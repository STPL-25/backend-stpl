import { validateCompanyFormat, normalizeCompanyRecord } from "./companyRules.js";
import { validateBranchFormat, normalizeBranchRecord } from "./branchRules.js";

// Server-side mirror of the "require" flags in
// nt-frontend-stpl/src/FieldDatas/Data.tsx (useXxxMasterFields). The client
// check alone is not enforcement — anyone can call the API directly, so the
// same required-field list is re-checked here before a stored procedure
// ever runs. Only masters with a create stored procedure registered in
// CommonMasterRepo's createProcedureMap are listed; a masterField with no
// entry here is left unvalidated rather than blocked.
const REQUIRED_FIELDS = {
  CompanyMaster: [
    "com_name",
    "add_pan",
    "is_gst_applicable",
    "add_city",
    "add_state",
    "add_state_code",
    "add_pin_code",
    "add_reg_door_no",
    "add_reg_street",
    "add_reg_city",
    "add_reg_state",
    "add_reg_pincode",
  ],
  DivisionMaster: ["div_name", "div_prefix", "div_type", "com_sno"],
  BranchMaster: [
    "com_sno",
    "div_sno",
    "brn_name",
    "brn_prefix",
    "add_city",
    "add_state",
    "add_state_code",
    "add_pin_code",
  ],
  // uom_con_factor is deliberately NOT required — a non-base packaging unit
  // like Box has no single fixed conversion (it varies per product), so its
  // uom_con_factor is left blank on purpose. Products using such a unit
  // supply their own prod_uom_con_factor instead (see ProductMaster below).
  UomMaster: ["uom_code", "uom_name", "uom_class", "uom_base_uom_flag"],
  UomClassMaster: ["uom_class_code", "uom_class_name"],
  GSTStateCodeMaster: ["gst_state_un_name", "gst_code", "gst_alpha_code"],
  AcYearMaster: ["ac_year_code", "ac_year"],
  PriorityMaster: ["priority_name", "priority_desc"],
  DeptMaster: ["com_sno", "div_sno", "brn_sno", "dept_name", "dept_code"],
  ScreenMaster: ["screen_name"],
  ScreenPermission: ["permission_name"],
  // prod_uom_con_factor is conditionally required (only when the selected
  // uom_sno is a non-base unit with no fixed uom_master.uom_con_factor, e.g.
  // Box) — that depends on a DB lookup this synchronous validator can't do,
  // so it's left unvalidated here and enforced authoritatively in
  // sp_nt_CreateProductRecord (see backend-stpl/sql/26_product_uom_conversion_factor.sql).
  ProductMaster: ["cat_sno", "subcat_sno", "prod_name", "uom_sno"],
  // cat_notes doubles as the product-code prefix (see
  // sp_nt_CreateProductRecord's CategoryPrefix CTE) — not optional free text.
  ProductCategoryMaster: ["cat_name", "cat_notes"],
  ProductSubCategoryMaster: ["cat_sno", "subcat_name"],
  WorkflowMaster: ["workflow_name", "workflow_code", "entity_type"],
  TransportMaster: ["transport_name"],
  BankAccountTypeMaster: ["account_type_code", "account_type_name"],
  PaymentTermsMaster: ["payment_terms_code", "payment_terms_name"],
  WarehouseLocationMaster: ["location_code", "location_name", "com_snos"],
  DesignationMaster: ["designation_code", "designation_name"],
  SupplierCatagoryMaster: ["supp_cat_name"],
  PaymentModeMaster: ["payment_mode_code", "payment_mode_name"],
  TdsSectionMaster: ["section_code", "description", "rate_individual", "rate_other"],
  ServiceTypeMaster: ["service_type_code", "service_type_name"],
  ServiceMaster: ["service_name", "service_code", "service_type_sno"],
  RecurrenceCadenceMaster: ["cadence_code", "cadence_name", "interval_unit", "interval_value"],
  AccountHeadMaster: ["head_name", "head_type"],
  StockTypeMaster: ["stock_type_name"],
  // file_type is left out on purpose: blank means the only type today (BANK_UPLOAD) - the stored procedure fills it in (sql/138).
  PaymentBankMaster: ["com_sno", "div_sno", "brn_sno", "profile_name", "bank_name", "ac_holder_name", "ac_number", "ifsc", "file_format_sno", "file_prefix", "client_code", "file_code"],
  // delimiter / has_header / line_ending / quote_text default in the stored procedure (sql/149).
  BankFileFormatMaster: ["format_name"],
  BankFileFormatColumnMaster: ["format_sno", "position", "source_field"],
  // The digits-only / 2-8 length / unique / 0-100 rate rules are enforced in sp_nt_CreateHsnRecords (sql/168).
  HsnMaster: ["hsn_code", "hsn_description"],
};

// Fields that are only mandatory conditionally on another field's value.
// CompanyMaster: GST/TAN/CIN are required unless the company has explicitly
// said GST does not apply (fixes D-14 — the unconditional rule contradicted
// real data: a legitimate company with Gst Applicable = N and all three blank).
const CONDITIONAL_RULES = {
  CompanyMaster: (data) => {
    if (data?.is_gst_applicable === "N") return [];
    return ["add_gst", "add_tan", "add_cin"].filter((field) => isBlank(data?.[field]));
  },
  // perishable_days (shelf life) only means something for a Perishable
  // subcategory — see backend-stpl/sql/77_subcategory_perishable_type.sql,
  // which enforces the same rule authoritatively in sp_nt_CreateSubCategoryRecords.
  ProductSubCategoryMaster: (data) => {
    if (data?.subcat_stock_type !== "Perishable") return [];
    return isBlank(data?.perishable_days) ? ["perishable_days"] : [];
  },
};

