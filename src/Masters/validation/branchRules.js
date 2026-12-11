// Field-level rules for the Branch master's contact details (branch_master.brn_mobile / brn_email, sql/170), used by
// masterValidation.js for create (Add New and Excel import) AND update. Both are optional: a branch with no contact
// is fine, but one that has a value must look like a phone number / e-mail address, because the value is printed on the
// Purchase Order PDF the supplier receives ("Billing and Delivery Address" box).
//
// Column widths: branch_master.brn_mobile VARCHAR(20), brn_email VARCHAR(100).

export const BRANCH_MOBILE_MAX = 20;
export const BRANCH_EMAIL_MAX = 100;

// Free text like the KYC mobile field ("+91 98765 43210", or a landline "(0422) 2345678"): an optional leading +, then a
// digit or opening bracket, then digits, spaces, dashes, brackets.
const MOBILE_CHARS = /^\+?[0-9(][0-9 ()-]*$/;
const EMAIL_PATTERN = /^[^\s@,;]+@[^\s@,;]+\.[^\s@,;]{2,}$/;

const LABELS = { brn_mobile: "Phone", brn_email: "Email" };

const text = (value) => (value === undefined || value === null ? "" : String(value).trim());

/** Trims the contact fields (single spaces inside a number) and lower-cases the e-mail. Mutates and returns `row`. */
export function normalizeBranchRecord(row) {
  if (!row || typeof row !== "object") return row;
  if (typeof row.brn_mobile === "string") row.brn_mobile = row.brn_mobile.trim().replace(/\s+/g, " ");
  if (typeof row.brn_email === "string") row.brn_email = row.brn_email.trim().toLowerCase();
  return row;
}

/**
 * Format errors for the contact fields of one branch record, as [{ field, message }]. A blank value is always fine.
 * An update may send only some fields (`partial` true): an absent field is left alone, a present one is checked.
 */
export function validateBranchFormat(row, { partial = false } = {}) {
  const errors = [];
  const add = (field, message) => errors.push({ field, message: `${LABELS[field]}: ${message}` });
  const has = (field) => !partial || Object.prototype.hasOwnProperty.call(row ?? {}, field);

  if (has("brn_mobile")) {
    const mobile = text(row?.brn_mobile);
    if (mobile) {
      const digits = mobile.replace(/\D/g, "").length;
      if (mobile.length > BRANCH_MOBILE_MAX) add("brn_mobile", `must be at most ${BRANCH_MOBILE_MAX} characters (it has ${mobile.length})`);
      else if (!MOBILE_CHARS.test(mobile)) add("brn_mobile", "can only have digits, spaces, + - and brackets");
      else if (digits < 10 || digits > 15) add("brn_mobile", `must have 10 to 15 digits (it has ${digits})`);
    }
  }

  if (has("brn_email")) {
    const email = text(row?.brn_email);
    if (email) {
      if (email.length > BRANCH_EMAIL_MAX) add("brn_email", `must be at most ${BRANCH_EMAIL_MAX} characters (it has ${email.length})`);
      else if (!EMAIL_PATTERN.test(email)) add("brn_email", "must be a valid e-mail address like store@example.com");
    }
  }

  return errors;
}
