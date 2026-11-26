// Live check (after sql/158 is applied): runs the REAL backend repository/service methods that used to run inline SQL and compares
// them with that old SQL run directly. Read-only except savePOPdfUrl(-1, ..) which matches no row.
//   cd backend-stpl && node sql/_verify_158_live.mjs
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
console.log("DATABASE =", process.env.DATABASE);

const CommonMasterServices = (await import("../src/Common/Services/CommonMasterServices.js")).default;
const KYCRepo = (await import("../src/Kyc/repository/Kyc.repository.js")).default;
const PRRepository = (await import("../src/PR/repository/PR.repository.js")).default;
const PurchaseTeamRepository = (await import("../src/PurchaseTeam/repository/PurchaseTeam.repository.js")).default;
const ServiceAgreementRepository = (await import("../src/ServiceAgreement/repository/ServiceAgreement.repository.js")).default;

const pool = await sql.connect({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true }, connectionTimeout: 30000, requestTimeout: 60000 });
const q = async (text, inputs = {}) => { const r = pool.request(); for (const [k, [t, v]] of Object.entries(inputs)) r.input(k, t, v); return (await r.query(text)).recordset; };
let pass = 0, fail = 0;
const same = (name, a, b) => { const x = JSON.stringify(a), y = JSON.stringify(b); const ok = x === y; ok ? pass++ : fail++; console.log(`${ok ? "PASS" : "FAIL"}  ${name}${ok ? "" : `\n   old=${x?.slice(0, 250)}\n   new=${y?.slice(0, 250)}`}`); };

