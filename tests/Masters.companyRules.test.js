import {
  gstinCheckChar,
  isValidGstinChecksum,
  isValidGstStateCode,
  validateCompanyFormat,
  normalizeCompanyRecord,
  findCompanyConflicts,
} from "../src/Masters/validation/companyRules.js";
import { validateMasterCreate, validateMasterUpdate, canonicalMasterName } from "../src/Masters/validation/masterValidation.js";

// A complete, valid company (values of the same shape as the live rows).
const valid = () => ({
  com_name: "Space Textiles Private Limited",
  com_prefix: "STPL",
  add_pan: "AAKCS0757M",
  is_gst_applicable: "Y",
  add_gst: "33AAKCS0757M1Z0",
  add_tan: "CHES12345A",
  add_cin: "U17111TZ2006PTC012949",
  add_door_no: "12",
  add_street: "Cross Cut Road",
  add_city: "Coimbatore",
  add_state: "Tamil Nadu",
  add_state_code: "33",
  add_pin_code: "641012",
  add_reg_door_no: "12",
  add_reg_street: "Cross Cut Road",
  add_reg_city: "Coimbatore",
  add_reg_state: "Tamil Nadu",
  add_reg_pincode: "641012",
});

const messages = (row, opts) => validateCompanyFormat(row, opts).map((e) => e.message);

describe("GSTIN checksum", () => {
  it.each(["33AAKCS0757M1Z0", "33AABCG8863D1ZP", "33AAKFK9153A1ZJ", "27AAACR5055K1Z7"])("accepts real GSTIN %s", (g) => {
    expect(isValidGstinChecksum(g)).toBe(true);
  });
  it("rejects a GSTIN with one character changed", () => {
    expect(isValidGstinChecksum("33AAKCS0757M1Z1")).toBe(false);
    expect(gstinCheckChar("33AAKCS0757M1Z")).toBe("0");
  });
});

describe("GST state codes", () => {
  it.each([1, 33, 38, 97, 99, "09"])("%s is valid", (c) => expect(isValidGstStateCode(c)).toBe(true));
  it.each([0, 39, 50, 98, "ab", "", null])("%s is not valid", (c) => expect(isValidGstStateCode(c)).toBe(false));
});

describe("validateCompanyFormat", () => {
  it("accepts a fully valid company", () => {
    expect(messages(valid())).toEqual([]);
  });

  it("checks PAN format and holder type", () => {
    expect(messages({ ...valid(), add_pan: "AAKCS0757" })).toEqual([expect.stringMatching(/PAN: must be 10 characters/)]);
    expect(messages({ ...valid(), add_pan: "AAKXS0757M", add_gst: "" })).toEqual([expect.stringMatching(/4th character "X"/)]);
  });

  it("checks GSTIN format, state, checksum and that it belongs to the PAN", () => {
    expect(messages({ ...valid(), add_gst: "33AAKCS0757M1" })).toEqual([expect.stringMatching(/15 characters/)]);
    expect(messages({ ...valid(), add_gst: "33AAKCS0757M1Z1" })).toEqual([expect.stringMatching(/check character/)]);
    // checksum-correct GSTIN of a different PAN
    expect(messages({ ...valid(), add_gst: "33AABCG8863D1ZP" })).toEqual([expect.stringMatching(/belongs to PAN AABCG8863D, not AAKCS0757M/)]);
  });

  it("rejects a GST number when GST is not applicable", () => {
    expect(messages({ ...valid(), is_gst_applicable: "N" })).toEqual([expect.stringMatching(/must be blank when GST is not applicable/)]);
  });

  it("checks TAN and CIN", () => {
    expect(messages({ ...valid(), add_tan: "12345667" })).toEqual([expect.stringMatching(/TAN: must be 10 characters/)]);
    expect(messages({ ...valid(), add_cin: "U00095KA1980PTC00389" })).toEqual([expect.stringMatching(/CIN: must be 21 characters/)]);
    expect(messages({ ...valid(), add_tan: "", add_cin: "" })).toEqual([]);
  });

  it("checks pincodes and the state code", () => {
    expect(messages({ ...valid(), add_pin_code: "041012" })).toEqual([expect.stringMatching(/Pincode: must be a 6-digit/)]);
    expect(messages({ ...valid(), add_reg_pincode: 33 })).toEqual([expect.stringMatching(/Reg Pincode/)]);
    expect(messages({ ...valid(), add_state_code: "60" })).toEqual([expect.stringMatching(/State Code/)]);
  });

  it("enforces the real column widths (50 chars) instead of failing inside the insert", () => {
    const long = "x".repeat(51);
    expect(messages({ ...valid(), add_street: long, add_reg_door_no: long, com_name: long })).toEqual(
      expect.arrayContaining([
        expect.stringMatching(/Company Name: must be at most 50/),
        expect.stringMatching(/Street: must be at most 50/),
        expect.stringMatching(/Reg Door No: must be at most 50/),
      ])
    );
    expect(messages({ ...valid(), com_prefix: "ABCDEF" })).toEqual([expect.stringMatching(/Prefix: must be at most 5/)]);
  });

  it("partial mode only checks the fields that are present", () => {
    expect(messages({ add_pin_code: "12" }, { partial: true })).toEqual([expect.stringMatching(/Pincode/)]);
    expect(messages({ com_name: "Only A Name" }, { partial: true })).toEqual([]);
  });
});

