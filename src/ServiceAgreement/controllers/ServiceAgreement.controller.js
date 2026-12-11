import ServiceAgreementService from "../services/ServiceAgreement.service.js";
import { dispatchServicePo } from "../services/ServicePoDispatch.service.js";
import { notifyApproversNow } from "../jobs/AgreementPoJob.js";
import { invalidateCacheByPattern } from "../../Middleware/redisCache.js";
import { ftpUploader } from "../../Utils/ImagesUpload/ImgUpload.js";
import { notifyDecision } from "../../Utils/Notify/notifyClient.js";

const AGREEMENT_DOC_SUBDIRECTORY = "NON_TRADE_DATAS/SERVICE_AGREEMENTS";
const SIGNED_DOC_SUBDIRECTORY = "NON_TRADE_DATAS/SERVICE_AGREEMENTS_SIGNED";

// Every list/approval screen for service agreements listens on this room.
const notifyAgreementChange = (req, payload) =>
  req.io?.to("service_agreement:approval").emit("service_agreement:approval:updated", payload);

// The create/edit forms post multipart FormData, so the supplier split
// arrives as a JSON string (or already-parsed values when
// the client posts JSON). Returns undefined for absent/blank, throws on garbage.
function parseJsonField(value, fieldName) {
  if (value === undefined || value === null || value === "") return undefined;
  if (typeof value !== "string") return value;
  try {
    return JSON.parse(value);
  } catch {
    throw new Error(`${fieldName} must be valid JSON`);
  }
}

// vendors: [{ vendor_sno, share_amount }]. The SP re-validates everything (approved
// vendors, no duplicates, shares must add up to rate x qty) — this only guards the
// shape so a malformed post gets a clean 400 instead of a confusing SQL error.
function readSuppliers(body) {
  const vendors = parseJsonField(body.vendors, "vendors");
  if (vendors === undefined) {
    // Legacy single-supplier clients: the SP falls back to vendor_sno at 100%.
    return body.vendor_sno ? { vendors: undefined } : { error: "At least one supplier is required" };
  }
  if (!Array.isArray(vendors) || vendors.length === 0) {
    return { error: "vendors must be a non-empty list of { vendor_sno, share_amount }" };
  }
  if (vendors.some((v) => !v?.vendor_sno || !(Number(v.share_amount) > 0))) {
    return { error: "Every supplier needs a vendor and a share amount greater than zero" };
  }
  return { vendors };
}

// sql/157: a Statutory agreement is a government / utility due (PF, ESI, property tax ...) paid on Statutory Payments. It has
// no supplier and the document is optional; instead it carries { kind, amount_type, payee_sno?, reference_no? }. The client
// says which type it is filling in, only so the supplier / document checks here can be skipped - the SP decides by the
// service's real type and re-checks everything.
const isStatutoryForm = (body) => String(body?.agreement_type ?? "").toUpperCase() === "STATUTORY";
function readStatutoryDue(body) {
  const due = parseJsonField(body.statutory_due, "statutory_due");
  if (!due || typeof due !== "object" || Array.isArray(due)) {
    return { error: "Choose where it is paid on Statutory Payments (Others or GST) and whether the amount is Fixed or Unfixed" };
  }
  return { statutory_due: due };
}

// sql/177: an optional advance on Fixed / Unfixed agreements - Returnable (a deposit the supplier gives back) or
// Non-Returnable. The form posts both fields only when an advance is chosen. The SP re-checks everything; this only gives a
// clean 400 for a malformed post. A Statutory due has no advance, so whatever was posted is dropped.
const ADVANCE_TYPES = ["RETURNABLE", "NON_RETURNABLE"];
function readAdvance(body) {
  if (isStatutoryForm(body)) return { advance_type: undefined, advance_amount: undefined };
  const type = String(body?.advance_type ?? "").trim().toUpperCase();
  if (!type) return { advance_type: undefined, advance_amount: undefined };
  if (!ADVANCE_TYPES.includes(type)) {
    return { error: "advance_type must be RETURNABLE (Returnable Advance) or NON_RETURNABLE (Non-Returnable Advance)" };
  }
  const amount = Number(body?.advance_amount);
  if (!(amount > 0)) return { error: "Enter the advance amount (greater than zero) for the chosen advance type" };
  return { advance_type: type, advance_amount: amount };
}

