// KycApproverEdit - the approver whose workflow stage has "Can Edit Data" changes the KYC waiting on them (sql/187).
// The stored procedure holds the real rules (gate, masters, duplicates, history; covered by a transactional dry run); these
// tests pin the layers above it: who the editor is, what is checked before anything is stored, and how failures reach the client.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";
import zlib from "node:zlib";
import { mockRes } from "./setup.js";

const repo = { open: jest.fn(), save: jest.fn() };
const ftpUploader = { uploadFileIfExists: jest.fn() };
jest.unstable_mockModule("../src/KycApproverEdit/KycApproverEdit.repository.js", () => ({ default: function Repo() { return repo; } }));
jest.unstable_mockModule("../src/Utils/ImagesUpload/ImgUpload.js", () => ({ ftpUploader }));

const { default: Service, parseRemovedDocuments } = await import("../src/KycApproverEdit/KycApproverEdit.service.js");
const { default: Controller } = await import("../src/KycApproverEdit/KycApproverEdit.controller.js");

const png = (() => {
  const chunk = (t, d) => { const l = Buffer.alloc(4); l.writeUInt32BE(d.length); return Buffer.concat([l, Buffer.from(t), d, Buffer.alloc(4)]); };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(8, 0); ihdr.writeUInt32BE(8, 4); ihdr[8] = 8; ihdr[9] = 2;
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk("IHDR", ihdr), chunk("IDAT", zlib.deflateSync(Buffer.alloc(30))), chunk("IEND", Buffer.alloc(0))]);
})();
const file = (buffer, originalname, mimetype, fieldname) => ({ fieldname, originalname, mimetype, size: buffer.length, buffer });

const goodForm = (extra = {}) => ({
  reason: "Bank account number corrected from the cancelled cheque",
  basic: { company_name: "Acme", contact_person: "Ravi", email: "r@acme.example", mobile_number: "9876543210", business_type: "1", supplier_cat_code: "PS", pan_no: "ABCDE1234F", is_gst_avail: "N", is_msme_avail: "N", pay_via_portal: "N" },
  addresses: [{ kyc_address_sno: 1, door_no: "1", street: "S", area: "A", city: "C", state: "TN", pincode: "641004", is_primary: "Y" }],
  banks: [{ kyc_bank_sno: 2, ac_holder_name: "Acme", ac_number: "123456789012", ac_type: "10", ifsc: "HDFC0001234", bank_name: "HDFC", bank_branch_name: "RS", bank_address: "CBE", is_primary: "Y" }],
  contacts: [{ kyc_contact_sno: 3, contact_name: "Ravi", contact_mobile: "9876543210", contact_email: "r@acme.example", is_primary: "Y" }],
  ...extra,
});
const saved = { result: "EDIT_SAVED", kyc_basic_info_sno: 114, company_name: "Acme", stage_seq: 0, stage_name: "STORE INCHARGE", edit_sno: 9 };

beforeEach(() => {
  Object.values(repo).forEach((f) => f.mockReset());
  ftpUploader.uploadFileIfExists.mockReset();
  delete process.env.CLAMAV_HOST;
});

describe("parseRemovedDocuments", () => {
  it("accepts nothing, or a list of positive whole numbers (duplicates dropped)", () => {
    expect(parseRemovedDocuments(undefined)).toEqual([]);
    expect(parseRemovedDocuments("")).toEqual([]);
    expect(parseRemovedDocuments([4, "5", 4])).toEqual([4, 5]);
  });
  it.each([["not a list", "7"], ["zero", [0]], ["negative", [-1]], ["a fraction", [1.5]], ["text", ["x"]]])("refuses %s", (_n, value) => {
    expect(() => parseRemovedDocuments(value)).toThrow(expect.objectContaining({ userFacing: true }));
  });
});

