// POController.approverEditQuotation - the approver whose stage has "Can Edit Data" changes the quotation (sql/186).
// The stored procedure holds the real rules (gate, validation, history; covered by a transactional dry run); these tests
// pin the HTTP layer: who the editor is, what is forwarded, and how the procedure's errors reach the client.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";
import POController, { pickQuotationEdit } from "../src/PO/controllers/PO.controller.js";
import POService from "../src/PO/services/PO.service.js";
import { mockRes } from "./setup.js";

const line = { pr_item_sno: 7, specification: "A4", qty: 3, unit_price: 100, discount_pct: 0, tax_pct: 18, delivery_days: 5, remarks: "", additional: [{ type: "Warranty", years: 2 }] };
const body = (extra = {}) => ({ sq_basic_sno: 45, reason: "Price agreed on call", quotation_ref_no: "Q-1", items: [line], ...extra });
const req = (b = body(), extra = {}) => ({
  user_ecno: "KTM1166", redisClient: null, io: null, body: b, query: {}, files: [],
  is: () => false, ...extra,
});
const saved = [{ result: "EDIT_SAVED", sq_basic_sno: 45, edit_sno: 9 }];

describe("pickQuotationEdit", () => {
  it("keeps only the fields an approver may change", () => {
    const picked = pickQuotationEdit({
      sq_basic_sno: 45, reason: "r", remarks: "x", freight_type: "PAY",
      edited_by: "SPOOFED", vendor_sno: 9, com_sno: 9, status: "A", approver_ecno: "EVIL", workflow_types_id: 1, is_selected: 1,
      items: [{ ...line, total_amount: 1, prod_sno: 99, unit: 99, sq_item_sno: 5 }],
    });
    expect(picked).toEqual({ sq_basic_sno: 45, reason: "r", remarks: "x", freight_type: "PAY", items: [line] });
  });

  it("gives an empty list when the lines are missing or not an array", () => {
    expect(pickQuotationEdit({ sq_basic_sno: 1 }).items).toEqual([]);
    expect(pickQuotationEdit({ sq_basic_sno: 1, items: "x" }).items).toEqual([]);
  });
});

describe("POController.approverEditQuotation", () => {
  let edit;
  beforeEach(() => {
    jest.restoreAllMocks();
    edit = jest.spyOn(POService, "approverEditQuotation").mockResolvedValue(saved);
  });

  it("uses the session ecno as the editor, never one from the body", async () => {
    const res = mockRes();
    await POController.approverEditQuotation(req(body({ edited_by: "SPOOFED", approved_by: "SPOOFED" })), res);
    expect(edit).toHaveBeenCalledTimes(1);
    const sent = edit.mock.calls[0][0];
    expect(sent.edited_by).toBe("KTM1166");
    expect(sent).not.toHaveProperty("approved_by");
    expect(sent.items).toEqual([line]);
    expect(sent.sq_quotation_file).toBe("");
    expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ success: true, data: saved }));
  });

  it("needs a session", async () => {
    const res = mockRes();
    await POController.approverEditQuotation(req(body(), { user_ecno: undefined }), res);
    expect(res.status).toHaveBeenCalledWith(401);
    expect(edit).not.toHaveBeenCalled();
  });

  it.each([
    ["no quotation", body({ sq_basic_sno: undefined })],
    ["no reason", body({ reason: "   " })],
    ["no lines", body({ items: [] })],
  ])("answers 400 before touching the database: %s", async (_name, b) => {
    const res = mockRes();
    await POController.approverEditQuotation(req(b), res);
    expect(res.status).toHaveBeenCalledWith(400);
    expect(edit).not.toHaveBeenCalled();
  });

  it("answers 400 with the message when the procedure refuses (stage may not edit, nothing changed ...)", async () => {
    edit.mockRejectedValue(Object.assign(new Error("Your approval stage is not allowed to edit the data."), { userFacing: true, sqlNumber: 52303 }));
    const res = mockRes();
    await POController.approverEditQuotation(req(), res);
    expect(res.status).toHaveBeenCalledWith(400);
    expect(res.json).toHaveBeenCalledWith({ success: false, error: "Your approval stage is not allowed to edit the data." });
  });

  it("answers 500 for any other failure", async () => {
    edit.mockRejectedValue(new Error("Database error: boom"));
    const res = mockRes();
    await POController.approverEditQuotation(req(), res);
    expect(res.status).toHaveBeenCalledWith(500);
  });

  it("tells the other approvers on the screen to reload", async () => {
    const emit = jest.fn();
    const to = jest.fn().mockReturnValue({ emit });
    const res = mockRes();
    await POController.approverEditQuotation(req(body(), { io: { to } }), res);
    expect(to).toHaveBeenCalledWith("po:approval");
    expect(emit).toHaveBeenCalledWith("po:approval:updated", expect.objectContaining({ sq_basic_sno: 45, action: "edit", approved_by: "KTM1166" }));
  });
});
