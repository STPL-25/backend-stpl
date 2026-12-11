import POService from "../services/PO.service.js";
import { invalidateCacheByPattern } from "../../Middleware/redisCache.js";
import { notifyDecision } from "../../Utils/Notify/notifyClient.js";
import { ftpUploader } from "../../Utils/ImagesUpload/ImgUpload.js";
import { decryptFormPayload } from "../../Middleware/payloadCrypto.js";

// What an approver may change on a quotation (sp_nt_ApproverEditQuotation). Everything else in the body - above all
// edited_by and the supplier / org / workflow columns - is dropped here, never forwarded.
const QUOTATION_EDIT_FIELDS = [
  "sq_basic_sno", "reason", "quotation_ref_no", "quotation_date", "valid_upto", "currency_code", "payment_terms",
  "delivery_days", "remarks", "freight_type", "freight_charges", "freight_gst_pct", "other_charges", "other_charges_gst_pct",
  "buyback_available", "buyback_value", "advance_payment_required", "advance_payment_pct", "advance_payment_data",
];
const QUOTATION_EDIT_ITEM_FIELDS = ["pr_item_sno", "specification", "qty", "unit_price", "discount_pct", "tax_pct", "delivery_days", "remarks", "additional"];

export function pickQuotationEdit(body = {}) {
  const picked = {};
  for (const key of QUOTATION_EDIT_FIELDS) if (body[key] !== undefined) picked[key] = body[key];
  const items = Array.isArray(body.items) ? body.items : [];
  picked.items = items.map((item) => {
    const line = {};
    for (const key of QUOTATION_EDIT_ITEM_FIELDS) if (item?.[key] !== undefined) line[key] = item[key];
    return line;
  });
  return picked;
}