describe("KycApproverEditService.open", () => {
  it("shapes what the edit form shows and never exposes where a stored file lives", async () => {
    repo.open.mockResolvedValue([
      [{ kyc_basic_info_sno: 114, stage_seq: 0, stage_name: "STORE INCHARGE", company_name: "Acme", business_type: "1" }],
      [{ kyc_address_sno: 1 }], [{ kyc_bank_sno: 2 }], [{ kyc_contact_sno: 3 }],
      [{ kyc_document_sno: 8, document_type: "pan_file", document_name: "pan.pdf", document_path: "http://secret/dwl/pan.pdf", uploaded_date: "2026-10-01" }],
      [{ value: "1", label: "Manufacturer" }], [{ value: "10", label: "Savings" }], [{ value: "PS", label: "Product Supplier" }],
    ]);
    const data = await Service.open(114, "ED001");
    expect(repo.open).toHaveBeenCalledWith(114, "ED001");
    expect(data.stage).toEqual({ seq: 0, name: "STORE INCHARGE" });
    expect(data.kyc).toEqual({ company_name: "Acme", business_type: "1" });
    expect(data.documents).toEqual([{ kyc_document_sno: 8, document_type: "pan_file", label: expect.any(String), document_name: "pan.pdf", uploaded_date: "2026-10-01" }]);
    expect(JSON.stringify(data)).not.toContain("secret");
    expect(data.choices.business_types).toEqual([{ value: "1", label: "Manufacturer" }]);
    expect(data.uploads.fields.map((f) => f.type)).toContain("pan_file");
  });

  it("lets the refusal of the procedure through (stage may not edit, not waiting for you ...)", async () => {
    repo.open.mockRejectedValue(Object.assign(new Error("Your approval stage is not allowed to edit the data."), { userFacing: true }));
    await expect(Service.open(114, "ED001")).rejects.toThrow("not allowed to edit");
  });
});

describe("KycApproverEditService.save", () => {
  it("hands the checked form to the procedure with the caller as the editor", async () => {
    repo.save.mockResolvedValue(saved);
    const row = await Service.save({ kycId: 114, ecno: "ED001", form: goodForm({ remove_documents: [8] }), files: [] });
    expect(row).toBe(saved);
    const sent = repo.save.mock.calls[0][0];
    expect(sent).toMatchObject({ kyc_basic_info_sno: 114, edited_by: "ED001", reason: "Bank account number corrected from the cancelled cheque", documents: [], remove_documents: [8] });
    expect(sent.form.basic.company_name).toBe("Acme");
    expect(sent.form.banks[0].ac_number).toBe("123456789012");
    expect(sent.form).not.toHaveProperty("reason");
    expect(sent.form).not.toHaveProperty("note");
  });

  it("needs a reason of 3+ characters, before anything else", async () => {
    for (const reason of [undefined, "", "  ", "ab"]) {
      await expect(Service.save({ kycId: 114, ecno: "ED001", form: goodForm({ reason }), files: [] })).rejects.toThrow(/reason/i);
    }
    expect(repo.save).not.toHaveBeenCalled();
    expect(ftpUploader.uploadFileIfExists).not.toHaveBeenCalled();
  });

  it("applies the same field rules as the supplier's own correction form", async () => {
    const bad = goodForm();
    bad.basic.pan_no = "NOT-A-PAN";
    await expect(Service.save({ kycId: 114, ecno: "ED001", form: bad, files: [] })).rejects.toMatchObject({ userFacing: true, status: 422 });
    expect(repo.save).not.toHaveBeenCalled();
  });

  it("refuses a bad list of removed documents before storing anything", async () => {
    await expect(Service.save({ kycId: 114, ecno: "ED001", form: goodForm({ remove_documents: ["x"] }), files: [] })).rejects.toMatchObject({ userFacing: true });
    expect(repo.save).not.toHaveBeenCalled();
  });

  it("checks every file before one byte goes to the FTP server or the database", async () => {
    const fake = file(Buffer.from("this is not a picture"), "pan.png", "image/png", "pan_file");
    await expect(Service.save({ kycId: 114, ecno: "ED001", form: goodForm(), files: [fake] })).rejects.toMatchObject({ name: "FileRejected" });
    expect(ftpUploader.uploadFileIfExists).not.toHaveBeenCalled();
    expect(repo.save).not.toHaveBeenCalled();
  });

  it("stores a checked file and sends its address with the document type it replaces", async () => {
    ftpUploader.uploadFileIfExists.mockResolvedValue("http://files/NON_TRADE_DATAS/KYC_DATAS/pan.png");
    repo.save.mockResolvedValue(saved);
    await Service.save({ kycId: 114, ecno: "ED001", form: goodForm(), files: [file(png, "pan.png", "image/png", "pan_file")] });
    expect(ftpUploader.uploadFileIfExists).toHaveBeenCalledWith(expect.objectContaining({ originalname: "pan.png" }), "NON_TRADE_DATAS/KYC_DATAS");
    expect(repo.save.mock.calls[0][0].documents).toEqual([
      { document_type: "pan_file", document_name: "pan.png", document_path: "http://files/NON_TRADE_DATAS/KYC_DATAS/pan.png", file_size: png.length },
    ]);
  });

  it("does not touch the database when a file cannot be stored", async () => {
    ftpUploader.uploadFileIfExists.mockResolvedValue(null);
    await expect(Service.save({ kycId: 114, ecno: "ED001", form: goodForm(), files: [file(png, "pan.png", "image/png", "pan_file")] }))
      .rejects.toMatchObject({ userFacing: true, status: 502 });
    expect(repo.save).not.toHaveBeenCalled();
  });
});

