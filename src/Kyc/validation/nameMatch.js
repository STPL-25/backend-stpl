// KYC rule: the bank account holder's name must match the supplier's legal name
// or trade name (the company name — the PAN-registered name — is accepted too).
// Mirrors nt-frontend-stpl/src/Application/Kyc-Screen/bankNameMatch.ts — keep in step.

const NOISE = new Set(["PVT", "PRIVATE", "LTD", "LIMITED", "LLP", "LP", "INC", "THE", "AND", "CO", "COMPANY"]);

export const nameTokens = (value) =>
  String(value ?? "")
    .toUpperCase()
    .replace(/^\s*(M\/S\.?|MESSRS\.?|MS\.?)\s+/, "")
    .replace(/&/g, " AND ")
    .replace(/[^A-Z0-9]+/g, " ")
    .split(" ")
    .filter((t) => t && !NOISE.has(t));

export function namesMatch(a, b) {
  const ta = nameTokens(a);
  const tb = nameTokens(b);
  if (!ta.length || !tb.length) return false;
  const ca = ta.join("");
  const cb = tb.join("");
  if (ca === cb) return true;

  const [short, long] = ta.length <= tb.length ? [ta, tb] : [tb, ta];
  if (short.length >= 2 && short.every((t) => long.includes(t))) return true;

  const [cs, cl] = ca.length <= cb.length ? [ca, cb] : [cb, ca];
  return cs.length >= 15 && cl.startsWith(cs);
}

export const entityNameCandidates = (info) =>
  [info?.legal_name, info?.trade_name, info?.company_name]
    .map((v) => String(v ?? "").trim())
    .filter(Boolean);

/** Accounts (by position) whose holder name matches none of the legal / trade / company names. */
export function bankNameMismatches(banks, info) {
  const names = entityNameCandidates(info);
  const bad = [];
  (Array.isArray(banks) ? banks : []).forEach((b, i) => {
    const holder = String(b?.ac_holder_name ?? "").trim();
    if (!holder) return; // blank holder is already a missing-required-field error
    if (!names.some((n) => namesMatch(holder, n))) bad.push({ index: i, holder });
  });
  return { names, bad };
}
