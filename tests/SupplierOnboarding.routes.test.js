// The onboarding routes over real HTTP: the public /open (no login, never cached, no internals leaked) and the staff routes (the caller's
// company access always reaches the service, a bad body is a 400).
import { describe, it, expect, jest, beforeEach } from "@jest/globals";
import express from "express";
import request from "supertest";

const service = { open: jest.fn(), createAndSend: jest.fn(), resend: jest.fn(), revoke: jest.fn(), list: jest.fn() };
jest.unstable_mockModule("../src/SupplierOnboarding/SupplierOnboarding.service.js", () => ({ default: service }));
jest.unstable_mockModule("../src/Middleware/hierarchyScope.js", () => ({
  attachHierarchyScope: (req, _res, next) => { req.hierarchyJson = req.headers["x-test-scope"] ? JSON.parse(req.headers["x-test-scope"]) : []; next(); },
}));

const { PublicOnboardingRouter, StaffOnboardingRouter } = await import("../src/SupplierOnboarding/SupplierOnboarding.routes.js");

const app = express();
app.use(express.json());
app.use((req, _res, next) => { req.user_ecno = "KTM1148"; next(); });
app.use("/public", PublicOnboardingRouter);
app.use("/staff", StaffOnboardingRouter);

const linkError = (status, message) => Object.assign(new Error(message), { userFacing: true, status });

beforeEach(() => {
  Object.values(service).forEach((f) => f.mockReset());
  jest.spyOn(console, "error").mockImplementation(() => {});
});

describe("public POST /open", () => {
  it("returns the invitation and never lets the browser cache or leak it", async () => {
    service.open.mockResolvedValue({ companies: [{ com_sno: 2, com_name: "GARSONS (P) LTD" }], recipient_hint: "bu***@acme.example" });
    const res = await request(app).post("/public/open").send({ token: "T0K" });
    expect(res.status).toBe(200);
    expect(res.body.data.companies[0].com_name).toBe("GARSONS (P) LTD");
    expect(service.open).toHaveBeenCalledWith("T0K");
    expect(res.headers["cache-control"]).toBe("no-store");
    expect(res.headers["referrer-policy"]).toBe("no-referrer");
  });
  it("gives the reason a link cannot be used with its status", async () => {
    service.open.mockRejectedValue(linkError(410, "This link has expired."));
    const res = await request(app).post("/public/open").send({ token: "T" });
    expect(res.status).toBe(410);
    expect(res.body).toEqual({ success: false, error: "This link has expired." });
  });
  it("treats a missing token as an unusable link", async () => {
    service.open.mockRejectedValue(linkError(410, "This link is not valid."));
    await request(app).post("/public/open").send({});
    expect(service.open).toHaveBeenCalledWith("");
  });
  it("hides the details of a real failure from an anonymous caller", async () => {
    service.open.mockRejectedValue(new Error("Login failed for user 'sa' on SPACEKTMDB"));
    const res = await request(app).post("/public/open").send({ token: "T" });
    expect(res.status).toBe(500);
    expect(JSON.stringify(res.body)).not.toMatch(/sa'|SPACEKTMDB/);
  });
});

describe("staff routes", () => {
  const scope = [{ com_sno: 2 }];
  const asStaff = (r) => r.set("x-test-scope", JSON.stringify(scope));

  it("send: passes the body, the sender and the sender's company access", async () => {
    service.createAndSend.mockResolvedValue({ link_sno: 11, sent: true });
    const res = await asStaff(request(app).post("/staff/send")).send({
      recipient: "a@b.co", companies: [2], supplier_name: "Acme", note: "hi", valid_days: 5, channel: "EMAIL",
    });
    expect(res.status).toBe(201);
    expect(service.createAndSend).toHaveBeenCalledWith({
      recipient: "a@b.co", channel: "EMAIL", companies: [2], supplierName: "Acme", note: "hi", validDays: 5, createdBy: "KTM1148", hierarchy: scope,
    });
  });
  it("send: a caller with no company access sends '[]', never nothing (= unrestricted)", async () => {
    service.createAndSend.mockResolvedValue({ link_sno: 1 });
    await request(app).post("/staff/send").send({ recipient: "a@b.co", companies: [2] });
    expect(service.createAndSend.mock.calls[0][0].hierarchy).toEqual([]);
  });
  it("send: the person gets the reason in their own words", async () => {
    service.createAndSend.mockRejectedValue(linkError(403, "You can invite a supplier only for the companies you have access to."));
    const res = await request(app).post("/staff/send").send({ recipient: "a@b.co", companies: [1] });
    expect(res.status).toBe(403);
    expect(res.body.error).toMatch(/only for the companies you have access to/);
  });
  it("resend and revoke need a link number", async () => {
    expect((await request(app).post("/staff/resend").send({})).status).toBe(400);
    expect((await request(app).post("/staff/revoke").send({ link_sno: "abc" })).status).toBe(400);
    expect(service.resend).not.toHaveBeenCalled();
    expect(service.revoke).not.toHaveBeenCalled();
  });
  it("resend and revoke act as the session's user with their access", async () => {
    service.resend.mockResolvedValue({ link_sno: 11 });
    service.revoke.mockResolvedValue({ link_sno: 11, state: "REVOKED" });
    await asStaff(request(app).post("/staff/resend")).send({ link_sno: 11, valid_days: 3 });
    await asStaff(request(app).post("/staff/revoke")).send({ link_sno: 11 });
    expect(service.resend).toHaveBeenCalledWith({ linkSno: 11, validDays: 3, ecno: "KTM1148", hierarchy: scope });
    expect(service.revoke).toHaveBeenCalledWith({ linkSno: 11, ecno: "KTM1148", hierarchy: scope });
  });
  it("links: lists for the session's user with their access", async () => {
    service.list.mockResolvedValue([{ link_sno: 11 }]);
    const res = await asStaff(request(app).get("/staff/links"));
    expect(res.body).toEqual({ success: true, data: [{ link_sno: 11 }], count: 1 });
    expect(service.list).toHaveBeenCalledWith({ ecno: "KTM1148", hierarchy: scope });
  });
});