describe("normalizeCompanyRecord", () => {
  it("trims, upper-cases identifiers and removes stray spaces (legacy rows have ' U00095KA1980PTC00389')", () => {
    const row = normalizeCompanyRecord({
      com_name: "  Garsons   (P) Ltd ", com_prefix: "gpl", add_pan: " aabcg8863d ", add_gst: "33aabcg8863d1zp", add_cin: " u00095ka1980ptc003891", is_gst_applicable: "y",
    });
    expect(row).toMatchObject({ com_name: "Garsons (P) Ltd", com_prefix: "GPL", add_pan: "AABCG8863D", add_gst: "33AABCG8863D1ZP", add_cin: "U00095KA1980PTC003891", is_gst_applicable: "Y" });
  });
});

describe("findCompanyConflicts", () => {
  const existing = [
    { com_sno: 1, com_name: "Space Textiles Private Limited", com_prefix: "STPL", add_gst: "33AAKCS0757M1Z0" },
    { com_sno: 2, com_name: "Garsons (P) Ltd", com_prefix: "GPL", add_gst: "33AABCG8863D1ZP" },
  ];
  it("finds a duplicate GSTIN, name and prefix (case/space-insensitive)", () => {
    const found = findCompanyConflicts({ com_name: "space  textiles private limited", com_prefix: "stpl", add_gst: "33AAKCS0757M1Z0" }, existing);
    expect(found.map((e) => e.field).sort()).toEqual(["add_gst", "com_name", "com_prefix"]);
  });
  it("does not clash a company with itself", () => {
    expect(findCompanyConflicts({ com_name: "Garsons (P) Ltd", com_prefix: "GPL", add_gst: "33AABCG8863D1ZP" }, existing, 2)).toEqual([]);
  });
  it("ignores blank GST / prefix", () => {
    expect(findCompanyConflicts({ com_name: "New Co", com_prefix: "", add_gst: "" }, existing)).toEqual([]);
  });
});

describe("validateMasterCreate / validateMasterUpdate for CompanyMaster", () => {
  it("create: passes a valid company and normalises it in place", () => {
    const row = { ...valid(), add_pan: "aakcs0757m", add_gst: "33aakcs0757m1z0" };
    expect(validateMasterCreate("CompanyMaster", row)).toEqual({ valid: true, errors: [] });
    expect(row.add_pan).toBe("AAKCS0757M");
    expect(row.add_gst).toBe("33AAKCS0757M1Z0");
  });

  it("create: reports missing fields and bad formats together, with a row number for an import", () => {
    const res = validateMasterCreate("CompanyMaster", [valid(), { ...valid(), add_pan: "BAD", add_reg_city: "" }]);
    expect(res.valid).toBe(false);
    expect(res.errors.join(" | ")).toMatch(/Row 2: missing add_reg_city/);
    expect(res.errors.join(" | ")).toMatch(/Row 2: PAN: must be 10 characters/);
  });

  it("create: GST/TAN/CIN stay optional when GST is not applicable", () => {
    const row = { ...valid(), is_gst_applicable: "N", add_gst: "", add_tan: "", add_cin: "" };
    expect(validateMasterCreate("CompanyMaster", row).valid).toBe(true);
  });

  it("update: a full record is checked", () => {
    const res = validateMasterUpdate("CompanyMaster", { ...valid(), add_tan: "12345667" });
    expect(res.valid).toBe(false);
    expect(res.errors[0]).toMatch(/TAN: must be 10 characters/);
  });

  it("update: a required field cannot be blanked, but an absent one is left alone", () => {
    expect(validateMasterUpdate("CompanyMaster", { com_prefix: "NEW" }).valid).toBe(true);
    const res = validateMasterUpdate("CompanyMaster", { add_reg_city: " " });
    expect(res.valid).toBe(false);
    expect(res.errors[0]).toMatch(/Cannot be blank: add_reg_city/);
  });

  it("update: the master name is matched case-insensitively, like the update route", () => {
    expect(canonicalMasterName("companymaster")).toBe("CompanyMaster");
    expect(validateMasterUpdate("companymaster", { add_pan: "BAD" }).valid).toBe(false);
  });

  it("other masters are untouched by the new update check", () => {
    expect(validateMasterUpdate("UomMaster", { uom_name: "" })).toEqual({ valid: true, errors: [] });
  });
});
