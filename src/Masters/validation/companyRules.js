// Field-level rules for CompanyMaster (company_master + address_master), used by
// masterValidation.js for create AND update. The Company form validates the same
// things in the browser (nt-frontend-stpl/.../CompanyMaster/companyValidation.ts),
// but the API can be called directly, so this is the authoritative copy.
//
// Column widths come from the live tables, not from the stored procedures'
// parameter types (the SPs declare wider variables than the columns, so an
// over-long value used to fail inside the insert with "String or binary data
// would be truncated"):
//   company_master.com_name varchar(50), com_prefix varchar(5)
//   address_master.add_door_no / add_street / add_city / add_state (and the add_reg_ twins) varchar(50)
//   address_master.add_state_code / add_pin_code / add_reg_pincode are INT.

export const PAN_PATTERN = /^[A-Z]{5}[0-9]{4}[A-Z]$/;
export const GSTIN_PATTERN = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/;
export const TAN_PATTERN = /^[A-Z]{4}[0-9]{5}[A-Z]$/;
// 21 chars: listed(L)/unlisted(U) + 5-digit industry code + state + year + ownership type + 6-digit registration number
export const CIN_PATTERN = /^[LU][0-9]{5}[A-Z]{2}[0-9]{4}[A-Z]{3}[0-9]{6}$/;
export const PINCODE_PATTERN = /^[1-9][0-9]{5}$/;

// The 4th character of a PAN says what kind of holder it is.
export const PAN_HOLDER_TYPES = {
  P: "Individual", C: "Company", H: "Hindu Undivided Family", F: "Firm / LLP", A: "Association of Persons",
  T: "Trust", B: "Body of Individuals", L: "Local Authority", J: "Artificial Juridical Person", G: "Government",
};

// GST state / UT codes in use (01-38) plus 97 (Other Territory) and 99 (Centre Jurisdiction).
export const isValidGstStateCode = (code) => {
  const n = Number(code);
  return Number.isInteger(n) && ((n >= 1 && n <= 38) || n === 97 || n === 99);
};

const CHARSET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";

// The 15th character of a GSTIN is a mod-36 checksum of the first 14, so most typos
// are caught here without spending a (billed) Cashfree lookup.
export function gstinCheckChar(first14) {
  let sum = 0;
  for (let i = 0; i < 14; i++) {
    const product = CHARSET.indexOf(first14[i]) * (i % 2 === 0 ? 1 : 2);
    sum += Math.floor(product / 36) + (product % 36);
  }
  return CHARSET[(36 - (sum % 36)) % 36];
}

export const isValidGstinChecksum = (gstin) => gstin.length === 15 && gstinCheckChar(gstin.slice(0, 14)) === gstin[14];

const MAX = { com_name: 50, com_prefix: 5, address: 50 };

const LABELS = {
  com_name: "Company Name", com_prefix: "Prefix", add_pan: "PAN", is_gst_applicable: "GST Applicable",
  add_gst: "GST No", add_tan: "TAN", add_cin: "CIN",
  add_door_no: "Door No", add_street: "Street", add_city: "City", add_state: "State",
  add_state_code: "State Code", add_pin_code: "Pincode",
  add_reg_door_no: "Reg Door No", add_reg_street: "Reg Street", add_reg_city: "Reg City",
  add_reg_state: "Reg State", add_reg_pincode: "Reg Pincode",
};

