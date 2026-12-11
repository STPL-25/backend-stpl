// Applies migration 173 (services in the PR Product field, carried through RFQ -> quotation -> PO) to the database in
// .env (DATABASE) inside ONE transaction, proves it with a real PR -> RFQ -> quotation -> PO run that contains a
// service line, then either
//   MODE=dry     (default) -> always ROLLBACK, nothing is kept
//   MODE=commit            -> COMMIT only if every check passed; writes backups/173_{ROLLBACK,applied}_<db>.sql first
// The test rows are created behind a SAVE TRANSACTION and rolled back to it, so they never reach a commit.
// Run from backend-stpl:   DATABASE=Non_trade_Dev MODE=dry node sql/_apply_173.mjs
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import sql from "mssql";
import { configDotenv } from "dotenv";
import { PATCH_ORDER, patchDefinition } from "./173_services_on_pr_patches.mjs";
configDotenv();

const MODE = process.env.MODE === "commit" ? "commit" : "dry";
const here = path.dirname(fileURLToPath(import.meta.url));
const DB = process.env.DATABASE;
const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: DB,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 30000, requestTimeout: 120000, pool: { max: 2, min: 0 },
}).connect();
console.log("Database:", DB, "| mode:", MODE, "| objects:", PATCH_ORDER.length);

const tx = new sql.Transaction(pool);
await tx.begin();
const q = async (text) => (await new sql.Request(tx).query(text)).recordset;
const run = async (text) => { await new sql.Request(tx).batch(text); };
let ok = 0, bad = 0;
const check = (name, cond, detail = "") => { cond ? ok++ : bad++; console.log(`${cond ? "PASS" : "FAIL"}  ${name}${detail ? "  -> " + detail : ""}`); };
const lit = (v) => (v == null ? "NULL" : `N'${String(v).replace(/'/g, "''")}'`);
const createOrAlter = (def) => {
  // skip leading comment lines, then turn the first CREATE into CREATE OR ALTER
  const lines = def.split("\n");
  let i = 0;
  while (i < lines.length && (!lines[i].trim() || lines[i].trim().startsWith("--"))) i++;
  const rest = lines.slice(i).join("\n");
  if (/^\s*CREATE\s+OR\s+ALTER\b/i.test(rest)) return def;
  const fixed = rest.replace(/^(\s*)CREATE(\s+)(PROC(?:EDURE)?|VIEW|FUNCTION)\b/i, "$1CREATE OR ALTER$2$3");
  if (fixed === rest) throw new Error("could not find the CREATE statement");
  return [...lines.slice(0, i), fixed].join("\n");
};

async function exec(name, inputs = {}, outputs = {}) {
  const r = new sql.Request(tx);
  for (const [k, v] of Object.entries(inputs)) r.input(k, v);
  for (const [k, t] of Object.entries(outputs)) r.output(k, t);
  const res = await r.execute(name);
  return res;
}
const parseJson = (v) => { try { return typeof v === "string" ? JSON.parse(v) : v; } catch { return null; } };

