import crypto from "node:crypto";

/**
 * The private "set up your access" link sent on WhatsApp in place of a temporary password.
 *
 * No table: the token is `<payload>.<signature>`, and the signature covers the account's CURRENT password hash. Saving a new
 * password changes that hash, so the link stops working the moment it is used (and also when staff reset the login).
 */
export const KINDS = Object.freeze({ supplier: "s", nonstaff: "n" });
export const VALID_DAYS = Number(process.env.SETUP_LINK_VALID_DAYS) || 7;

const secret = () => {
  const value = process.env.SETUP_LINK_SECRET || process.env.JWT_SECRET;
  if (!value) throw new Error("JWT_SECRET is not set.");
  return value;
};

const sign = (payload, passwordHash) =>
  crypto.createHmac("sha256", secret()).update(`set-access|${payload}|${passwordHash}`).digest("base64url");

export function makeToken({ kind, id, passwordHash, expiresAt }) {
  const payload = Buffer.from(JSON.stringify({ k: KINDS[kind], i: String(id), e: Math.floor(expiresAt.getTime() / 1000) })).toString("base64url");
  return `${payload}.${sign(payload, passwordHash)}`;
}

/** What the token says, NOT yet trusted: the signature can only be checked once the account has been read. Null when unreadable. */
export function readToken(token) {
  if (typeof token !== "string" || token.length > 400) return null;
  const [payload, signature, extra] = token.split(".");
  if (!payload || !signature || extra !== undefined) return null;
  try {
    const { k, i, e } = JSON.parse(Buffer.from(payload, "base64url").toString("utf8"));
    const kind = Object.keys(KINDS).find((name) => KINDS[name] === k);
    if (!kind || typeof i !== "string" || !i || !Number.isInteger(e)) return null;
    return { kind, id: i, expiresAt: new Date(e * 1000), payload, signature };
  } catch {
    return null;
  }
}

export function signatureMatches(parsed, passwordHash) {
  const expected = Buffer.from(sign(parsed.payload, passwordHash));
  const given = Buffer.from(parsed.signature);
  return expected.length === given.length && crypto.timingSafeEqual(expected, given);
}

/** The link lives on the same website as the portal. The token sits after # so it is never sent to a server or written to a log. */
export function setupLink({ kind, id, passwordHash, portalUrl, now = new Date() }) {
  const expiresAt = new Date(now.getTime() + VALID_DAYS * 864e5);
  let origin = "http://localhost:5173";
  try {
    origin = new URL(portalUrl).origin;
  } catch {
    /* a portal URL that is not a URL: keep the local default */
  }
  return { link: `${origin}/set_access#t=${makeToken({ kind, id, passwordHash, expiresAt })}`, expiresAt };
}