const NAME_CHARS = /^[\p{L}\p{N} .,&()'’\-/@+:_]+$/u;
const PLACE_CHARS = /^[\p{L}\p{N} .,&()'’\-/]+$/u;

const text = (value) => (value === undefined || value === null ? "" : String(value).trim());
const isBlank = (value) => text(value) === "";

/**
 * Trims every text field and upper-cases the identifiers (PAN / GSTIN / TAN / CIN), so
 * " u00095ka1980ptc00389" is stored as "U00095KA1980PTC00389". Mutates and returns `row`.
 */
export function normalizeCompanyRecord(row) {
  if (!row || typeof row !== "object") return row;
  for (const key of Object.keys(LABELS)) {
    if (typeof row[key] === "string") row[key] = row[key].trim().replace(/\s+/g, " ");
  }
  for (const key of ["add_pan", "add_gst", "add_tan", "add_cin"]) {
    if (typeof row[key] === "string") row[key] = row[key].toUpperCase().replace(/\s+/g, "");
  }
  if (typeof row.is_gst_applicable === "string") row.is_gst_applicable = row.is_gst_applicable.toUpperCase();
  if (typeof row.com_prefix === "string") row.com_prefix = row.com_prefix.toUpperCase();
  return row;
}

/**
 * Format / consistency errors for one company record, as [{ field, message }].
 *
 * Create sends a whole record (`partial` false). An update may send only some fields
 * (`partial` true): a field that is absent is left alone, but one that is present is
 * checked the same way and cannot be blanked if it is required.
 */
export function validateCompanyFormat(row, { partial = false } = {}) {
  const errors = [];
  const add = (field, message) => errors.push({ field, message: `${LABELS[field]}: ${message}` });
  const has = (field) => !partial || Object.prototype.hasOwnProperty.call(row ?? {}, field);

  const pan = text(row?.add_pan).toUpperCase();
  const gstin = text(row?.add_gst).toUpperCase();
  const gstApplicable = text(row?.is_gst_applicable).toUpperCase();

  // "is it filled in" is masterValidation's job (REQUIRED_FIELDS); this only checks what IS filled in.
  if (has("com_name")) {
    const name = text(row?.com_name);
    if (name && name.length > MAX.com_name) add("com_name", `must be at most ${MAX.com_name} characters (it has ${name.length})`);
    else if (name && !NAME_CHARS.test(name)) add("com_name", "contains characters that are not allowed");
  }

  if (has("com_prefix") && !isBlank(row?.com_prefix)) {
    const prefix = text(row.com_prefix);
    if (prefix.length > MAX.com_prefix) add("com_prefix", `must be at most ${MAX.com_prefix} characters`);
    else if (!/^[A-Za-z0-9]+$/.test(prefix)) add("com_prefix", "can only have letters and digits");
  }

  if (has("add_pan") && pan) {
    if (!PAN_PATTERN.test(pan)) add("add_pan", "must be 10 characters like ABCDE1234F");
    else if (!PAN_HOLDER_TYPES[pan[3]]) add("add_pan", `the 4th character "${pan[3]}" is not a valid holder type`);
  }

  if (has("is_gst_applicable") && gstApplicable && gstApplicable !== "Y" && gstApplicable !== "N") {
    add("is_gst_applicable", "must be Yes or No");
  }

  if (has("add_gst")) {
    if (gstin) {
      if (gstApplicable === "N") add("add_gst", "must be blank when GST is not applicable");
      else if (!GSTIN_PATTERN.test(gstin)) add("add_gst", "must be 15 characters like 33AAKCS0757M1Z0");
      else if (!isValidGstStateCode(gstin.slice(0, 2))) add("add_gst", `the state code "${gstin.slice(0, 2)}" is not a valid GST state`);
      else if (!isValidGstinChecksum(gstin)) add("add_gst", "the check character is wrong - please re-check the number");
      else if (PAN_PATTERN.test(pan) && gstin.slice(2, 12) !== pan) add("add_gst", `belongs to PAN ${gstin.slice(2, 12)}, not ${pan}`);
    }
  }

  for (const field of ["add_tan", "add_cin"]) {
    if (!has(field) || isBlank(row?.[field])) continue;
    const value = text(row[field]).toUpperCase();
    if (field === "add_tan" && !TAN_PATTERN.test(value)) add(field, "must be 10 characters like CHEC12345A");
    if (field === "add_cin" && !CIN_PATTERN.test(value)) add(field, "must be 21 characters like U17111TZ2006PTC012949");
  }

  for (const field of ["add_door_no", "add_street", "add_reg_door_no", "add_reg_street"]) {
    if (!has(field) || isBlank(row?.[field])) continue;
    const value = text(row[field]);
    if (value.length > MAX.address) add(field, `must be at most ${MAX.address} characters (it has ${value.length})`);
  }

  for (const field of ["add_city", "add_state", "add_reg_city", "add_reg_state"]) {
    if (!has(field) || isBlank(row?.[field])) continue;
    const value = text(row[field]);
    if (value.length > MAX.address) add(field, `must be at most ${MAX.address} characters`);
    else if (!PLACE_CHARS.test(value)) add(field, "contains characters that are not allowed");
  }

  for (const field of ["add_pin_code", "add_reg_pincode"]) {
    if (!has(field) || isBlank(row?.[field])) continue;
    if (!PINCODE_PATTERN.test(text(row[field]))) add(field, "must be a 6-digit pincode that does not start with 0");
  }

  if (has("add_state_code") && !isBlank(row?.add_state_code) && !isValidGstStateCode(text(row.add_state_code))) {
    add("add_state_code", "is not a valid GST state code (01-38, 97 or 99)");
  }

  return errors;
}

const squash = (value) => text(value).toLowerCase().replace(/\s+/g, " ");

/**
 * Clashes between `row` and the companies that already exist ([{ com_sno, com_name,
 * com_prefix, add_gst }]), ignoring the company being edited (`ownSno`). A GSTIN, a
 * name and a prefix each identify exactly one company.
 */
export function findCompanyConflicts(row, existing, ownSno = null) {
  const errors = [];
  const others = (existing ?? []).filter((c) => ownSno === null || String(c.com_sno) !== String(ownSno));
  const gstin = text(row?.add_gst).toUpperCase();
  const name = squash(row?.com_name);
  const prefix = text(row?.com_prefix).toUpperCase();

  if (gstin) {
    const hit = others.find((c) => text(c.add_gst).toUpperCase() === gstin);
    if (hit) errors.push({ field: "add_gst", message: `GST No: ${gstin} is already registered for "${hit.com_name}"` });
  }
  if (name) {
    const hit = others.find((c) => squash(c.com_name) === name);
    if (hit) errors.push({ field: "com_name", message: `Company Name: "${hit.com_name}" already exists` });
  }
  if (prefix) {
    const hit = others.find((c) => text(c.com_prefix).toUpperCase() === prefix);
    if (hit) errors.push({ field: "com_prefix", message: `Prefix: ${prefix} is already used by "${hit.com_name}"` });
  }
  return errors;
}