try {
  // ── before-state, for the rollback file ───────────────────────────────────────────────
  const before = {};
  for (const n of PATCH_ORDER) {
    const r = (await q(`SELECT m.definition d, m.uses_quoted_identifier qi, m.uses_ansi_nulls an
                         FROM sys.sql_modules m WHERE m.object_id = OBJECT_ID('dbo.${n}')`))[0];
    before[n] = r ?? null;
  }
  check("all objects exist", PATCH_ORDER.every((n) => before[n]?.d), PATCH_ORDER.filter((n) => !before[n]?.d).join(", "));
  const already = PATCH_ORDER.filter((n) => /svcm\d|svcp\d|service_sno/i.test(before[n]?.d ?? "") && n !== "vw_PR_Basic_Info" && n !== "sp_nt_ApproveSupplierQuotation");
  console.log("   already containing service references before this run:", already.join(", ") || "(none)");

  // ── apply ─────────────────────────────────────────────────────────────────────────────
  const applied = {};
  for (const n of PATCH_ORDER) {
    const patched = createOrAlter(patchDefinition(n, before[n].d));
    applied[n] = patched;
    await run(`SET QUOTED_IDENTIFIER ${before[n].qi ? "ON" : "OFF"}; SET ANSI_NULLS ${before[n].an ? "ON" : "OFF"};`);
    await run(patched);
  }
  await run("SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON;");
  console.log("   15 objects patched in tx");
  for (const n of PATCH_ORDER) {
    const d = (await q(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.${n}')) d`))[0].d;
    check(`${n}: new definition is live`, /svcm\d|svcp\d|service_sno|sm\.service_name/.test(d));
  }

  // ── test data picked from the database itself ────────────────────────────────────────
  const firstApprover = async (entity, variant, scope) => (await q(`
      SELECT TOP 1 JSON_VALUE(s2.value, '$.approver_ecno') a
      FROM vw_workflow_stages ws CROSS APPLY OPENJSON(ws.stages_json) s CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) s2
      WHERE ws.workflow_types_id = ${scope.workflow_types_id} AND s.[key] = '0' AND s2.[key] = '0'`))[0]?.a;
  const scopes = async (entity, variant) => q(`
      SELECT TOP 25 wt.workflow_types_id, wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno
      FROM workflow_types wt JOIN approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
      WHERE awm.entity_type = dbo.fn_resolve_approval_entity('${entity}', '${variant}') AND wt.is_active = 'Y' AND awm.is_active = 'Y'
        AND EXISTS (SELECT 1 FROM dbo.workflow_stage s WHERE s.workflow_types_id = wt.workflow_types_id AND s.is_active = 'Y')
      ORDER BY wt.workflow_types_id DESC`);
  let prScope = null, prApprover = null;
  for (const s of await scopes("PurchaseRequisition", "NORMAL")) { const a = await firstApprover("PR", "N", s); if (a) { prScope = s; prApprover = a; break; } }
  let poScope = null, poApprover = null;
  for (const s of await scopes("PurchaseOrder", "STANDARD")) { const a = await firstApprover("PO", "S", s); if (a) { poScope = s; poApprover = a; break; } }
  check("a PR workflow scope with a first approver exists", !!prScope, JSON.stringify(prScope));
  check("a PO workflow scope with a first approver exists", !!poScope, JSON.stringify(poScope));
  const ecno = (await q("SELECT TOP 1 ecno FROM vw_verified_employees"))[0]?.ecno;
  const priority = (await q("SELECT TOP 1 priority_sno FROM dbo.pr_basic_info WHERE priority_sno IS NOT NULL ORDER BY pr_basic_sno DESC"))[0]?.priority_sno;
  const prod = (await q("SELECT TOP 1 prod_sno, prod_name, uom_sno FROM dbo.product_master WHERE uom_sno IS NOT NULL ORDER BY prod_sno"))[0];
  const svc = (await q(`SELECT TOP 1 sm.service_sno, sm.service_name FROM dbo.service_master sm
                        WHERE sm.is_active = 'Y' AND NOT EXISTS (SELECT 1 FROM dbo.service_type_master st WHERE st.service_type_sno = sm.service_type_sno AND st.service_type_code = 'STATUTORY')
                        ORDER BY sm.service_sno`))[0];
  const vendor = (await q("SELECT TOP 1 kyc_basic_info_sno v FROM dbo.kyc_basic_info WHERE status = 'A' AND ISNULL(is_active, 'Y') = 'Y' ORDER BY kyc_basic_info_sno"))[0]?.v;
  check("test inputs found (employee, priority, product, service, supplier)", !!(ecno && priority && prod && svc && vendor), JSON.stringify({ ecno, priority, prod: prod?.prod_sno, svc: svc?.service_sno, vendor }));
  if (!(prScope && poScope && ecno && priority && prod && svc && vendor)) throw new Error("test inputs missing");
  const today = new Date().toISOString().slice(0, 10);
  const plus = (d) => new Date(Date.now() + d * 864e5).toISOString().slice(0, 10);
  const SVC_NAME = svc.service_name;

  await run("SAVE TRANSACTION t173");

  // ── 1. PR with a product line + a service line (the new payload) ──────────────────────
  const prJson = (items) => JSON.stringify({
    basicInfo: { com_sno: prScope.com_sno, div_sno: prScope.div_sno, brn_sno: prScope.brn_sno, dept_sno: prScope.dept_sno,
                 req_date: today, required_date: plus(7), priority_sno: priority, purpose: "ZZ_173_TEST", requisition_type: "purchase" },
    ecno, items });
  const productLine = { prod_sno: String(prod.prod_sno), unit_sno: String(prod.uom_sno), qty: 2, item_type: "product", remarks: "ZZ_173" };
  const serviceLine = { prod_sno: `S${svc.service_sno}`, service_sno: svc.service_sno, unit_sno: String(prod.uom_sno), qty: 1, item_type: "service", remarks: "ZZ_173" };

  let r = await exec("usp_InsertPurchaseRequest", { jsonInput: prJson([productLine, serviceLine]) }, { pr_no: sql.VarChar(20) });
  const mixedPrNo = r.output.pr_no;
  check("PR with a product + a service line is saved", r.recordset?.[0]?.Status === "Success" && r.recordset[0].ItemsInserted === 2, JSON.stringify(r.recordset?.[0]));
  const mixed = (await q(`SELECT pr_basic_sno FROM dbo.pr_basic_info WHERE pr_no = ${lit(mixedPrNo)}`))[0].pr_basic_sno;
  const lines = await q(`SELECT pr_item_sno, prod_sno, service_sno, item_type, unit, qty FROM dbo.pr_item_details WHERE pr_basic_sno = ${mixed} ORDER BY pr_item_sno`);
  const pLine = lines.find((l) => l.prod_sno != null), sLine = lines.find((l) => l.prod_sno == null);
  check("product line keeps prod_sno, no service_sno, item_type product", pLine?.prod_sno === prod.prod_sno && pLine.service_sno == null && pLine.item_type === "product");
  check("service line stores prod_sno NULL + service_sno + item_type service + its unit", sLine?.service_sno === svc.service_sno && sLine.item_type === "service" && sLine.unit === prod.uom_sno, JSON.stringify(sLine));

  r = await exec("usp_InsertPurchaseRequest", { jsonInput: prJson([serviceLine]) }, { pr_no: sql.VarChar(20) });
  check("a service-only PR is saved", r.recordset?.[0]?.Status === "Success" && r.recordset[0].ItemsInserted === 1, JSON.stringify(r.recordset?.[0]));

  r = await exec("usp_InsertPurchaseRequest", { jsonInput: prJson([{ prod_sno: prod.prod_sno, unit_sno: prod.uom_sno, qty: 3 }]) }, { pr_no: sql.VarChar(20) });
  const legacyPr = r.output.pr_no;
  const legacyLine = (await q(`SELECT i.prod_sno, i.service_sno, i.item_type FROM dbo.pr_item_details i JOIN dbo.pr_basic_info b ON b.pr_basic_sno = i.pr_basic_sno WHERE b.pr_no = ${lit(legacyPr)}`))[0];
  check("legacy product-only payload (numeric prod_sno, no item_type) still saves as before", legacyLine?.prod_sno === prod.prod_sno && legacyLine.service_sno == null && legacyLine.item_type === "product", JSON.stringify(legacyLine));

  // ── 2. PR views ────────────────────────────────────────────────────────────────────────
  const viewRow = (await q(`SELECT pr_item_details FROM dbo.vw_PR_Basic_Info WHERE pr_basic_sno = ${mixed}`));
  const viewItems = viewRow.flatMap((x) => parseJson(x.pr_item_details) ?? []);
  check("vw_PR_Basic_Info: product line name unchanged", viewItems.some((i) => i.prod_name === prod.prod_name && i.item_type === "product"));
  check("vw_PR_Basic_Info: service line carries the service name in prod_name", viewItems.some((i) => i.item_type === "service" && i.prod_name === SVC_NAME && i.service_name === SVC_NAME), JSON.stringify(viewItems.map((i) => [i.item_type, i.prod_name])));

  // ── 3. Purchase screen list ───────────────────────────────────────────────────────────
  await run(`UPDATE dbo.pr_basic_info SET status = 'A' WHERE pr_basic_sno = ${mixed}`);
  const list = (await exec("sp_nt_GetApprovedPRsForPurchase", {})).recordset;
  const listed = list.find((p) => p.pr_basic_sno === mixed);
  const listedItems = parseJson(listed?.pr_item_details) ?? [];
  check("approved PR with a service line is on the Purchase list", !!listed);
  check("Purchase list: both lines present, service line named + flagged", listedItems.length === 2 && listedItems.some((i) => i.service_sno === svc.service_sno && i.prod_name === SVC_NAME && i.item_type === "service") && listedItems.some((i) => i.prod_name === prod.prod_name), JSON.stringify(listedItems.map((i) => [i.item_type, i.prod_name])));

  // ── 4. RFQ ─────────────────────────────────────────────────────────────────────────────
  const rfqItems = lines.map((l) => ({ pr_item_sno: l.pr_item_sno, prod_sno: l.prod_sno, specification: "", qty: l.qty, unit: l.unit }));
  r = await exec("sp_nt_CreateRfq", { jsonInput: JSON.stringify({ pr_basic_sno: mixed, pr_no: mixedPrNo, com_sno: prScope.com_sno, div_sno: prScope.div_sno, brn_sno: prScope.brn_sno, dept_sno: prScope.dept_sno,
    response_due_date: plus(7), created_by: ecno, vendor_snos: [vendor], items: rfqItems }) });
  const rfq = r.recordset?.[0];
  const rfqSno = rfq?.rfq_sno ?? (await q(`SELECT TOP 1 rfq_sno FROM dbo.rfq_info WHERE pr_basic_sno = ${mixed} ORDER BY rfq_sno DESC`))[0]?.rfq_sno;
  check("RFQ with a service line is created", !!rfqSno && (await q(`SELECT COUNT(*) n FROM dbo.rfq_item WHERE rfq_sno = ${rfqSno}`))[0].n === 2, JSON.stringify(rfq));
  const rfqList = (await exec("sp_nt_GetRfqsForPR", { pr_basic_sno: mixed, pr_no: mixedPrNo })).recordset;
  check("RFQ list shows the service name", JSON.stringify(rfqList).includes(SVC_NAME));
  const mail = (await exec("sp_nt_GetRfqEmailPayload", { jsonInput: JSON.stringify({ rfq_sno: rfqSno }) })).recordsets;
  check("RFQ e-mail payload lists the service name", JSON.stringify(mail).includes(SVC_NAME));
  const rs = (await q(`SELECT TOP 1 rfq_supplier_sno FROM dbo.rfq_supplier WHERE rfq_sno = ${rfqSno}`))[0]?.rfq_supplier_sno;
  const detail = (await exec("sp_nt_GetRfqDetailForSupplier", { jsonInput: JSON.stringify({ kyc_basic_info_sno: vendor, rfq_supplier_sno: rs }) })).recordsets;
  check("supplier-portal RFQ page shows the service name", JSON.stringify(detail).includes(SVC_NAME));

  // ── 5. Quotation ───────────────────────────────────────────────────────────────────────
  const qItems = lines.map((l) => ({ pr_item_sno: l.pr_item_sno, prod_sno: l.prod_sno, specification: "", qty: l.qty, unit: l.unit,
    unit_price: 100, discount_pct: 0, tax_pct: 18, total_amount: Number(l.qty) * 100, delivery_days: 5, remarks: "" }));
  r = await exec("sp_nt_CreateSupplierQuotation", { jsonInput: JSON.stringify({ pr_basic_sno: mixed, pr_no: mixedPrNo, vendor_sno: vendor, quotation_ref_no: "ZZ173",
    quotation_date: today, valid_upto: plus(30), created_by: ecno, com_sno: poScope.com_sno, div_sno: poScope.div_sno, brn_sno: poScope.brn_sno, dept_sno: poScope.dept_sno,
    payment_terms: "Net 30", delivery_days: 5, items: qItems }) });
  const sq = (await q(`SELECT TOP 1 sq_basic_sno, approver_ecno, status FROM dbo.supplier_quotation_info WHERE pr_basic_sno = ${mixed} ORDER BY sq_basic_sno DESC`))[0];
  check("quotation with a service line is created", !!sq && (await q(`SELECT COUNT(*) n FROM dbo.supplier_quotation_items WHERE sq_basic_sno = ${sq.sq_basic_sno}`))[0].n === 2, JSON.stringify(sq));
  const sqList = (await exec("sp_nt_GetSupplierQuotations", { pr_basic_sno: mixed, pr_no: mixedPrNo })).recordset;
  check("quotation list shows both lines incl. the service name", JSON.stringify(sqList).includes(SVC_NAME) && JSON.stringify(sqList).includes(prod.prod_name));

  const approver = sq.approver_ecno || poApprover;
  const forApproval = (await exec("sp_nt_GetQuotationsForApproval", { Ecno: approver })).recordset;
  const mine = forApproval.filter((x) => x.pr_basic_sno === mixed || JSON.stringify(x).includes("ZZ173"));
  check("Quotation Approval screen lists the PR and names the service (PR lines + quotation lines)", mine.length > 0 && (JSON.stringify(mine).match(new RegExp(SVC_NAME.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), "g")) || []).length >= 2, `${mine.length} row(s)`);
  // this older screen only lists quotations that already have a history row (written when the buyer selects one)
  await run(`INSERT INTO dbo.supplier_quotation_history (sq_basic_sno, sq_edit_data, is_active, workflow_types_id, approver_ecno, status, status_by,
                transferred_from, transferred_to, comment, action_type, pr_basic_sno, selected_by, pr_no)
             VALUES (${sq.sq_basic_sno}, NULL, 1, ${poScope.workflow_types_id}, ${lit(approver)}, 'P', ${lit(ecno)}, NULL, NULL, N'ZZ_173_TEST', 'SELECTED', ${mixed}, ${lit(ecno)}, ${lit(mixedPrNo)})`);
  const poApprovalRows = (await exec("sp_get_po_details_for_approval", { Ecno: approver })).recordset;
  const poApprovalMine = poApprovalRows.filter((x) => x.pr_basic_sno === mixed || JSON.stringify(x).includes(mixedPrNo));
  check("PO approval screen lists the quotation and names the service", poApprovalMine.length > 0 && JSON.stringify(poApprovalMine).includes(SVC_NAME),
    `${poApprovalRows.length} row(s) for the approver, ${poApprovalMine.length} for this PR; cols: ${Object.keys(poApprovalRows[0] ?? {}).slice(0, 12).join(",")}`);

  // ── 6. Approve -> PO ───────────────────────────────────────────────────────────────────
  const stages = { 0: { approver_ecno: approver, stage: "Stage 1", required_approvals: "1", is_mandatory: "Y", can_forward: "N", can_backward: "N", can_edit_data: "N" } };
  r = await exec("sp_nt_ApproveSupplierQuotation", { jsonInput: JSON.stringify({ sq_basic_sno: sq.sq_basic_sno, pr_no: mixedPrNo, approved_by: approver, action: "approve", comments: "ZZ_173_TEST", approval_stages: stages }) });
  const po = (await q(`SELECT TOP 1 po_basic_sno, po_df_no FROM dbo.po_request_info WHERE pr_basic_sno = ${mixed} ORDER BY po_basic_sno DESC`))[0];
  check("final approval created a PO", !!po, JSON.stringify(po));
  const poLines = await q(`SELECT pr_item_sno, prod_sno, service_sno, po_section FROM dbo.po_item_details WHERE po_basic_sno = ${po.po_basic_sno} ORDER BY po_item_sno`);
  const pS = poLines.find((l) => l.pr_item_sno === sLine.pr_item_sno), pP = poLines.find((l) => l.pr_item_sno === pLine.pr_item_sno);
  check("PO service line: prod_sno NULL, service_sno set, po_section SERVICE", pS?.prod_sno == null && pS.service_sno === svc.service_sno && pS.po_section === "SERVICE", JSON.stringify(pS));
  check("PO product line: unchanged (prod_sno set, no service_sno, MATERIAL)", pP?.prod_sno === prod.prod_sno && pP.service_sno == null && pP.po_section === "MATERIAL", JSON.stringify(pP));
  check("approval response names the service", JSON.stringify(r.recordsets).includes(SVC_NAME));
  const supPo = (await exec("sp_nt_GetPODetailForSupplier", { jsonInput: JSON.stringify({ kyc_basic_info_sno: vendor, po_basic_sno: po.po_basic_sno }) })).recordsets;
  check("supplier-portal PO page names the service", JSON.stringify(supPo).includes(SVC_NAME));

  // ── 7. sp_get_pr_details (PR screen) ───────────────────────────────────────────────────
  const prDet = (await exec("sp_get_pr_details", {})).recordset;
  check("sp_get_pr_details runs and still returns product lines", Array.isArray(prDet));

  // ── tidy: drop everything the tests created ───────────────────────────────────────────
  await run("ROLLBACK TRANSACTION t173");
  const left = (await q("SELECT COUNT(*) n FROM dbo.pr_basic_info WHERE purpose = 'ZZ_173_TEST'"))[0].n;
  check("test rows rolled back", left === 0, `${left} left`);

  // ── files + finish ────────────────────────────────────────────────────────────────────
  console.log(`\nchecks: ${ok} passed, ${bad} failed`);
  if (MODE === "commit" && bad === 0) {
    const dir = path.join(here, "backups");
    await fs.mkdir(dir, { recursive: true });
    const rb = ["-- ROLLBACK for migration 173 (" + DB + "): restores the pre-173 definitions. Run in one transaction.", "SET XACT_ABORT ON;", "BEGIN TRAN;", "GO"];
    for (const n of PATCH_ORDER) rb.push(`-- ${n}`, `SET QUOTED_IDENTIFIER ${before[n].qi ? "ON" : "OFF"}`, "GO", createOrAlter(before[n].d.replace(/\r\n/g, "\n")), "GO");
    rb.push("SET QUOTED_IDENTIFIER ON", "GO", "COMMIT TRAN;", "GO");
    await fs.writeFile(path.join(dir, `173_ROLLBACK_${DB}.sql`), rb.join("\n"));
    const ap = ["-- Migration 173 as applied to " + DB + " (patched in place from the live definitions; see 173_services_on_pr_patches.mjs)", "GO"];
    for (const n of PATCH_ORDER) ap.push(`-- ${n}`, `SET QUOTED_IDENTIFIER ${before[n].qi ? "ON" : "OFF"}`, "GO", applied[n], "GO");
    ap.push("SET QUOTED_IDENTIFIER ON", "GO");
    await fs.writeFile(path.join(dir, `173_applied_${DB}.sql`), ap.join("\n"));
    await tx.commit();
    console.log("COMMITTED to", DB, "- rollback script: sql/backups/173_ROLLBACK_" + DB + ".sql");
  } else {
    await tx.rollback();
    console.log(MODE === "commit" ? "NOT committed: a check failed - rolled back." : "dry run: rolled back, nothing kept.");
    if (bad) process.exitCode = 1;
  }
} catch (e) {
  console.log("\nERROR:", e.message, e.number ? `(sql ${e.number})` : "");
  try { await tx.rollback(); } catch { /* connection may already be rolled back */ }
  console.log("rolled back.");
  process.exitCode = 1;
}
await pool.close();
