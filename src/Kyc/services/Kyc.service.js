import axios from "axios";
import crypto from "crypto";
import bcrypt from "bcryptjs";
import xml2js from "xml2js";
import KYCRepo from "../repository/Kyc.repository.js";
import { setupLink } from "../../SetAccess/setAccess.token.js";
import { sendSupplierInviteEmail, sendSupplierLoginWhatsApp } from "../../Utils/Notify/notifyClient.js";

const { stripPrefix } = xml2js.processors;
const GSTN_SERVICE_URL =
  process.env.GSTN_SERVICE_URL ||
  "http://10.0.21.2/Mywebservice/MyWebService.asmx";
const GSTN_SOAP_ACTION = "http://tempuri.org/Get_GSTN_Details";
const GSTN_SERVICE_TIMEOUT_MS =
  Number(process.env.GSTN_SERVICE_TIMEOUT_MS) || 15000;

const SUPPLIER_PORTAL_URL =
  process.env.SUPPLIER_PORTAL_URL || "http://localhost:5173/supplier";
const SALT_ROUNDS = 10;

function generateTempPassword() {
  // 10 URL-safe chars, e.g. "aZ3-kQ9pLm" — easy to read out/paste
  return crypto.randomBytes(8).toString("base64url").slice(0, 10);
}