try {
  // CommonMasterServices
  same("getBasicDetailsEmployee({})", (await q("SELECT ename, ecno FROM vw_verified_employees WHERE 1=1")).map((r) => ({ ename: r.ename, ecno: r.ecno })), await CommonMasterServices.getBasicDetailsEmployee({}));
  same("getBasicDetailsEmployee({ecno})", (await q("SELECT ename, ecno FROM vw_verified_employees WHERE ecno = @e", { e: [sql.NVarChar, "SNV10069"] })).map((r) => ({ ename: r.ename, ecno: r.ecno })), await CommonMasterServices.getBasicDetailsEmployee({ ecno: "SNV10069" }));
  same("getBasicDetailsEmployee({ecno:''}) = all", (await q("SELECT ename, ecno FROM vw_verified_employees")).length, (await CommonMasterServices.getBasicDetailsEmployee({ ecno: "" })).length);

  const struct = (rows) => CommonMasterServices.transformToStructuredData(rows);
  same("getBasicDetailsByFields({})", struct(await q("SELECT * FROM vw_company_basic_details ORDER BY com_name, div_name, brn_name, dept_name")), await CommonMasterServices.getBasicDetailsByFields({}));
  same("getBasicDetailsByFields({com_sno:{value:1}})", struct(await q("SELECT * FROM vw_company_basic_details WHERE com_sno = @c ORDER BY com_name, div_name, brn_name, dept_name", { c: [sql.Int, 1] })), await CommonMasterServices.getBasicDetailsByFields({ com_sno: { value: 1, label: "x" } }));
  same("getBasicDetailsByFields({dept_name:'a', limit:3})", struct(await q("SELECT TOP 3 * FROM vw_company_basic_details WHERE dept_name LIKE @d ORDER BY com_name, div_name, brn_name, dept_name", { d: [sql.NVarChar, "%a%"] })), await CommonMasterServices.getBasicDetailsByFields({ dept_name: "a", limit: 3 }));
  same("getCompanies()", (await q("SELECT DISTINCT com_sno, com_name, com_prefix FROM vw_company_basic_details ORDER BY com_name")).map((r) => ({ value: r.com_sno, label: r.com_name })), await CommonMasterServices.getCompanies());
  same("getDivisionsByCompany(1)", (await q("SELECT DISTINCT div_sno, div_name, div_prefix, div_type FROM vw_company_basic_details WHERE com_sno = 1 AND div_sno IS NOT NULL ORDER BY div_name")).map((r) => ({ value: r.div_sno, label: r.div_name, companyId: 1 })), await CommonMasterServices.getDivisionsByCompany(1));
  same("getBranchesByCompanyDivision(1,1)", (await q("SELECT DISTINCT brn_sno, brn_name, brn_prefix FROM vw_company_basic_details WHERE com_sno = 1 AND div_sno = 1 AND brn_sno IS NOT NULL ORDER BY brn_name")).map((r) => ({ value: r.brn_sno, label: r.brn_name, companyId: 1, divisionId: 1 })), await CommonMasterServices.getBranchesByCompanyDivision(1, 1));
  same("getDepartmentsByHierarchy(1,1,1,'a')", (await q("SELECT DISTINCT dept_sno, dept_name, dept_code FROM vw_company_basic_details WHERE com_sno = 1 AND div_sno = 1 AND brn_sno = 1 AND dept_sno IS NOT NULL AND dept_name LIKE '%a%' ORDER BY dept_name")).map((r) => ({ value: r.dept_sno, label: r.dept_name, companyId: 1, divisionId: 1, branchId: 1 })), await CommonMasterServices.getDepartmentsByHierarchy(1, 1, 1, "a"));

  // KYC
  const kyc = new KYCRepo();
  same("KYC getSupplierContact(95)", (await q("SELECT company_name, email, supp_code FROM kyc_basic_info WHERE kyc_basic_info_sno = 95"))[0], await kyc.getSupplierContact(95));
  const bad = { com_sno: 1, div_sno: 1, brn_sno: -3, dept_sno: 1 };
  same("KYC validateOrgMappings([valid, bad]) = [bad]", [bad], await kyc.validateOrgMappings([{ com_sno: 1, div_sno: 1, brn_sno: 1, dept_sno: 1 }, bad]));
  same("KYC getKYCOrgMappings(95)", await q("SELECT k.kyc_cmp_sno FROM kyc_cmp_info k WHERE k.kyc_basic_info_sno = 95 AND k.is_active = 'Y'"), (await kyc.getKYCOrgMappings(95)).map((r) => ({ kyc_cmp_sno: r.kyc_cmp_sno })));

  // PR
  const pr = new PRRepository();
  for (const variant of ["NORMAL", "VENDOR_DRIVEN"]) {
    const ent = variant === "VENDOR_DRIVEN" ? "VendorDrivenPurchaseRequisition" : "PurchaseRequisition";
    same(`PR getWorkflowDepartments(${variant})`, await q("SELECT DISTINCT wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno FROM dbo.workflow_types wt JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id WHERE awm.entity_type = dbo.fn_resolve_approval_entity('PurchaseRequisition', @v) AND awm.is_active='Y' AND wt.is_active='Y' AND wt.dept_sno IS NOT NULL", { v: [sql.VarChar, variant] }).catch(() => q("SELECT 1 WHERE 1=0")), await pr.getWorkflowDepartments(variant));
  }

  // Purchase team
  const pt = new PurchaseTeamRepository();
  same("PT getVendorContact(95)", (await q("SELECT company_name, email FROM kyc_basic_info WHERE kyc_basic_info_sno = 95"))[0], (({ company_name, email }) => ({ company_name, email }))(await pt.getVendorContact(95)));
  same("PT getVendorBankDetails(95)", (await q("SELECT TOP 1 b.ac_holder_name, b.ac_number, b.ifsc, b.bank_name, b.bank_branch_name FROM kyc_bank_info b WHERE b.kyc_basic_info_sno = 95 AND ISNULL(b.is_active,'Y') <> 'N' ORDER BY CASE WHEN b.is_primary = 'Y' THEN 0 ELSE 1 END, b.kyc_address_sno"))[0] ?? null, await pt.getVendorBankDetails(95));
  let msg = "no error";
  try { await pt.assertCanSelectQuotation(-1, "X"); } catch (e) { msg = e.message; }
  same("PT assertCanSelectQuotation(-1) -> 'Quotation not found'", "Quotation not found", msg);
  const pending = (await q("SELECT TOP 1 sq_basic_sno, approver_ecno FROM supplier_quotation_info WHERE status = 'P' AND approver_ecno IS NOT NULL AND is_active = 1"))[0];
  if (pending) { let m2 = "no error"; try { await pt.assertCanSelectQuotation(pending.sq_basic_sno, "NOT-THE-APPROVER"); } catch (e) { m2 = e.message; } same("PT assertCanSelectQuotation(pending, other user)", "Only the current approver can select a quotation", m2); }
  else console.log("skip  assertCanSelectQuotation pending case (no pending quotation in Dev)");
  await pt.savePOPdfUrl(-1, "ftp://none");   // matches no PO: proves the call is wired without touching data
  same("PT savePOPdfUrl(-1) ran without error", true, true);

  // Service agreement
  const sa = new ServiceAgreementRepository();
  same("SA getPoVendorSno(1138)", (await q("SELECT vendor_sno FROM po_request_info WHERE po_basic_sno = 1138"))[0]?.vendor_sno ?? null, await sa.getPoVendorSno(1138));
  same("SA getPoVendorSno(-1) = null", null, await sa.getPoVendorSno(-1));
} catch (e) {
  fail++; console.log("FAIL  crashed:", e.stack ?? e.message);
}
console.log(`\n${pass} passed, ${fail} failed`);
await pool.close();
process.exit(fail ? 1 : 0);
