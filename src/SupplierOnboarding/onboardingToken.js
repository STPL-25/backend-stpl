import crypto from "node:crypto";

/**
 * The token inside a supplier onboarding link (sql/164). Kept SHORT so the link can be shared on WhatsApp:
 *
 *   token = base64url( link_sno (4 bytes) | first 12 bytes of HMAC-SHA256(link_sno) )        = 22 characters
 *
 * It only proves "we made this link" and names the database row; the row is the source of truth (companies, expiry, spent,
 * cancelled). Changing any character fails the signature, so a supplier cannot walk to another link number.
 *
 * Links sent before this format carried an encrypted AES-256-GCM payload (version 1) - they are still opened.
 *
 * Keys: SUPPLIER_ONBOARDING_LINK_SECRET if set, otherwise the server's JWT_SECRET - either way run through HKDF with a label of its
 * own, so the raw secret is never used as a key here and a token can never be mistaken for anything else the server issues.
 * Changing the secret invalidates every link that is out there (suppliers get a new one from Resend).
 */
const VERSION = 1;
const AAD = Buffer.from("supplier-onboarding-link/v1");
const IV_BYTES = 12;
const TAG_BYTES = 16;
/** base64url of at least iv + tag + a few bytes of ciphertext; and a ceiling so a hostile caller cannot make us decrypt a megabyte. */
const TOKEN_RE = /^[A-Za-z0-9_-]{40,600}$/;
const SHORT_RE = /^[A-Za-z0-9_-]{22}$/;
const MAC_BYTES = 12;

export class OnboardingTokenError extends Error {
  constructor(message = "This link is not valid.") {
    super(message);
    this.name = "OnboardingTokenError";
  }
}

const cachedKeys = new Map();
function key(info = "aes-256-gcm key v1") {
  if (cachedKeys.has(info)) return cachedKeys.get(info);
  const secret = process.env.SUPPLIER_ONBOARDING_LINK_SECRET || process.env.JWT_SECRET;
  if (!secret) throw new Error("SUPPLIER_ONBOARDING_LINK_SECRET (or JWT_SECRET) must be set to make supplier onboarding links.");
  cachedKeys.set(info, Buffer.from(crypto.hkdfSync("sha256", secret, "supplier-onboarding-link", info, 32)));
  return cachedKeys.get(info);
}

/** Tests change the environment between runs. */
export function resetOnboardingKeyCache() {
  cachedKeys.clear();
}

const macOf = (id) => crypto.createHmac("sha256", key("short token mac v2")).update(id).digest().subarray(0, MAC_BYTES);

/** @returns {string} the URL-safe token */
export function sealOnboardingToken({ linkSno }) {
  if (!Number.isInteger(linkSno) || linkSno <= 0 || linkSno > 0xffffffff) throw new Error("sealOnboardingToken: link number is required");
  const id = Buffer.alloc(4);
  id.writeUInt32BE(linkSno);
  return Buffer.concat([id, macOf(id)]).toString("base64url");
}

function openShortToken(token) {
  const raw = Buffer.from(token, "base64url");
  const id = raw.subarray(0, 4);
  // re-encode: the last character has spare bits, so only the exact string we issued is accepted
  if (raw.toString("base64url") !== token || !crypto.timingSafeEqual(raw.subarray(4), macOf(id)) || id.readUInt32BE() === 0) {
    throw new OnboardingTokenError();
  }
  return { linkSno: id.readUInt32BE() };
}

/**
 * @returns {{ linkSno: number, companies?: number[], expiresAt?: Date }} companies / expiry only on old (long) tokens
 * @throws {OnboardingTokenError} when it is not a token we made (wrong shape, edited, made with another secret, unknown version)
 */
export function openOnboardingToken(token) {
  if (typeof token === "string" && SHORT_RE.test(token)) return openShortToken(token);
  if (typeof token !== "string" || !TOKEN_RE.test(token)) throw new OnboardingTokenError();
  const raw = Buffer.from(token, "base64url");
  if (raw.length < IV_BYTES + TAG_BYTES + 8) throw new OnboardingTokenError();
  try {
    const decipher = crypto.createDecipheriv("aes-256-gcm", key(), raw.subarray(0, IV_BYTES), { authTagLength: TAG_BYTES });
    decipher.setAAD(AAD);
    decipher.setAuthTag(raw.subarray(IV_BYTES, IV_BYTES + TAG_BYTES));
    const plain = Buffer.concat([decipher.update(raw.subarray(IV_BYTES + TAG_BYTES)), decipher.final()]).toString("utf8");
    const p = JSON.parse(plain);
    if (p?.v !== VERSION || !Number.isInteger(p.l) || p.l <= 0 || !Array.isArray(p.c) || !p.c.every(Number.isInteger) || !Number.isFinite(p.x)) {
      throw new OnboardingTokenError();
    }
    return { linkSno: p.l, companies: p.c, expiresAt: new Date(p.x * 1000) };
  } catch (error) {
    if (error instanceof OnboardingTokenError) throw error;
    // "key not configured" is a server fault, not a bad link - let it through as such
    if (/must be set/.test(error?.message ?? "")) throw error;
    throw new OnboardingTokenError();
  }
}