function escapeXml(value) {
  return value
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

class KYCServices {
  static kycRepository = new KYCRepo();

  static async createKYCRecord(data) {
    const { orgMappings, ...kycPayload } = data;

    if (Array.isArray(orgMappings) && orgMappings.length > 0) {
      const invalid = await this.kycRepository.validateOrgMappings(orgMappings);
      if (invalid.length > 0) {
        const error = new Error(
          `These company/division/branch/department selections don't form a real combination: ${invalid
            .map((m) => `com ${m.com_sno} / div ${m.div_sno} / branch ${m.brn_sno} / dept ${m.dept_sno}`)
            .join("; ")}`
        );
        error.statusCode = 400;
        throw error;
      }
    }

    const result = await this.kycRepository.createKYCRecord(kycPayload);
    const kycBasicInfoSno = result?.kyc_basic_info_sno;

    if (kycBasicInfoSno && Array.isArray(orgMappings) && orgMappings.length > 0) {
      await this.kycRepository.createKYCOrgMappings(kycBasicInfoSno, orgMappings, kycPayload.created_by);
    }

    // How the supplier wants POs (E-mail / WhatsApp / SMS + the PO e-mail / mobile). Saved by its own small procedure so the large
    // insert procedure stays untouched. The KYC is already created: a failure here must not lose it (POs then go by e-mail).
    const { po_channel, po_email, po_mobile } = kycPayload;
    if (kycBasicInfoSno && (po_channel || po_email || po_mobile)) {
      try {
        await this.kycRepository.savePoDelivery({
          kyc_basic_info_sno: kycBasicInfoSno,
          po_channel: po_channel ? String(po_channel).trim().toUpperCase() : null,
          po_email: po_email ? String(po_email).trim() : null,
          po_mobile: po_mobile ? String(po_mobile).replace(/[\s-]/g, "") : null,
        });
      } catch (error) {
        console.error(`[kyc] PO delivery preference for KYC ${kycBasicInfoSno} was not saved:`, error.message);
      }
    }

    return result;
  }

  static getKYCOrgMappings(kycBasicInfoSno) {
    return this.kycRepository.getKYCOrgMappings(kycBasicInfoSno);
  }

  static getAllKycRecord(hierarchyJson) {
    return this.kycRepository.getAllKYCRecords(hierarchyJson);
  }

  /** 404 (not 403 - do not confirm it exists) when this KYC is registered only for companies the caller cannot see. */
  static async assertKycVisible(kycBasicInfoSno, hierarchyJson) {
    if (!(await this.kycRepository.isKycVisible(kycBasicInfoSno, hierarchyJson))) {
      const error = new Error("Supplier not found");
      error.statusCode = 404;
      throw error;
    }
  }
  static getKycApproval(ecno) {
    return this.kycRepository.getKycApproval(ecno);
  }

  static getSupplierStatusList(hierarchyJson) {
    return this.kycRepository.getSupplierStatusList(hierarchyJson);
  }

  static async getSupplierStatusTimeline(source, recordId) {
    const [header, stages, history] = await this.kycRepository.getSupplierStatusTimeline(source, recordId);
    return { header: header?.[0] ?? null, stages: stages ?? [], history: history ?? [] };
  }

  static async getSupplierFullDetails(source, recordId) {
    // RS7 (grn sql/92) = the changes the supplier made on the portal; absent until that migration is applied.
    const [basic, addresses, banks, contacts, documents, verifications, modifications] =
      await this.kycRepository.getSupplierFullDetails(source, recordId);
    return {
      basic: basic?.[0] ?? null,
      addresses: addresses ?? [],
      banks: banks ?? [],
      contacts: contacts ?? [],
      documents: documents ?? [],
      verifications: verifications ?? [],
      // approvals (grn sql/93) is JSON text too, like old_data / new_data / files
      modifications: (modifications ?? []).map((m) => this.#changeRow(m)),
    };
  }

  static #parseJson(text, fallback) {
    try {
      return text ? JSON.parse(text) : fallback;
    } catch {
      return fallback;
    }
  }

  // The JSON columns of a change request, as objects.
  static #changeRow(r) {
    return {
      ...r,
      old_data: this.#parseJson(r.old_data, null),
      new_data: this.#parseJson(r.new_data, null),
      files: this.#parseJson(r.files, []),
      approvals: this.#parseJson(r.approvals, []),
    };
  }

  /** The decision on a KYC change, on WhatsApp too - only for a supplier that chose WhatsApp. */
  static async sendKycChangeWhatsApp(row, note, send) {
    const contact = await this.kycRepository.getSupplierContact(row.kyc_basic_info_sno);
    if (String(contact?.po_channel ?? "").toUpperCase() !== "WHATSAPP") return { sent: false, reason: "supplier did not choose WhatsApp" };
    return send({
      template: row.status === "A" ? "kyc_change_approved" : "kyc_change_rejected",
      to: String(contact.po_mobile ?? "").trim() || String(contact.mobile_number ?? "").trim(),
      data: { companyName: contact.company_name, requestNo: row.version_no, reason: row.decision_note ?? note },
    });
  }

  /** Supplier KYC change requests for one approver: { waiting (for me), history (I acted on) } - grn sql/93. */
  static async getKycChangeApprovals(ecno) {
    const [waiting, history] = await this.kycRepository.getKycChangeApprovals(ecno);
    return { waiting: (waiting ?? []).map((r) => this.#changeRow(r)), history: (history ?? []).map((r) => this.#changeRow(r)) };
  }

  /** Approve / reject one request as `ecno`. Returns the procedure's row (status P / A / R, the next approver, the supplier). */
  static actKycChange(input) {
    return this.kycRepository.actOnKycChange(input);
  }

  static getPendingApprovals(ecno, scope) {
    return this.kycRepository.getPendingApprovals(ecno, scope);
  }

  static async approveKyc(data) {
    const recordsets = await this.kycRepository.approveKyc(data);
    // The SP emits debug SELECTs first; its real outcome is the last
    // recordset that carries a `result` column.
    const outcome =
      [...recordsets]
        .reverse()
        .find((rs) => rs?.length && "result" in rs[0]) ??
      recordsets[recordsets.length - 1] ??
      [];
    const row = outcome[0];

    // Final-stage approval (an earlier stage returns next_approver_ecno) — create the supplier's ledger.
    if (row?.result === "SUCCESS" && data.action === "approve" && !row.next_approver_ecno) {
      row.supplier_ledger = await this.createSupplierLedger(data.kyc_basic_info_sno, data.ecno);
    }

    // Final-stage approval generated the supplier code — send the portal
    // invite mail (username + temp password, forced reset on first login).
    if (row?.result === "SUCCESS" && row?.supp_code) {
      row.supplier_invite = await this.sendSupplierInvite(
        data.kyc_basic_info_sno,
        data.ecno
      );
    }

    // Rejected: e-mail the supplier a private link to correct the KYC and send it again (sql/155). Never throws - the rejection
    // is already committed; the approval screen shows row.resubmit_link when the link or its e-mail did not work.
    if (row?.result === "SUCCESS" && data.action === "reject") {
      try {
        const { default: KycResubmitService } = await import("../../KycResubmit/KycResubmit.service.js");
        row.resubmit_link = await KycResubmitService.issueAndSend({
          kycId: data.kyc_basic_info_sno,
          reason: data.comments,
          createdBy: data.ecno,
        });
      } catch (error) {
        console.error(`[kyc-resubmit] could not start for KYC ${data.kyc_basic_info_sno}:`, error.message);
        row.resubmit_link = { issued: false, emailSent: false, reason: "The correction link could not be created." };
      }
    }

    return outcome;
  }

  // Never throws: the approval is already committed by the stored procedure. A missed ledger can be created later by running
  // sp_nt_CreateSupplierLedger for that KYC.
  static async createSupplierLedger(kyc_basic_info_sno, created_by) {
    try {
      const ledger = await this.kycRepository.createSupplierLedger(kyc_basic_info_sno, created_by);
      return { created: true, head_sno: ledger.head_sno, head_code: ledger.head_code, head_name: ledger.head_name };
    } catch (error) {
      console.error(`Supplier ledger failed for KYC ${kyc_basic_info_sno}:`, error.message);
      return { created: false, reason: "The supplier ledger could not be created" };
    }
  }

  // Creates/resets the supplier portal login and emails the credentials.
  // Never throws: an email failure must not roll back an approval that has
  // already been committed by the stored procedure.
  // Result: { loginCreated, emailSent, login_email?, reason? } - the approval screen shows a warning when either is false, because
  // the supplier then has a code but cannot sign in (no login) or was never told the temporary password (login, no e-mail).
  static async sendSupplierInvite(kyc_basic_info_sno, created_by) {
    let loginCreated = false;
    try {
      const contact = await this.kycRepository.getSupplierContact(kyc_basic_info_sno);
      if (!contact?.email) {
        return { loginCreated, emailSent: false, reason: "No email on the KYC record - no supplier portal login was created" };
      }

      const tempPassword = generateTempPassword();
      const password_hash = await bcrypt.hash(tempPassword, SALT_ROUNDS);

      await this.kycRepository.createSupplierLogin({
        kyc_basic_info_sno,
        login_email: contact.email,
        password_hash,
        created_by,
      });
      loginCreated = true;

      const mailResult = await sendSupplierInviteEmail({
        to: contact.email,
        companyName: contact.company_name || "Supplier",
        suppCode: contact.supp_code,
        tempPassword,
        portalUrl: SUPPLIER_PORTAL_URL,
        scope: { kyc_basic_info_sno }, // the E-mail Account master picks the sender account from the KYC record's company
      });

      // Also on WhatsApp when the supplier chose WhatsApp for what it receives (KYC "Receive Purchase Orders By", sql/194): the supplier
      // code and a private set-up link (never the password), to its PO mobile else its KYC mobile. Best-effort, never throws.
      let whatsapp = {}; // only present when WhatsApp was attempted
      const waTo = String(contact.po_mobile ?? "").trim() || String(contact.mobile_number ?? "").trim();
      if (String(contact.po_channel ?? "").toUpperCase() === "WHATSAPP" && waTo) {
        const { link, expiresAt } = setupLink({ kind: "supplier", id: contact.supp_code, passwordHash: password_hash, portalUrl: SUPPLIER_PORTAL_URL });
        const wa = await sendSupplierLoginWhatsApp({ to: waTo, companyName: contact.company_name || "Supplier", suppCode: contact.supp_code, link, expiresAt });
        whatsapp = { whatsappSent: Boolean(wa.sent) };
        if (!wa.sent) console.error(`Supplier invite: WhatsApp for KYC ${kyc_basic_info_sno} not sent: ${wa.reason}`);
      }

      return {
        loginCreated, emailSent: mailResult.sent, ...whatsapp, login_email: contact.email,
        ...(mailResult.sent ? {} : { reason: `The login was created but the invite e-mail was not sent (${mailResult.reason ?? "mail service unavailable"}) - the supplier does not have the temporary password` }),
      };
    } catch (error) {
      console.error(`Supplier invite failed for KYC ${kyc_basic_info_sno}:`, error.message);
      return {
        loginCreated, emailSent: false,
        reason: loginCreated ? error.message : `No supplier portal login was created: ${error.message}`,
      };
    }
  }

  static fetchVendorDatas(filters = {}) {
    return this.kycRepository.fetchVendorDatas(filters);
  }

  static async getGSTNDetails(gst) {
    const xmlPayload = `<?xml version="1.0" encoding="utf-8"?>
<soap:Envelope xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/">
  <soap:Body>
    <Get_GSTN_Details xmlns="http://tempuri.org/">
      <GSTN>${escapeXml(gst)}</GSTN>
    </Get_GSTN_Details>
  </soap:Body>
</soap:Envelope>`;

    const response = await axios.post(GSTN_SERVICE_URL, xmlPayload, {
      headers: {
        "Content-Type": "text/xml; charset=utf-8",
        SOAPAction: GSTN_SOAP_ACTION,
      },
      responseType: "text",
      timeout: GSTN_SERVICE_TIMEOUT_MS,
    });

    const parser = new xml2js.Parser({
      explicitArray: false,
      tagNameProcessors: [stripPrefix],
      trim: true,
    });

    const parsedXml = await parser.parseStringPromise(response.data);
    const resultNode =
      parsedXml?.Envelope?.Body?.Get_GSTN_DetailsResponse
        ?.Get_GSTN_DetailsResult;

    if (!resultNode) {
      const error = new Error("No result returned from GSTN service");
      error.statusCode = 502;
      throw error;
    }

    const jsonString =
      typeof resultNode === "object" &&
      resultNode !== null &&
      "_" in resultNode
        ? resultNode._
        : resultNode;

    if (typeof jsonString !== "string") {
      const error = new Error("Invalid result returned from GSTN service");
      error.statusCode = 502;
      throw error;
    }

    try {
      return JSON.parse(jsonString);
    } catch {
      const error = new Error("Invalid JSON returned by GSTN service");
      error.statusCode = 502;
      throw error;
    }
  }
}

export default KYCServices;
