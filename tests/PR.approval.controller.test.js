// PRController — conditional approval endpoints (sql/99). The stored procedure holds the real
// rules (covered by a transactional dry run); these tests pin the HTTP layer around it:
// what is accepted, what is forwarded to the engine, and how its errors reach the client.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";
import PRController from "../src/PR/controllers/PR.controller.js";
import PRService from "../src/PR/services/PR.service.js";
import { mockRes } from "./setup.js";

const req = (body = {}, extra = {}) => ({
  user_ecno: "KKV100",
  redisClient: null,
  io: null,
  body,
  query: {},
  ...extra,
});

const success = [{ result: "SUCCESS", pr_no: "PR1", next_approver: "KKV107", request_mode: "NORMAL", pr_basic_sno: 1 }];

describe("PRController.approvePr", () => {
  let approve;
  beforeEach(() => {
    jest.restoreAllMocks();
    approve = jest.spyOn(PRService, "approvePr").mockResolvedValue(success);
  });

  it("sends the engine only the intent — never a client-supplied stage list — and the session ecno as approver", async () => {
    const res = mockRes();
    await PRController.approvePr(
      req({
        pr_no: "PR1", action: "forward", comments: "escalate", target_seq: 2,
        approval_stages: [{ approver_ecno: "EVIL" }], approved_by: "SPOOFED", ecno: "SPOOFED",
      }),
      res
    );

    expect(approve).toHaveBeenCalledTimes(1);
    expect(approve).toHaveBeenCalledWith({
      pr_no: "PR1", approved_by: "KKV100", comments: "escalate", action: "forward",
      target_seq: 2, target: undefined, edits: undefined,
    });
    expect(approve.mock.calls[0][0]).not.toHaveProperty("approval_stages");
    expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ success: true, data: success }));
  });

  it.each(["approve", "reject", "forward", "send_back", "edit", "resubmit"])("accepts action %s", async (action) => {
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action, comments: "because" }), res);
    expect(res.status).not.toHaveBeenCalled();
    expect(approve).toHaveBeenCalled();
  });

  it("rejects an unknown action with 400 before touching the database", async () => {
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action: "delete" }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    expect(approve).not.toHaveBeenCalled();
  });

  it.each(["reject", "send_back", "edit"])("requires a comment for %s", async (action) => {
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action, comments: "   " }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    expect(approve).not.toHaveBeenCalled();
  });

  it("does not require a comment to approve, forward or resubmit", async () => {
    for (const action of ["approve", "forward", "resubmit"]) {
      const res = mockRes();
      await PRController.approvePr(req({ pr_no: "PR1", action }), res);
      expect(res.status).not.toHaveBeenCalled();
    }
  });

  it("needs a session, a pr_no and an action", async () => {
    let res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action: "approve" }, { user_ecno: undefined }), res);
    expect(res.status).toHaveBeenCalledWith(401);
    res = mockRes();
    await PRController.approvePr(req({ action: "approve" }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1" }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    expect(approve).not.toHaveBeenCalled();
  });

  it("passes an engine rule error to the user as a 400 with its own message", async () => {
    const err = new Error("You are the alternate approver for this stage. You can act once it has been pending for 24 hours");
    err.userFacing = true;
    approve.mockRejectedValue(err);
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action: "approve" }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    expect(res.json).toHaveBeenCalledWith({ success: false, error: err.message });
  });

  it("keeps a genuine database failure a 500", async () => {
    approve.mockRejectedValue(new Error("Database error: connection lost"));
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action: "approve" }), res);
    expect(res.status).toHaveBeenCalledWith(500);
  });

  it("tells the open approval screens (all actions) and the PR's tracking room", async () => {
    const emit = jest.fn();
    const to = jest.fn().mockReturnValue({ emit });
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action: "send_back", comments: "fix", target: "REQUESTER" }, { io: { to } }), res);

    expect(to).toHaveBeenCalledWith("pr:approval");
    expect(emit).toHaveBeenCalledWith("pr:approval:updated", { pr_no: "PR1", action: "send_back", approved_by: "KKV100" });
    expect(to).toHaveBeenCalledWith("pr:track:PR1");
    expect(emit).toHaveBeenCalledWith("pr:track:updated", expect.objectContaining({ pr_no: "PR1", stage: "PR Approval", status: "send_back" }));
  });

  it("labels a rejection in the tracking push", async () => {
    const emit = jest.fn();
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action: "reject", comments: "no" }, { io: { to: () => ({ emit }) } }), res);
    expect(emit).toHaveBeenCalledWith("pr:track:updated", expect.objectContaining({ stage: "PR Rejected" }));
  });
});

