// Verification for sql/158 (+ grn-service sql/97, payment-service sql/02): applies the three migrations INSIDE ONE TRANSACTION,
// compares every new procedure with the inline statement it replaces (real data), exercises the write ones, then ALWAYS rolls back.
//   cd backend-stpl && node sql/_verify_158.mjs
import fs from "node:fs/promises";
import path from "node:path";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv();
console.log("DATABASE =", process.env.DATABASE, "| SERVER =", process.env.SERVER);

const pool = await sql.connect({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 30000, requestTimeout: 120000,
});
const tx = new sql.Transaction(pool);
await tx.begin();
let pass = 0, fail = 0;
const ok = (name, cond, extra = "") => { cond ? pass++ : fail++; console.log(`${cond ? "PASS" : "FAIL"}  ${name}${extra ? "  " + extra : ""}`); };
const R = () => new sql.Request(tx);
const inline = async (text, inputs = {}) => { const r = R(); for (const [k, [t, v]] of Object.entries(inputs)) r.input(k, t, v); return (await r.query(text)); };
const proc = async (name, inputs = {}) => { const r = R(); for (const [k, [t, v]] of Object.entries(inputs)) r.input(k, t, v); return (await r.execute(name)); };
const j = (x) => JSON.stringify(x);
const same = (name, a, b) => { const sa = j(a), sb = j(b); ok(name, sa === sb, sa === sb ? `(${Array.isArray(a) ? a.length + " rows" : ""})` : `\n   inline=${sa.slice(0, 300)}\n   proc  =${sb.slice(0, 300)}`); };
const jsonIn = (o) => ({ jsonInput: [sql.NVarChar(sql.MAX), JSON.stringify(o)] });

