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

// The only fields of an approval procedure's result row notification-service reads to tell approved / rejected /
// final / next approver apart - not the whole row (a quotation's can carry a full PO document).
const DECISION_RESULT_KEYS = ["result", "next_approver", "next_approver_ecno", "transferred_to", "is_final"];

/**
 * An approver approved / rejected something: tell the person who raised it, in the bell (live over Socket.IO + browser
 * alert) - "Your Purchase Requisition PR26270003 has been rejected by <name>. Reason: <reason>".
 * POST /api/notifications/decision. notification-service looks up who raised it, the document number and the approver's
 * display name (sp_nt_GetDecisionNotifyContext, sql/169) and works out approved / final / rejected from `action` + `result`,
 * so callers pass what they already hold:
 *   entity   PR | QUOTATION | KYC | SERVICE_AGREEMENT | SERVICE_PO | SERVICE_GRN | SPECIAL_AGREEMENT
 *   ref_id   the entity's numeric key (pr_basic_sno, sq_basic_sno, ...);  ref_no  a PR's pr_no when ref_id is not at hand
 *   action   the approver's choice (approve | reject | send_back | forward ...)
 *   result   the approval procedure's result row
 *   actor_id the approver (the session's ecno);  reason  their comment / rejection reason
 *   screen   the component to open from the bell (data.screen)
 * Never throws and is meant NOT to be awaited: an approval has already been committed when this runs.
 * Resolves { sent, reason? }.
 */
async function notifyDecision({ entity, ref_id, ref_no, action, result, actor_id, reason, notes, screen, data }) {
  try {
    const slim = Object.fromEntries(DECISION_RESULT_KEYS.filter((k) => result?.[k] != null).map((k) => [k, result[k]]));
    const resp = await fetch(`${NOTIFICATION_SERVICE_URL}/api/notifications/decision`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "x-internal-secret": INTERNAL_BROADCAST_SECRET },
      body: JSON.stringify({ entity, ref_id, ref_no, action, result: slim, actor_id, reason, notes, screen, data }),
      signal: AbortSignal.timeout(5000),
    });
    const body = await resp.json().catch(() => ({}));
    if (!resp.ok) return { sent: false, reason: body.message || `notification-service HTTP ${resp.status}` };
    return { sent: Boolean(body.sent), reason: body.reason };
  } catch (err) {
    return { sent: false, reason: err.message };
  }
}

/**
 * WhatsApp through notification-service (the only place that holds the gateway credentials). Same contract as the e-mail
 * calls: resolves { sent, reason? } and never throws. `to` is one mobile number or an array; notification-service
 * normalises them (91 added when missing). A built-in message is picked by `template` (notification-service
 * src/whatsapp/whatsapp.templates.js: po_generated | supplier_onboarding | kyc_resubmit | schedule_alert) and `data` is the
 * same object the matching e-mail endpoint takes.
 */
async function sendWhatsAppTemplate({ template, to, data }) {
  if (!to || (Array.isArray(to) && to.length === 0)) return { sent: false, reason: "no WhatsApp number" };
  try {
    const resp = await fetch(`${NOTIFICATION_SERVICE_URL}/api/notify/whatsapp/template`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "x-internal-secret": INTERNAL_BROADCAST_SECRET },
      body: JSON.stringify({ template, to, data }),
      signal: AbortSignal.timeout(15000),
    });
    const body = await resp.json().catch(() => ({}));
    if (!resp.ok) return { sent: false, reason: body.message || `notification-service HTTP ${resp.status}` };
    return { sent: Boolean(body.sent), reason: body.reason };
  } catch (err) {
    return { sent: false, reason: err.message };
  }
}

/** Generic: any approved template id, for a message that has no built-in template yet. */
async function sendWhatsApp({ templateId, to, text, variables, payload }) {
  try {
    const resp = await fetch(`${NOTIFICATION_SERVICE_URL}/api/notify/whatsapp/send`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "x-internal-secret": INTERNAL_BROADCAST_SECRET },
      body: JSON.stringify({ templateId, to, text, variables, payload }),
      signal: AbortSignal.timeout(15000),
    });
    const body = await resp.json().catch(() => ({}));
    if (!resp.ok) return { sent: false, reason: body.message || `notification-service HTTP ${resp.status}` };
    return { sent: Boolean(body.sent), reason: body.reason };
  } catch (err) {
    return { sent: false, reason: err.message };
  }
}

