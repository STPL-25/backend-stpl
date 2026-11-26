// Verifies sql/161 (freight Pay / To Pay). The migration is applied INSIDE every transaction below and ALWAYS rolled back,
// so nothing is left behind.   node sql/_verify_161.mjs            (run from the backend-stpl directory)
//   node sql/_verify_161.mjs apply   -> only COMMITS the migration (no data calls), after the verification passed.
//   node sql/_verify_161.mjs post    -> re-runs the checks against the already-migrated Dev DB (nothing applied in the tx).
import fs from "node:fs/promises";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
if (process.env.DATABASE !== "Non_trade_Dev") { console.error("Refusing: not Non_trade_Dev (", process.env.DATABASE, ")"); process.exit(1); }
const MODE = process.argv[2] || "verify";
const pool = await new sql.ConnectionPool({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true }, requestTimeout: 120000, connectionTimeout: 30000, pool: { max: 1, min: 0 } }).connect();
console.log("DB =", process.env.DATABASE, "| mode =", MODE);
const split = (s) => s.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));
const batches = split(await fs.readFile(new URL("./161_freight_pay_or_to_pay.sql", import.meta.url), "utf8"));
const scalar = async (s) => Object.values((await pool.request().query(s)).recordset[0] ?? {})[0];

if (MODE === "apply") {
  const had = await scalar(`SELECT COL_LENGTH('dbo.supplier_quotation_info','freight_type')`);
  console.log("column already there before apply:", !!had);
  const tx = new sql.Transaction(pool); await tx.begin();
  try { for (const b of batches) await new sql.Request(tx).batch(b); await tx.commit(); console.log("COMMITTED sql/161"); }
  catch (e) { try { await tx.rollback(); } catch {} console.log("APPLY FAILED, rolled back:", e.message); process.exit(1); }
  console.log("column after apply: sqi", !!(await scalar(`SELECT COL_LENGTH('dbo.supplier_quotation_info','freight_type')`)), "| rfq_response", !!(await scalar(`SELECT COL_LENGTH('dbo.rfq_response','freight_type')`)));
  await pool.close(); process.exit(0);
}

let failures = 0;
const check = (label, ok, extra = "") => { console.log(`${ok ? "PASS" : "FAIL"}  ${label}${extra ? "  " + extra : ""}`); if (!ok) failures++; };
const day = (n) => new Date(Date.now() + n * 864e5).toISOString().slice(0, 10);
const num = (x) => Number(x ?? 0);
const POST = MODE === "post";

async function inTx(name, fn, expectError) {
  console.log(`\n── ${name}`);
  const tx = new sql.Transaction(pool); await tx.begin();
  const R = () => new sql.Request(tx);
  const call = async (sp, obj) => { const rq = R(); rq.input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(obj)); return await rq.execute(sp); };
  const exec = async (sp, params) => { const rq = R(); for (const [k, v] of Object.entries(params)) rq.input(k, v); return await rq.execute(sp); };
  const q = async (text) => (await R().query(text)).recordset;
  try {
    if (!POST) for (const b of batches) await R().batch(b);
    await fn({ call, exec, q, R });
    if (expectError) check(`${name}: expected "${expectError}" but no error was raised`, false);
  } catch (e) {
    if (expectError) check(`${name}: raises "${expectError}"`, String(e.message).includes(expectError), `(got: ${String(e.message).slice(0, 160)})`);
    else check(`${name}: unexpected error`, false, e.message);
  } finally { try { await tx.rollback(); } catch { /* the procedure already rolled it back */ } }
}

// ── real Dev data (same PR / suppliers the RFQ verifier uses)
const PR = 5144;
const prItems = (await pool.request().query(`SELECT pr_item_sno, prod_sno, specification, qty, unit FROM pr_item_details WHERE pr_basic_sno=${PR} AND ISNULL(is_active,'Y')='Y' ORDER BY pr_item_sno`)).recordset;
const pr = (await pool.request().query(`SELECT pr_no, com_sno, div_sno, brn_sno, dept_sno, created_by FROM pr_basic_info WHERE pr_basic_sno=${PR}`)).recordset[0];
console.log("PR", PR, pr.pr_no, "items:", prItems.length, "| scope", [pr.com_sno, pr.div_sno, pr.brn_sno, pr.dept_sno].join("/"));
const staff = pr.created_by;
const before = {
  sq: await scalar(`SELECT COUNT(*) FROM supplier_quotation_info`), rfq: await scalar(`SELECT COUNT(*) FROM rfq_response`),
  maxSq: await scalar(`SELECT ISNULL(MAX(sq_basic_sno),0) FROM supplier_quotation_info`),
};