describe("PRController.getApprovalContext", () => {
  beforeEach(() => jest.restoreAllMocks());

  it("shapes the six result sets the procedure returns", async () => {
    const sets = [[{ pr_no: "PR1", my_role: "PRIMARY" }], [{ seq: 0 }, { seq: 1 }], [{ seq: 1 }], [{ target_type: "REQUESTER" }], [{ log_id: 1 }], [{ field_key: "amount", field_label: "Amount (PR total)" }]];
    const spy = jest.spyOn(PRService, "getApprovalContext").mockResolvedValue(sets);
    const res = mockRes();
    await PRController.getApprovalContext(req({}, { query: { pr_no: "PR1" } }), res);

    expect(spy).toHaveBeenCalledWith("PR1", "KKV100");
    expect(res.json).toHaveBeenCalledWith({
      success: true,
      data: {
        summary: { pr_no: "PR1", my_role: "PRIMARY" },
        stages: [{ seq: 0 }, { seq: 1 }],
        forwardTargets: [{ seq: 1 }],
        sendBackTargets: [{ target_type: "REQUESTER" }],
        log: [{ log_id: 1 }],
        fields: [{ field_key: "amount", field_label: "Amount (PR total)" }],
      },
    });
  });

  it("needs a session and a pr_no; the caller is always the session user", async () => {
    const spy = jest.spyOn(PRService, "getApprovalContext").mockResolvedValue([[], [], [], [], [], []]);
    let res = mockRes();
    await PRController.getApprovalContext(req({}, { query: {}, user_ecno: undefined }), res);
    expect(res.status).toHaveBeenCalledWith(401);
    res = mockRes();
    await PRController.getApprovalContext(req({}, { query: {} }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    res = mockRes();
    await PRController.getApprovalContext(req({}, { query: { pr_no: "PR1", ecno: "SPOOFED" } }), res);
    expect(spy).toHaveBeenCalledWith("PR1", "KKV100");
  });

  it("copes with an empty result (PR unknown to the engine)", async () => {
    jest.spyOn(PRService, "getApprovalContext").mockResolvedValue([[], undefined, undefined, undefined, undefined, undefined]);
    const res = mockRes();
    await PRController.getApprovalContext(req({}, { query: { pr_no: "PR1" } }), res);
    expect(res.json).toHaveBeenCalledWith({
      success: true,
      data: { summary: null, stages: [], forwardTargets: [], sendBackTargets: [], log: [], fields: [] },
    });
  });

  it("answers a business error with 400", async () => {
    const err = new Error("Purchase Request not found or inactive.");
    err.userFacing = true;
    jest.spyOn(PRService, "getApprovalContext").mockRejectedValue(err);
    const res = mockRes();
    await PRController.getApprovalContext(req({}, { query: { pr_no: "NOPE" } }), res);
    expect(res.status).toHaveBeenCalledWith(400);
  });
});

// "<approver> approved / rejected your request": the controller hands the decision to notification-service, which
// looks up the requester and the approver's name (sql/169). Spying on fetch pins the whole client path: where it
// goes, that it carries the SESSION's ecno as the approver and the comment as the reason, and that a notice that
// cannot be delivered never turns a committed approval into an error.
describe("PRController.approvePr - tells the requester", () => {
  let fetchSpy;
  const sent = () => fetchSpy.mock.calls.map(([url, init]) => ({ url, body: JSON.parse(init.body), headers: init.headers }));
  beforeEach(() => {
    jest.restoreAllMocks();
    fetchSpy = jest.spyOn(globalThis, "fetch").mockResolvedValue({ ok: true, json: async () => ({ success: true, sent: true }) });
  });

  it("a rejection posts the decision with the session ecno as the approver and the comment as the reason", async () => {
    jest.spyOn(PRService, "approvePr").mockResolvedValue([{ result: "REJECTED", pr_no: "PR1", pr_basic_sno: 7, request_mode: "NORMAL", next_approver: null }]);
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action: "reject", comments: "Over budget", actor_id: "SPOOFED" }), res);

    expect(res.status).not.toHaveBeenCalled();
    const calls = sent();
    expect(calls).toHaveLength(1);
    expect(calls[0].url).toMatch(/\/api\/notifications\/decision$/);
    expect(calls[0].headers).toHaveProperty("x-internal-secret");
    expect(calls[0].body).toMatchObject({
      entity: "PR", ref_id: 7, ref_no: "PR1", action: "reject", actor_id: "KKV100", reason: "Over budget", screen: "PRTrackingPage",
      result: { result: "REJECTED" },
    });
  });

  it("an approval sends only the fields needed to tell final from mid-chain", async () => {
    jest.spyOn(PRService, "approvePr").mockResolvedValue([{ result: "SUCCESS", pr_no: "PR1", pr_basic_sno: 7, request_mode: "NORMAL", next_approver: "KKV107", approved_on: "x" }]);
    await PRController.approvePr(req({ pr_no: "PR1", action: "approve", comments: "" }), mockRes());
    expect(sent()[0].body.result).toEqual({ result: "SUCCESS", next_approver: "KKV107" });
    expect(sent()[0].body.action).toBe("approve");
  });

  it("a notification-service that is down or slow never fails the approval", async () => {
    jest.spyOn(PRService, "approvePr").mockResolvedValue(success);
    fetchSpy.mockRejectedValue(new Error("connect ECONNREFUSED"));
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action: "approve" }), res);
    await new Promise((r) => setImmediate(r)); // let the un-awaited notice settle
    expect(res.status).not.toHaveBeenCalled();
    expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ success: true }));
  });

  it("nothing is sent when the engine refuses the action", async () => {
    const err = new Error("This Purchase Request is no longer pending approval.");
    err.userFacing = true;
    jest.spyOn(PRService, "approvePr").mockRejectedValue(err);
    const res = mockRes();
    await PRController.approvePr(req({ pr_no: "PR1", action: "approve" }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    expect(fetchSpy).not.toHaveBeenCalled();
  });
});
