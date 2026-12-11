// PR Tracking is limited to what the caller may see:
//   - the "Team / Org View" list: only the caller's own company/division/branch/department access (sql/188)
//   - one PR's timeline + its live-update room: only its requester, someone whose org access covers it, or someone in its
//     approval chain (sql/189)
// The stored procedures hold the real rules (covered by sql/_verify_188.mjs / _verify_189.mjs against real data); these
// tests pin the Node side: the route resolves the caller's access, the controller forwards it (failing closed) and refuses
// before building anything, the repository sends it to the procedure, the socket room is only joined when allowed.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";
import { mockRes } from "./setup.js";

// No real database: the repository / middleware both open their pool at import time.
const execute = jest.fn();
const inputs = {};
const fakePool = {
  request: () => {
    const rq = {
      input: (name, _type, value) => { inputs[name] = value; return rq; },
      execute: (proc) => execute(proc, { ...inputs }),
    };
    return rq;
  },
};
jest.unstable_mockModule("../src/Dbconnections/Dbconnections.js", () => ({ initializeDatabase: async () => fakePool }));

const { default: PRTrackingController } = await import("../src/PRTracking/controllers/PRTracking.controller.js");
const { default: PRTrackingService } = await import("../src/PRTracking/services/PRTracking.service.js");
const { default: PRTrackingRouter } = await import("../src/PRTracking/routes/PRTracking.routes.js");
const { default: PRTrackingRepository } = await import("../src/PRTracking/repository/PRTracking.repository.js");
const { registerPrTrackRoom } = await import("../src/PRTracking/socket/prTrackRoom.js");

const req = (query = {}, extra = {}) => ({ user_ecno: "KTM1148", query, ...extra });
const grants = [{ com_sno: 1, div_sno: 3, brn_sno: 4, dept_sno: 16 }];

describe("PRTrackingController.getOrgTracking", () => {
  let allowed;
  let list;
  beforeEach(() => {
    jest.restoreAllMocks();
    allowed = jest.spyOn(PRTrackingService, "canViewOrgTracking").mockResolvedValue(true);
    list = jest.spyOn(PRTrackingService, "getOrgPRTracking").mockResolvedValue([{ pr_no: "PR1" }]);
  });

  it("hands the caller's own access to the list along with the requested filters", async () => {
    const res = mockRes();
    await PRTrackingController.getOrgTracking(req({ com_sno: "1", div_sno: "3", brn_sno: "4", dept_sno: "16" }, { hierarchyJson: grants }), res);

    expect(list).toHaveBeenCalledWith({ com_sno: 1, div_sno: 3, brn_sno: 4, dept_sno: 16, hierarchy: grants });
    expect(res.json).toHaveBeenCalledWith({ success: true, data: [{ pr_no: "PR1" }] });
  });

  it("fails closed: with no resolved access it sends an empty list, never undefined/null (= unfiltered)", async () => {
    for (const extra of [{}, { hierarchyJson: undefined }, { hierarchyJson: null }]) {
      list.mockClear();
      await PRTrackingController.getOrgTracking(req({ com_sno: "1" }, extra), mockRes());
      expect(list).toHaveBeenCalledTimes(1);
      expect(list.mock.calls[0][0].hierarchy).toEqual([]);
    }
  });

  it("a request-supplied scope cannot widen access: the requested company is only a filter", async () => {
    // someone not granted company 14 asks for it; the access list sent down is still theirs
    await PRTrackingController.getOrgTracking(
      req({ com_sno: "14", hierarchy: JSON.stringify([{ com_sno: 14 }]) }, { hierarchyJson: [{ com_sno: 1 }], body: { hierarchy: [{ com_sno: 14 }] } }),
      mockRes()
    );
    expect(list.mock.calls[0][0].hierarchy).toEqual([{ com_sno: 1 }]);
  });

  it("still requires the Approve permission on the screen (403, nothing listed)", async () => {
    allowed.mockResolvedValue(false);
    const res = mockRes();
    await PRTrackingController.getOrgTracking(req({ com_sno: "1" }, { hierarchyJson: grants }), res);
    expect(res.status).toHaveBeenCalledWith(403);
    expect(list).not.toHaveBeenCalled();
  });

  it("still requires a company (400, nothing listed)", async () => {
    const res = mockRes();
    await PRTrackingController.getOrgTracking(req({}, { hierarchyJson: grants }), res);
    expect(res.status).toHaveBeenCalledWith(400);
    expect(list).not.toHaveBeenCalled();
  });
});