// Quotation scenarios use PR 5146 (org 1/16/8/18 - no PO workflow - and no approval history, so its quotations stay editable)
// raised under billing scope 1/1/1/1: the same shape as the real case (PR org vs the billing org the buyer picked).
const QPR = 5146;
const qprItems = (await pool.request().query(`SELECT pr_item_sno, prod_sno, specification, qty, unit FROM pr_item_details WHERE pr_basic_sno=${QPR} AND ISNULL(is_active,'Y')='Y' ORDER BY pr_item_sno`)).recordset;
const qpr = (await pool.request().query(`SELECT pr_no, created_by FROM pr_basic_info WHERE pr_basic_sno=${QPR}`)).recordset[0];
console.log("quotation PR", QPR, qpr.pr_no, "items:", qprItems.length, "| billing scope 1/1/1/1");
const qItems = (extra = {}) => qprItems.map((i, idx) => ({ pr_item_sno: i.pr_item_sno, prod_sno: i.prod_sno, specification: i.specification, qty: Number(i.qty), unit: i.unit,
  unit_price: 100 + idx, discount_pct: 0, tax_pct: 18, total_amount: Math.round(Number(i.qty) * (100 + idx) * 1.18 * 100) / 100, delivery_days: 5, remarks: "r", ...extra }));
const qBody = (extra = {}) => ({ pr_basic_sno: QPR, pr_no: qpr.pr_no, vendor_sno: 96, quotation_ref_no: "VERIFY-161-" + Math.random().toString(36).slice(2, 7),
  quotation_date: day(0), valid_upto: day(30), currency_code: "INR", payment_terms: "Net 30", delivery_days: 7, remarks: "verify", created_by: qpr.created_by,
  com_sno: 1, div_sno: 1, brn_sno: 1, dept_sno: 1, other_charges: 100, other_charges_gst_pct: 12, items: qItems(), ...extra });
const sqRow = (q, id) => q(`SELECT freight_type, freight_charges, freight_gst_pct, other_charges, other_charges_gst_pct FROM supplier_quotation_info WHERE sq_basic_sno=${id}`).then((r) => r[0]);

// ═════ 1) schema ═════
await inTx("schema: columns, default, CHECK, idempotent re-apply", async ({ q, R }) => {
  if (!POST) for (const b of batches) await R().batch(b);                 // a second application must be a no-op
  for (const t of ["supplier_quotation_info", "rfq_response"]) {
    const c = (await q(`SELECT c.is_nullable, d.definition FROM sys.columns c LEFT JOIN sys.default_constraints d ON d.object_id=c.default_object_id WHERE c.object_id=OBJECT_ID('dbo.${t}') AND c.name='freight_type'`))[0];
    check(`${t}.freight_type exists, NOT NULL, default 'PAY'`, !!c && c.is_nullable === false && /PAY/.test(c.definition || ""), JSON.stringify(c));
  }
  check("every existing quotation / RFQ response is 'PAY' (behaves as before)", num((await q(`SELECT (SELECT COUNT(*) FROM supplier_quotation_info WHERE freight_type<>'PAY') + (SELECT COUNT(*) FROM rfq_response WHERE freight_type<>'PAY') n`))[0].n) === 0);
  let bad = false;
  try { await R().batch(`UPDATE TOP (1) supplier_quotation_info SET freight_type='BOGUS'`); } catch { bad = true; }
  check("CHECK constraint rejects any other value", bad);
});

