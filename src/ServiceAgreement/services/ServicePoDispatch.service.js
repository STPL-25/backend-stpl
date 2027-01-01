// Supplier/Incharge dispatch for an auto-issued Service PO
// (sql/81_service_agreement_dispatch_grn.sql). Deliberately reuses existing
// infrastructure rather than adding a parallel one:
//   - sendPOGeneratedEmail / createInAppNotification
//     (Utils/Notify/notifyClient.js) — the same notification-service calls
//     PurchaseTeamService.sendPOEmail already uses for the regular PO flow.
//   - logPOSentToSupplier (sp_nt_LogPOSentToSupplier, sql/29_pr_tracking.sql)
//     — the same po_history_data audit row the regular PO flow already logs.
// Called from both PO-issuance paths: inline at an agreement's final
// approval (ServiceAgreement.controller.js) and from the hourly recurring
// sweep (ServiceAgreement/jobs/AgreementPoJob.js).
import { createInAppNotification, notifySupplier } from "../../Utils/Notify/notifyClient.js";
import { sendPoToSupplier } from "../../Utils/Notify/poDelivery.js";
import ServiceAgreementRepository from "../repository/ServiceAgreement.repository.js";
import PurchaseTeamService from "../../PurchaseTeam/services/PurchaseTeam.service.js";
import { signFileUrl } from "../../Utils/ImagesUpload/fileAccess.js";
import { buildServicePoPdf } from "./servicePoPdf.js";

const SUPPLIER_PORTAL_URL = process.env.SUPPLIER_PORTAL_URL || "http://localhost:5173/supplier";

const repo = new ServiceAgreementRepository();

/**
 * Builds the PO's PDF and stores it where ordinary PO PDFs live (so the supplier portal offers the download too).
 * Never throws: with no PDF the PO still goes out, by the text-only WhatsApp template / an e-mail with no attachment.
 */
async function preparePoPdf(po_basic_sno, po_no) {
  let pdf = {};
  try {
    const { header, items } = await repo.getServicePoPdfData(po_basic_sno);
    const { buffer, totalAmount } = buildServicePoPdf(header, items);
    const pdfFilename = `${String(po_no).replace(/[^\w.-]+/g, "_")}.pdf`;
    pdf = { pdfBuffer: buffer, pdfFilename, totalAmount: totalAmount.toFixed(2) };
    const url = await PurchaseTeamService.storePOPdf({ po_basic_sno, po_no, pdfBuffer: buffer, pdfFilename });
    return { ...pdf, storedUrl: url, pdfUrl: signFileUrl(url) };
  } catch (error) {
    console.error(`Service PO dispatch: PDF failed for PO ${po_no}:`, error.message);
    return pdf;
  }
}