/** `pdfUrl` = a public link to the PO PDF (sent as the message's document); without it the text-only template is used. */
const sendPOGeneratedWhatsApp = ({ to, companyName, poNo, poDate, requiredDate, totalAmount, portalUrl, pdfUrl, pdfFilename }) =>
  sendWhatsAppTemplate({ template: "po_generated", to, data: { companyName, poNo, poDate, requiredDate, totalAmount, portalUrl, pdfUrl, pdfFilename } });

const sendSupplierOnboardingWhatsApp = ({ to, supplierName, companyNames, link, expiresAt }) =>
  sendWhatsAppTemplate({ template: "supplier_onboarding", to, data: { supplierName, companyNames, link, expiresAt } });

/** Portal login (supplier code + temporary password + portal URL) on WhatsApp. */
const sendSupplierLoginWhatsApp = ({ to, companyName, suppCode, tempPassword, portalUrl }) =>
  sendWhatsAppTemplate({ template: "supplier_login", to, data: { companyName, suppCode, tempPassword, portalUrl } });

const sendNonStaffLoginWhatsApp = ({ to, fullName, loginId, tempPassword, portalUrl }) =>
  sendWhatsAppTemplate({ template: "nonstaff_login", to, data: { fullName, loginId, tempPassword, portalUrl } });

const sendKycResubmitWhatsApp = ({ to, companyName, reason, link, expiresAt }) =>
  sendWhatsAppTemplate({ template: "kyc_resubmit", to, data: { companyName, reason, link, expiresAt } });

function sendSupplierInviteEmail({ to, companyName, suppCode, tempPassword, portalUrl, scope }) {
  return callEmailApi("supplier-invite", { to, companyName, suppCode, tempPassword, portalUrl, scope });
}

function sendNonStaffInviteEmail({ to, fullName, designationName, loginId, tempPassword, portalUrl, scope }) {
  return callEmailApi("nonstaff-invite", { to, fullName, designationName, loginId, tempPassword, portalUrl, scope });
}

/** pdfBuffer is a Node Buffer — base64-encoded here since it has to cross HTTP/JSON. */
function sendPOGeneratedEmail({
  to, companyName, poNo, poDate, requiredDate, items, totalAmount,
  termsConditions, deliveryAddress, portalUrl, pdfBuffer, pdfFilename, scope,
}) {
  const attachment = pdfBuffer
    ? { filename: pdfFilename || `${poNo}.pdf`, contentBase64: Buffer.from(pdfBuffer).toString("base64"), contentType: "application/pdf" }
    : undefined;

  return callEmailApi("po-generated", {
    to, companyName, poNo, poDate, requiredDate, items, totalAmount,
    termsConditions, deliveryAddress, portalUrl, attachment, scope,
  });
}

/** Request For Quotation / reminder / revision request. kind: 'request' | 'reminder' | 'revision'. */
function sendRfqRequestEmail({
  to, companyName, rfqNo, kind, dueDate, notes, revisionNote, buyerCompany, items, suppCode, portalUrl, scope,
}) {
  return callEmailApi("rfq-request", {
    to, companyName, rfqNo, kind, dueDate, notes, revisionNote, buyerCompany, items, suppCode, portalUrl, scope,
  });
}

/** The private link a supplier uses to correct a rejected KYC (sql/155). `link` is the full https URL with its token. */
function sendKycResubmitEmail({ to, companyName, reason, link, expiresAt, scope }) {
  return callEmailApi("kyc-resubmit", { to, companyName, reason, link, expiresAt, scope });
}

/**
 * The private link a new supplier uses to register (sql/164). `link` is the full https URL with its encrypted token,
 * `companyNames` the companies the supplier is being invited for.
 */
function sendSupplierOnboardingEmail({ to, supplierName, companyNames, link, expiresAt, note, scope }) {
  return callEmailApi("supplier-onboarding", { to, supplierName, companyNames, link, expiresAt, note, scope });
}

export { sendSupplierInviteEmail, sendNonStaffInviteEmail, sendPOGeneratedEmail, sendRfqRequestEmail, sendKycResubmitEmail, sendSupplierOnboardingEmail, createInAppNotification, notifySupplier, notifyDecision, sendWhatsApp, sendWhatsAppTemplate, sendPOGeneratedWhatsApp, sendSupplierOnboardingWhatsApp, sendKycResubmitWhatsApp, sendSupplierLoginWhatsApp, sendNonStaffLoginWhatsApp };