describe("KycApproverEditController", () => {
  const req = (extra = {}) => ({ user_ecno: "ED001", redisClient: null, io: null, params: { kycId: "114" }, body: { kyc_basic_info_sno: "114", payload: JSON.stringify(goodForm()) }, files: [], ...extra });
  let open, save;
  beforeEach(() => {
    jest.restoreAllMocks();
    open = jest.spyOn(Service, "open").mockResolvedValue({ kyc_basic_info_sno: 114 });
    save = jest.spyOn(Service, "save").mockResolvedValue(saved);
  });

  describe("form", () => {
    it("opens the form for the session user", async () => {
      const res = mockRes();
      await Controller.form(req(), res);
      expect(open).toHaveBeenCalledWith(114, "ED001");
      expect(res.json).toHaveBeenCalledWith({ success: true, data: { kyc_basic_info_sno: 114 } });
    });
    it("needs a session and a numeric id", async () => {
      let res = mockRes();
      await Controller.form(req({ user_ecno: undefined }), res);
      expect(res.status).toHaveBeenCalledWith(401);
      res = mockRes();
      await Controller.form(req({ params: { kycId: "abc" } }), res);
      expect(res.status).toHaveBeenCalledWith(400);
      expect(open).not.toHaveBeenCalled();
    });
    it("answers 400 with the message when the caller may not edit this KYC", async () => {
      open.mockRejectedValue(Object.assign(new Error("Your approval stage is not allowed to edit the data (Can Edit Data is off for this stage)."), { userFacing: true }));
      const res = mockRes();
      await Controller.form(req(), res);
      expect(res.status).toHaveBeenCalledWith(400);
      expect(res.json).toHaveBeenCalledWith({ success: false, error: expect.stringContaining("Can Edit Data is off") });
    });
  });

  describe("save", () => {
    it("uses the session ecno as the editor, never one from the body", async () => {
      const res = mockRes();
      await Controller.save(req({ body: { kyc_basic_info_sno: "114", payload: JSON.stringify(goodForm()), edited_by: "SPOOFED", ecno: "SPOOFED" } }), res);
      expect(save).toHaveBeenCalledTimes(1);
      expect(save.mock.calls[0][0]).toMatchObject({ kycId: 114, ecno: "ED001" });
      expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ success: true, data: saved }));
    });

    it("needs a session", async () => {
      const res = mockRes();
      await Controller.save(req({ user_ecno: undefined }), res);
      expect(res.status).toHaveBeenCalledWith(401);
      expect(save).not.toHaveBeenCalled();
    });

    it.each([
      ["no KYC", { payload: JSON.stringify(goodForm()) }],
      ["a KYC that is not a number", { kyc_basic_info_sno: "abc", payload: JSON.stringify(goodForm()) }],
      ["a form that is not JSON", { kyc_basic_info_sno: "114", payload: "{oops" }],
      ["no form", { kyc_basic_info_sno: "114" }],
    ])("answers 400 before touching anything: %s", async (_n, body) => {
      const res = mockRes();
      await Controller.save(req({ body }), res);
      expect(res.status).toHaveBeenCalledWith(400);
      expect(save).not.toHaveBeenCalled();
    });

    it("answers 400 with the message when the procedure refuses (stage may not edit, nothing changed ...)", async () => {
      save.mockRejectedValue(Object.assign(new Error("Nothing was changed."), { userFacing: true }));
      const res = mockRes();
      await Controller.save(req(), res);
      expect(res.status).toHaveBeenCalledWith(400);
      expect(res.json).toHaveBeenCalledWith({ success: false, error: "Nothing was changed." });
    });

    it("keeps the status a validation error carries (a bad field is 422)", async () => {
      save.mockRejectedValue(Object.assign(new Error("Company details: enter the company name."), { userFacing: true, status: 422 }));
      const res = mockRes();
      await Controller.save(req(), res);
      expect(res.status).toHaveBeenCalledWith(422);
    });

    it("answers 500 for any other failure", async () => {
      jest.spyOn(console, "error").mockImplementation(() => {});
      save.mockRejectedValue(new Error("boom"));
      const res = mockRes();
      await Controller.save(req(), res);
      expect(res.status).toHaveBeenCalledWith(500);
    });

    it("tells the other approvers on the screen to reload", async () => {
      const emit = jest.fn();
      const to = jest.fn().mockReturnValue({ emit });
      const res = mockRes();
      await Controller.save(req({ io: { to } }), res);
      expect(to).toHaveBeenCalledWith("kyc:approval");
      expect(emit).toHaveBeenCalledWith("kyc:approval:updated", { kyc_basic_info_sno: 114, action: "edit", approved_by: "ED001" });
    });
  });
});
