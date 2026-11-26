import {
  searchProductOptions,
  normalizeLimit,
  PRODUCT_SEARCH_DEFAULT_LIMIT,
  PRODUCT_SEARCH_MAX_LIMIT,
} from "../src/Masters/productSearch.js";

const p = (value, label, prod_code = "") => ({ value, label, prod_code, uom_sno: 1, uom_name: "Nos" });

const products = [
  p(1, "Steel Pipe 2in", "CAN-001"),
  p(2, "Pipe, Steel 4in", "CAN-002"),
  p(3, "Pipe Wrench", "ELE-001"),
  p(4, "A4 Paper", "STA-001"),
  p(5, "Spare Pipe Clamp", "ELE-002"),
];

const values = (r) => r.items.map((o) => o.value);

describe("searchProductOptions", () => {
  test("no keyword returns the first `limit` products and the full total", () => {
    const r = searchProductOptions(products, { q: "", limit: 3 });
    expect(values(r)).toEqual([1, 2, 3]);
    expect(r.total).toBe(5);
  });

  test("missing / non-string keyword behaves like an empty keyword", () => {
    expect(searchProductOptions(products, {}).total).toBe(5);
    expect(searchProductOptions(products, { q: 123 }).total).toBe(5);
    expect(searchProductOptions(products).total).toBe(5);
  });

  test("every typed word must match, any order, case-insensitive", () => {
    expect(values(searchProductOptions(products, { q: "STEEL pipe" })).sort()).toEqual([1, 2]);
  });

  test("ranks name-prefix matches first, then word-start, then anywhere", () => {
    expect(values(searchProductOptions(products, { q: "pipe" }))).toEqual([2, 3, 1, 5]);
  });

  test("also matches the product code", () => {
    expect(values(searchProductOptions(products, { q: "ele-00" }))).toEqual([3, 5]);
    expect(values(searchProductOptions(products, { q: "pipe ele" })).sort()).toEqual([3, 5]);
  });

  test("returns nothing when nothing matches", () => {
    expect(searchProductOptions(products, { q: "zzz" })).toEqual({ items: [], total: 0 });
  });

  test("caps the result to the limit but still reports how many matched", () => {
    const many = Array.from({ length: 5000 }, (_, i) => p(i + 1, `Item ${i + 1}`));
    const r = searchProductOptions(many, { q: "item" });
    expect(r.items).toHaveLength(PRODUCT_SEARCH_DEFAULT_LIMIT);
    expect(r.total).toBe(5000);
    expect(searchProductOptions(many, { q: "item", limit: 100000 }).items).toHaveLength(PRODUCT_SEARCH_MAX_LIMIT);
  });

  test("a specific keyword narrows a long list to the right product", () => {
    const many = Array.from({ length: 5000 }, (_, i) => p(i + 1, `Item ${i + 1}`));
    expect(values(searchProductOptions(many, { q: "item 4999" }))).toEqual([4999]);
  });

  test("ids returns exactly those products (used to label an already-chosen product)", () => {
    const r = searchProductOptions(products, { ids: [4, "2", 99] });
    expect(values(r).sort()).toEqual([2, 4]);
    expect(r.total).toBe(2);
  });

  test("ids wins over a keyword", () => {
    expect(values(searchProductOptions(products, { q: "pipe", ids: [4] }))).toEqual([4]);
  });

  test("tolerates products with missing name or code", () => {
    const r = searchProductOptions([{ value: 1 }, p(2, "Bolt")], { q: "bolt" });
    expect(values(r)).toEqual([2]);
  });

  test("searching 5000 products is fast", () => {
    const many = Array.from({ length: 5000 }, (_, i) => p(i + 1, `Product number ${i + 1} bolt`, `C-${i}`));
    const t = performance.now();
    searchProductOptions(many, { q: "prod 12 bolt" });
    expect(performance.now() - t).toBeLessThan(100);
  });
});

describe("normalizeLimit", () => {
  test("defaults and clamps", () => {
    expect(normalizeLimit(undefined)).toBe(PRODUCT_SEARCH_DEFAULT_LIMIT);
    expect(normalizeLimit("abc")).toBe(PRODUCT_SEARCH_DEFAULT_LIMIT);
    expect(normalizeLimit(0)).toBe(PRODUCT_SEARCH_DEFAULT_LIMIT);
    expect(normalizeLimit(-5)).toBe(PRODUCT_SEARCH_DEFAULT_LIMIT);
    expect(normalizeLimit(10)).toBe(10);
    expect(normalizeLimit("25")).toBe(25);
    expect(normalizeLimit(9999)).toBe(PRODUCT_SEARCH_MAX_LIMIT);
  });
});
