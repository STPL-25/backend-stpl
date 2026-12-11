// Shaping of the HSN picker's search (no database access in this file).
//
// The Product form's HSN field searches the HSN master by description or code. The matching and ordering happen in
// sp_nt_SearchHsnOptions (sql/168); CommonMasterRepo.searchHsnOptions cleans the request with normalizeHsnSearchParams,
// runs the procedure and turns its rows into picker options with hsnRowsToResult.

export const HSN_SEARCH_DEFAULT_LIMIT = 50;
export const HSN_SEARCH_MAX_LIMIT = 100;
export const HSN_SEARCH_MAX_QUERY_LENGTH = 100;

/** { q, limit } -> { q: trimmed single-spaced text (max 100 chars, "" if not a string), limit: 1..100, default 50 }. */
export function normalizeHsnSearchParams({ q, limit } = {}) {
  const n = Math.floor(Number(limit));
  const safeLimit = !Number.isFinite(n) || n < 1 ? HSN_SEARCH_DEFAULT_LIMIT : Math.min(n, HSN_SEARCH_MAX_LIMIT);
  const text = typeof q === "string" ? q.replace(/\s+/g, " ").trim().slice(0, HSN_SEARCH_MAX_QUERY_LENGTH) : "";
  return { q: text, limit: safeLimit };
}

/**
 * Rows of sp_nt_SearchHsnOptions -> { items, total }.
 * The option value is the HSN CODE (what product_master.prod_hsn_code stores); label is the master's hsn_label
 * ("8501 - ELECTRIC MOTORS ...  [18%]"). total is the number of matches before the limit (every row repeats it).
 */
export function hsnRowsToResult(rows) {
  const list = Array.isArray(rows) ? rows : [];
  const items = list.map((r) => ({
    label: String(r.hsn_label ?? `${r.hsn_code} - ${r.hsn_description ?? ""}`),
    value: String(r.hsn_code),
    hsn_code: String(r.hsn_code),
    hsn_description: r.hsn_description ?? null,
    gst_rate: r.gst_rate ?? null,
    rate_basis: r.rate_basis ?? null,
  }));
  const total = list.length > 0 ? Math.max(Number(list[0].total_count) || 0, items.length) : 0;
  return { items, total };
}
