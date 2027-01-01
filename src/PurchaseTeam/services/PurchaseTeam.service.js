import PurchaseTeamRepository from "../repository/PurchaseTeam.repository.js";
import { notifySupplier } from "../../Utils/Notify/notifyClient.js";
import { sendPoToSupplier } from "../../Utils/Notify/poDelivery.js";
import { ftpUploader } from "../../Utils/ImagesUpload/ImgUpload.js";
import { nanoid } from "nanoid";
import { poWorkflowMissingMessage } from "../poWorkflowMessage.js";

const SUPPLIER_PORTAL_URL =
  process.env.SUPPLIER_PORTAL_URL || "http://localhost:5173/supplier";

import { signFileUrl } from "../../Utils/ImagesUpload/fileAccess.js";

const PO_PDF_SUBDIRECTORY = "NON_TRADE_DATAS/PO_DATAS";

// "2026-11-14" -> "14 Nov 2026"; anything unparseable is shown as given rather than as "Invalid Date".
function formatDate(value) {
  const d = new Date(value);
  return Number.isNaN(d.getTime())
    ? String(value)
    : d.toLocaleDateString("en-GB", { day: "2-digit", month: "short", year: "numeric" });
}

class PurchaseTeamService {
  static repo = new PurchaseTeamRepository();

  static async getApprovedPRs(hierarchyJson) {
    return this.repo.getApprovedPRs(hierarchyJson);
  }

  static async getVendorDrivenApprovedPRs(filters) {
    return this.repo.getVendorDrivenApprovedPRs(filters);
  }

  static async getApprovedVendors(filters, hierarchyJson) {
    return this.repo.getApprovedVendors(filters, hierarchyJson);
  }

  static async createSupplierQuotation(quotationData) {
    return this.repo.createSupplierQuotation(quotationData);
  }

  static async updateSupplierQuotation(quotationData) {
    return this.repo.updateSupplierQuotation(quotationData);
  }

  /** { configured, workflow_types_id, scope_label, message? } - message is set when nothing is configured. */
  static async checkPoWorkflow(scope) {
    const row = await this.repo.checkPoWorkflow(scope);
    const configured = row.configured === true || row.configured === 1;
    return {
      configured,
      workflow_types_id: row.workflow_types_id ?? null,
      scope_label: row.scope_label ?? null,
      ...(configured ? {} : { message: poWorkflowMissingMessage(row.scope_label) }),
    };
  }

  static async getSupplierQuotations(prBasicSno,pr_no) {
    return this.repo.getSupplierQuotations(prBasicSno,pr_no);
  }

  static async getQuotationSupplyInfo(vendorSno, comSno) {
    return this.repo.getQuotationSupplyInfo(vendorSno, comSno);
  }

  static async selectQuotation(selectedQuotation, selectedBy) {
    await this.repo.assertCanSelectQuotation(selectedQuotation?.sq_basic_sno, selectedBy);
    return this.repo.selectQuotation(selectedQuotation, selectedBy);
  }

  static async deselectQuotation(selectedQuotation, selectedBy) {
    await this.repo.assertCanSelectQuotation(selectedQuotation?.sq_basic_sno, selectedBy);
    return this.repo.deselectQuotation(selectedQuotation, selectedBy);
  }

  static async createPOFromQuotation(poData) {
    return this.repo.createPOFromQuotation(poData);
  }

  static async createVendorDrivenPO(poData) {
    return this.repo.createVendorDrivenPO(poData);
  }