// ═════ 2) quotation create / update / read ═════
await inTx("quotation: create Pay + To Pay, edit, list, approval screen feed", async ({ call, exec, q }) => {
  const ok = (r) => { const x = r.recordset[0]; return x && (x.success === 1 || x.success === true) ? x : null; };
  const idOf = (r) => (r.recordset[0] ? Object.values(r.recordset[0])[2] : undefined);   // 3rd column = new sq_basic_sno
  const pay = await call("sp_nt_CreateSupplierQuotation", qBody({ freight_type: "PAY", freight_charges: 500, freight_gst_pct: 18 }));
  const payId = idOf(pay);
  check("create Pay quotation succeeds", !!ok(pay), JSON.stringify(pay.recordset[0]));
  const a = await sqRow(q, payId);
  check("Pay: freight 500 + GST 18% stored", a.freight_type === "PAY" && num(a.freight_charges) === 500 && num(a.freight_gst_pct) === 18, JSON.stringify(a));
  check("Pay: other charges GST % now stored on CREATE too (was dropped before)", num(a.other_charges) === 100 && num(a.other_charges_gst_pct) === 12, JSON.stringify(a));

  const tp = await call("sp_nt_CreateSupplierQuotation", qBody({ freight_type: "TO_PAY", freight_charges: 500, freight_gst_pct: 18 }));
  const tpId = idOf(tp);
  check("create To Pay quotation succeeds", !!ok(tp), JSON.stringify(tp.recordset[0]));
  const b = await sqRow(q, tpId);
  check("To Pay: freight amount + freight GST forced to 0 even if the client sent them", b.freight_type === "TO_PAY" && num(b.freight_charges) === 0 && num(b.freight_gst_pct) === 0, JSON.stringify(b));
  check("To Pay: other charges untouched", num(b.other_charges) === 100 && num(b.other_charges_gst_pct) === 12);

  const old = await call("sp_nt_CreateSupplierQuotation", qBody({ freight_charges: 200 }));
  const oldId = idOf(old);
  const c = await sqRow(q, oldId);
  check("older client (no freight_type) => Pay, freight kept", c.freight_type === "PAY" && num(c.freight_charges) === 200, JSON.stringify(c));

  // edit: Pay -> To Pay zeroes freight; edit without freight_type keeps To Pay; To Pay -> Pay stores new freight
  const upd = (id, extra) => call("sp_nt_UpdateSupplierQuotation", { sq_basic_sno: id, modified_by: qpr.created_by, quotation_ref_no: "VERIFY-161-U", quotation_date: day(0), valid_upto: day(30),
    currency_code: "INR", payment_terms: "Net 30", delivery_days: 7, remarks: "edit", other_charges: 100, other_charges_gst_pct: 12, items: qItems(), ...extra });
  await upd(payId, { freight_type: "TO_PAY", freight_charges: 500, freight_gst_pct: 18 });
  const d = await sqRow(q, payId);
  check("edit Pay -> To Pay: freight + GST zeroed", d.freight_type === "TO_PAY" && num(d.freight_charges) === 0 && num(d.freight_gst_pct) === 0, JSON.stringify(d));
  await upd(payId, { freight_charges: 0 });                               // an older client that does not send freight_type
  check("edit without freight_type keeps To Pay", (await sqRow(q, payId)).freight_type === "TO_PAY");
  await upd(payId, { freight_type: "PAY", freight_charges: 250, freight_gst_pct: 5 });
  const e = await sqRow(q, payId);
  check("edit To Pay -> Pay: new freight + GST stored", e.freight_type === "PAY" && num(e.freight_charges) === 250 && num(e.freight_gst_pct) === 5, JSON.stringify(e));

  // reads
  const list = (await exec("sp_nt_GetSupplierQuotations", { pr_basic_sno: QPR, pr_no: qpr.pr_no })).recordset;
  const lt = list.find((x) => x.sq_basic_sno === tpId);
  check("GetSupplierQuotations returns freight_type", !!lt && lt.freight_type === "TO_PAY", `rows=${list.length}`);

});

