import crypto from "node:crypto";
// SupplierOnboarding.service.js - making, sending, opening and managing onboarding links (sql/164). The stored procedures hold the
// database rules (checked in rolled-back transactions by sql/_verify_164.mjs); these tests pin what the service decides around them.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";

const repo = { create: jest.fn(), open: jest.fn(), markSent: jest.fn(), renew: jest.fn(), revoke: jest.fn(), list: jest.fn() };
const sendSupplierOnboardingEmail = jest.fn();
const sendSupplierOnboardingWhatsApp = jest.fn();
jest.unstable_mockModule("../src/SupplierOnboarding/SupplierOnboarding.repository.js", () => ({ default: function Repo() { return repo; } }));
jest.unstable_mockModule("../src/Utils/Notify/notifyClient.js", () => ({ sendSupplierOnboardingEmail, sendSupplierOnboardingWhatsApp }));

const { default: Service, maskRecipient, onboardingBaseUrl, onboardingLink } = await import("../src/SupplierOnboarding/SupplierOnboarding.service.js");
const { openOnboardingToken, sealOnboardingToken, resetOnboardingKeyCache } = await import("../src/SupplierOnboarding/onboardingToken.js");

const GARSONS = { com_sno: 2, com_name: "GARSONS (P) LTD" };
const SPACE = { com_sno: 1, com_name: "SPACE TEXTILES PRIVATE LIMITED" };
const EXPIRES = new Date(Date.now() + 7 * 864e5).toISOString();
const linkRow = (extra = {}) => ({ link_sno: 11, channel: "EMAIL", recipient: "buyer@acme.example", supplier_name: "Acme", expires_at: EXPIRES, created_by: "KTM1148", state: "ACTIVE", ...extra });
const tokenOf = (url) => decodeURIComponent(url.split("/s#")[1]);

beforeEach(() => {
  Object.values(repo).forEach((f) => f.mockReset());
  repo.markSent.mockResolvedValue();
  sendSupplierOnboardingEmail.mockReset().mockResolvedValue({ sent: true });
  process.env.SUPPLIER_ONBOARDING_LINK_SECRET = "service-test-secret";
  process.env.SUPPLIER_PORTAL_URL = "https://uat.example.net/supplier";
  delete process.env.SUPPLIER_ONBOARDING_BASE_URL;
  delete process.env.KYC_RESUBMIT_BASE_URL;
  resetOnboardingKeyCache();
  jest.spyOn(console, "error").mockImplementation(() => {});
});

describe("the link address", () => {
  it("is the short /s with the token after #, so the token never reaches a server log or a Referer", () => {
    expect(onboardingLink("TOK")).toBe("https://uat.example.net/s#TOK");
  });
  it("can be pointed at its own origin", () => {
    process.env.SUPPLIER_ONBOARDING_BASE_URL = "https://onboard.example.com/";
    expect(onboardingBaseUrl()).toBe("https://onboard.example.com");
  });
  it("masks the recipient for the supplier's page", () => {
    expect(maskRecipient("supplier@acme.example")).toBe("su******@acme.example");
    expect(maskRecipient("ab@x.co")).toBe("ab***@x.co");
    expect(maskRecipient("9876543210")).toMatch(/^\*+210$/);
  });
});

