// Server-side rights: hiding a button is not enough, the API itself must refuse. Also login, sign-up and the login limit.
import { describe, it, expect, jest, beforeAll, afterAll, beforeEach } from "@jest/globals";
import express from "express";
import bcrypt from "bcryptjs";

const input = jest.fn();
const execute = jest.fn();
const request = { input, execute };
input.mockReturnValue(request);
jest.unstable_mockModule("../src/Dbconnections/Dbconnections.js", () => ({
  initializeDatabase: async () => ({ connected: true, request: () => request }),
}));
let user = null;
jest.unstable_mockModule("../src/AuthMiddleware/JwtAuth.js", () => ({
  default: (req, res, next) => {
    if (!user) return res.status(401).json({ success: false });
    req.user = user; req.user_ecno = user.ecno ?? user.login_id; next();
  },
}));
jest.unstable_mockModule("../src/AuthMiddleware/rememberMe.js", () => ({ startSession: jest.fn(async () => {}), remember: jest.fn(), forget: jest.fn() }));

const { requireScreen, requireMaster, requireSelfOrScreen, PERMISSION } = await import("../src/Middleware/requireScreen.js");
const { default: verifyJWT } = await import("../src/AuthMiddleware/JwtAuth.js");
const { default: signUpRouter } = await import("../src/Login/Routes/SignUpRoutes.js");
const { default: WorkflowRouter } = await import("../src/WorkFlowApproval/routes/WorkFlowApproval.routes.js");
const { default: UserApprovalRouter } = await import("../src/UserApproval/routes/UserApproval.routes.js");
const { default: MasterRouter } = await import("../src/Masters/Routes/CommonMasterRoutes.js");

let server, base;
beforeAll(() => {
  const app = express();
  app.use(express.json());
  app.use((req, _res, next) => { req.io = { to: () => ({ emit() {} }), emit() {} }; next(); });
  app.use("/secure", signUpRouter);
  app.use("/wf", verifyJWT, WorkflowRouter);
  app.use("/ua", verifyJWT, UserApprovalRouter);
  app.use("/cm", verifyJWT, MasterRouter);
  const done = (_req, res) => res.json({ success: true });
  app.post("/guard", verifyJWT, requireScreen("RoleApproval", PERMISSION.EDIT), done);
  app.post("/master/:masterField", verifyJWT, requireMaster(PERMISSION.CREATE), done);
  app.get("/own/:ecno", verifyJWT, requireSelfOrScreen("ecno", "RoleApproval", PERMISSION.VIEW), done);
  server = app.listen(0);
  base = `http://127.0.0.1:${server.address().port}`;
});
afterAll(() => new Promise((r) => server.close(r)));

// what the database answers; `grants` = ["comp:permission"]
let grants, account, legacyRows, missing;
const lastInput = (name) => input.mock.calls.filter(([n]) => n === name).at(-1)?.[2];
beforeEach(() => {
  user = null; grants = []; account = null; legacyRows = []; missing = [];
  input.mockClear(); execute.mockReset();
  execute.mockImplementation(async (proc) => {
    if (missing.includes(proc)) throw Object.assign(new Error(`Could not find stored procedure '${proc}'.`), { number: 2812 });
    if (proc === "sp_nt_HasScreenPermission") return { recordset: [{ has_permission: grants.includes(`${lastInput("screen_comp")}:${lastInput("permission_id")}`) }] };
    if (proc === "sp_nt_GetUserScreensAndPermissionsJson") return { recordset: grants.map((g) => ({ comp: g.split(":")[0], permission_id: Number(g.split(":")[1]) })) };
    if (proc === "sp_nt_GetLoginAccount") return { recordset: account ? [account] : [] };
    if (proc === "sp_nt_check_user_exists") return { recordset: [{ UserExists: true }] };
    if (proc === "sp_nt_Login") return { recordset: legacyRows };
    return { recordset: [{ ecno: "KTM1" }] };
  });
});
const call = async (method, path, body) => {
  const res = await fetch(base + path, { method, headers: { "Content-Type": "application/json" }, body: body && JSON.stringify(body) });
  return { status: res.status, body: await res.json() };
};
const ran = (proc) => execute.mock.calls.some(([p]) => p === proc);

