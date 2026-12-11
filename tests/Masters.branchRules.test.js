import { validateBranchFormat, normalizeBranchRecord } from "../src/Masters/validation/branchRules.js";
import { validateMasterCreate, validateMasterUpdate } from "../src/Masters/validation/masterValidation.js";

// Branch master contact details (branch_master.brn_mobile / brn_email, sql/170): optional, but printed on the PO PDF.

const branch = (over = {}) => ({
  com_sno: 1, div_sno: 1, brn_name: "SKTM-Coimbatore", brn_prefix: "CBE",
  add_city: "Coimbatore", add_state: "Tamil Nadu", add_state_code: "33", add_pin_code: "641012", ...over,
});

describe("validateBranchFormat", () => {
  it("accepts a branch with no contact at all (both fields are optional)", () => {
    expect(validateBranchFormat(branch())).toEqual([]);
    expect(validateBranchFormat(branch({ brn_mobile: "", brn_email: "   " }))).toEqual([]);
    expect(validateBranchFormat(branch({ brn_mobile: null, brn_email: null }))).toEqual([]);
  });

  it.each(["9876543210", "+91 98765 43210", "+91-98765-43210", "(0422) 2345678", "044 2345 6789"])("accepts the number %s", (mobile) => {
    expect(validateBranchFormat(branch({ brn_mobile: mobile }))).toEqual([]);
  });

  it.each([
    ["98765", "10 to 15 digits"],
    ["1234567890123456", "10 to 15 digits"],
    ["98765abc43", "digits, spaces"],
    ["call me", "digits, spaces"],
    ["++91 9876543210", "digits, spaces"],
    ["+91 98765 43210 98765 4321", "at most 20"],
  ])("rejects the number %s", (mobile, why) => {
    const errors = validateBranchFormat(branch({ brn_mobile: mobile }));
    expect(errors).toHaveLength(1);
    expect(errors[0].field).toBe("brn_mobile");
    expect(errors[0].message).toContain(why);
  });

  it.each(["store@space.example", "a.b+c@mail.co.in"])("accepts the e-mail %s", (email) => {
    expect(validateBranchFormat(branch({ brn_email: email }))).toEqual([]);
  });

  it.each(["store", "store@", "@space.example", "a b@space.example", "a@b", "a@b.c", "one@x.com, two@x.com"])("rejects the e-mail %s", (email) => {
    const errors = validateBranchFormat(branch({ brn_email: email }));
    expect(errors).toHaveLength(1);
    expect(errors[0].field).toBe("brn_email");
  });

  it("rejects an e-mail longer than the column (100)", () => {
    const errors = validateBranchFormat(branch({ brn_email: `${"a".repeat(95)}@x.com` }));
    expect(errors[0].message).toContain("at most 100");
  });

  it("on a partial update checks only the fields that are present", () => {
    expect(validateBranchFormat({ brn_name: "New name" }, { partial: true })).toEqual([]);
    expect(validateBranchFormat({ brn_mobile: "12" }, { partial: true }).map((e) => e.field)).toEqual(["brn_mobile"]);
    expect(validateBranchFormat({ brn_email: "bad" }, { partial: true }).map((e) => e.field)).toEqual(["brn_email"]);
  });
});

describe("normalizeBranchRecord", () => {
  it("trims the number, collapses inner spaces and lower-cases the e-mail", () => {
    const row = normalizeBranchRecord({ brn_mobile: "  +91   98765  43210 ", brn_email: "  Store@Space.EXAMPLE " });
    expect(row).toEqual({ brn_mobile: "+91 98765 43210", brn_email: "store@space.example" });
  });

  it("leaves a payload without the contact fields alone", () => {
    expect(normalizeBranchRecord({ brn_name: "X" })).toEqual({ brn_name: "X" });
  });
});

describe("validateMasterCreate / validateMasterUpdate for BranchMaster", () => {
  it("create passes a branch with and without contact, and normalises it in place for the stored procedure", () => {
    expect(validateMasterCreate("BranchMaster", branch())).toEqual({ valid: true, errors: [] });
    const row = branch({ brn_mobile: " 98765 43210 ", brn_email: " A@B.CO " });
    expect(validateMasterCreate("BranchMaster", row).valid).toBe(true);
    expect(row.brn_mobile).toBe("98765 43210");
    expect(row.brn_email).toBe("a@b.co");
  });

  it("create still reports a missing required field, and names the row of an Excel import", () => {
    expect(validateMasterCreate("BranchMaster", branch({ brn_name: "" })).errors[0]).toContain("brn_name");
    const res = validateMasterCreate("BranchMaster", [branch(), branch({ brn_mobile: "12" })]);
    expect(res.valid).toBe(false);
    expect(res.errors).toEqual(["Row 2: Phone: must have 10 to 15 digits (it has 2)"]);
  });

  it("update rejects a bad contact (any spelling of the master name) and accepts a valid or cleared one", () => {
    expect(validateMasterUpdate("branchmaster", { brn_sno: 1, brn_email: "nope" })).toEqual({
      valid: false, errors: ["Email: must be a valid e-mail address like store@example.com"],
    });
    expect(validateMasterUpdate("BranchMaster", { brn_sno: 1, brn_mobile: "9876543210", brn_email: "a@b.co" }).valid).toBe(true);
    expect(validateMasterUpdate("BranchMaster", { brn_sno: 1, brn_mobile: "", brn_email: "" }).valid).toBe(true);
  });

  it("update does NOT start refusing blank address fields on an old branch row (only the company master does)", () => {
    const res = validateMasterUpdate("BranchMaster", { brn_sno: 1, brn_name: "X", add_city: "", add_state_code: "", brn_mobile: "9876543210" });
    expect(res).toEqual({ valid: true, errors: [] });
  });

  it("the company master still refuses to blank a required field on update", () => {
    const res = validateMasterUpdate("CompanyMaster", { com_sno: 1, com_name: "" });
    expect(res.valid).toBe(false);
    expect(res.errors[0]).toContain("Cannot be blank");
  });
});