class POController {
  static async getPoRecords(req, res) {
    try {
      // Identity is never taken from the client — a caller could otherwise
      // pass ?ecno=<someone-else> and read that employee's PO records.
      const ecno = req.user_ecno;
      // ?view=all -> the Pending / Approved / Rejected lists; default = what is waiting on the user
      const data = await POService.getPoRecords(ecno, req.hierarchyJson, req.query?.view === "all" ? { view: "all" } : undefined);
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  static async approvePo(req, res) {
    try {
      const { sq_basic_sno, quotation_ref_no, comments, approval_stages, action } = req.body;
      // approved_by is always the authenticated session's ecno, never a
      // client-supplied value — otherwise anyone could forge the approval
      // audit trail by approving on another employee's behalf.
      const ecno = req.user_ecno;

      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });
      if (!sq_basic_sno || !action) {
        return res.status(400).json({ success: false, error: "sq_basic_sno and action are required" });
      }
      // if (!["approve", "reject"].includes(action)) {
      //   return res.status(400).json({ success: false, error: "action must be 'approve' or 'reject'" });
      // }
      if (action === "reject" && !comments?.trim()) {
        return res.status(400).json({ success: false, error: "comments are required when rejecting" });
      }

      // sp_nt_ApproveSupplierQuotation reads a single `transfer_to_ecno` for both
      // forward and backward; the screen sends them as forward_to / backward_to.
      let transfer_to_ecno = null;
      if (action === "forward" || action === "backward") {
        const { forward_to, backward_to, transfer_to_ecno: explicitTarget } = req.body;
        transfer_to_ecno = String((action === "forward" ? forward_to : backward_to) ?? explicitTarget ?? "").trim();
        if (!transfer_to_ecno) {
          return res.status(400).json({
            success: false,
            error: action === "forward" ? "No next approver found to forward to" : "Select an approver to send back to",
          });
        }
        if (transfer_to_ecno === ecno) {
          return res.status(400).json({ success: false, error: "You cannot transfer the quotation to yourself" });
        }
        const stageEcnos = (Array.isArray(approval_stages) ? approval_stages : []).map((s) => String(s?.approver_ecno ?? ""));
        if (!stageEcnos.includes(transfer_to_ecno)) {
          return res.status(400).json({ success: false, error: "Selected approver is not part of this approval workflow" });
        }
      }

      const data = await POService.approvePo({
        sq_basic_sno,
        quotation_ref_no,
        approved_by: ecno,
        comments: comments || "",
        approval_stages,
        action,
        ...(transfer_to_ecno ? { transfer_to_ecno } : {}),
      });
      await invalidateCacheByPattern(req.redisClient, "po:list:*");

      // Live update for everyone else on the quotation approval screen
      req.io.to("po:approval").emit("po:approval:updated", {
        sq_basic_sno,
        sq_no: quotation_ref_no,
        action,
        approved_by: ecno,
      });

      // Additive PR-tracking push — sp_nt_ApproveSupplierQuotation always
      // returns pr_no, and on FINAL_APPROVED this is also the point a PO
      // gets auto-created, so one event here covers both "Quotation" and
      // "PO Approval" stages.
      const trackPrNo = data?.[0]?.pr_no;
      if (trackPrNo) {
        req.io.to(`pr:track:${trackPrNo}`).emit("pr:track:updated", {
          pr_no: trackPrNo,
          stage: data?.[0]?.is_final === "Y" ? "PO Approval" : "Purchase Quotation",
          status: data?.[0]?.result,
          payload: { sq_basic_sno, is_new_po: data?.[0]?.is_new_po },
        });
      }

      // Tell the person who raised the quotation (the Purchase team) what the approver decided.
      // Not awaited and never throws: the decision is already committed.
      notifyDecision({
        entity: "QUOTATION",
        ref_id: sq_basic_sno,
        action,
        result: data?.[0],
        actor_id: ecno,
        reason: comments,
        screen: "PurchaseTeamPage",
      });

      res.json({ success: true, data, message: "successfully" });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  // The approver whose workflow stage has "Can Edit Data" = Yes changes the quotation waiting on them. The approval
  // continues at the same stage; the change is stored in approval_edit_history (sql/186). Body is JSON, or multipart when a
  // new quotation document is attached (encrypted metadata in `_ep`, file as `quotation_file`).
  static async approverEditQuotation(req, res) {
    try {
      if (req.is("multipart/form-data")) {
        try {
          decryptFormPayload(req);
        } catch {
          return res.status(400).json({ success: false, error: "Invalid encrypted form payload." });
        }
      }
      // The editor is always the authenticated session, never a client-supplied value.
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      const edit = pickQuotationEdit(req.body);
      if (!edit.sq_basic_sno) return res.status(400).json({ success: false, error: "sq_basic_sno is required" });
      if (!String(edit.reason ?? "").trim()) {
        return res.status(400).json({ success: false, error: "Give a reason for the change" });
      }
      if (edit.items.length === 0) return res.status(400).json({ success: false, error: "At least one line is required" });

      // A new document replaces the stored one; no file keeps the existing one.
      let quotationFileUrl = "";
      if (Array.isArray(req.files) && req.files.length) {
        const quotationFile = req.files.find((f) => f.fieldname === "quotation_file") || req.files[0];
        if (quotationFile) quotationFileUrl = await ftpUploader.uploadFileIfExists(quotationFile, "NON_TRADE_DATAS/QUOTATION_DATAS");
      }

      const data = await POService.approverEditQuotation({ ...edit, sq_quotation_file: quotationFileUrl, edited_by: ecno });
      await invalidateCacheByPattern(req.redisClient, "po:list:*");

      // Everyone else on the approval screen reloads the quotation
      req.io?.to("po:approval").emit("po:approval:updated", {
        sq_basic_sno: edit.sq_basic_sno,
        sq_no: edit.quotation_ref_no,
        action: "edit",
        approved_by: ecno,
      });

      res.json({ success: true, data, message: "Quotation updated" });
    } catch (error) {
      console.log(error);
      res.status(error.userFacing ? 400 : 500).json({ success: false, error: error.message });
    }
  }
}

export default POController;