class ServiceAgreementController {
  static async createServiceAgreement(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      let {
        com_sno, div_sno, brn_sno, dept_sno, service_sno, vendor_sno,
        qty, rate_amount, rate_uom_sno, recurrence_cadence_sno,
        po_generation_day, notify_days_before,
        period_start_date, period_end_date, remarks, terms_conditions,
      } = req.body;

      if (!com_sno || !div_sno || !brn_sno || !dept_sno || !service_sno) {
        return res.status(400).json({ success: false, error: "com_sno, div_sno, brn_sno, dept_sno and service_sno are required" });
      }
      const statutory = isStatutoryForm(req.body);
      const { vendors, error: supplierError } = statutory ? { vendors: undefined } : readSuppliers(req.body);
      if (supplierError) return res.status(400).json({ success: false, error: supplierError });
      const { statutory_due, error: dueError } = statutory ? readStatutoryDue(req.body) : {};
      if (dueError) return res.status(400).json({ success: false, error: dueError });
      const { advance_type, advance_amount, error: advanceError } = readAdvance(req.body);
      if (advanceError) return res.status(400).json({ success: false, error: advanceError });
      if (statutory) qty = qty || 1;
      if (!qty || !rate_amount) {
        return res.status(400).json({ success: false, error: "qty and rate_amount are required (an approximate rate is fine for an Unfixed agreement)" });
      }
      if (!recurrence_cadence_sno) {
        return res.status(400).json({ success: false, error: "recurrence_cadence_sno is required" });
      }
      if (!period_start_date || !period_end_date) {
        return res.status(400).json({ success: false, error: "period_start_date and period_end_date are required" });
      }

      // Upload the agreement/contract document to FTP. Required — an
      // agreement can't be submitted without one (sp_nt_CreateServiceAgreement
      // THROWs 58105 otherwise) — except a Statutory due, where it is optional.
      let agreement_doc_url = "";
      if (Array.isArray(req.files) && req.files.length) {
        const doc = req.files.find((f) => f.fieldname === "agreement_document") || req.files[0];
        if (doc) {
          agreement_doc_url = await ftpUploader.uploadFileIfExists(doc, AGREEMENT_DOC_SUBDIRECTORY);
        }
      }
      if (!agreement_doc_url && !statutory) {
        return res.status(400).json({ success: false, error: "Agreement document upload failed or was not provided" });
      }

      const data = await ServiceAgreementService.createServiceAgreement({
        com_sno, div_sno, brn_sno, dept_sno, service_sno, vendor_sno, vendors, statutory_due,
        qty, rate_amount, rate_uom_sno, recurrence_cadence_sno,
        po_generation_day, notify_days_before,
        period_start_date, period_end_date, remarks, terms_conditions,
        advance_type, advance_amount,
        agreement_doc_url,
        // created_by is always the authenticated session's ecno, never client-supplied
        created_by: ecno,
      });

      await invalidateCacheByPattern(req.redisClient, "service_agreement:list:*");
      notifyAgreementChange(req, { action: "created", approved_by: ecno });
      notifyApproversNow(req.io);

      res.json({ success: true, data });
    } catch (error) {
      console.error("Error in createServiceAgreement:", error);
      res.status(500).json({ success: false, error: error.message });
    }
  }

  // Edits an existing Approved/Rejected agreement, or RENEWS an Expired one
  // (sp_nt_UpdateServiceAgreement treats status X as a renewal: new version,
  // same agreement_no). Either way it re-enters approval (status goes back to
  // 'P' and the first approver is re-resolved), it does not take effect
  // immediately, and every submit keeps a version snapshot for the History view.
  // The document is optional here (unlike create): if no new file is
  // attached, req.body.agreement_doc_url (the existing URL the list screen
  // already had from sp_nt_GetServiceAgreements) is carried forward as-is.
  static async updateServiceAgreement(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      let {
        agreement_sno,
        com_sno, div_sno, brn_sno, dept_sno, service_sno, vendor_sno,
        qty, rate_amount, rate_uom_sno, recurrence_cadence_sno,
        po_generation_day, notify_days_before,
        period_start_date, period_end_date, remarks, terms_conditions,
        agreement_doc_url: existingDocUrl,
      } = req.body;

      if (!agreement_sno) {
        return res.status(400).json({ success: false, error: "agreement_sno is required" });
      }
      if (!com_sno || !div_sno || !brn_sno || !dept_sno || !service_sno) {
        return res.status(400).json({ success: false, error: "com_sno, div_sno, brn_sno, dept_sno and service_sno are required" });
      }
      const statutory = isStatutoryForm(req.body);
      const { vendors, error: supplierError } = statutory ? { vendors: undefined } : readSuppliers(req.body);
      if (supplierError) return res.status(400).json({ success: false, error: supplierError });
      const { statutory_due, error: dueError } = statutory ? readStatutoryDue(req.body) : {};
      if (dueError) return res.status(400).json({ success: false, error: dueError });
      const { advance_type, advance_amount, error: advanceError } = readAdvance(req.body);
      if (advanceError) return res.status(400).json({ success: false, error: advanceError });
      if (statutory) qty = qty || 1;
      if (!qty || !rate_amount) {
        return res.status(400).json({ success: false, error: "qty and rate_amount are required" });
      }
      if (!period_start_date || !period_end_date) {
        return res.status(400).json({ success: false, error: "period_start_date and period_end_date are required" });
      }

      let agreement_doc_url = existingDocUrl || "";
      if (Array.isArray(req.files) && req.files.length) {
        const doc = req.files.find((f) => f.fieldname === "agreement_document") || req.files[0];
        if (doc) {
          agreement_doc_url = await ftpUploader.uploadFileIfExists(doc, AGREEMENT_DOC_SUBDIRECTORY);
        }
      }
      if (!agreement_doc_url && !statutory) {
        return res.status(400).json({ success: false, error: "Agreement document is required (upload a new one, or keep the existing one)" });
      }

      const data = await ServiceAgreementService.updateServiceAgreement({
        agreement_sno,
        com_sno, div_sno, brn_sno, dept_sno, service_sno, vendor_sno, vendors, statutory_due,
        qty, rate_amount, rate_uom_sno, recurrence_cadence_sno,
        po_generation_day, notify_days_before,
        period_start_date, period_end_date, remarks, terms_conditions,
        advance_type, advance_amount,
        agreement_doc_url,
        // edited_by is always the authenticated session's ecno, never client-supplied
        edited_by: ecno,
      });

      await invalidateCacheByPattern(req.redisClient, "service_agreement:list:*");
      notifyAgreementChange(req, { agreement_sno, action: "updated", approved_by: ecno });
      notifyApproversNow(req.io);

      res.json({ success: true, data });
    } catch (error) {
      console.error("Error in updateServiceAgreement:", error);
      res.status(500).json({ success: false, error: error.message });
    }
  }

  static async approveServiceAgreement(req, res) {
    try {
      const { agreement_sno, comments, approval_stages, action, send_back_to } = req.body;
      const ecno = req.user_ecno;

      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });
      if (!agreement_sno || !action) {
        return res.status(400).json({ success: false, error: "agreement_sno and action are required" });
      }
      if ((action === "reject" || action === "send_back") && !comments?.trim()) {
        return res.status(400).json({ success: false, error: `comments are required when ${action === "reject" ? "rejecting" : "sending back"}` });
      }
      if (action === "send_back" && !send_back_to) {
        return res.status(400).json({ success: false, error: "send_back_to is required when sending back" });
      }

      const data = await ServiceAgreementService.approveServiceAgreement({
        agreement_sno,
        // approved_by comes from the session, never the request body — a
        // client-supplied ecno would let anyone forge who approved an agreement
        approved_by: ecno,
        comments: comments || "",
        approval_stages,
        action,
        send_back_to,
      });

      // The SP reports validation/runtime failures as an ERROR row rather than throwing.
      if (data?.[0]?.result === "ERROR") {
        return res.status(400).json({ success: false, error: data[0].error_message || "Action failed" });
      }

      await invalidateCacheByPattern(req.redisClient, "service_agreement:list:*");

      notifyAgreementChange(req, { agreement_sno, action, approved_by: ecno });
      notifyApproversNow(req.io);
      // Tell whoever raised the agreement what the approver decided. Not awaited and never throws.
      notifyDecision({
        entity: "SERVICE_AGREEMENT",
        ref_id: agreement_sno,
        action,
        result: data?.[0],
        actor_id: ecno,
        reason: comments,
        screen: "ServiceAgreementPage",
      });
      // Final approval raises the first PO cycle straight away — tell the Service PO screens too.
      req.io?.to("service_po:approval").emit("service_po:approval:updated", { agreement_sno, action: "cycle_created" });

      res.json({ success: true, data });

      // Additive-only, fires after the response above is already sent — a
      // dispatch failure must never affect the approval result itself.
      const auto_po_basic_sno = data?.[0]?.auto_po_basic_sno;
      if (auto_po_basic_sno) {
        dispatchServicePo(auto_po_basic_sno).catch((err) =>
          console.error(`Service PO dispatch failed for PO ${auto_po_basic_sno}:`, err.message)
        );
      }
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  // Signed/scanned copy of an Approved agreement. Several uploads are kept; the
  // newest one is what the list shows as the current signed copy.
  static async uploadSignedAgreement(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      const agreement_sno = Number(req.body.agreement_sno);
      if (!Number.isInteger(agreement_sno) || agreement_sno <= 0) {
        return res.status(400).json({ success: false, error: "agreement_sno is required" });
      }
      const file = Array.isArray(req.files) ? req.files.find((f) => f.fieldname === "signed_document") || req.files[0] : null;
      if (!file) return res.status(400).json({ success: false, error: "The signed agreement file is required" });

      const doc_url = await ftpUploader.uploadFileIfExists(file, SIGNED_DOC_SUBDIRECTORY);
      if (!doc_url) return res.status(500).json({ success: false, error: "File upload failed, please try again" });

      const data = await ServiceAgreementService.uploadSignedDoc({
        agreement_sno, doc_url, remarks: req.body.remarks, uploaded_by: ecno,
      });

      await invalidateCacheByPattern(req.redisClient, "service_agreement:list:*");
      notifyAgreementChange(req, { agreement_sno, action: "signed_uploaded", approved_by: ecno });

      res.json({ success: true, data });
    } catch (error) {
      console.error("Error in uploadSignedAgreement:", error);
      res.status(500).json({ success: false, error: error.message });
    }
  }

  static async getServiceAgreements(req, res) {
    try {
      const data = await ServiceAgreementService.getServiceAgreements(req.query);
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  // AMC / Warranty / Others tab: covers from the quotations, listed after the GRN is approved.
  // Scoped to the caller's company / division / branch access (req.hierarchyJson, [] = nothing).
  static async getAmcWarrantyCovers(req, res) {
    try {
      const data = await ServiceAgreementService.getAmcWarrantyCovers({ hierarchy: req.hierarchyJson });
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  // Whole life of one agreement: every version (terms + approval trail) and
  // every recurring cycle with the PO(s) raised for it.
  static async getServiceAgreementHistory(req, res) {
    try {
      const agreement_sno = Number(req.query.agreement_sno);
      if (!Number.isInteger(agreement_sno) || agreement_sno <= 0) {
        return res.status(400).json({ success: false, error: "agreement_sno is required" });
      }
      const data = await ServiceAgreementService.getServiceAgreementHistory(agreement_sno);
      if (!data) return res.status(404).json({ success: false, error: "Service agreement not found" });
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  static async getServiceAgreementsForApproval(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      // ?view=all -> the Pending / Approved / Rejected lists (everything the user is involved in); default = pending for them
      const scope = req.query?.view === "all" ? { view: "all", hierarchy: req.hierarchyJson ?? [] } : undefined;
      const data = await ServiceAgreementService.getServiceAgreementsForApproval(ecno, scope);
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }
}

export default ServiceAgreementController;
