import SupplierOnboardingRepo from "./SupplierOnboarding.repository.js";
import { sealOnboardingToken, openOnboardingToken, OnboardingTokenError } from "./onboardingToken.js";
import { sendSupplierOnboardingEmail, sendSupplierOnboardingWhatsApp } from "../Utils/Notify/notifyClient.js";

const repo = new SupplierOnboardingRepo();

const VALID_DAYS = Number(process.env.SUPPLIER_ONBOARDING_VALID_DAYS) || 7;
const EMAIL_RE = /^[^\s@<>"']+@[^\s@<>"']+\.[^\s@<>"']{2,}$/;

function userError(message, status = 400) {
  const err = new Error(message);
  err.userFacing = true;
  err.status = status;
  return err;
}

/** The same words for every kind of bad token, so a caller learns nothing about which part was wrong. */
const NOT_VALID = "This link is not valid. Open the latest link we sent you, or ask our purchase team to send a new one.";
const STATE_MESSAGE = {
  USED: "This link has already been used to register. If something needs correcting, ask our purchase team.",
  REVOKED: "This link was cancelled. Ask our purchase team to send you a new one.",
  EXPIRED: "This link has expired. Ask our purchase team to send you a new one.",
};

/** Where the page lives: SUPPLIER_ONBOARDING_BASE_URL, else KYC_RESUBMIT_BASE_URL, else the origin of the supplier portal URL, else local dev. */
export function onboardingBaseUrl() {
  const explicit = process.env.SUPPLIER_ONBOARDING_BASE_URL || process.env.KYC_RESUBMIT_BASE_URL;
  if (explicit) return explicit.replace(/\/+$/, "");
  try {
    return new URL(process.env.SUPPLIER_PORTAL_URL || "http://localhost:5173/supplier").origin;
  } catch {
    return "http://localhost:5173";
  }
}

/** The token goes after # so it is never sent to a server, never written to an access log and never leaves in a Referer. */
export const onboardingLink = (token) => `${onboardingBaseUrl()}/supplier_onboarding#t=${token}`;

/** "supplier@acme.com" -> "su*****@acme.com": enough for the supplier to recognise the invitation, not enough to harvest it. */
export function maskRecipient(recipient) {
  const [name = "", domain = ""] = String(recipient ?? "").split("@");
  if (!domain) return String(recipient ?? "").replace(/.(?=.{3})/g, "*");
  return `${name.slice(0, 2)}${"*".repeat(Math.max(3, name.length - 2))}@${domain}`;
}

/**
 * How a link reaches the supplier, by channel: E-MAIL and WHATSAPP (via notification-service). To add SMS later: add the sender here (it
 * gets the recipient, the finished link and what the message needs, returns { sent: boolean, reason?: string }), accept the channel
 * in the validators below and enable its button on the Send Link screen. Nothing else changes - the database already stores the channel.
 */
const SENDERS = {
  EMAIL: ({ recipient, supplierName, companies, link, expiresAt, note }) =>
    sendSupplierOnboardingEmail({
      to: recipient, supplierName, companyNames: companies.map((c) => c.com_name), link, expiresAt, note,
      // one company -> the E-mail Account master may pick that company's KYC account; several companies -> the account covering every company
      scope: companies.length === 1 ? { com_sno: companies[0].com_sno } : undefined,
    }),
  WHATSAPP: ({ recipient, supplierName, companies, link, expiresAt }) =>
    sendSupplierOnboardingWhatsApp({ to: recipient, supplierName, companyNames: companies.map((c) => c.com_name), link, expiresAt }),
};
const RECIPIENT_CHECKS = {
  EMAIL: (value) => {
    const v = String(value ?? "").trim().toLowerCase();
    if (v.length > 200 || !EMAIL_RE.test(v)) throw userError("Enter a valid e-mail address for the supplier.");
    return v;
  },
  // Stored as the digits only (country code kept if typed); notification-service adds 91 to a bare 10-digit number.
  WHATSAPP: (value) => {
    const digits = String(value ?? "").replace(/\D/g, "");
    if (digits.length < 10 || digits.length > 15) throw userError("Enter a valid WhatsApp mobile number for the supplier (10 digits, or with the country code).");
    return digits;
  },
};

function pickChannel(channel) {
  const c = String(channel ?? "EMAIL").trim().toUpperCase();
  if (!SENDERS[c]) throw userError("SMS is not set up yet. Send the link by e-mail or WhatsApp, or copy it and send it yourself.");
  return c;
}

const companyIdsOf = (hierarchy) => new Set((hierarchy ?? []).map((h) => h?.com_sno).filter((n) => n != null));