describe("screen rights", () => {
  it("lets a holder through and refuses everyone else", async () => {
    user = { ecno: "KTM1" };
    expect((await call("POST", "/guard")).status).toBe(403);
    grants = ["RoleApproval:2"];                                        // View is not Edit
    expect((await call("POST", "/guard")).status).toBe(403);
    grants = ["RoleApproval:4"];
    expect((await call("POST", "/guard")).status).toBe(200);
  });
  it("checks non-staff users by their login id, and refuses when the check fails", async () => {
    user = { login_id: "ED001" }; grants = ["RoleApproval:4"];
    expect((await call("POST", "/guard")).status).toBe(200);
    missing = ["sp_nt_GetUserScreensAndPermissionsJson"];
    expect((await call("POST", "/guard")).status).toBe(500);
  });
  it("each master has its own right", async () => {
    user = { ecno: "KTM1" }; grants = ["masters.UomMaster:3"];
    expect((await call("POST", "/master/UomMaster")).status).toBe(200);
    expect((await call("POST", "/master/CompanyMaster")).status).toBe(403);
  });
  it("a user reads their own menu, not somebody else's", async () => {
    user = { ecno: "KTM1" };
    expect((await call("GET", "/own/ktm1")).status).toBe(200);
    expect((await call("GET", "/own/KTM2")).status).toBe(403);
  });
  it.each([
    ["POST", "/ua/save_user_permissions_json", "sp_nt_SaveUserPermissionsJson"],
    ["PUT", "/ua/update_user_permissions_json/5", "sp_nt_UpdateUserPermissionsJson"],
    ["DELETE", "/ua/delete_user_permissions_json/5", "sp_nt_DeleteUserPermissionsJson"],
    ["POST", "/wf/saveFullWorkflow", "sp_nt_SaveFullWorkflow"],
    ["POST", "/wf/saveApprovalRoute", null], ["PUT", "/wf/updateWorkflowStage", null], ["DELETE", "/wf/deleteWorkflow", "sp_nt_DeleteWorkflow"],
    ["POST", "/cm/UomMaster", null], ["PUT", "/cm/UomMaster/1", null], ["DELETE", "/cm/UomMaster/1", null],
  ])("%s %s is refused without the right, before anything is saved", async (method, path, proc) => {
    user = { ecno: "KTM1" };
    expect((await call(method, path, { user_id: 5 })).status).toBe(403);
    expect(execute.mock.calls.every(([p]) => p === "sp_nt_HasScreenPermission")).toBe(true);
    if (proc) expect(ran(proc)).toBe(false);
  });
  it("the user list needs a login", async () => {
    expect((await call("GET", "/secure/get_all_users_sign_up")).status).toBe(401);
  });
});

describe("login", () => {
  const login = (ecno, sign_up_pass) => call("POST", "/secure/log_user", { ecno, sign_up_pass });
  it("checks a hashed password and never returns it", async () => {
    account = { ecno: "KTM1", ename: "A", sign_up_pass: await bcrypt.hash("right-pass", 4), is_active: "Y" };
    const ok = await login("KTM1", "right-pass");
    expect(ok.status).toBe(200);
    expect(ok.body.data).toEqual([{ ecno: "KTM1", ename: "A" }]);
    expect((await login("KTM1", "wrong")).status).toBe(401);
  });
  it("replaces an old plain password with its hash at the next sign-in", async () => {
    account = { ecno: "KTM2", sign_up_pass: "123456", is_active: "Y" }; legacyRows = [{ ecno: "KTM2" }];
    expect((await login("KTM2", "123456")).status).toBe(200);
    const saved = JSON.parse(input.mock.calls.at(-1)[2]);
    expect(await bcrypt.compare("123456", saved.password_hash)).toBe(true);
  });
  it("gives the same answer for an unknown id and a wrong password", async () => {
    const unknown = await login("ZZ1", "x");
    account = { ecno: "KTM3", sign_up_pass: "123456", is_active: "Y" };
    const wrong = await login("KTM3", "x");
    expect(unknown.status).toBe(401);
    expect(wrong).toEqual(unknown);
  });
  it("tells a waiting user so, only with the right password", async () => {
    account = { ecno: "KTM4", sign_up_pass: await bcrypt.hash("right-pass", 4), is_active: "P" };
    expect((await login("KTM4", "nope")).status).toBe(401);
    expect((await login("KTM4", "right-pass")).body.message).toMatch(/approval/);
  });
  it("still works before sql/211 is applied", async () => {
    missing = ["sp_nt_GetLoginAccount"]; legacyRows = [{ ecno: "KTM5" }];
    expect((await login("KTM5", "123456")).status).toBe(200);
    legacyRows = [];
    expect((await login("KTM5", "bad")).status).toBe(401);
  });
  it("stops the 11th wrong try for one login id, not for a colleague at the same address", async () => {
    for (let i = 0; i < 10; i++) expect((await login("ZZ_LOCK", "x")).status).toBe(401);
    expect((await login("ZZ_LOCK", "x")).status).toBe(429);
    expect((await login("ZZ_OTHER", "x")).status).toBe(401);
  });
});

describe("sign-up", () => {
  const signUp = (b) => call("POST", "/secure/sign_up", { ecno: "KTM9", official_mail: "ktm9@company.test", sign_up_pass: "long-enough", con_sign_up_pass: "long-enough", ...b });
  it("stores a hash, never the password", async () => {
    execute.mockImplementation(async () => ({ recordset: [] }));
    expect((await signUp()).status).toBe(201);
    const sent = input.mock.calls.map(([, , v]) => String(v)).join();
    expect(sent).not.toContain("long-enough");
    expect(sent).toContain("$2");
  });
  it("refuses a short or mistyped password, and says when the database is not ready", async () => {
    execute.mockImplementation(async () => ({ recordset: [] }));
    expect((await signUp({ sign_up_pass: "123456", con_sign_up_pass: "123456" })).status).toBe(400);
    expect((await signUp({ con_sign_up_pass: "different1" })).status).toBe(400);
    execute.mockImplementation(async (p) => { if (p === "sp_nt_CreateSignUpAccount") throw new Error("Could not find stored procedure"); return { recordset: [] }; });
    expect((await signUp()).status).toBe(503);
  });
});
