import {
  normalizeHsnSearchParams,
  hsnRowsToResult,
  HSN_SEARCH_DEFAULT_LIMIT,
  HSN_SEARCH_MAX_LIMIT,
  HSN_SEARCH_MAX_QUERY_LENGTH,
} from "../src/Masters/hsnSearch.js";
import { validateMasterCreate } from "../src/Masters/validation/masterValidation.js";

describe("normalizeHsnSearchParams", () => {
  test("trims and single-spaces the keyword", () => {
    expect(normalizeHsnSearchParams({ q: "  electric   motor \n", limit: 10 })).toEqual({ q: "electric motor", limit: 10 });
  });

  test("a missing or non-string keyword becomes an empty keyword", () => {
    expect(normalizeHsnSearchParams({}).q).toBe("");
    expect(normalizeHsnSearchParams().q).toBe("");
    expect(normalizeHsnSearchParams({ q: 8501 }).q).toBe("");
    expect(normalizeHsnSearchParams({ q: { $ne: "" } }).q).toBe("");
  });

  test("the keyword is cut to the maximum length", () => {
    expect(normalizeHsnSearchParams({ q: "a".repeat(500) }).q).toHaveLength(HSN_SEARCH_MAX_QUERY_LENGTH);
  });

  test("limit defaults to 50 and is clamped into 1..100", () => {
    expect(normalizeHsnSearchParams({}).limit).toBe(HSN_SEARCH_DEFAULT_LIMIT);
    expect(normalizeHsnSearchParams({ limit: "abc" }).limit).toBe(HSN_SEARCH_DEFAULT_LIMIT);
    expect(normalizeHsnSearchParams({ limit: 0 }).limit).toBe(HSN_SEARCH_DEFAULT_LIMIT);
    expect(normalizeHsnSearchParams({ limit: -3 }).limit).toBe(HSN_SEARCH_DEFAULT_LIMIT);
    expect(normalizeHsnSearchParams({ limit: 7.9 }).limit).toBe(7);
    expect(normalizeHsnSearchParams({ limit: 100000 }).limit).toBe(HSN_SEARCH_MAX_LIMIT);
  });
});

describe("hsnRowsToResult", () => {
  const row = (code, extra = {}) => ({
    hsn_code: code,
    hsn_description: `Desc ${code}`,
    gst_rate: 18,
    rate_basis: "Notified",
    hsn_level: code.length,
    hsn_label: `${code} - Desc ${code}  [18%]`,
    total_count: 34,
    ...extra,
  });

  test("the option value is the HSN code and the label is the master's hsn_label", () => {
    const r = hsnRowsToResult([row("8501"), row("85011011")]);
    expect(r.items.map((o) => o.value)).toEqual(["8501", "85011011"]);
    expect(r.items[0]).toEqual({
      label: "8501 - Desc 8501  [18%]",
      value: "8501",
      hsn_code: "8501",
      hsn_description: "Desc 8501",
      gst_rate: 18,
      rate_basis: "Notified",
    });
  });

  test("total comes from total_count (matches before the limit), never below the rows returned", () => {
    expect(hsnRowsToResult([row("8501"), row("8502")]).total).toBe(34);
    expect(hsnRowsToResult([row("8501", { total_count: 1 }), row("8502", { total_count: 1 })]).total).toBe(2);
    expect(hsnRowsToResult([row("8501", { total_count: null })]).total).toBe(1);
  });

  test("no rows, or something that is not a list, is an empty result", () => {
    expect(hsnRowsToResult([])).toEqual({ items: [], total: 0 });
    expect(hsnRowsToResult(undefined)).toEqual({ items: [], total: 0 });
    expect(hsnRowsToResult(null)).toEqual({ items: [], total: 0 });
  });

  test("a row without a label still gets a readable one, and a null rate stays null (outside GST / chapter)", () => {
    const r = hsnRowsToResult([{ hsn_code: "2203", hsn_description: "BEER", gst_rate: null, rate_basis: "State excise" }]);
    expect(r.items[0].label).toBe("2203 - BEER");
    expect(r.items[0].gst_rate).toBeNull();
  });
});

describe("HsnMaster create validation", () => {
  test("hsn_code and hsn_description are required", () => {
    const r = validateMasterCreate("HsnMaster", { gst_rate: 5 });
    expect(r.valid).toBe(false);
    expect(r.errors.join(" ")).toMatch(/hsn_code/);
    expect(r.errors.join(" ")).toMatch(/hsn_description/);
  });

  test("a complete row passes (the rest is enforced by the stored procedure)", () => {
    expect(validateMasterCreate("HsnMaster", { hsn_code: "8501", hsn_description: "Electric motors" }).valid).toBe(true);
  });
});