// Never throws — a dispatch failure must not fail the approval/sweep that
// triggered it (same philosophy as sp_approve_service_agreement's own
// PO-issuance try/catch). Failures are just console-logged; nothing else in
// this module persists a dispatch-attempt row, since po_history_data (via
// logPOSentToSupplier/logServiceDispatchToIncharge) already is that record.
async function dispatchServicePo(po_basic_sno) {
  if (!po_basic_sno) return;

  let info;
  try {
    info = await repo.getServicePoDispatchInfo(po_basic_sno);
  } catch (error) {
    console.error(`Service PO dispatch: failed to load info for PO ${po_basic_sno}:`, error.message);
    return;
  }
  if (!info) {
    console.error(`Service PO dispatch: PO ${po_basic_sno} has no dispatch info (not a service PO?).`);
    return;
  }

  try {
    if (info.dispatch_type === "I") {
      if (info.incharge_ecno) {
        const result = await createInAppNotification({
          ecno: info.incharge_ecno,
          type: "info",
          title: "Service PO assigned to you",
          message: `PO ${info.po_no} for ${info.service_name} (Agreement ${info.agreement_no}) needs to be fulfilled — you're the configured Incharge for this service.`,
          data: { po_basic_sno, agreement_sno: info.agreement_sno },
        });
        if (!result.sent) {
          console.error(`Service PO dispatch: in-app notify to incharge ${info.incharge_ecno} failed for PO ${info.po_no}: ${result.reason}`);
        }
      } else {
        console.error(`Service PO dispatch: PO ${info.po_no} routed to Incharge but service has no incharge_ecno configured.`);
      }

      await repo.logServiceDispatchToIncharge(
        po_basic_sno,
        info.incharge_ecno || "SYSTEM",
        `Service PO routed to Incharge${info.incharge_ecno ? ` ${info.incharge_ecno}` : " (none configured)"}.`
      );
      return;
    }

    // Supplier path (default / dispatch_type === 'S')

    // Bell inside the supplier portal, regardless of whether an e-mail address is on file.
    // Best-effort: a lookup/notify failure must not stop the e-mail or the audit row below.
    let supplier_sno = null;
    try {
      supplier_sno = await repo.getPoVendorSno(po_basic_sno);
      const result = await notifySupplier({
        supplier_sno,
        type: "success",
        title: "New purchase order",
        message: `PO ${info.po_no} for ${info.service_name} has been issued to you. Open Purchase Orders to review and accept it.`,
        data: { kind: "po", view: "workspace", po_basic_sno, po_no: info.po_no },
      });
      if (!result.sent) {
        console.error(`Service PO dispatch: portal bell to supplier failed for PO ${info.po_no}: ${result.reason}`);
      }
    } catch (error) {
      console.error(`Service PO dispatch: portal bell lookup failed for PO ${info.po_no}:`, error.message);
    }

    // The supplier's own choice (KYC: E-mail / WhatsApp / SMS, to the PO e-mail / mobile it gave). If its KYC cannot be read, fall
    // back to the vendor e-mail this procedure already returns, exactly as before.
    let contact = null;
    try {
      if (supplier_sno) contact = await repo.getVendorContact(supplier_sno);
    } catch (error) {
      console.error(`Service PO dispatch: supplier contact lookup failed for PO ${info.po_no}:`, error.message);
    }
    contact = { ...(contact ?? {}), email: contact?.email || info.vendor_email };

    const { pdfBuffer, pdfFilename, pdfUrl, storedUrl, totalAmount: pdfTotal } = await preparePoPdf(po_basic_sno, info.po_no);
    // The message's total matches the PDF's (with GST); without a PDF, qty x rate as before.
    const totalAmount = pdfTotal ?? (Number(info.rate_amount) * Number(info.qty)).toFixed(2);
    const companyName = info.vendor_name || "Supplier";
    const result = await sendPoToSupplier({
      contact,
      email: {
        companyName, poNo: info.po_no, poDate: info.po_date, requiredDate: info.required_date,
        items: [{ prod_name: info.service_name, qty: info.qty, unit_price: info.rate_amount, total_amount: totalAmount }],
        totalAmount, termsConditions: null, deliveryAddress: null, portalUrl: SUPPLIER_PORTAL_URL, pdfBuffer, pdfFilename,
        scope: { po_basic_sno }, // the E-mail Account master picks the sender account from the PO's company / department
      },
      whatsapp: { companyName, poNo: info.po_no, poDate: info.po_date, requiredDate: info.required_date, totalAmount, portalUrl: SUPPLIER_PORTAL_URL, pdfUrl, pdfFilename },
    });
    if (!result.sent) console.error(`Service PO dispatch: ${result.channel} to supplier failed for PO ${info.po_no}: ${result.reason}`);

    const via = result.channel === "WHATSAPP" ? "WhatsApp" : "E-mail";
    await PurchaseTeamService.recordPoSend({
      po_basic_sno, po_no: info.po_no, po_pdf_url: storedUrl, sent_by: info.created_by || "SYSTEM",
      channel: result.channel, requested: result.requested, to: result.to, sent: result.sent, reason: result.reason,
    });
    if (result.sent) {
      await repo.logPOSentToSupplier(po_basic_sno, info.created_by || "SYSTEM", `Service PO auto-issued and sent to supplier by ${via}.`);
    }

    if (info.created_by) {
      const result = await createInAppNotification({
        ecno: info.created_by,
        type: result.sent ? "success" : "warning",
        title: result.sent ? "Service PO sent to supplier" : "Service PO not sent to supplier",
        message: result.sent
          ? `PO ${info.po_no} for Agreement ${info.agreement_no} was sent to ${info.vendor_name || "the supplier"} by ${via}.`
          : `PO ${info.po_no} for Agreement ${info.agreement_no} could not be sent to ${info.vendor_name || "the supplier"}: ${result.reason || "unknown reason"}.`,
        data: { po_basic_sno, agreement_sno: info.agreement_sno },
      });
      if (!result.sent) {
        console.error(`Service PO dispatch: in-app confirmation to ${info.created_by} failed for PO ${info.po_no}: ${result.reason}`);
      }
    }
  } catch (error) {
    console.error(`Service PO dispatch crashed for PO ${po_basic_sno}:`, error.message);
  }
}

export { dispatchServicePo };