describe("PRTrackingController.getTimeline", () => {
  let access;
  let timeline;
  beforeEach(() => {
    jest.restoreAllMocks();
    access = jest.spyOn(PRTrackingService, "checkPrAccess").mockResolvedValue({ found: true, allowed: true, reason: "SCOPE" });
    timeline = jest.spyOn(PRTrackingService, "getPRTrackingTimeline").mockResolvedValue({ prHeader: [{ pr_no: "PR1" }] });
  });
  const get = (extra = {}, params = { pr_no: "PR1" }) => ({ user_ecno: "KTM1148", params, ...extra });

  it("builds the timeline for an allowed caller, checking with the session user and their own access rows", async () => {
    const res = mockRes();
    await PRTrackingController.getTimeline(get({ hierarchyJson: grants }), res);

    expect(access).toHaveBeenCalledWith({ pr_no: "PR1", ecno: "KTM1148", hierarchy: grants });
    expect(timeline).toHaveBeenCalledWith("PR1");
    expect(res.json).toHaveBeenCalledWith({ success: true, data: { prHeader: [{ pr_no: "PR1" }] } });
  });

  it("refuses a PR the caller may not open with 403 — and never builds the timeline", async () => {
    access.mockResolvedValue({ found: true, allowed: false, reason: null });
    const res = mockRes();
    await PRTrackingController.getTimeline(get({ hierarchyJson: grants }), res);

    expect(res.status).toHaveBeenCalledWith(403);
    expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ success: false }));
    expect(timeline).not.toHaveBeenCalled();
  });

  it("an unknown PR is still a 404, and nothing is built", async () => {
    access.mockResolvedValue({ found: false, allowed: false, reason: null });
    const res = mockRes();
    await PRTrackingController.getTimeline(get({ hierarchyJson: grants }), res);
    expect(res.status).toHaveBeenCalledWith(404);
    expect(timeline).not.toHaveBeenCalled();
  });

  it("fails closed: with no resolved access it checks with an empty list, never undefined/null", async () => {
    for (const extra of [{}, { hierarchyJson: undefined }, { hierarchyJson: null }]) {
      access.mockClear();
      await PRTrackingController.getTimeline(get(extra), mockRes());
      expect(access.mock.calls[0][0].hierarchy).toEqual([]);
    }
  });

  it("no session user -> 401, nothing checked or built", async () => {
    const res = mockRes();
    await PRTrackingController.getTimeline({ params: { pr_no: "PR1" } }, res);
    expect(res.status).toHaveBeenCalledWith(401);
    expect(access).not.toHaveBeenCalled();
    expect(timeline).not.toHaveBeenCalled();
  });

  it("a failing access check is a 500, not an open door", async () => {
    access.mockRejectedValue(new Error("db down"));
    const res = mockRes();
    await PRTrackingController.getTimeline(get({ hierarchyJson: grants }), res);
    expect(res.status).toHaveBeenCalledWith(500);
    expect(timeline).not.toHaveBeenCalled();
  });
});

describe("PRTracking route", () => {
  it("resolves the caller's access (attachHierarchyScope) before the org list handler runs", () => {
    const layer = PRTrackingRouter.stack.find((l) => l.route?.path === "/getOrgTracking");
    expect(layer).toBeTruthy();
    const names = layer.route.stack.map((s) => s.handle.name);
    expect(names).toEqual(["attachHierarchyScope", "getOrgTracking"]);
  });

  it("one PR's timeline resolves the caller's access before the handler runs", () => {
    const layer = PRTrackingRouter.stack.find((l) => l.route?.path === "/getTimeline/:pr_no");
    expect(layer.route.stack.map((s) => s.handle.name)).toEqual(["attachHierarchyScope", "getTimeline"]);
  });

  it("the caller's own list is unchanged (no org scoping needed: it is created_by = caller)", () => {
    const layer = PRTrackingRouter.stack.find((l) => l.route?.path === "/getMyTracking");
    expect(layer.route.stack.map((s) => s.handle.name)).toEqual(["getMyTracking"]);
  });
});

describe("PRTrackingRepository.getOrgPRTracking", () => {
  const repo = new PRTrackingRepository();
  beforeEach(() => {
    execute.mockReset().mockResolvedValue({ recordset: [{ pr_no: "PR1" }] });
    for (const k of Object.keys(inputs)) delete inputs[k];
  });

  it("calls the procedure with the access rows as a JSON array", async () => {
    const rows = await repo.getOrgPRTracking({ com_sno: 1, div_sno: null, brn_sno: null, dept_sno: null, hierarchy: grants });

    expect(rows).toEqual([{ pr_no: "PR1" }]);
    expect(execute).toHaveBeenCalledWith("sp_nt_GetOrgPRTracking", expect.objectContaining({
      com_sno: 1, div_sno: null, brn_sno: null, dept_sno: null, HierarchyJson: JSON.stringify(grants),
    }));
  });

  it("sends '[]' (nothing visible) rather than NULL (everything) when no access is given", async () => {
    await repo.getOrgPRTracking({ com_sno: 1 });
    expect(execute.mock.calls[0][1].HierarchyJson).toBe("[]");
  });
});

