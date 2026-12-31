import { jest } from "@jest/globals";

const createAccount = jest.fn(async (a) => ({ ecno: a.ecno }));
const setOfficialMail = jest.fn(async (a) => a);
const getOfficialMails = jest.fn(async () => [{ ecno: "A1", official_mail: "a@x.test" }]);
jest.unstable_mockModule("../src/Login/Repository/SignUpRepo.js", () => ({
  default: class { isUserExists = async () => false; createAccount = createAccount; setOfficialMail = setOfficialMail; getOfficialMails = getOfficialMails;
    getHomeOrgList = async () => ({ users: [{ ecno: "A1" }, { ecno: "A2" }], departments: [] }); },
}));
const { default: SignUpService } = await import("../src/Login/Services/SignUpServices.js");

const form = { ecno: "KTM9999", sign_up_cug: "9000000000", sign_up_pass: "password123", con_sign_up_pass: "password123" };

describe("official mail ID on Create Account", () => {
  beforeEach(() => createAccount.mockClear());

  it("is saved, trimmed", async () => {
    await SignUpService.createUser("sign_up", { ...form, official_mail: " accounts@company.test " });
    expect(createAccount.mock.calls[0][0].official_mail).toBe("accounts@company.test");
  });

  it.each([undefined, "", "abc", "a@b", "a@b.com, c@d.com"])("refuses %p", async (official_mail) => {
    await expect(SignUpService.createUser("sign_up", { ...form, official_mail })).rejects.toThrow(/^Invalid official mail ID/);
    expect(createAccount).not.toHaveBeenCalled();
  });
});

describe("official mail ID of existing staff (User Home Org)", () => {
  beforeEach(() => setOfficialMail.mockClear());

  it("saves a valid address and lets an empty one clear it", async () => {
    await SignUpService.setOfficialMail({ ecno: "A1", official_mail: " a@x.test " });
    await SignUpService.setOfficialMail({ ecno: "A1", official_mail: "" });
    expect(setOfficialMail.mock.calls.map(([a]) => a.official_mail)).toEqual(["a@x.test", ""]);
  });

  it("refuses a bad address", async () => {
    await expect(SignUpService.setOfficialMail({ ecno: "A1", official_mail: "abc" })).rejects.toThrow(/^Invalid official mail ID/);
    expect(setOfficialMail).not.toHaveBeenCalled();
  });

  it("is listed with each user, and left out when the database has no procedure for it", async () => {
    expect((await SignUpService.getHomeOrgList()).users.map((u) => u.official_mail)).toEqual(["a@x.test", ""]);
    getOfficialMails.mockRejectedValueOnce(new Error("Database error: Could not find stored procedure"));
    expect((await SignUpService.getHomeOrgList()).users[0]).toEqual({ ecno: "A1" });
  });
});
