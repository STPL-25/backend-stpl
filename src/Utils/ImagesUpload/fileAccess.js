/**
 * Who may download a protected /dwl file (purchase order PDFs carry the supplier's bank details):
 *   - a logged-in staff user or supplier (?token=..., as the frontend already sends it), or
 *   - a signed, expiring link (?exp=...&sig=...) for receivers with no login, e.g. the WhatsApp document.
 */
import crypto from 'crypto';
import { posix } from 'path';
import jwt from 'jsonwebtoken';

const PROTECTED_DIRS = ['NON_TRADE_DATAS/PO_DATAS'];

// Judged on the path as the FTP server will resolve it (it ignores case, and %2F, ".." or "\\" in the URL must not
// slip a protected file past the check).
export function isProtectedPath(path) {
  const resolved = posix.normalize(path.replace(/\\/g, '/').replace(/\/{2,}/g, '/')).toLowerCase();
  return PROTECTED_DIRS.some((dir) => resolved.startsWith(`/${dir.toLowerCase()}/`));
}

const sign = (path, exp) =>
  crypto.createHmac('sha256', process.env.JWT_SECRET).update(`dwl:${path}:${exp}`).digest('hex');

/** `url` with an expiring signature, for a receiver that cannot log in. */
export function signFileUrl(url, days = 7) {
  if (!url || !url.includes('/dwl/')) return url;
  const path = url.slice(url.indexOf('/dwl/')).split('?')[0];
  const exp = Math.floor(Date.now() / 1000) + days * 86400;
  return `${url.split('?')[0]}?exp=${exp}&sig=${sign(path, exp)}`;
}

export function hasValidSignature(path, exp, sig) {
  if (!exp || !sig || Number(exp) * 1000 < Date.now()) return false;
  const expected = Buffer.from(sign(path, Number(exp)));
  const given = Buffer.from(String(sig));
  return given.length === expected.length && crypto.timingSafeEqual(given, expected);
}

/** The supplier portal's token is a plain JWT, base64 wrapped by the same helper the staff screens use. */
export function isSupplierToken(tokenParam) {
  if (!tokenParam) return false;
  try {
    const payload = jwt.verify(String(tokenParam), process.env.JWT_SECRET, { algorithms: ['HS256'] });
    return Boolean(payload?.supplier);
  } catch {
    return false;
  }
}
