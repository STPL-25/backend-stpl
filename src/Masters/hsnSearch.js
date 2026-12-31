// Shaping of the HSN picker's search (no database access in this file).
//
// The Product form's HSN field searches the HSN master by description or code. CommonMasterRepo.searchHsnOptions cleans
// the request with normalizeHsnSearchParams, matches it against its cached copy of the master (buildHsnIndex +
// searchHsnIndex) and turns the matched rows into picker options with hsnRowsToResult.
// The matching and ordering are the same as sp_nt_SearchHsnOptions (sql/168): change them together.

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

/** "5206 - COTTON YARN  [5%]", the same text as the computed column hsn_master.hsn_label. */
function hsnLabel({ hsn_code, hsn_description, gst_rate, rate_basis }) {
  let suffix = "";
  if (gst_rate !== null && gst_rate !== undefined) suffix = Number(gst_rate) === 0 ? "  [Exempt]" : `  [${Number(gst_rate)}%]`;
  else if (rate_basis === "State excise") suffix = "  [Outside GST]";
  return `${hsn_code} - ${hsn_description ?? ""}${suffix}`;
}

// Case-insensitive, and ¹ ² ³ count as 1 2 3 as they do in the database's collation ("M³" is found by "m3").
const fold = (s) => s.toLowerCase().replace(/[¹²³]/g, (c) => (c === "¹" ? "1" : c === "²" ? "2" : "3"));

/**
 * Active rows of sp_nt_GetHsnRecords -> what searchHsnIndex reads. Chapters (2 digits) are not offered by the picker;
 * the label and the lower-case description are worked out once here instead of on every search.
 */
export function buildHsnIndex(rows) {
  return (Array.isArray(rows) ? rows : [])
    .filter((r) => String(r.hsn_code).length >= 4)
    .map((r) => ({
      row: { ...r, hsn_label: hsnLabel(r) },
      code: String(r.hsn_code),
      desc: fold(String(r.hsn_description ?? "")),
    }))
    .sort((a, b) => (a.code < b.code ? -1 : a.code > b.code ? 1 : 0));
}

/**
 * Every word of q must be in the description or start the code (any order, case-insensitive). Ranking: the code itself,
 * code starts with q, description starts with q, every word starts a word of the description, the rest; then by code.
 * q and limit come from normalizeHsnSearchParams. Returns at most `limit` rows, each carrying total_count.
 */
export function searchHsnIndex(index, { q, limit }) {
  const text = fold(q);
  const tokens = text.split(" ").filter(Boolean);
  const ranked = [[], [], [], [], []];
  let total = 0;
  for (const { row, code, desc } of index) {
    if (!tokens.every((t) => desc.includes(t) || code.startsWith(t))) continue;
    let rank = 4;
    if (text) {
      if (code === text) rank = 0;
      else if (code.startsWith(text)) rank = 1;
      else if (desc.startsWith(text)) rank = 2;
      else if (tokens.every((t) => desc.startsWith(t) || desc.includes(` ${t}`))) rank = 3;
    }
    total++;
    if (ranked[rank].length < limit) ranked[rank].push(row);
  }
  return ranked.flat().slice(0, limit).map((r) => ({ ...r, total_count: total }));
}

/**
 * Rows of searchHsnIndex -> { items, total }.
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
