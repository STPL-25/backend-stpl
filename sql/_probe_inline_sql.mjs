// throwaway: read-only catalog probe for the "inline SQL -> stored procedure" job. Deleted afterwards.
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv();
console.log("DATABASE =", process.env.DATABASE, "| SERVER =", process.env.SERVER);

const pool = await sql.connect({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER,
  database: process.env.DATABASE, port: parseInt(process.env.DB_PORT) || 1433,
  options: { trustServerCertificate: true, enableArithAbort: true }, connectionTimeout: 30000, requestTimeout: 60000,
});

const need = {
  vw_verified_employees: ["ename", "ecno"],
  vw_company_basic_details: ["com_sno", "com_name", "com_prefix", "div_sno", "div_name", "div_prefix", "div_type", "brn_sno", "brn_name", "brn_prefix", "dept_sno", "dept_name", "dept_code"],
  kyc_basic_info: ["kyc_basic_info_sno", "company_name", "email", "supp_code", "payment_instructions"],
  dept_master: ["dept_sno", "brn_sno", "is_active"], branch_master: ["brn_sno", "div_sno", "is_active", "brn_name"], division_master: ["div_sno", "com_sno", "is_active", "div_name"],
  company_master: ["com_sno", "com_name"],
  kyc_cmp_info: ["kyc_cmp_sno", "kyc_basic_info_sno", "com_sno", "div_sno", "brn_sno", "dept_sno", "is_primary", "created_by", "created_date", "is_active"],
  workflow_types: ["workflow_id", "com_sno", "div_sno", "brn_sno", "dept_sno", "is_active"], approval_workflow_master: ["workflow_id", "entity_type", "is_active"],
  supplier_quotation_info: ["sq_basic_sno", "status", "approver_ecno", "workflow_types_id", "is_active"], workflow_stage: ["workflow_types_id", "stage_order_json", "is_active"],
  po_request_info: ["po_basic_sno", "terms_conditions", "po_pdf_url", "vendor_sno", "com_sno", "div_sno", "brn_sno"],
  kyc_bank_info: ["kyc_basic_info_sno", "ac_holder_name", "ac_number", "ifsc", "bank_name", "bank_branch_name", "is_primary", "is_active", "kyc_address_sno"],
  grn_basic_info: ["grn_basic_sno", "invoice_date", "invoice_amount", "invoice_doc_url", "invoice_taxable_value"],
  product_master: ["prod_sno", "uom_sno", "prod_uom_con_factor"], uom_master: ["uom_sno", "uom_name", "uom_class", "uom_con_factor"],
  payment_bank_master: ["payment_bank_sno", "ac_holder_name", "ifsc", "file_format_sno"],
  bank_file_format: ["format_sno", "format_name", "delimiter", "has_header", "line_ending", "quote_text", "is_active"],
  bank_file_format_column: ["format_sno", "position", "header_text", "source_field", "fixed_value", "max_len", "pad_side", "pad_char", "date_format", "is_active"],
  invoice_allocation_details: ["invoice_alloc_sno", "invoice_sno", "is_active"], invoice_info: ["invoice_sno", "po_basic_sno", "com_sno", "div_sno", "brn_sno"],
  payment_gst_pending: ["invoice_sno", "gst_amount", "status"], kyc_portal_detail_log: ["log_sno", "kyc_basic_info_sno", "changed_by", "changed_at"],
  payment_batch: ["file_no"], payment_batch_item: ["batch_sno", "vendor_name", "supp_code", "payment_sno", "line_no", "returned_to_run"], payment_info: ["payment_sno", "payment_no"],
  payment_idempotency: ["created_by", "idem_key", "request_hash", "status", "payment_sno", "response_json"],
};
for (const [t, cols] of Object.entries(need)) {
  const r = await pool.request().query(`SELECT c.name FROM sys.columns c WHERE c.object_id = OBJECT_ID('dbo.${t}')`);
  const have = new Set(r.recordset.map((x) => x.name.toLowerCase()));
  const missing = cols.filter((c) => !have.has(c.toLowerCase()));
  console.log(have.size === 0 ? `MISSING OBJECT  ${t}` : missing.length ? `MISSING COLS    ${t}: ${missing.join(", ")}` : `ok              ${t}`);
}
for (const o of ["fn_resolve_approval_entity", "payment_file_creation_no", "sp_nt_GetPaymentSenders", "sp_nt_CreateStatutoryBatch", "statutory_payable", "sp_nt_EnterStatutoryAgreementAmount", "sp_nt_RecordStatutoryOnlinePayment", "sp_nt_UpdateSupplierPortalDetails", "sp_nt_ApplyPaymentReverseFile"]) {
  const r = await pool.request().query(`SELECT OBJECT_ID('dbo.${o}') AS id`);
  console.log(r.recordset[0].id == null ? `MISSING OBJECT  ${o}` : `ok              ${o}`);
}
const names = ["sp_nt_GetBasicDetailsEmployee", "sp_nt_GetCompanyBasicDetails", "sp_nt_GetCompaniesList", "sp_nt_GetDivisionsByCompany", "sp_nt_GetBranchesByCompanyDivision", "sp_nt_GetDepartmentsByHierarchy", "sp_nt_GetKycSupplierContact", "sp_nt_ValidateKycOrgMapping", "sp_nt_InsertKycOrgMapping", "sp_nt_GetKycOrgMappings", "sp_nt_GetPrWorkflowDepartments", "sp_nt_GetQuotationSelectionState", "sp_nt_GetPoTermsConditions", "sp_nt_SavePoPdfUrl", "sp_nt_GetVendorPrimaryBank", "sp_nt_GetPoVendorSno", "sp_nt_GetGrnInvoiceDetails", "sp_nt_GetUnitConversionInfo", "sp_nt_GetProductPackUnits", "sp_nt_GetBankFileLayout", "sp_nt_GetPayableBillOrgs", "sp_nt_GetSupplierPortalDetails", "sp_nt_GetGstHeldByInvoice", "sp_nt_GetPaymentBatchPayees", "sp_nt_CheckPaymentSchemaReady", "sp_nt_ClaimPaymentIdempotencyKey", "sp_nt_CompletePaymentIdempotencyKey", "sp_nt_FailPaymentIdempotencyKey", "sp_nt_Ping"];
const ex = await pool.request().query(`SELECT name FROM sys.objects WHERE name IN (${names.map((n) => `'${n}'`).join(",")})`);
console.log("proc names already taken:", ex.recordset.map((x) => x.name));
const like = await pool.request().query(`SELECT name FROM sys.procedures WHERE name LIKE '%KycOrg%' OR name LIKE '%Idempot%' OR name LIKE '%Ping%' OR name LIKE '%HealthCheck%' OR name LIKE '%VerifiedEmp%' OR name LIKE '%SupplierContact%' OR name LIKE '%VendorContact%' OR name LIKE '%PoPdf%' OR name LIKE '%TermsCond%'`);
console.log("similar existing procs:", like.recordset.map((x) => x.name));
await pool.close();
