/**
 * Thin client for notification-service's email API — replaces this
 * service's old local mailer (Utils/Mailer/mailer.js, deleted) now that
 * SMTP setup and templates live in one place instead of being copy-pasted
 * per service. Same return contract as the old sendMail() so call sites
 * barely change: { sent: boolean, reason?: string }.
 */
const NOTIFICATION_SERVICE_URL = process.env.NOTIFICATION_SERVICE_URL || "http://localhost:8086";
const INTERNAL_BROADCAST_SECRET = process.env.INTERNAL_BROADCAST_SECRET;

async function callEmailApi(path, body) {
  try {
    const resp = await fetch(`${NOTIFICATION_SERVICE_URL}/api/notify/email/${path}`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "x-internal-secret": INTERNAL_BROADCAST_SECRET },
      body: JSON.stringify(body),
      // Emails involve an outbound SMTP round-trip on the other side —
      // longer than the ~3s used for the fire-and-forget socket broadcast.
      signal: AbortSignal.timeout(15000),
    });
    const data = await resp.json().catch(() => ({}));
    if (!resp.ok) return { sent: false, reason: data.message || `notification-service HTTP ${resp.status}` };
    return { sent: Boolean(data.sent), reason: data.reason };
  } catch (err) {
    return { sent: false, reason: err.message };
  }
}

/**
 * Creates an in-app "bell" notification for a staff ecno — POST /api/notifications,
 * authenticated the same way as the email routes (x-internal-secret) since this
 * is a service-to-service call with no user JWT (see notification-service's
 * internalOrJwtAuth middleware). Returns { sent, reason?, notif? } so the
 * caller can pull notif.notif_sno through to sp_nt_MarkAgreementNotificationSent.
 */
async function createInAppNotification({ ecno, supplier_sno, type = "info", title, message, data }) {
  try {
    const resp = await fetch(`${NOTIFICATION_SERVICE_URL}/api/notifications`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "x-internal-secret": INTERNAL_BROADCAST_SECRET },
      body: JSON.stringify({ ecno, supplier_sno, type, title, message, data }),
      signal: AbortSignal.timeout(5000),
    });
    const body = await resp.json().catch(() => ({}));
    if (!resp.ok) return { sent: false, reason: body.message || `notification-service HTTP ${resp.status}` };
    return { sent: true, notif: body.data };
  } catch (err) {
    return { sent: false, reason: err.message };
  }
}

/**
 * Bell notification inside the /Supplier portal. `supplier_sno` is the supplier's kyc_basic_info_sno
 * (the PO's vendor_sno) - the id every supplier-facing query already scopes by. `data.view` tells the
 * portal which screen to open ('rfq-entry' | 'workspace' | 'debit-notes' | 'payments').
 * Best-effort like every other bell: resolves to { sent, reason? } and never throws.
 */
function notifySupplier({ supplier_sno, type = "info", title, message, data }) {
  if (!supplier_sno) return Promise.resolve({ sent: false, reason: "no supplier_sno" });
  return createInAppNotification({ supplier_sno, type, title, message, data });
}

function sendSupplierInviteEmail({ to, companyName, suppCode, tempPassword, portalUrl }) {
  return callEmailApi("supplier-invite", { to, companyName, suppCode, tempPassword, portalUrl });
}

function sendNonStaffInviteEmail({ to, fullName, designationName, loginId, tempPassword, portalUrl }) {
  return callEmailApi("nonstaff-invite", { to, fullName, designationName, loginId, tempPassword, portalUrl });
}

/** pdfBuffer is a Node Buffer — base64-encoded here since it has to cross HTTP/JSON. */
function sendPOGeneratedEmail({
  to, companyName, poNo, poDate, requiredDate, items, totalAmount,
  termsConditions, deliveryAddress, portalUrl, pdfBuffer, pdfFilename,
}) {
  const attachment = pdfBuffer
    ? { filename: pdfFilename || `${poNo}.pdf`, contentBase64: Buffer.from(pdfBuffer).toString("base64"), contentType: "application/pdf" }
    : undefined;

  return callEmailApi("po-generated", {
    to, companyName, poNo, poDate, requiredDate, items, totalAmount,
    termsConditions, deliveryAddress, portalUrl, attachment,
  });
}

/** Request For Quotation / reminder / revision request. kind: 'request' | 'reminder' | 'revision'. */
function sendRfqRequestEmail({
  to, companyName, rfqNo, kind, dueDate, notes, revisionNote, buyerCompany, items, suppCode, portalUrl,
}) {
  return callEmailApi("rfq-request", {
    to, companyName, rfqNo, kind, dueDate, notes, revisionNote, buyerCompany, items, suppCode, portalUrl,
  });
}

/** The private link a supplier uses to correct a rejected KYC (sql/155). `link` is the full https URL with its token. */
function sendKycResubmitEmail({ to, companyName, reason, link, expiresAt }) {
  return callEmailApi("kyc-resubmit", { to, companyName, reason, link, expiresAt });
}

/**
 * The private link a new supplier uses to register (sql/164). `link` is the full https URL with its encrypted token,
 * `companyNames` the companies the supplier is being invited for.
 */
function sendSupplierOnboardingEmail({ to, supplierName, companyNames, link, expiresAt, note }) {
  return callEmailApi("supplier-onboarding", { to, supplierName, companyNames, link, expiresAt, note });
}

export { sendSupplierInviteEmail, sendNonStaffInviteEmail, sendPOGeneratedEmail, sendRfqRequestEmail, sendKycResubmitEmail, sendSupplierOnboardingEmail, createInAppNotification, notifySupplier };