  // Emails the supplier the PO PDF the frontend already generated (it has
  // the real po_no returned by createPOFromQuotation baked into it). Never
  // throws: a mail failure must not fail the request after the PDF was
  // already generated and the PO already saved.
  static async sendPOEmail({
    vendor_sno,
    po_no,
    po_date,
    required_date,
    terms_conditions,
    delivery_address,
    items,
    pdfBuffer,
    pdfFilename,
    po_basic_sno,
    sent_by,
  }) {
    let po_pdf_url;
    try {
      po_pdf_url = await this.storePOPdf({ po_basic_sno, po_no, pdfBuffer, pdfFilename });
    } catch (error) {
      // Storage failure must not block the email that follows.
      console.error("PO PDF storage failed:", error.message);
    }

    // Bell inside the supplier portal - independent of the e-mail below (no address on file, or a bounce,
    // must not hide the PO from a supplier who logs in). Fire-and-forget; also fires on a re-send.
    notifySupplier({
      supplier_sno: vendor_sno,
      type: "success",
      title: "New purchase order",
      message: `PO ${po_no} has been issued to you${required_date ? `, required by ${formatDate(required_date)}` : ""}. Open Purchase Orders to review and accept it.`,
      data: { kind: "po", view: "workspace", po_basic_sno: po_basic_sno ?? undefined, po_no },
    }).catch(() => {});

    // Every outcome, sent or not, goes to the PO send log (sql/218) that PR Tracking and the report read.
    const finish = async (outcome) => {
      await this.recordPoSend({
        po_basic_sno, po_no, po_pdf_url, sent_by,
        channel: outcome.channel, requested: outcome.requested, to: outcome.sent_to, sent: outcome.sent, reason: outcome.reason,
      });
      return outcome;
    };

    try {
      const contact = await this.repo.getVendorContact(vendor_sno);
      if (!contact) return finish({ emailSent: false, sent: false, reason: "Vendor KYC record not found", po_pdf_url });

      const safeItems = Array.isArray(items) ? items : [];
      const totalAmount = safeItems.reduce(
        (sum, it) => sum + (Number(it.total_amount) || Number(it.qty) * Number(it.unit_price) || 0),
        0
      );
      const companyName = contact.company_name || "Supplier";

      // How the supplier wants POs (KYC: E-mail / WhatsApp / SMS, to the PO e-mail / mobile it gave; sql/194).
      const result = await sendPoToSupplier({
        contact,
        email: {
          companyName, poNo: po_no, poDate: po_date, requiredDate: required_date, items: safeItems, totalAmount: totalAmount.toFixed(2),
          termsConditions: terms_conditions, deliveryAddress: delivery_address, portalUrl: SUPPLIER_PORTAL_URL, pdfBuffer, pdfFilename,
          scope: { po_basic_sno }, // the E-mail Account master picks the sender account from the PO's company / department
        },
        whatsapp: { companyName, poNo: po_no, poDate: po_date, requiredDate: required_date, totalAmount: totalAmount.toFixed(2), portalUrl: SUPPLIER_PORTAL_URL, pdfUrl: signFileUrl(po_pdf_url), pdfFilename },
      });
      if (!result.sent) console.error(`PO ${po_no}: not delivered by ${result.channel}: ${result.reason}`);

      // emailSent keeps its old meaning for existing callers: "the PO reached the supplier by e-mail".
      return finish({
        emailSent: result.channel === "EMAIL" && result.sent,
        sent: result.sent,
        channel: result.channel,
        requested: result.requested,
        sent_to: result.to,
        login_email: contact.email,
        po_pdf_url,
        ...(result.reason ? { reason: result.reason } : {}),
      });
    } catch (error) {
      console.error("PO delivery failed:", error.message);
      return finish({ emailSent: false, sent: false, reason: error.message, po_pdf_url });
    }
  }

  /** One row per send attempt (sql/218). Never throws: a logging failure must not look like a send failure. */
  static async recordPoSend({ po_basic_sno, po_no, channel, requested, to, sent, reason, po_pdf_url, sent_by }) {
    if (!po_basic_sno) return;
    try {
      await this.repo.logPoSend({
        po_basic_sno, po_no,
        channel: channel || "EMAIL",
        requested_channel: requested ?? null,
        sent_to: to ?? null,
        send_status: sent ? "SENT" : "FAILED",
        reason: reason ? String(reason).slice(0, 500) : null,
        po_pdf_url: po_pdf_url ?? null,
        sent_by: sent_by ?? null,
      });
    } catch (error) {
      console.error(`PO ${po_no}: send log failed:`, error.message);
    }
  }