// The approver's feed only lists PRs that are in pr_groups (5146 is not), so use PR 5151 - the real KTM1006 case.
await inTx("approval feed: a To Pay quotation reaches the PO approval screen with freight_type", async ({ call, exec, q }) => {
  const FPR = 5151;
  const fItems = (await q(`SELECT pr_item_sno, prod_sno, specification, qty, unit FROM pr_item_details WHERE pr_basic_sno=${FPR} AND ISNULL(is_active,'Y')='Y' ORDER BY pr_item_sno`));
  const fpr = (await q(`SELECT pr_no, created_by FROM pr_basic_info WHERE pr_basic_sno=${FPR}`))[0];
  const items = fItems.map((i, idx) => ({ pr_item_sno: i.pr_item_sno, prod_sno: i.prod_sno, specification: i.specification, qty: Number(i.qty), unit: i.unit, unit_price: 100, discount_pct: 0, tax_pct: 18, total_amount: Number(i.qty) * 118, delivery_days: 5, remarks: "r" }));
  const r = await call("sp_nt_CreateSupplierQuotation", qBody({ pr_basic_sno: FPR, pr_no: fpr.pr_no, created_by: fpr.created_by, items, freight_type: "TO_PAY", freight_charges: 999, freight_gst_pct: 18 }));
  const id = r.recordset[0] ? Object.values(r.recordset[0])[2] : undefined;
  check("create To Pay quotation on PR 5151 (billing 1/1/1/1)", !!id, JSON.stringify(r.recordset[0]));
  const appr = (await q(`SELECT approver_ecno FROM supplier_quotation_info WHERE sq_basic_sno=${id}`))[0]?.approver_ecno;
  const feed = (await exec("sp_nt_GetQuotationsForApproval", { Ecno: appr, HierarchyJson: null })).recordset;
  const found = feed.flatMap((x) => { try { return JSON.parse(x.quotations ?? "[]"); } catch { return []; } }).find((x) => x.sq_basic_sno === id);
  check("approval feed (GetQuotationsForApproval) returns freight_type + zero freight", !!found && found.freight_type === "TO_PAY" && num(found.freight_charges) === 0, found ? JSON.stringify({ t: found.freight_type, f: found.freight_charges }) : `approver=${appr}, feed rows=${feed.length} (quotation not in feed)`);
});

// The create proc ROLLBACKs in its CATCH, which cannot be done inside our own verification transaction. This refusal path
// throws before any INSERT, so in "post" mode (proc already live) it is safe to call directly - and the row count proves it.
if (POST) {
  console.log("\n── quotation: Charges GST % outside 0-100 is refused (called directly, throws before any INSERT)");
  const r = await pool.request().input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(qBody({ freight_type: "PAY", freight_charges: 10, freight_gst_pct: 150 }))).execute("sp_nt_CreateSupplierQuotation");
  const x = r.recordset[0];
  check("GST % 150 -> success=0 with the GST message", x && (x.success === 0 || x.success === false) && /GST %/.test(x.message || ""), JSON.stringify(x));
  check("...and nothing was saved", (await scalar(`SELECT COUNT(*) FROM supplier_quotation_info`)) === before.sq);
} else console.log("\n(GST % > 100 refusal is checked in post mode, once the proc is live)");

// ═════ 3) RFQ: supplier submits -> buyer reads -> takes ═════
const rfqBody = (extra = {}) => ({ pr_basic_sno: PR, pr_no: pr.pr_no, com_sno: pr.com_sno, div_sno: pr.div_sno, brn_sno: pr.brn_sno, dept_sno: pr.dept_sno,
  response_due_date: day(5), notes: "verify", created_by: staff, vendor_snos: [96], items: prItems.map((i) => ({ pr_item_sno: i.pr_item_sno, prod_sno: i.prod_sno, specification: i.specification, qty: Number(i.qty), unit: i.unit })), ...extra });
const respBody = (k, rs, rfqItems, extra = {}) => ({ kyc_basic_info_sno: k, rfq_supplier_sno: rs, valid_upto: day(30), payment_terms: "Net 30", delivery_days: 7, remarks: "ok",
  freight_charges: 100, freight_gst_pct: 18, other_charges: 50, other_charges_gst_pct: 0, submitted_by: "x@y.z",
  items: rfqItems.map((ri, idx) => ({ rfq_item_sno: ri.rfq_item_sno, is_quoted: true, unit_price: 100 + idx, discount_pct: 0, tax_pct: 18, delivery_days: 5, remarks: "r", additional: [] })), ...extra });

