import multer from "multer";
import KycApproverEditService from "./KycApproverEdit.service.js";
import { invalidateCache } from "../Middleware/redisCache.js";
import {
  FileRejected, MAX_FILES, MAX_FILE_BYTES, ALLOWED_EXTENSIONS_TEXT, RESUBMIT_DOCUMENT_FIELDS, extensionKind,
} from "../KycResubmit/fileSecurity.js";

/** A failure the approver can act on keeps its message; anything else is a real failure. */
function sendError(res, error) {
  if (error instanceof multer.MulterError) {
    const text = {
      LIMIT_FILE_SIZE: `A file is larger than ${MAX_FILE_BYTES / 1024 / 1024} MB.`,
      LIMIT_FILE_COUNT: `You can upload at most ${MAX_FILES} files at a time.`,
      LIMIT_UNEXPECTED_FILE: "One of the files was sent for a document we do not accept.",
    }[error.code] ?? "The upload could not be read. Please try again.";
    return res.status(error.code === "LIMIT_FILE_SIZE" ? 413 : 400).json({ success: false, error: text });
  }
  if (error?.userFacing) return res.status(error.status ?? 400).json({ success: false, error: error.message });
  console.error("[kyc-approver-edit]", error);
  return res.status(500).json({ success: false, error: error?.message || "Something went wrong. Please try again." });
}

/** multipart parser for the save: files stay in memory and are checked (type, content, size) before anything is stored. */
const parser = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: MAX_FILE_BYTES, files: MAX_FILES, fields: 6, fieldSize: 512 * 1024, parts: MAX_FILES + 6, headerPairs: 40 },
  fileFilter(req, file, cb) {
    if (!Object.hasOwn(RESUBMIT_DOCUMENT_FIELDS, file.fieldname)) {
      return cb(new FileRejected("One of the files was sent for a document we do not accept."));
    }
    if (!extensionKind(file.originalname)) {
      return cb(new FileRejected(`Only ${ALLOWED_EXTENSIONS_TEXT} files can be uploaded.`));
    }
    return cb(null, true);
  },
}).any();

export const parseUpload = (req, res, next) =>
  parser(req, res, (err) => (err ? sendError(res, err) : next()));

class KycApproverEditController {
  /** GET /api/kyc/approver_edit/form/:kycId - what the edit form shows; 400 when the caller may not edit this KYC. */
  static async form(req, res) {
    try {
      // The editor is always the authenticated session, never a client-supplied value.
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });
      const kycId = Number.parseInt(req.params.kycId, 10);
      if (!Number.isInteger(kycId) || kycId <= 0) return res.status(400).json({ success: false, error: "kycId must be a number" });
      const data = await KycApproverEditService.open(kycId, ecno);
      res.json({ success: true, data });
    } catch (error) {
      sendError(res, error);
    }
  }

  /**
   * POST /api/kyc/approver_edit (multipart: kyc_basic_info_sno, payload = JSON { reason, basic, addresses, banks, contacts,
   * remove_documents }, plus the new files named by the document they replace). The approval continues at the same stage;
   * the change is stored in approval_edit_history (sql/187).
   */
  static async save(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });
      const kycId = Number.parseInt(req.body?.kyc_basic_info_sno, 10);
      if (!Number.isInteger(kycId) || kycId <= 0) return res.status(400).json({ success: false, error: "kyc_basic_info_sno is required" });

      let form;
      try {
        form = JSON.parse(String(req.body?.payload ?? ""));
      } catch {
        return res.status(400).json({ success: false, error: "The form could not be read. Reload the page and try again." });
      }

      const data = await KycApproverEditService.save({ kycId, ecno, form, files: req.files });
      await invalidateCache(req.redisClient, "kyc:list", "kyc:pending").catch(() => {});

      // Everyone else on the approval screen reloads the KYC
      req.io?.to("kyc:approval").emit("kyc:approval:updated", { kyc_basic_info_sno: kycId, action: "edit", approved_by: ecno });

      res.json({ success: true, data, message: "KYC updated" });
    } catch (error) {
      sendError(res, error);
    }
  }
}

export default KycApproverEditController;
