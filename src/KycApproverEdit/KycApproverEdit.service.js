import KycApproverEditRepo from "./KycApproverEdit.repository.js";
import { ftpUploader } from "../Utils/ImagesUpload/ImgUpload.js";
import { parseResubmitPayload } from "../KycResubmit/resubmit.validation.js";
import { inspectUploads, RESUBMIT_DOCUMENT_FIELDS, ALLOWED_EXTENSIONS_TEXT, MAX_FILE_BYTES, MAX_FILES } from "../KycResubmit/fileSecurity.js";

const repo = new KycApproverEditRepo();

const FTP_FOLDER = "NON_TRADE_DATAS/KYC_DATAS";

function userError(message, status = 400) {
  const err = new Error(message);
  err.userFacing = true;
  err.status = status;
  return err;
}

/** The ids of the stored documents the approver removed: a list of positive whole numbers, nothing else. */
export function parseRemovedDocuments(value) {
  if (value === undefined || value === null || value === "") return [];
  if (!Array.isArray(value)) throw userError("The list of removed documents could not be read. Reload the page and try again.");
  const ids = value.map((v) => Number(v));
  if (ids.some((n) => !Number.isInteger(n) || n <= 0)) throw userError("The list of removed documents could not be read. Reload the page and try again.");
  return [...new Set(ids)];
}

class KycApproverEditService {
  /** What the edit form shows: the KYC as it is on file + the choices. Throws when the caller may not edit it. */
  static async open(kycId, ecno) {
    const [head, addresses, banks, contacts, documents, businessTypes, accountTypes, categories] = await repo.open(kycId, ecno);
    const { stage_seq, stage_name, kyc_basic_info_sno, ...kyc } = head[0];
    return {
      kyc_basic_info_sno,
      stage: { seq: stage_seq, name: stage_name },
      kyc,
      addresses,
      banks,
      contacts,
      // names only: the stored files stay private
      documents: documents.map((d) => ({
        kyc_document_sno: d.kyc_document_sno, document_type: d.document_type, label: RESUBMIT_DOCUMENT_FIELDS[d.document_type] ?? d.document_type,
        document_name: d.document_name, uploaded_date: d.uploaded_date,
      })),
      choices: { business_types: businessTypes, account_types: accountTypes, supplier_categories: categories },
      uploads: {
        fields: Object.entries(RESUBMIT_DOCUMENT_FIELDS).map(([type, label]) => ({ type, label })),
        allowed: ALLOWED_EXTENSIONS_TEXT,
        max_mb: MAX_FILE_BYTES / 1024 / 1024,
        max_files: MAX_FILES,
      },
    };
  }

  /**
   * Saves the approver's change. Order matters: the form, the reason and EVERY file are checked first; only then do files go to
   * the FTP server and the database change happen (the procedure re-checks who may edit and what keeps the KYC whole).
   * @param edit {{ kycId, ecno, form, files }}  form = { reason, basic, addresses, banks, contacts, remove_documents }
   */
  static async save({ kycId, ecno, form, files }) {
    const reason = String(form?.reason ?? "").trim();
    if (reason.length < 3) throw userError("Give a reason for the change (at least 3 characters).");
    if (reason.length > 1000) throw userError("The reason can be at most 1000 characters.");

    // formats and lengths: the same rules as the supplier's own correction form (the masters are checked by the procedure)
    const parsed = parseResubmitPayload(form);
    const removeDocuments = parseRemovedDocuments(form?.remove_documents);

    const checked = await inspectUploads(files);
    const documents = [];
    for (const f of checked) {
      const url = await ftpUploader.uploadFileIfExists({ originalname: f.originalname, buffer: f.buffer }, FTP_FOLDER);
      if (!url) throw userError("A file could not be stored. Please try again in a few minutes.", 502);
      documents.push({ document_type: f.fieldname, document_name: f.originalname, document_path: url, file_size: f.size });
    }

    return repo.save({
      kyc_basic_info_sno: kycId,
      edited_by: ecno,
      reason,
      form: { basic: parsed.basic, addresses: parsed.addresses, banks: parsed.banks, contacts: parsed.contacts },
      documents,
      remove_documents: removeDocuments,
    });
  }
}

export default KycApproverEditService;