try {
  // ── apply the migrations inside the transaction ──
  const files = ["158_inline_queries_to_procedures.sql", "../../grn-service/sql/97_inline_queries_to_procedures.sql",
                 "../../payment-service/sql/01_payment_idempotency.sql", "../../payment-service/sql/02_inline_queries_to_procedures.sql"];
  for (const f of files) {
    const text = await fs.readFile(path.resolve(import.meta.dirname, f), "utf8");
    const batches = text.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));
    for (const b of batches) await R().batch(b);
    console.log(`applied (in tx) ${path.basename(f)}: ${batches.length} batches`);
  }

  // ── sample ids ──
  const one = async (q) => (await inline(q)).recordset[0] ?? {};
  const emp = await one("SELECT TOP 1 ecno FROM dbo.vw_verified_employees");
  const org = await one("SELECT TOP 1 com_sno, div_sno, brn_sno, dept_sno, com_name FROM dbo.vw_company_basic_details WHERE dept_sno IS NOT NULL AND brn_sno IS NOT NULL AND div_sno IS NOT NULL ORDER BY com_sno");
  const kyc = await one("SELECT TOP 1 kyc_basic_info_sno FROM dbo.kyc_basic_info WHERE email IS NOT NULL ORDER BY kyc_basic_info_sno");
  const po = await one("SELECT TOP 1 po_basic_sno FROM dbo.po_request_info WHERE terms_conditions IS NOT NULL ORDER BY po_basic_sno DESC");
  const poAny = await one("SELECT TOP 1 po_basic_sno, vendor_sno FROM dbo.po_request_info WHERE vendor_sno IS NOT NULL ORDER BY po_basic_sno DESC");
  console.log("sample:", j({ emp, org, kyc, po, poAny }));

  // ── backend: pickers ──
  const e1 = await inline("SELECT ename, ecno FROM vw_verified_employees WHERE 1=1");
  const p1 = await proc("sp_nt_GetBasicDetailsEmployee");
  same("GetBasicDetailsEmployee (all)", e1.recordset, p1.recordset);
  const e2 = await inline("SELECT ename, ecno FROM vw_verified_employees WHERE 1=1 AND ecno = @ecno", { ecno: [sql.NVarChar, emp.ecno] });
  const p2 = await proc("sp_nt_GetBasicDetailsEmployee", { ecno: [sql.NVarChar(106), emp.ecno] });
  same("GetBasicDetailsEmployee (one ecno)", e2.recordset, p2.recordset);

  const cb = async (label, where, inl, prm, limit) => {
    let q = `SELECT * FROM vw_company_basic_details WHERE 1=1${where} ORDER BY com_name, div_name, brn_name, dept_name`;
    if (limit) q = q.replace("SELECT *", `SELECT TOP ${limit} *`);
    const a = await inline(q, inl);
    const b = await proc("sp_nt_GetCompanyBasicDetails", prm);
    same(`GetCompanyBasicDetails ${label}`, a.recordset, b.recordset);
  };
  await cb("(no filter)", "", {}, {});
  await cb("(com_sno)", " AND com_sno = @p1", { p1: [sql.Int, org.com_sno] }, { com_sno: [sql.Int, org.com_sno] });
  await cb("(com+div+brn+dept)", " AND com_sno=@p1 AND div_sno=@p2 AND brn_sno=@p3 AND dept_sno=@p4",
    { p1: [sql.Int, org.com_sno], p2: [sql.Int, org.div_sno], p3: [sql.Int, org.brn_sno], p4: [sql.Int, org.dept_sno] },
    { com_sno: [sql.Int, org.com_sno], div_sno: [sql.Int, org.div_sno], brn_sno: [sql.Int, org.brn_sno], dept_sno: [sql.Int, org.dept_sno] });
  await cb("(com_name LIKE + limit 5)", " AND com_name LIKE @p1", { p1: [sql.NVarChar, `%${org.com_name.slice(0, 3)}%`] }, { com_name: [sql.NVarChar(100), org.com_name.slice(0, 3)], limit: [sql.Int, 5] }, 5);
  await cb("(dept_name LIKE 'a')", " AND dept_name LIKE @p1", { p1: [sql.NVarChar, "%a%"] }, { dept_name: [sql.NVarChar(100), "a"] });

  const c1 = await inline("SELECT DISTINCT com_sno, com_name, com_prefix FROM vw_company_basic_details WHERE 1=1 ORDER BY com_name");
  same("GetCompaniesList", c1.recordset, (await proc("sp_nt_GetCompaniesList")).recordset);
  const c2 = await inline("SELECT DISTINCT com_sno, com_name, com_prefix FROM vw_company_basic_details WHERE 1=1 AND com_name LIKE @s ORDER BY com_name", { s: [sql.NVarChar, `%${org.com_name.slice(0, 3)}%`] });
  same("GetCompaniesList (search)", c2.recordset, (await proc("sp_nt_GetCompaniesList", { searchTerm: [sql.NVarChar(100), org.com_name.slice(0, 3)] })).recordset);
  const d1 = await inline("SELECT DISTINCT div_sno, div_name, div_prefix, div_type FROM vw_company_basic_details WHERE com_sno = @c AND div_sno IS NOT NULL ORDER BY div_name", { c: [sql.Int, org.com_sno] });
  same("GetDivisionsByCompany", d1.recordset, (await proc("sp_nt_GetDivisionsByCompany", { com_sno: [sql.Int, org.com_sno] })).recordset);
  const b1 = await inline("SELECT DISTINCT brn_sno, brn_name, brn_prefix FROM vw_company_basic_details WHERE com_sno = @c AND div_sno = @d AND brn_sno IS NOT NULL ORDER BY brn_name", { c: [sql.Int, org.com_sno], d: [sql.Int, org.div_sno] });
  same("GetBranchesByCompanyDivision", b1.recordset, (await proc("sp_nt_GetBranchesByCompanyDivision", { com_sno: [sql.Int, org.com_sno], div_sno: [sql.Int, org.div_sno] })).recordset);
  const dp1 = await inline("SELECT DISTINCT dept_sno, dept_name, dept_code FROM vw_company_basic_details WHERE com_sno = @c AND div_sno = @d AND brn_sno = @b AND dept_sno IS NOT NULL ORDER BY dept_name", { c: [sql.Int, org.com_sno], d: [sql.Int, org.div_sno], b: [sql.Int, org.brn_sno] });
  same("GetDepartmentsByHierarchy", dp1.recordset, (await proc("sp_nt_GetDepartmentsByHierarchy", { com_sno: [sql.Int, org.com_sno], div_sno: [sql.Int, org.div_sno], brn_sno: [sql.Int, org.brn_sno] })).recordset);

  // ── KYC ──
  const kc1 = await inline("SELECT company_name, email, supp_code FROM kyc_basic_info WHERE kyc_basic_info_sno = @k", { k: [sql.Int, kyc.kyc_basic_info_sno] });
  const kp1 = await proc("sp_nt_GetKycSupplierContact", { kyc_basic_info_sno: [sql.Int, kyc.kyc_basic_info_sno] });
  same("GetKycSupplierContact", kc1.recordset, kp1.recordset);
  ok("GetKycSupplierContact returns a row", kp1.recordset.length === 1);
  same("GetKycSupplierContact (missing id)", [], (await proc("sp_nt_GetKycSupplierContact", { kyc_basic_info_sno: [sql.Int, -1] })).recordset);

  const vinl = `SELECT d.dept_sno FROM dept_master d JOIN branch_master b ON b.brn_sno = d.brn_sno JOIN division_master v ON v.div_sno = b.div_sno
    WHERE d.dept_sno = @dept_sno AND d.brn_sno = @brn_sno AND b.div_sno = @div_sno AND v.com_sno = @com_sno AND d.is_active = 'Y' AND b.is_active = 'Y' AND v.is_active = 'Y'`;
  const mk = (c, d, b, p) => ({ com_sno: [sql.Int, c], div_sno: [sql.Int, d], brn_sno: [sql.Int, b], dept_sno: [sql.Int, p] });
  for (const [label, m] of [["valid chain", [org.com_sno, org.div_sno, org.brn_sno, org.dept_sno]], ["wrong branch", [org.com_sno, org.div_sno, -5, org.dept_sno]], ["wrong company", [-9, org.div_sno, org.brn_sno, org.dept_sno]]]) {
    const a = await inline(vinl, mk(...m)); const b = await proc("sp_nt_ValidateKycOrgMapping", mk(...m));
    same(`ValidateKycOrgMapping ${label}`, a.recordset, b.recordset);
    if (label === "valid chain") ok("ValidateKycOrgMapping valid chain returns a row", b.recordset.length === 1);
    else ok(`ValidateKycOrgMapping ${label} returns no row`, b.recordset.length === 0);
  }

  const before = (await inline("SELECT COUNT(*) n FROM kyc_cmp_info WHERE kyc_basic_info_sno = @k", { k: [sql.Int, kyc.kyc_basic_info_sno] })).recordset[0].n;
  const ins = await proc("sp_nt_InsertKycOrgMapping", { kyc_basic_info_sno: [sql.Int, kyc.kyc_basic_info_sno], com_sno: [sql.Int, org.com_sno], div_sno: [sql.Int, org.div_sno], brn_sno: [sql.Int, org.brn_sno], dept_sno: [sql.Int, org.dept_sno], is_primary: [sql.Char(1), "Y"], created_by: [sql.NVarChar(100), "SQL158TEST"] });
  ok("InsertKycOrgMapping returns kyc_cmp_sno", ins.recordset.length === 1 && Number.isInteger(ins.recordset[0].kyc_cmp_sno), j(ins.recordset));
  const after = (await inline("SELECT COUNT(*) n FROM kyc_cmp_info WHERE kyc_basic_info_sno = @k", { k: [sql.Int, kyc.kyc_basic_info_sno] })).recordset[0].n;
  ok("InsertKycOrgMapping added exactly one row", after === before + 1);
  const row = (await inline("SELECT is_primary, created_by, is_active, created_date FROM kyc_cmp_info WHERE kyc_cmp_sno = @i", { i: [sql.Int, ins.recordset[0].kyc_cmp_sno] })).recordset[0];
  ok("InsertKycOrgMapping row values (Y / SQL158TEST / Y / today)", row.is_primary === "Y" && row.created_by === "SQL158TEST" && row.is_active === "Y" && Math.abs(Date.now() - new Date(row.created_date).getTime()) < 36 * 3600e3, j(row));
  const oinl = `SELECT k.kyc_cmp_sno, k.com_sno, k.div_sno, k.brn_sno, k.dept_sno, k.is_primary, c.com_name, v.div_name, b.brn_name, d.dept_name
    FROM kyc_cmp_info k JOIN company_master c ON c.com_sno = k.com_sno JOIN division_master v ON v.div_sno = k.div_sno JOIN branch_master b ON b.brn_sno = k.brn_sno JOIN dept_master d ON d.dept_sno = k.dept_sno
    WHERE k.kyc_basic_info_sno = @k AND k.is_active = 'Y' ORDER BY k.is_primary DESC, k.kyc_cmp_sno`;
  const om1 = await inline(oinl, { k: [sql.Int, kyc.kyc_basic_info_sno] });
  const om2 = await proc("sp_nt_GetKycOrgMappings", { kyc_basic_info_sno: [sql.Int, kyc.kyc_basic_info_sno] });
  same("GetKycOrgMappings (with the test row)", om1.recordset, om2.recordset);
  ok("GetKycOrgMappings sees the inserted row", om2.recordset.length === after);

  // ── PR ──
  for (const variant of ["NORMAL", "VENDOR_DRIVEN"]) {
    const text = `DECLARE @entity VARCHAR(50) = CASE WHEN @variant = 'VENDOR_DRIVEN' THEN 'VendorDrivenPurchaseRequisition' ELSE 'PurchaseRequisition' END;
      IF OBJECT_ID('dbo.fn_resolve_approval_entity') IS NOT NULL
        EXEC sp_executesql N'SELECT @e = dbo.fn_resolve_approval_entity(''PurchaseRequisition'', @v)', N'@v VARCHAR(50), @e VARCHAR(50) OUTPUT', @v = @variant, @e = @entity OUTPUT;
      SELECT DISTINCT wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno FROM dbo.workflow_types wt INNER JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
      WHERE awm.entity_type = @entity AND awm.is_active = 'Y' AND wt.is_active = 'Y' AND wt.dept_sno IS NOT NULL;`;
    const a = await inline(text, { variant: [sql.VarChar(30), variant] });
    const b = await proc("sp_nt_GetPrWorkflowDepartments", { variant: [sql.VarChar(30), variant] });
    same(`GetPrWorkflowDepartments ${variant}`, a.recordset, b.recordset);
  }

  // ── Purchase team ──
  const sqs = (await inline("SELECT TOP 12 sq_basic_sno FROM supplier_quotation_info ORDER BY sq_basic_sno DESC")).recordset.map((x) => x.sq_basic_sno).concat([-1]);
  for (const s of sqs) {
    const a = await inline(`SELECT sq.status, sq.approver_ecno, (SELECT TOP 1 ws.stage_order_json FROM workflow_stage ws WHERE ws.workflow_types_id = sq.workflow_types_id AND ws.is_active = 'Y') AS stage_order_json
      FROM supplier_quotation_info sq WHERE sq.sq_basic_sno = @s AND sq.is_active = 1`, { s: [sql.Int, s] });
    const b = await proc("sp_nt_GetQuotationSelectionState", { sq_basic_sno: [sql.Int, s] });
    same(`GetQuotationSelectionState sq=${s}`, a.recordset, b.recordset);
  }
  same("GetPoTermsConditions", (await inline("SELECT terms_conditions FROM po_request_info WHERE po_basic_sno = @p", { p: [sql.Int, po.po_basic_sno] })).recordset,
       (await proc("sp_nt_GetPoTermsConditions", { po_basic_sno: [sql.Int, po.po_basic_sno] })).recordset);
  same("GetPoVendorSno", (await inline("SELECT vendor_sno FROM dbo.po_request_info WHERE po_basic_sno = @p", { p: [sql.Int, poAny.po_basic_sno] })).recordset,
       (await proc("sp_nt_GetPoVendorSno", { po_basic_sno: [sql.Int, poAny.po_basic_sno] })).recordset);
  const url = "ftp://example.test/po/158-verify.pdf";
  await proc("sp_nt_SavePoPdfUrl", { po_basic_sno: [sql.Int, poAny.po_basic_sno], url: [sql.NVarChar(500), url] });
  ok("SavePoPdfUrl stored the url", (await inline("SELECT po_pdf_url FROM po_request_info WHERE po_basic_sno = @p", { p: [sql.Int, poAny.po_basic_sno] })).recordset[0].po_pdf_url === url);
  for (const v of (await inline("SELECT DISTINCT TOP 6 kyc_basic_info_sno v FROM kyc_bank_info")).recordset.map((x) => x.v).concat([-1])) {
    const a = await inline(`SELECT TOP 1 b.ac_holder_name, b.ac_number, b.ifsc, b.bank_name, b.bank_branch_name FROM kyc_bank_info b WHERE b.kyc_basic_info_sno = @v AND ISNULL(b.is_active, 'Y') <> 'N'
      ORDER BY CASE WHEN b.is_primary = 'Y' THEN 0 ELSE 1 END, b.kyc_address_sno`, { v: [sql.Int, v] });
    same(`GetVendorPrimaryBank vendor=${v}`, a.recordset, (await proc("sp_nt_GetVendorPrimaryBank", { vendor_sno: [sql.Int, v] })).recordset);
  }

  // ── grn-service ──
  const grns = (await inline("SELECT TOP 15 grn_basic_sno FROM grn_basic_info ORDER BY grn_basic_sno DESC")).recordset.map((x) => x.grn_basic_sno);
  const gi = await inline(`SELECT grn_basic_sno, CONVERT(VARCHAR(10), invoice_date, 120) AS invoice_date, invoice_amount, invoice_doc_url, invoice_taxable_value FROM dbo.grn_basic_info WHERE grn_basic_sno IN (${grns.join(",")})`);
  same("GetGrnInvoiceDetails", gi.recordset, (await proc("sp_nt_GetGrnInvoiceDetails", jsonIn({ grn_basic_snos: grns }))).recordset);

  const pk = await one("SELECT TOP 1 pm.prod_sno FROM dbo.product_master pm WHERE pm.prod_uom_con_factor > 0 ORDER BY pm.prod_sno");
  const prodSnos = [pk.prod_sno, ...(await inline("SELECT TOP 10 prod_sno FROM dbo.product_master ORDER BY prod_sno")).recordset.map((x) => x.prod_sno)];
  const names = ["liter", "milliliter", "tin", "kg", "gram", "nos"];
  const ui = await inline(`SELECT um.uom_name, pm.prod_uom_con_factor AS factor FROM dbo.product_master pm JOIN dbo.uom_master um ON um.uom_sno = pm.uom_sno WHERE pm.prod_sno = @prod_sno AND pm.prod_uom_con_factor > 0;
      SELECT LOWER(LTRIM(RTRIM(uom_name))) AS unit_key, uom_class, uom_con_factor FROM dbo.uom_master WHERE LOWER(LTRIM(RTRIM(uom_name))) IN (SELECT value FROM OPENJSON(@names));`,
    { prod_sno: [sql.Int, pk.prod_sno], names: [sql.NVarChar(sql.MAX), JSON.stringify(names)] });
  const up = await proc("sp_nt_GetUnitConversionInfo", jsonIn({ prod_sno: pk.prod_sno, names }));
  same("GetUnitConversionInfo recordset 1 (pack)", ui.recordsets[0], up.recordsets[0]);
  same("GetUnitConversionInfo recordset 2 (units)", ui.recordsets[1], up.recordsets[1]);
  ok("GetUnitConversionInfo returns 2 recordsets", up.recordsets.length === 2);
  const pu = await inline(`SELECT pm.prod_sno, um.uom_name AS pack_uom_name, pm.prod_uom_con_factor AS pack_factor FROM dbo.product_master pm JOIN dbo.uom_master um ON um.uom_sno = pm.uom_sno
      WHERE pm.prod_uom_con_factor > 0 AND pm.prod_sno IN (SELECT CAST(value AS INT) FROM OPENJSON(@ids));`, { ids: [sql.NVarChar(sql.MAX), JSON.stringify(prodSnos)] });
  same("GetProductPackUnits", pu.recordset, (await proc("sp_nt_GetProductPackUnits", jsonIn({ prod_snos: prodSnos }))).recordset);

  const banks = (await inline("SELECT payment_bank_sno FROM dbo.payment_bank_master")).recordset.map((x) => x.payment_bank_sno).concat([-1]);
  for (const id of banks) {
    const head = await inline(`SELECT f.format_sno, f.format_name, f.delimiter, f.has_header, f.line_ending, f.quote_text, m.ac_holder_name, m.ifsc FROM dbo.payment_bank_master m
      JOIN dbo.bank_file_format f ON f.format_sno = m.file_format_sno AND f.is_active = 'Y' WHERE m.payment_bank_sno = ${id}`);
    const cols = head.recordset[0] ? await inline(`SELECT position, header_text, source_field, fixed_value, max_len, pad_side, pad_char, date_format FROM dbo.bank_file_format_column WHERE format_sno = ${head.recordset[0].format_sno} AND is_active = 'Y' ORDER BY position`) : { recordset: [] };
    const p = await proc("sp_nt_GetBankFileLayout", jsonIn({ payment_bank_sno: id }));
    same(`GetBankFileLayout bank=${id} header`, head.recordset, p.recordsets[0]);
    same(`GetBankFileLayout bank=${id} columns`, cols.recordset, p.recordsets[1]);
  }

  const orgSql = `SELECT iad.invoice_alloc_sno AS bill_sno, IIF(i.com_sno IS NULL, p.com_sno, i.com_sno) AS com_sno, IIF(i.com_sno IS NULL, p.div_sno, i.div_sno) AS div_sno,
      IIF(i.com_sno IS NULL, p.brn_sno, i.brn_sno) AS brn_sno, c.com_name FROM dbo.invoice_allocation_details iad JOIN dbo.invoice_info i ON i.invoice_sno = iad.invoice_sno
      LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = i.po_basic_sno LEFT JOIN dbo.company_master c ON c.com_sno = IIF(i.com_sno IS NULL, p.com_sno, i.com_sno) WHERE iad.is_active = 'Y'`;
  const allOrgs = await inline(orgSql);
  same("GetPayableBillOrgs (all)", allOrgs.recordset, (await proc("sp_nt_GetPayableBillOrgs")).recordset);
  const someBills = allOrgs.recordset.slice(0, 7).map((x) => x.bill_sno);
  same("GetPayableBillOrgs (filtered = subset of all)", allOrgs.recordset.filter((x) => someBills.includes(x.bill_sno)), (await proc("sp_nt_GetPayableBillOrgs", jsonIn({ bill_snos: someBills }))).recordset);
  same("GetPayableBillOrgs (empty filter = nothing)", [], (await proc("sp_nt_GetPayableBillOrgs", jsonIn({ bill_snos: [] }))).recordset);

  const vendors = (await inline("SELECT TOP 8 kyc_basic_info_sno v FROM kyc_basic_info ORDER BY kyc_basic_info_sno")).recordset.map((x) => x.v);
  const pd = await inline(`DECLARE @v TABLE (vendor_sno INT PRIMARY KEY);
      INSERT INTO @v SELECT DISTINCT TRY_CAST(value AS INT) FROM OPENJSON(@vendors) WHERE TRY_CAST(value AS INT) IS NOT NULL;
      SELECT k.kyc_basic_info_sno AS vendor_sno, NULLIF(LTRIM(RTRIM(k.payment_instructions)), '') AS payment_instructions FROM dbo.kyc_basic_info k JOIN @v v ON v.vendor_sno = k.kyc_basic_info_sno;
      IF OBJECT_ID('dbo.kyc_portal_detail_log', 'U') IS NOT NULL
        SELECT x.vendor_sno, x.changed_by AS portal_edited_by, x.changed_at AS portal_edited_at FROM (SELECT l.kyc_basic_info_sno AS vendor_sno, l.changed_by, l.changed_at,
          ROW_NUMBER() OVER (PARTITION BY l.kyc_basic_info_sno ORDER BY l.log_sno DESC) AS rn FROM dbo.kyc_portal_detail_log l JOIN @v v ON v.vendor_sno = l.kyc_basic_info_sno) x WHERE x.rn = 1;`,
    { vendors: [sql.NVarChar(sql.MAX), JSON.stringify(vendors)] });
  const pdp = await proc("sp_nt_GetSupplierPortalDetails", jsonIn({ vendors }));
  same("GetSupplierPortalDetails recordset 1", pd.recordsets[0], pdp.recordsets[0]);
  same("GetSupplierPortalDetails recordset 2", pd.recordsets[1], pdp.recordsets[1]);

  same("GetGstHeldByInvoice", (await inline("SELECT invoice_sno, SUM(gst_amount) AS gst_held FROM dbo.payment_gst_pending WHERE status = 'Awaiting 2B' GROUP BY invoice_sno")).recordset,
       (await proc("sp_nt_GetGstHeldByInvoice")).recordset);

  const batches = (await inline("SELECT TOP 20 batch_sno FROM dbo.payment_batch ORDER BY batch_sno DESC")).recordset.map((x) => x.batch_sno);
  const bp = await inline(`SELECT i.batch_sno, STRING_AGG(CAST(ISNULL(i.vendor_name, N'') AS NVARCHAR(MAX)), NCHAR(31)) WITHIN GROUP (ORDER BY i.line_no) AS vendor_names,
      STRING_AGG(CAST(ISNULL(i.supp_code, N'') AS NVARCHAR(MAX)), NCHAR(31)) WITHIN GROUP (ORDER BY i.line_no) AS supp_codes,
      STRING_AGG(CAST(p.payment_no AS NVARCHAR(MAX)), NCHAR(31)) WITHIN GROUP (ORDER BY i.line_no) AS payment_nos
      FROM dbo.payment_batch_item i JOIN dbo.payment_info p ON p.payment_sno = i.payment_sno WHERE i.batch_sno IN (SELECT TRY_CAST([value] AS INT) FROM OPENJSON(@ids)) GROUP BY i.batch_sno`,
    { ids: [sql.NVarChar(sql.MAX), JSON.stringify(batches)] });
  same("GetPaymentBatchPayees", bp.recordset, (await proc("sp_nt_GetPaymentBatchPayees", jsonIn({ batch_snos: batches }))).recordset);

  // schema probes: every one must equal the old inline probe
  const probes = {
    BANK_FILE: "SELECT CASE WHEN COL_LENGTH('dbo.payment_batch', 'file_no') IS NOT NULL AND OBJECT_ID('dbo.sp_nt_GetPaymentSenders') IS NOT NULL AND OBJECT_ID('dbo.payment_file_creation_no') IS NOT NULL THEN 1 ELSE 0 END AS ready",
    REVERSE_FILE: "SELECT CASE WHEN COL_LENGTH('dbo.payment_batch_item', 'returned_to_run') IS NOT NULL AND OBJECT_ID('dbo.sp_nt_ApplyPaymentReverseFile') IS NOT NULL THEN 1 ELSE 0 END AS ready",
    PORTAL_EDIT: "SELECT CASE WHEN OBJECT_ID('dbo.sp_nt_UpdateSupplierPortalDetails') IS NOT NULL THEN 1 ELSE 0 END AS ready",
    STATUTORY: "SELECT CASE WHEN OBJECT_ID('dbo.sp_nt_CreateStatutoryBatch') IS NOT NULL AND OBJECT_ID('dbo.statutory_payable') IS NOT NULL THEN 1 ELSE 0 END AS ready",
    STATUTORY_AGREEMENT_DUES: "SELECT CASE WHEN OBJECT_ID('dbo.sp_nt_EnterStatutoryAgreementAmount') IS NOT NULL THEN 1 ELSE 0 END AS ready",
    STATUTORY_ONLINE: "SELECT CASE WHEN OBJECT_ID('dbo.sp_nt_RecordStatutoryOnlinePayment') IS NOT NULL THEN 1 ELSE 0 END AS ready",
  };
  for (const [feature, q] of Object.entries(probes)) {
    const a = (await inline(q)).recordset[0].ready; const b = (await proc("sp_nt_CheckPaymentSchemaReady", jsonIn({ feature }))).recordset[0].ready;
    ok(`CheckPaymentSchemaReady ${feature}`, Boolean(a) === Boolean(b), `inline=${a} proc=${b}`);
  }

  // ── payment-service ──
  ok("Ping", (await proc("sp_nt_Ping")).recordset[0].ok === 1);
  const idem = (u, k) => ({ created_by: [sql.VarChar(50), u], idem_key: [sql.VarChar(100), k] });
  const H1 = "a".repeat(64), H2 = "b".repeat(64);
  const c1x = (await proc("sp_nt_ClaimPaymentIdempotencyKey", { ...idem("U1", "key-0001"), request_hash: [sql.Char(64), H1] })).recordset[0];
  ok("Idempotency: first claim wins", c1x.claimed === true && c1x.status === "PENDING", j(c1x));
  const c2x = (await proc("sp_nt_ClaimPaymentIdempotencyKey", { ...idem("U1", "key-0001"), request_hash: [sql.Char(64), H1] })).recordset[0];
  ok("Idempotency: same key while PENDING -> not claimed, status PENDING, same hash", c2x.claimed === false && c2x.status === "PENDING" && c2x.request_hash === H1, j(c2x));
  const c3x = (await proc("sp_nt_ClaimPaymentIdempotencyKey", { ...idem("U2", "key-0001"), request_hash: [sql.Char(64), H2] })).recordset[0];
  ok("Idempotency: the key is scoped per user", c3x.claimed === true);
  await proc("sp_nt_FailPaymentIdempotencyKey", idem("U1", "key-0001"));
  ok("Idempotency: FAILED after fail", (await inline("SELECT status FROM dbo.payment_idempotency WHERE created_by='U1' AND idem_key='key-0001'")).recordset[0].status === "FAILED");
  const c4x = (await proc("sp_nt_ClaimPaymentIdempotencyKey", { ...idem("U1", "key-0001"), request_hash: [sql.Char(64), H2] })).recordset[0];
  const st = (await inline("SELECT status, request_hash FROM dbo.payment_idempotency WHERE created_by='U1' AND idem_key='key-0001'")).recordset[0];
  ok("Idempotency: a FAILED claim is re-claimed with the new hash", c4x.claimed === true && st.status === "PENDING" && st.request_hash === H2, j(st));
  await proc("sp_nt_CompletePaymentIdempotencyKey", { ...idem("U1", "key-0001"), payment_sno: [sql.Int, 42], response_json: [sql.NVarChar(sql.MAX), JSON.stringify({ ok: true, payment_sno: 42 })] });
  const c5x = (await proc("sp_nt_ClaimPaymentIdempotencyKey", { ...idem("U1", "key-0001"), request_hash: [sql.Char(64), H2] })).recordset[0];
  ok("Idempotency: DONE replays the stored response", c5x.claimed === false && c5x.status === "DONE" && JSON.parse(c5x.response_json).payment_sno === 42, j(c5x));
  await proc("sp_nt_FailPaymentIdempotencyKey", idem("U1", "key-0001"));
  ok("Idempotency: Fail never downgrades a DONE key", (await inline("SELECT status FROM dbo.payment_idempotency WHERE created_by='U1' AND idem_key='key-0001'")).recordset[0].status === "DONE");

  // ── error path last ──
  let err = null;
  try { await proc("sp_nt_CheckPaymentSchemaReady", jsonIn({ feature: "NOPE" })); } catch (e) { err = e; }
  ok("CheckPaymentSchemaReady unknown feature -> error 57310", err?.number === 57310 || err?.originalError?.info?.number === 57310, err?.message);
} catch (e) {
  fail++; console.log("FAIL  harness crashed:", e.message);
} finally {
  await tx.rollback();
  const left = await pool.request().query("SELECT (SELECT COUNT(*) FROM sys.objects WHERE name IN ('sp_nt_GetBasicDetailsEmployee','sp_nt_GetGrnInvoiceDetails','sp_nt_ClaimPaymentIdempotencyKey','sp_nt_Ping')) AS procs_left, OBJECT_ID('dbo.payment_idempotency') AS idem_tbl");
  console.log(`\nrolled back. procs still present after rollback: ${left.recordset[0].procs_left} (expected 0), payment_idempotency: ${left.recordset[0].idem_tbl} (expected null)`);
  console.log(`\n${pass} passed, ${fail} failed`);
  await pool.close();
  process.exit(fail ? 1 : 0);
}