describe("createAndSend", () => {
  const input = (extra = {}) => ({
    recipient: "  Buyer@Acme.Example ", companies: [2], supplierName: "Acme", note: "Welcome", createdBy: "KTM1148",
    hierarchy: [{ com_sno: 2 }], ...extra,
  });
  beforeEach(() => repo.create.mockResolvedValue({ link: linkRow(), companies: [GARSONS] }));

  it("creates the link for exactly the chosen companies, with the sender's own access", async () => {
    await Service.createAndSend(input());
    expect(repo.create).toHaveBeenCalledWith(expect.objectContaining({
      recipient: "buyer@acme.example", channel: "EMAIL", companies: [2], createdBy: "KTM1148", hierarchy: [{ com_sno: 2 }], supplierName: "Acme", note: "Welcome",
    }));
  });

  it("makes a short token that opens to the link number", async () => {
    const out = await Service.createAndSend(input());
    expect(out.link_url).toMatch(/^https:\/\/uat\.example\.net\/s#[A-Za-z0-9_-]{22}$/);
    const opened = openOnboardingToken(tokenOf(out.link_url));
    expect(opened.linkSno).toBe(11);
    expect(opened.companies).toBeUndefined(); // the short token carries no companies: the database row does
    expect(out.link_url).not.toMatch(/GARSONS|com_sno/i);
  });

  it("e-mails the same address it returns, with the company names", async () => {
    const out = await Service.createAndSend(input());
    expect(sendSupplierOnboardingEmail).toHaveBeenCalledWith(expect.objectContaining({
      to: "buyer@acme.example", supplierName: "Acme", companyNames: ["GARSONS (P) LTD"], link: out.link_url,
    }));
    expect(out).toMatchObject({ link_sno: 11, sent: true, recipient: "buyer@acme.example", channel: "EMAIL" });
    expect(out.reason).toBeUndefined();
    expect(repo.markSent).toHaveBeenCalledWith(11, true, null);
  });

  it("still returns the link when the e-mail did not go, and says why", async () => {
    sendSupplierOnboardingEmail.mockResolvedValue({ sent: false, reason: "smtp down" });
    const out = await Service.createAndSend(input());
    expect(out.sent).toBe(false);
    expect(out.link_url).toContain("/s#");
    expect(out.reason).toMatch(/not sent \(smtp down\).*copy the link/i);
    expect(repo.markSent).toHaveBeenCalledWith(11, false, "smtp down");
  });

  it("survives a mail client that throws", async () => {
    sendSupplierOnboardingEmail.mockRejectedValue(new Error("boom"));
    const out = await Service.createAndSend(input());
    expect(out.sent).toBe(false);
    expect(out.reason).toMatch(/boom/);
  });

  it("survives a failure to record the result (the link and the mail are already out)", async () => {
    repo.markSent.mockRejectedValue(new Error("db blip"));
    const out = await Service.createAndSend(input());
    expect(out.sent).toBe(true);
  });

  it.each([["no @", "buyer.acme.example"], ["nothing", ""], ["two addresses", "a@b.co, c@d.co"], ["angle brackets", "<a@b.co>"], ["too long", `${"a".repeat(201)}@b.co`]])(
    "refuses an invalid e-mail: %s", async (_n, recipient) => {
      await expect(Service.createAndSend(input({ recipient }))).rejects.toMatchObject({ userFacing: true, status: 400, message: expect.stringMatching(/valid e-mail/i) });
      expect(repo.create).not.toHaveBeenCalled();
    });

  it.each([[undefined], [[]], ["2"]])("refuses no companies (%j)", async (companies) => {
    await expect(Service.createAndSend(input({ companies }))).rejects.toMatchObject({ userFacing: true, message: expect.stringMatching(/at least one company/i) });
    expect(repo.create).not.toHaveBeenCalled();
  });

  it.each([[[0]], [[-1]], [["abc"]], [[1.5]]])("refuses a company id that is not a positive whole number (%j)", async (companies) => {
    await expect(Service.createAndSend(input({ companies }))).rejects.toMatchObject({ userFacing: true });
    expect(repo.create).not.toHaveBeenCalled();
  });

  it("collapses duplicate company ids before they reach the database", async () => {
    await Service.createAndSend(input({ companies: [2, "2", 2] }));
    expect(repo.create).toHaveBeenCalledWith(expect.objectContaining({ companies: [2] }));
  });

  it.each([["SMS"], ["pigeon"]])("SMS and the other channels are not set up yet: %s", async (channel) => {
    await expect(Service.createAndSend(input({ channel }))).rejects.toMatchObject({ userFacing: true, message: expect.stringMatching(/not set up yet/i) });
    expect(repo.create).not.toHaveBeenCalled();
    expect(sendSupplierOnboardingEmail).not.toHaveBeenCalled();
  });

  it("a WhatsApp invite goes out by WhatsApp to the cleaned number, not by e-mail", async () => {
    sendSupplierOnboardingWhatsApp.mockResolvedValue({ sent: true });
    repo.create.mockResolvedValueOnce({ link: linkRow({ channel: "WHATSAPP", recipient: "919876543210" }), companies: [GARSONS] }); // what the database stores
    await Service.createAndSend(input({ channel: "whatsapp", recipient: "+91 98765-43210" }));
    expect(repo.create).toHaveBeenCalledWith(expect.objectContaining({ channel: "WHATSAPP", recipient: "919876543210" }));
    expect(sendSupplierOnboardingWhatsApp).toHaveBeenCalledWith(expect.objectContaining({ to: "919876543210" }));
    expect(sendSupplierOnboardingEmail).not.toHaveBeenCalled();
    await expect(Service.createAndSend(input({ channel: "WHATSAPP", recipient: "12345" }))).rejects.toMatchObject({ userFacing: true });
  });

  it("flattens line breaks in the free text so it cannot add mail headers or fake lines", async () => {
    await Service.createAndSend(input({ supplierName: "Acme\r\nBcc: x@y.z", note: "a\nb" }));
    expect(repo.create).toHaveBeenCalledWith(expect.objectContaining({ supplierName: "Acme Bcc: x@y.z", note: "a b" }));
  });

  it("uses the default validity for nonsense and passes a sensible number through", async () => {
    await Service.createAndSend(input({ validDays: 99 }));
    await Service.createAndSend(input({ validDays: 3 }));
    expect(repo.create.mock.calls[0][0].validDays).toBe(7);
    expect(repo.create.mock.calls[1][0].validDays).toBe(3);
  });

  it("lets the database's own refusal through to the person (a company they cannot invite for)", async () => {
    repo.create.mockRejectedValue(Object.assign(new Error("You can invite a supplier only for the companies you have access to."), { userFacing: true, status: 403 }));
    await expect(Service.createAndSend(input({ companies: [1] }))).rejects.toMatchObject({ status: 403 });
    expect(sendSupplierOnboardingEmail).not.toHaveBeenCalled();
  });
});

describe("open (the supplier's page)", () => {
  const seal = (linkSno = 11, companies = [2]) => sealOnboardingToken({ linkSno, companies, expiresAt: EXPIRES });
  const NOT_VALID = /not valid/i;

  it("names the companies from the DATABASE and masks the recipient", async () => {
    repo.open.mockResolvedValue({ link: linkRow(), companies: [GARSONS] });
    const data = await Service.open(seal());
    expect(repo.open).toHaveBeenCalledWith(11, true); // counts as opened
    expect(data).toEqual({ recipient_hint: "bu***@acme.example", supplier_name: "Acme", expires_at: EXPIRES, companies: [GARSONS] });
  });

  it.each([
    ["USED", /already been used/i],
    ["REVOKED", /cancelled/i],
    ["EXPIRED", /expired/i],
  ])("a %s link says what happened (410)", async (state, message) => {
    repo.open.mockResolvedValue({ link: linkRow({ state }), companies: [GARSONS] });
    await expect(Service.open(seal())).rejects.toMatchObject({ userFacing: true, status: 410, message: expect.stringMatching(message) });
  });

  it("an unknown link number gets the same words as a tampered token", async () => {
    repo.open.mockResolvedValue({ link: undefined, companies: [] });
    await expect(Service.open(seal(999))).rejects.toMatchObject({ status: 410, message: expect.stringMatching(NOT_VALID) });
    await expect(Service.open("A".repeat(90))).rejects.toMatchObject({ status: 410, message: expect.stringMatching(NOT_VALID) });
    expect(repo.open).toHaveBeenCalledTimes(1); // the tampered one never reached the database
  });

  // an old long token, as sent before the short format
  const oldToken = (companies) => {
    const key = Buffer.from(crypto.hkdfSync("sha256", process.env.SUPPLIER_ONBOARDING_LINK_SECRET, "supplier-onboarding-link", "aes-256-gcm key v1", 32));
    const iv = crypto.randomBytes(12);
    const c = crypto.createCipheriv("aes-256-gcm", key, iv, { authTagLength: 16 });
    c.setAAD(Buffer.from("supplier-onboarding-link/v1"));
    const body = Buffer.concat([c.update(JSON.stringify({ v: 1, l: 11, c: companies, x: 1893456000 })), c.final()]);
    return Buffer.concat([iv, c.getAuthTag(), body]).toString("base64url");
  };

  it("refuses an old token when the row's companies no longer match it (the link was changed after it was sent)", async () => {
    repo.open.mockResolvedValue({ link: linkRow(), companies: [GARSONS, SPACE] });
    await expect(Service.open(oldToken([2]))).rejects.toMatchObject({ status: 410, message: expect.stringMatching(NOT_VALID) });
    repo.open.mockResolvedValue({ link: linkRow(), companies: [SPACE] });
    await expect(Service.open(oldToken([2]))).rejects.toMatchObject({ status: 410 });
  });

  it("a missing server secret is a server fault, never an 'invalid link'", async () => {
    const token = seal();
    delete process.env.SUPPLIER_ONBOARDING_LINK_SECRET;
    delete process.env.JWT_SECRET;
    resetOnboardingKeyCache();
    await expect(Service.open(token)).rejects.not.toHaveProperty("userFacing", true);
  });
});

describe("assertUsable (the KYC submit)", () => {
  it("returns the link number and the DATABASE's companies, and does not count as 'opened'", async () => {
    repo.open.mockResolvedValue({ link: linkRow(), companies: [GARSONS] });
    const out = await Service.assertUsable(sealOnboardingToken({ linkSno: 11, companies: [2], expiresAt: EXPIRES }));
    expect(out).toEqual({ linkSno: 11, companies: [GARSONS] });
    expect(repo.open).toHaveBeenCalledWith(11, false);
  });
  it("refuses no token at all", async () => {
    await expect(Service.assertUsable("")).rejects.toMatchObject({ userFacing: true, status: 410 });
    await expect(Service.assertUsable(undefined)).rejects.toMatchObject({ userFacing: true, status: 410 });
    expect(repo.open).not.toHaveBeenCalled();
  });
  it("refuses a spent link", async () => {
    repo.open.mockResolvedValue({ link: linkRow({ state: "USED" }), companies: [GARSONS] });
    await expect(Service.assertUsable(sealOnboardingToken({ linkSno: 11, companies: [2], expiresAt: EXPIRES }))).rejects.toMatchObject({ status: 410 });
  });
});

describe("resend / revoke / list", () => {
  beforeEach(() => {
    repo.open.mockResolvedValue({ link: linkRow(), companies: [GARSONS] });
    repo.renew.mockResolvedValue({ link: linkRow(), companies: [GARSONS], recipient: { recipient: "buyer@acme.example", supplier_name: "Acme", channel: "EMAIL" } });
    repo.revoke.mockResolvedValue({ link_sno: 11, state: "REVOKED" });
  });

  it("the sender may resend: a new token for the same link, a fresh expiry, mailed again", async () => {
    const out = await Service.resend({ linkSno: 11, validDays: 5, ecno: "KTM1148", hierarchy: [] });
    expect(repo.renew).toHaveBeenCalledWith(11, 5);
    expect(openOnboardingToken(tokenOf(out.link_url))).toEqual({ linkSno: 11 });
    expect(sendSupplierOnboardingEmail).toHaveBeenCalledWith(expect.objectContaining({ to: "buyer@acme.example" }));
    expect(out.sent).toBe(true);
  });

  it("someone else may manage it only with access to one of its companies", async () => {
    await expect(Service.resend({ linkSno: 11, ecno: "OTHER", hierarchy: [{ com_sno: 2 }] })).resolves.toMatchObject({ link_sno: 11 });
    await expect(Service.revoke({ linkSno: 11, ecno: "OTHER", hierarchy: [{ com_sno: 1 }] })).rejects.toMatchObject({ status: 404 });
    await expect(Service.resend({ linkSno: 11, ecno: "OTHER", hierarchy: [] })).rejects.toMatchObject({ status: 404 });
    expect(repo.renew).toHaveBeenCalledTimes(1);
    expect(repo.revoke).not.toHaveBeenCalled();
  });

  it("an unknown link is 'does not exist', not a crash", async () => {
    repo.open.mockResolvedValue({ link: undefined, companies: [] });
    await expect(Service.revoke({ linkSno: 5, ecno: "KTM1148", hierarchy: [] })).rejects.toMatchObject({ userFacing: true, status: 404 });
  });

  it("revoke is recorded against the person who did it", async () => {
    await Service.revoke({ linkSno: 11, ecno: "KTM1148", hierarchy: [] });
    expect(repo.revoke).toHaveBeenCalledWith(11, "KTM1148");
  });

  it("list always carries a scope: '[]' (sees only their own), never NULL (= everything)", async () => {
    repo.list.mockResolvedValue([]);
    await Service.list({ ecno: "KTM1148", hierarchy: undefined });
    expect(repo.list).toHaveBeenCalledWith({ ecno: "KTM1148", hierarchy: [] });
  });
});
