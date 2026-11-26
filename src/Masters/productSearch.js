// Keyword search over the product option list (no database access in this file).
//
// Why: request forms used to download EVERY product (getRequiredMasterForOptions → ProductMaster) and filter in
// the browser, which gets slower with every product created because all departments are offered all products.
// The forms now send the keyword to POST /api/common_master/searchProductOptions and get back at most `limit`
// matching products. CommonMasterRepo.searchProductOptions feeds this function the cached option list.

export const PRODUCT_SEARCH_DEFAULT_LIMIT = 50;
export const PRODUCT_SEARCH_MAX_LIMIT = 100;
export const PRODUCT_SEARCH_MAX_IDS = 200;
const MAX_QUERY_LENGTH = 100;

const norm = (s) => String(s ?? "").toLowerCase();

/** Clamp the caller's limit into 1..PRODUCT_SEARCH_MAX_LIMIT (default 50). */
export function normalizeLimit(limit) {
  const n = Math.floor(Number(limit));
  if (!Number.isFinite(n) || n < 1) return PRODUCT_SEARCH_DEFAULT_LIMIT;
  return Math.min(n, PRODUCT_SEARCH_MAX_LIMIT);
}

/**
 * options: [{ label, value, prod_code, ... }] (the ProductMaster option shape).
 *  - ids (non-empty): return exactly those products — used to show the label of an already-chosen product.
 *  - q: every whitespace-separated word must appear in the product name or code (any order, case-insensitive).
 *    Ranking: name/code starts with the text > a word starts with it > anywhere; ties keep master-data order.
 *  - empty q: the first `limit` products.
 * Returns { items, total } where total is the number of matches before the limit was applied.
 */
export function searchProductOptions(options, { q, limit, ids } = {}) {
  const list = Array.isArray(options) ? options : [];

  if (Array.isArray(ids) && ids.length > 0) {
    const wanted = new Set(ids.slice(0, PRODUCT_SEARCH_MAX_IDS).map(String));
    const items = list.filter((o) => wanted.has(String(o.value)));
    return { items, total: items.length };
  }

  const max = normalizeLimit(limit);
  const text = norm(typeof q === "string" ? q : "").trim().slice(0, MAX_QUERY_LENGTH);
  if (!text) return { items: list.slice(0, max), total: list.length };

  const tokens = text.split(/\s+/);
  const scored = [];
  for (let idx = 0; idx < list.length; idx++) {
    const o = list[idx];
    const label = norm(o.label);
    const code = norm(o.prod_code);
    const haystack = `${label} ${code}`;
    if (!tokens.every((t) => haystack.includes(t))) continue;

    let rank = 2;
    if (label.startsWith(text) || (code && code.startsWith(text))) rank = 0;
    else if (tokens.every((t) => label.startsWith(t) || label.includes(` ${t}`) || code.startsWith(t))) rank = 1;
    scored.push({ o, rank, idx });
  }
  scored.sort((a, b) => a.rank - b.rank || a.idx - b.idx);
  return { items: scored.slice(0, max).map((s) => s.o), total: scored.length };
}
