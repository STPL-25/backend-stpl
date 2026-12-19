/**
 * Sends a purchase order to a supplier the way the supplier asked in its KYC (kyc_basic_info.po_channel / po_email / po_mobile,
 * sql/194): E-mail, WhatsApp or SMS. Nothing chosen = E-mail to the KYC address (the behaviour before the choice existed).
 *
 * SMS is a stored choice only for now - there is no SMS gateway behind notification-service yet - so an SMS supplier gets the
 * e-mail instead and the result says so. Never throws; resolves { channel, requested, sent, to, reason? }.
 */
import { sendPOGeneratedEmail, sendPOGeneratedWhatsApp } from "./notifyClient.js";

export const PO_CHANNELS = ["EMAIL", "WHATSAPP", "SMS"];

/** Where and how this supplier wants POs: the preference, else the KYC e-mail / mobile. */
export function resolvePoDelivery(contact) {
  const requested = PO_CHANNELS.includes(String(contact?.po_channel ?? "").toUpperCase()) ? String(contact.po_channel).toUpperCase() : "EMAIL";
  const email = String(contact?.po_email ?? "").trim() || String(contact?.email ?? "").trim() || null;
  const mobile = String(contact?.po_mobile ?? "").trim() || String(contact?.mobile_number ?? "").trim() || null;
  const channel = requested === "SMS" ? "EMAIL" : requested; // no SMS sender yet
  return { requested, channel, email, mobile };
}

/**
 * @param contact  the row of sp_nt_GetKycSupplierContact
 * @param email    the e-mail payload without `to` (items, terms, pdfBuffer, ...)
 * @param whatsapp the WhatsApp payload without `to` (poNo, poDate, requiredDate, totalAmount, portalUrl, companyName)
 */
export async function sendPoToSupplier({ contact, email, whatsapp }) {
  const d = resolvePoDelivery(contact);
  const note = d.requested === "SMS" ? "SMS is not set up yet; sent by e-mail instead. " : "";
  try {
    if (d.channel === "WHATSAPP") {
      if (!d.mobile) return { channel: "WHATSAPP", requested: d.requested, sent: false, reason: "No mobile number on the supplier's KYC record" };
      const r = await sendPOGeneratedWhatsApp({ to: d.mobile, ...whatsapp });
      return { channel: "WHATSAPP", requested: d.requested, sent: Boolean(r.sent), to: d.mobile, ...(r.sent ? {} : { reason: r.reason }) };
    }
    if (!d.email) return { channel: "EMAIL", requested: d.requested, sent: false, reason: `${note}No email on the vendor's KYC record` };
    const r = await sendPOGeneratedEmail({ to: d.email, ...email });
    return { channel: "EMAIL", requested: d.requested, sent: Boolean(r.sent), to: d.email, ...(r.sent ? (note ? { reason: note.trim() } : {}) : { reason: `${note}${r.reason ?? ""}`.trim() }) };
  } catch (error) {
    return { channel: d.channel, requested: d.requested, sent: false, reason: error.message };
  }
}
