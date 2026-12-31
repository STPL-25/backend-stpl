// The private set-up link sent on WhatsApp in place of a temporary password: signed over the current password hash, so it
// stops working once a password is saved.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";

process.env.JWT_SECRET ??= "test-secret";
const repo = { findAccount: jest.fn(), setPassword: jest.fn() };
jest.unstable_mockModule("../src/SetAccess/SetAccess.repository.js", () => ({ default: function SetAccessRepository() { return repo; } }));

const { default: SetAccessService } = await import("../src/SetAccess/SetAccess.service.js");
const { setupLink } = await import("../src/SetAccess/setAccess.token.js");

const account = { login: "SCL2604", name: "Kanini", is_active: "Y", password_hash: "$2a$10$first", kyc_basic_info_sno: 101 };
const tokenOf = (over = {}) =>
  setupLink({ kind: "supplier", id: "SCL2604", passwordHash: account.password_hash, portalUrl: "https://app.test/supplier", ...over }).link.split("#t=")[1];

beforeEach(() => {
  repo.findAccount.mockReset().mockResolvedValue(account);
  repo.setPassword.mockReset();
});

describe("set-up link", () => {
  it("lives on the portal's website, after the #", () => {
    expect(setupLink({ kind: "nonstaff", id: "ED001", passwordHash: "h", portalUrl: "https://app.test/nonstaff" }).link)
      .toMatch(/^https:\/\/app\.test\/set_access#t=/);
  });

  it("opens the account it was made for", async () => {
    await expect(SetAccessService.open(tokenOf())).resolves.toMatchObject({ account_type: "supplier", login: "SCL2604", name: "Kanini" });
    expect(repo.findAccount).toHaveBeenCalledWith("supplier", "SCL2604");
  });

  it("saves a bcrypt hash of the new password", async () => {
    await SetAccessService.save(tokenOf(), "brandNew#1");
    const [kind, , hash] = repo.setPassword.mock.calls[0];
    expect(kind).toBe("supplier");
    expect(hash).toMatch(/^\$2[aby]\$/);
  });

  it("is dead once the password has changed", async () => {
    const token = tokenOf();
    repo.findAccount.mockResolvedValue({ ...account, password_hash: "$2a$10$second" });
    await expect(SetAccessService.open(token)).rejects.toMatchObject({ status: 410 });
    await expect(SetAccessService.save(token, "brandNew#1")).rejects.toMatchObject({ status: 410 });
    expect(repo.setPassword).not.toHaveBeenCalled();
  });

  it("refuses an expired, altered, switched-off or made-up link alike", async () => {
    await expect(SetAccessService.open(tokenOf({ now: new Date(Date.now() - 30 * 864e5) }))).rejects.toMatchObject({ status: 410 });
    const [, signature] = tokenOf().split(".");
    const forged = Buffer.from(JSON.stringify({ k: "s", i: "OTHER", e: 4102444800 })).toString("base64url");
    await expect(SetAccessService.open(`${forged}.${signature}`)).rejects.toMatchObject({ status: 410 });
    await expect(SetAccessService.open("nonsense")).rejects.toMatchObject({ status: 410 });
    const token = tokenOf();
    repo.findAccount.mockResolvedValue({ ...account, is_active: "N" });
    await expect(SetAccessService.open(token)).rejects.toMatchObject({ status: 410 });
  });

  it("refuses a weak password", async () => {
    await expect(SetAccessService.save(tokenOf(), "abc")).rejects.toMatchObject({ status: 422 });
    await expect(SetAccessService.save(tokenOf(), "xxscl2604")).rejects.toMatchObject({ status: 422 });
    expect(repo.setPassword).not.toHaveBeenCalled();
  });
});
