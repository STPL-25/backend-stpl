// ApprovalEditController - the history read shared by every approval page (sql/185). The procedure and the
// per-page edit rules are covered by transactional dry runs; these tests pin the HTTP layer.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";
import ApprovalEditController, { ENTITY_TYPES } from "../src/ApprovalEdit/controllers/ApprovalEdit.controller.js";
import ApprovalEditService from "../src/ApprovalEdit/services/ApprovalEdit.service.js";
import { toUserFacingError } from "../src/ApprovalEdit/approvalEditErrors.js";
import { mockRes } from "./setup.js";

const req = (query = {}, extra = {}) => ({ user_ecno: "KKV100", query, ...extra });
const rows = [{ edit_sno: 2, edited_by: "KKV100", reason: "typo" }];

describe("ApprovalEditController.getHistory", () => {
  let history;
  beforeEach(() => {
    jest.restoreAllMocks();
    history = jest.spyOn(ApprovalEditService, "getHistory").mockResolvedValue(rows);
  });

  it("returns the edits for a known page and record", async () => {
    const res = mockRes();
    await ApprovalEditController.getHistory(req({ entity_type: "pr", entity_ref: " PR26270107 " }), res);
    expect(history).toHaveBeenCalledWith("PR", "PR26270107");
    expect(res.json).toHaveBeenCalledWith({ success: true, data: rows });
  });

  it("needs a session", async () => {
    const res = mockRes();
    await ApprovalEditController.getHistory(req({ entity_type: "PR", entity_ref: "1" }, { user_ecno: undefined }), res);
    expect(res.status).toHaveBeenCalledWith(401);
    expect(history).not.toHaveBeenCalled();
  });

  it("rejects an unknown page or a missing record with 400, before touching the database", async () => {
    let res = mockRes();
    await ApprovalEditController.getHistory(req({ entity_type: "PAYROLL", entity_ref: "1" }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    res = mockRes();
    await ApprovalEditController.getHistory(req({ entity_type: "PR", entity_ref: "  " }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    res = mockRes();
    await ApprovalEditController.getHistory(req({ entity_type: "PR", entity_ref: "x".repeat(61) }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    expect(history).not.toHaveBeenCalled();
  });

  it("answers 500 when the read fails", async () => {
    history.mockRejectedValue(new Error("Database error: boom"));
    const res = mockRes();
    await ApprovalEditController.getHistory(req({ entity_type: "KYC", entity_ref: "5" }), res);
    expect(res.status).toHaveBeenCalledWith(500);
  });

  it("knows every approval page", () => {
    expect(ENTITY_TYPES).toEqual(expect.arrayContaining(["PR", "PO_QUOTATION", "KYC", "SERVICE_AGREEMENT", "GRN", "PAYMENT"]));
  });
});

describe("toUserFacingError", () => {
  it("keeps the message of a 52xxx / 523xx business error and flags it for a 400", () => {
    const e = toUserFacingError({ number: 52050, message: "wrapped", originalError: { message: "This stage is not allowed to edit values." } });
    expect(e.userFacing).toBe(true);
    expect(e.message).toBe("This stage is not allowed to edit values.");
    expect(toUserFacingError({ originalError: { info: { number: 52399 } }, message: "m" }).userFacing).toBe(true);
  });

  it("leaves every other error alone", () => {
    expect(toUserFacingError({ number: 547, message: "FK" })).toBeNull();
    expect(toUserFacingError(new Error("plain"))).toBeNull();
    expect(toUserFacingError({ number: 53000, message: "x" })).toBeNull();
  });
});