async function rfqScenario(label, freightType, expectFreight, expectGst) {
  await inTx(`RFQ ${label}: submit -> supplier form + buyer versions -> take as quotation`, async ({ call, exec, q }) => {
    const created = (await call("sp_nt_CreateRfq", rfqBody())).recordset[0];
    const sups = (await call("sp_nt_GetRfqEmailPayload", { rfq_sno: created.rfq_sno })).recordsets[1];
    const rs = sups.find((s) => s.vendor_sno === 96).rfq_supplier_sno;
    const det = await call("sp_nt_GetRfqDetailForSupplier", { kyc_basic_info_sno: 96, rfq_supplier_sno: rs });
    const rfqItems = det.recordsets[1];
    const v1 = (await call("sp_nt_SubmitRfqResponse", respBody(96, rs, rfqItems, { freight_type: freightType }))).recordset[0];
    const row = (await q(`SELECT freight_type, freight_charges, freight_gst_pct, items_total, grand_total, other_charges FROM rfq_response WHERE rfq_response_sno=${v1.rfq_response_sno}`))[0];
    check(`${label}: stored freight_type=${freightType}, freight=${expectFreight}, GST=${expectGst}`, row.freight_type === freightType && num(row.freight_charges) === expectFreight && num(row.freight_gst_pct) === expectGst, JSON.stringify(row));
    const expGrand = num(row.items_total) + Math.round(expectFreight * (1 + expectGst / 100) * 100) / 100 + 50;
    check(`${label}: grand total ${freightType === "TO_PAY" ? "has no freight" : "includes freight + its GST"}`, Math.abs(num(row.grand_total) - expGrand) < 0.05, `${row.grand_total} vs ${expGrand.toFixed(2)}`);

    const det2 = await call("sp_nt_GetRfqDetailForSupplier", { kyc_basic_info_sno: 96, rfq_supplier_sno: rs });
    check(`${label}: supplier form pre-fill (GetRfqDetailForSupplier) returns freight_type`, det2.recordsets[2][0]?.freight_type === freightType, det2.recordsets[2][0]?.freight_type);
    const vers = await exec("sp_nt_GetRfqResponseVersions", { rfq_supplier_sno: rs });
    check(`${label}: buyer's version list (GetRfqResponseVersions) returns freight_type`, vers.recordsets[0][0]?.freight_type === freightType, vers.recordsets[0][0]?.freight_type);

    const taken = (await call("sp_nt_TakeRfqResponse", { rfq_response_sno: v1.rfq_response_sno, taken_by: staff })).recordset[0];
    const sq = await sqRow(q, taken.sq_basic_sno);
    check(`${label}: taken quotation carries freight_type=${freightType}, freight=${expectFreight}, GST=${expectGst}`, sq.freight_type === freightType && num(sq.freight_charges) === expectFreight && num(sq.freight_gst_pct) === expectGst, JSON.stringify(sq));
  });
}
await rfqScenario("To Pay", "TO_PAY", 0, 0);
await rfqScenario("Pay", "PAY", 100, 18);

// ═════ 4) nothing may have persisted ═════
const after = {
  sq: await scalar(`SELECT COUNT(*) FROM supplier_quotation_info`), rfq: await scalar(`SELECT COUNT(*) FROM rfq_response`),
  maxSq: await scalar(`SELECT ISNULL(MAX(sq_basic_sno),0) FROM supplier_quotation_info`),
};
check("rollback: no quotation / RFQ response rows added", after.sq === before.sq && after.rfq === before.rfq, JSON.stringify({ before, after }));
const colNow = !!(await scalar(`SELECT COL_LENGTH('dbo.supplier_quotation_info','freight_type')`));
check(POST ? "post: migration is live (column present)" : "rollback: migration NOT left applied (column absent)", colNow === POST);
console.log(failures ? `\n${failures} CHECK(S) FAILED` : "\nALL CHECKS PASSED");
await pool.close();
process.exit(failures ? 1 : 0);
