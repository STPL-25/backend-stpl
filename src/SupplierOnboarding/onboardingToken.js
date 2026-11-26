import crypto from "node:crypto";

/**
 * The token inside a supplier onboarding link (sql/164) - the companies the supplier is being invited for, ENCRYPTED, so the
 * address shows neither company ids nor a guessable number, and cannot be edited by the supplier.
 *
 *   token = base64url( iv(12) | auth-tag(16) | AES-256-GCM( {"v":1,"l":link_sno,"c":[com_sno,...],"x":expires-epoch-seconds} ) )
 *
 * AES-GCM is authenticated: any changed character (a different company, a longer expiry, another link number) fails to decrypt.
 * The database row stays the source of truth (spent / cancelled / expired / companies): the token only proves "we made this" and
 * names the row. Opening it checks both.
 *
 * Key: SUPPLIER_ONBOARDING_LINK_SECRET if set, otherwise the server's JWT_SECRET - either way run through HKDF with a label of its
 * own, so the raw secret is never used as a key here and a token can never be mistaken for anything else the server issues.
 * Changing the secret invalidates every link that is out there (suppliers get a new one from Resend).
 */
const VERSION = 1;
const AAD = Buffer.from("supplier-onboarding-link/v1");
const IV_BYTES = 12;
const TAG_BYTES = 16;
/** base64url of at least iv + tag + a few bytes of ciphertext; and a ceiling so a hostile caller cannot make us decrypt a megabyte. */
const TOKEN_RE = /^[A-Za-z0-9_-]{40,600}$/;

export class OnboardingTokenError extends Error {
  constructor(message = "This link is not valid.") {
    super(message);
    this.name = "OnboardingTokenError";
  }
}

let cachedKey;
function key() {
  if (cachedKey) return cachedKey;
  const secret = process.env.SUPPLIER_ONBOARDING_LINK_SECRET || process.env.JWT_SECRET;
  if (!secret) throw new Error("SUPPLIER_ONBOARDING_LINK_SECRET (or JWT_SECRET) must be set to make supplier onboarding links.");
  cachedKey = Buffer.from(crypto.hkdfSync("sha256", secret, "supplier-onboarding-link", "aes-256-gcm key v1", 32));
  return cachedKey;
}

/** Tests change the environment between runs. */
export function resetOnboardingKeyCache() {
  cachedKey = undefined;
}

/** @returns {string} the URL-safe token */
export function sealOnboardingToken({ linkSno, companies, expiresAt }) {
  const x = Math.floor(new Date(expiresAt).getTime() / 1000);
  if (!Number.isInteger(linkSno) || linkSno <= 0 || !Number.isFinite(x)) throw new Error("sealOnboardingToken: link number and expiry are required");
  const c = [...new Set(companies.map(Number))].filter(Number.isInteger).sort((a, b) => a - b);
  const iv = crypto.randomBytes(IV_BYTES);
  const cipher = crypto.createCipheriv("aes-256-gcm", key(), iv, { authTagLength: TAG_BYTES });
  cipher.setAAD(AAD);
  const body = Buffer.concat([cipher.update(JSON.stringify({ v: VERSION, l: linkSno, c, x }), "utf8"), cipher.final()]);
  return Buffer.concat([iv, cipher.getAuthTag(), body]).toString("base64url");
}

/**
 * @returns {{ linkSno: number, companies: number[], expiresAt: Date }}
 * @throws {OnboardingTokenError} when it is not a token we made (wrong shape, edited, made with another secret, unknown version)
 */
export function openOnboardingToken(token) {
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
