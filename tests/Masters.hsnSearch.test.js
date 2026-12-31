import {
  normalizeHsnSearchParams,
  hsnRowsToResult,
  buildHsnIndex,
  searchHsnIndex,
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

describe("searchHsnIndex", () => {
  const rec = (hsn_code, hsn_description, gst_rate = 18, rate_basis = "Notified") => ({ hsn_code, hsn_description, gst_rate, rate_basis });
  const index = buildHsnIndex([
    rec("48", "PAPER AND PAPERBOARD"),
    rec("4820", "Registers and diaries of paper"),
    rec("4802", "Uncoated PAPER for writing", 12),
    rec("8441", "Machines for cutting paperboard", 0),
    rec("4901", "Newspapers", null, "State excise"),
    rec("9608", "Paper-mate pens", null, null),
  ]);
  const codes = (q, limit = 50) => searchHsnIndex(index, { q, limit }).map((r) => r.hsn_code);

  test("chapters are left out, and an empty keyword lists by code", () => {
    expect(codes("")).toEqual(["4802", "4820", "4901", "8441", "9608"]);
  });

  test("description start, then word start, then anywhere", () => {
    expect(codes("paper")).toEqual(["9608", "4802", "4820", "8441", "4901"]);
  });

  test("the exact code comes first, then codes starting with it", () => {
    expect(codes("48")).toEqual(["4802", "4820"]);
    expect(codes("4820")).toEqual(["4820"]);
  });

  test("every word must match, in any order", () => {
    expect(codes("writing paper")).toEqual(["4802"]);
    expect(codes("paper zebra")).toEqual([]);
  });

  test("the limit cuts the rows but total_count counts every match", () => {
    const rows = searchHsnIndex(index, { q: "paper", limit: 2 });
    expect(rows).toHaveLength(2);
    expect(rows[0].total_count).toBe(5);
  });

  test("superscript digits are found by plain digits, as in the database", () => {
    const tanks = buildHsnIndex([rec("8419", "Tanks over 20 M³")]);
    expect(searchHsnIndex(tanks, { q: "m3", limit: 5 })).toHaveLength(1);
    expect(searchHsnIndex(tanks, { q: "M³", limit: 5 })).toHaveLength(1);
  });

  test("labels match the hsn_label column", () => {
    const label = (code) => searchHsnIndex(index, { q: code, limit: 1 })[0].hsn_label;
    expect(label("4802")).toBe("4802 - Uncoated PAPER for writing  [12%]");
    expect(label("8441")).toBe("8441 - Machines for cutting paperboard  [Exempt]");
    expect(label("4901")).toBe("4901 - Newspapers  [Outside GST]");
    expect(label("9608")).toBe("9608 - Paper-mate pens");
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