class SupplierOnboardingService {
  /**
   * Makes a link for the chosen companies and sends it. The link is returned too, so staff can copy it when the mail did not go.
   * @returns {{link_sno, channel, recipient, expires_at, companies, link_url, sent, reason?}}
   */
  static async createAndSend({ recipient, channel, companies, supplierName, note, validDays, createdBy, hierarchy }) {
    const ch = pickChannel(channel);
    const to = RECIPIENT_CHECKS[ch](recipient);
    if (!Array.isArray(companies) || companies.length === 0) throw userError("Choose at least one company for this supplier.");
    const ids = [...new Set(companies.map(Number))];
    if (ids.some((n) => !Number.isInteger(n) || n <= 0)) throw userError("One of the chosen companies is not valid.");

    const { link, companies: names } = await repo.create({
      recipient: to, channel: ch, supplierName: cleanText(supplierName, 200), note: cleanText(note, 500),
      companies: ids, validDays: clampDays(validDays), createdBy, hierarchy: hierarchy ?? [],
    });
    return this.#deliver({ link, companies: names, channel: ch });
  }

  /** Sends a link again (new token, fresh expiry). Refused once the supplier has used it or it was cancelled. */
  static async resend({ linkSno, validDays, ecno, hierarchy }) {
    await this.#assertCanManage(linkSno, ecno, hierarchy);
    const { link, companies, recipient } = await repo.renew(linkSno, clampDays(validDays));
    return this.#deliver({ link: { ...link, recipient: recipient.recipient, supplier_name: recipient.supplier_name }, companies, channel: recipient.channel });
  }

  static async revoke({ linkSno, ecno, hierarchy }) {
    await this.#assertCanManage(linkSno, ecno, hierarchy);
    return repo.revoke(linkSno, ecno);
  }

  static list({ ecno, hierarchy }) {
    return repo.list({ ecno, hierarchy: hierarchy ?? [] });
  }

  /** What the supplier's page shows once it opened the link. Counts as "opened". Throws userFacing 410 for any unusable link. */
  static async open(token) {
    const { link, companies } = await this.#check(token, true);
    return {
      recipient_hint: maskRecipient(link.recipient),
      supplier_name: link.supplier_name ?? null,
      expires_at: link.expires_at,
      companies,
    };
  }

  /**
   * For the KYC submit: proves the token is a usable link and returns its number. The companies are read from the DATABASE, never from
   * anything the browser sent.
   * @returns {{linkSno: number, companies: {com_sno: number, com_name: string}[]}}
   */
  static async assertUsable(token) {
    const { link, companies } = await this.#check(token, false);
    return { linkSno: link.link_sno, companies };
  }

  // ── internals ──────────────────────────────────────────────────────────────────────────────────

  static async #check(token, markOpened) {
    let opened;
    try {
      opened = openOnboardingToken(token);
    } catch (error) {
      if (error instanceof OnboardingTokenError) throw userError(NOT_VALID, 410);
      throw error;
    }
    const { link, companies } = await repo.open(opened.linkSno, markOpened);
    if (!link) throw userError(NOT_VALID, 410);
    if (link.state !== "ACTIVE") throw userError(STATE_MESSAGE[link.state] ?? NOT_VALID, 410);
    // the token and the row must agree on the companies: if someone changed the row, the old links stop working
    const same = companies.length === opened.companies.length && companies.every((c) => opened.companies.includes(c.com_sno));
    if (!same) throw userError(NOT_VALID, 410);
    return { link, companies };
  }

  static async #assertCanManage(linkSno, ecno, hierarchy) {
    const { link, companies } = await repo.open(linkSno, false);
    const mine = companyIdsOf(hierarchy);
    const allowed = link && (link.created_by === ecno || companies.some((c) => mine.has(c.com_sno)));
    if (!allowed) throw userError("That onboarding link does not exist.", 404);
  }

  static async #deliver({ link, companies, channel }) {
    const token = sealOnboardingToken({ linkSno: link.link_sno, companies: companies.map((c) => c.com_sno), expiresAt: link.expires_at });
    const url = onboardingLink(token);

    let result;
    try {
      result = await SENDERS[channel]({ recipient: link.recipient, supplierName: link.supplier_name, companies, link: url, expiresAt: link.expires_at });
    } catch (error) {
      result = { sent: false, reason: error.message };
    }
    try {
      await repo.markSent(link.link_sno, result.sent, result.sent ? null : result.reason ?? "mail service unavailable");
    } catch (error) {
      console.error(`[supplier-onboarding] could not record the send result for link ${link.link_sno}:`, error.message);
    }
    return {
      link_sno: link.link_sno,
      channel,
      recipient: link.recipient,
      expires_at: link.expires_at,
      companies,
      link_url: url,
      sent: Boolean(result.sent),
      ...(result.sent ? {} : { reason: `The link was created but the ${channel === "EMAIL" ? "e-mail" : channel === "WHATSAPP" ? "WhatsApp message" : "message"} was not sent (${result.reason ?? "service unavailable"}). Copy the link and send it yourself, or use Resend.` }),
    };
  }
}

function cleanText(value, max) {
  const t = String(value ?? "").replace(/[\r\n\t]+/g, " ").trim();
  return t ? t.slice(0, max) : null;
}

function clampDays(value) {
  const n = Number(value);
  return Number.isInteger(n) && n >= 1 && n <= 30 ? n : VALID_DAYS;
}

export default SupplierOnboardingService;