function isBlank(value) {
  return value === undefined || value === null || (typeof value === "string" && value.trim() === "");
}

// Format / consistency checks beyond "is it filled in" (PAN, GSTIN, TAN, CIN, pincode, widths ...).
// Only masters listed here get them; every other master keeps the required-field check alone.
const FORMAT_RULES = {
  CompanyMaster: (row, options) => validateCompanyFormat(row, options),
  // Optional contact Mobile No. / Email of a branch (sql/170) - printed on the Purchase Order PDF.
  BranchMaster: (row, options) => validateBranchFormat(row, options),
};

// Identifiers are trimmed / upper-cased before they are checked and stored.
const NORMALIZERS = {
  CompanyMaster: normalizeCompanyRecord,
  BranchMaster: normalizeBranchRecord,
};

// Masters whose UPDATE also refuses to blank a field REQUIRED_FIELDS lists. Other masters in FORMAT_RULES get only their
// format checks on update, exactly as before - a Branch edit must not start failing on an old row's blank address field.
const BLANKING_CHECKED_ON_UPDATE = new Set(["CompanyMaster"]);

function validateOneRow(masterField, data) {
  const required = REQUIRED_FIELDS[masterField];
  if (!required) return [];

  const missing = required.filter((field) => isBlank(data?.[field]));
  const conditionalMissing = CONDITIONAL_RULES[masterField]?.(data) ?? [];
  return [...new Set([...missing, ...conditionalMissing])];
}

/** "companymaster" -> "CompanyMaster"; an unknown name is returned as given. */
export const canonicalMasterName = (masterField) =>
  Object.keys(REQUIRED_FIELDS).find((key) => key.toLowerCase() === String(masterField ?? "").toLowerCase()) ?? masterField;

const formatErrorsFor = (masterField, row, options) =>
  (FORMAT_RULES[masterField]?.(row, options) ?? []).map((e) => e.message);

/**
 * Validates a createMasterData request body, which is either a single
 * record object (normal Add New) or an array of records (Excel import,
 * which posts every parsed row in one request).
 *
 * For masters with NORMALIZERS the rows are cleaned IN PLACE first, so the
 * caller passes the cleaned values on to the stored procedure.
 */
export function validateMasterCreate(masterField, body) {
  const rows = Array.isArray(body) ? body : [body];

  if (rows.length === 0) {
    return { valid: false, errors: ["At least one record is required"] };
  }

  const multiRow = rows.length > 1;
  const errors = [];
  const normalize = NORMALIZERS[masterField];

  rows.forEach((row, index) => {
    if (normalize) normalize(row);
    const rowLabel = multiRow ? `Row ${index + 1}: ` : "";
    const missing = validateOneRow(masterField, row);
    if (missing.length > 0) {
      errors.push(multiRow ? `Row ${index + 1}: missing ${missing.join(", ")}` : `Missing required field${missing.length > 1 ? "s" : ""}: ${missing.join(", ")}`);
    }
    for (const message of formatErrorsFor(masterField, row)) errors.push(`${rowLabel}${message}`);
  });

  return { valid: errors.length === 0, errors };
}

/**
 * Validates an update body. Updates used to go straight to the stored procedure with no
 * checks at all; only masters with FORMAT_RULES are checked here (the rest are unchanged).
 * The body may be partial: a field that is absent is left alone, one that is present is
 * checked and - if the master requires it - cannot be blanked.
 */
export function validateMasterUpdate(masterFieldRaw, body) {
  // The update route matches the master name case-insensitively (see CommonMasterRepo.updateProcedureMap),
  // so the rules must too - "companymaster" must not be a way around them.
  const masterField = canonicalMasterName(masterFieldRaw);
  if (!FORMAT_RULES[masterField] || !body || typeof body !== "object") return { valid: true, errors: [] };

  NORMALIZERS[masterField]?.(body);
  const errors = [];

  if (BLANKING_CHECKED_ON_UPDATE.has(masterField)) {
    const blanked = (REQUIRED_FIELDS[masterField] ?? []).filter(
      (field) => Object.prototype.hasOwnProperty.call(body, field) && isBlank(body[field])
    );
    if (blanked.length > 0) errors.push(`Cannot be blank: ${blanked.join(", ")}`);

    // GST / TAN / CIN: required unless GST is explicitly not applicable (same rule as create).
    if (body.is_gst_applicable === "Y") {
      const blankedConditional = (CONDITIONAL_RULES[masterField]?.(body) ?? []).filter((field) =>
        Object.prototype.hasOwnProperty.call(body, field)
      );
      if (blankedConditional.length > 0) errors.push(`Cannot be blank: ${blankedConditional.join(", ")}`);
    }
  }

  errors.push(...formatErrorsFor(masterField, body, { partial: true }));
  return { valid: errors.length === 0, errors };
}