  // Additive-only PR-tracking hook, called from the controller AFTER
  // sendPOEmail's own response is already decided — logs the transition and
  // pushes a live update to the requester's tracking page. Swallows its own
  // errors so a tracking-side failure can never surface as a PO-send failure.
  static async logSentToSupplierAndBroadcast({ po_basic_sno, status_by, io, sent, channel, sent_to }) {
    if (!po_basic_sno) return;
    try {
      // The "sent to supplier" history row is written only when the message was actually accepted.
      if (sent) {
        const by = channel === "WHATSAPP" ? "WhatsApp" : "E-mail";
        await this.repo.logPOSentToSupplier(po_basic_sno, status_by, `PO sent to supplier by ${by}${sent_to ? ` (${sent_to})` : ""}`.slice(0, 250));
      }
      const pr_no = await this.repo.getPrNoByPoBasicSno(po_basic_sno);
      if (pr_no && io) {
        io.to(`pr:track:${pr_no}`).emit("pr:track:updated", {
          pr_no,
          stage: sent ? "PO Sent" : "PO not sent",
          status: sent ? "SENT_TO_SUPPLIER" : "SEND_FAILED",
          payload: { po_basic_sno, status_by },
        });
      }
    } catch (error) {
      console.error("PR tracking hook (sendPOEmail) failed:", error.message);
    }
  }

  // Uploads the PO PDF to FTP and, when the caller knows which PO row this
  // belongs to (final-approval flow), persists the URL onto po_request_info
  // so the supplier portal can offer it as a download.
  static async storePOPdf({ po_basic_sno, po_no, pdfBuffer, pdfFilename }) {
    if (!pdfBuffer) return undefined;

    const extension = (pdfFilename || "").split(".").pop() || "pdf";
    const uniqueFileName = `${po_no}_${nanoid(8)}.${extension}`;

    const result = await ftpUploader.uploadFile(pdfBuffer, uniqueFileName, PO_PDF_SUBDIRECTORY);
    if (!result.success) {
      console.error("PO PDF FTP upload failed:", result.message);
      return undefined;
    }

    const url = `${process.env.SERVER_URL}/dwl/${PO_PDF_SUBDIRECTORY}/${uniqueFileName}`;

    if (po_basic_sno) {
      await this.repo.savePOPdfUrl(po_basic_sno, url);
    }

    return url;
  }

  static async getVendorBankDetails(vendorSno) {
    return this.repo.getVendorBankDetails(vendorSno);
  }

  static async updateItemQuantity(updateData) {
    return this.repo.updateItemQuantity(updateData);
  }

  static async savePOConfirmation(confirmationData) {
    return this.repo.savePOConfirmation(confirmationData);
  }

  static async getPOConfirmation(prBasicSno, prNo) {
    return this.repo.getPOConfirmation(prBasicSno, prNo);
  }

  static async saveSplitGroup(splitData) {
    console.log("Saving split group with data:", splitData);
    return this.repo.saveSplitGroup(splitData);
  }

  static async getSplitGroups(prBasicSno) {
    return this.repo.getSplitGroups(prBasicSno);
  }

  static async updateSplitGroupOrg(data) {
    return this.repo.updateSplitGroupOrg(data);
  }

  static async saveQuotationDraft(redisClient, ecno, draftData) {
    return this.repo.saveQuotationDraft(redisClient, ecno, draftData);
  }

  static async getQuotationDrafts(redisClient, ecno) {
    return this.repo.getQuotationDrafts(redisClient, ecno);
  }

  static async deleteQuotationDraft(redisClient, ecno, draftId) {
    return this.repo.deleteQuotationDraft(redisClient, ecno, draftId);
  }
}

export default PurchaseTeamService;