describe("PRTrackingRepository.checkPrAccess", () => {
  const repo = new PRTrackingRepository();
  beforeEach(() => {
    execute.mockReset();
    for (const k of Object.keys(inputs)) delete inputs[k];
  });

  it("asks the procedure with the PR, the user and their access rows, and normalises the answer", async () => {
    execute.mockResolvedValue({ recordset: [{ found: 1, allowed: 1, reason: "INVOLVED" }] });
    const out = await repo.checkPrAccess({ pr_no: "PR1", ecno: "ED001", hierarchy: grants });

    expect(out).toEqual({ found: true, allowed: true, reason: "INVOLVED" });
    expect(execute).toHaveBeenCalledWith("sp_nt_CanViewPRTracking", expect.objectContaining({
      pr_no: "PR1", ecno: "ED001", HierarchyJson: JSON.stringify(grants),
    }));
  });

  it("sends '[]' when no access is given, and treats a missing row as not found / not allowed", async () => {
    execute.mockResolvedValue({ recordset: [] });
    const out = await repo.checkPrAccess({ pr_no: "PR1", ecno: "KTM1" });
    expect(execute.mock.calls[0][1].HierarchyJson).toBe("[]");
    expect(out).toEqual({ found: false, allowed: false, reason: null });
  });
});

describe("registerPrTrackRoom (live-update room pr:track:<pr_no>)", () => {
  // a socket whose .on() handlers can be fired by hand
  const makeSocket = () => {
    const handlers = {};
    return {
      hierarchy: undefined,
      joined: [], left: [],
      on: (ev, fn) => { handlers[ev] = fn; },
      join(room) { this.joined.push(room); },
      leave(room) { this.left.push(room); },
      fire: (ev, ...a) => handlers[ev](...a),
    };
  };
  const setup = ({ ecno = "KTM1148", notifyKey = ecno, checkPrAccess, hierarchy = grants } = {}) => {
    const socket = makeSocket();
    const getHierarchyJson = jest.fn().mockResolvedValue([{ com_sno: 9 }]);
    const check = checkPrAccess ?? jest.fn().mockResolvedValue({ found: true, allowed: true, reason: "SCOPE" });
    const log = jest.fn();
    registerPrTrackRoom(socket, { ecno, notifyKey, hierarchyReady: Promise.resolve(hierarchy), getHierarchyJson, checkPrAccess: check, log });
    return { socket, check, getHierarchyJson, log };
  };

  it("joins the PR's room when the user may open it, checking with their resolved access", async () => {
    const { socket, check } = setup();
    await socket.fire("join-pr-track", "PR1");
    expect(check).toHaveBeenCalledWith({ pr_no: "PR1", ecno: "KTM1148", hierarchy: grants });
    expect(socket.joined).toEqual(["pr:track:PR1"]);
  });

  it("does NOT join a PR the user may not open", async () => {
    const { socket } = setup({ checkPrAccess: jest.fn().mockResolvedValue({ found: true, allowed: false, reason: null }) });
    await socket.fire("join-pr-track", "PR1");
    expect(socket.joined).toEqual([]);
  });

  it("fails closed: a failing check joins nothing and is logged", async () => {
    const { socket, log } = setup({ checkPrAccess: jest.fn().mockRejectedValue(new Error("db down")) });
    await socket.fire("join-pr-track", "PR1");
    expect(socket.joined).toEqual([]);
    expect(log).toHaveBeenCalled();
  });

  it("ignores a missing / non-string pr_no without checking anything", async () => {
    const { socket, check } = setup();
    for (const bad of [undefined, null, "", 42, { pr_no: "PR1" }]) await socket.fire("join-pr-track", bad);
    expect(check).not.toHaveBeenCalled();
    expect(socket.joined).toEqual([]);
  });

  it("a non-staff session (no ecno) is checked by login id, with the access looked up for that id", async () => {
    const { socket, check, getHierarchyJson } = setup({ ecno: null, notifyKey: "ED001" });
    await socket.fire("join-pr-track", "PR1");
    expect(getHierarchyJson).toHaveBeenCalledWith("ED001");
    expect(check).toHaveBeenCalledWith({ pr_no: "PR1", ecno: "ED001", hierarchy: [{ com_sno: 9 }] });
    expect(socket.joined).toEqual(["pr:track:PR1"]);
  });

  it("a leave that arrives while the access check is still running wins (no late join)", async () => {
    let release;
    const slow = jest.fn().mockImplementation(() => new Promise((r) => { release = r; }));
    const { socket } = setup({ checkPrAccess: slow });
    const joining = socket.fire("join-pr-track", "PR1");
    await new Promise((r) => setImmediate(r));          // the access check is now in flight
    socket.fire("leave-pr-track", "PR1");
    release({ found: true, allowed: true, reason: "CREATOR" });
    await joining;
    expect(socket.joined).toEqual([]);
    expect(socket.left).toEqual(["pr:track:PR1"]);
  });
});
