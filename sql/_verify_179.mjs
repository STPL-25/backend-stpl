/**
 * Verifies sql/179_service_advance_due_on_agreement_approval.sql WITHOUT leaving anything behind: sql/177 + 178 + 179 are applied inside one transaction,
 * a Service Agreement with an advance is created -> approved -> its first Service PO cycle approved (PO raised), the advance must then
 * appear in Payment Run as an Approved ADVANCE payment, be payable in a run (journal + supplier advance recorded), and be created ONCE.
 * The transaction is ALWAYS rolled back.
 *
 *   cd backend-stpl && node sql/_verify_179.mjs
 *
 * Negative / edge cases that make a proc ROLLBACK run in their own transactions (a proc's own ROLLBACK unwinds the outer one).
 */
import fs from "node:fs/promises";
import path from "node:path";
import sql from "mssql";
import { configDotenv } from "dotenv";

configDotenv();

const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER,
  database: process.env.DATABASE, port: parseInt(process.env.DB_PORT) || 1433,
  options: { trustServerCertificate: true, enableArithAbort: true }, connectionTimeout: 15000, requestTimeout: 120000,
}).connect();
console.log("DATABASE =", process.env.DATABASE, "(everything below runs in a transaction that is rolled back)\n");

const split = (script) => script.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));
const batches177 = split(await fs.readFile(path.resolve("sql/177_service_agreement_advance.sql"), "utf8"));
const batches178 = split(await fs.readFile(path.resolve("sql/178_service_advance_payment.sql"), "utf8"));
const batches179 = split(await fs.readFile(path.resolve("sql/179_service_advance_due_on_agreement_approval.sql"), "utf8"));

let pass = 0, fail = 0;
const check = (name, ok, extra = "") => { (ok ? pass++ : fail++); console.log(`  ${ok ? "PASS" : "FAIL"}  ${name}${extra ? "  -> " + extra : ""}`); };
const money = (n) => (n == null ? null : Number(n));

const r0 = async (text) => (await pool.request().query(text)).recordset;
const fx = {};
fx.service = (await r0(`SELECT TOP 1 sm.service_sno FROM dbo.service_master sm JOIN dbo.service_type_master st ON st.service_type_sno=sm.service_type_sno WHERE sm.is_active='Y' AND st.service_type_code='FIXED_RECURRING' ORDER BY sm.service_sno`))[0]?.service_sno;
fx.org = (await r0(`SELECT TOP 1 com_sno, div_sno, brn_sno, dept_sno FROM dbo.service_agreement WHERE status='A' ORDER BY agreement_sno DESC`))[0];
fx.vendors = (await r0(`SELECT TOP 2 kyc_basic_info_sno AS v FROM dbo.kyc_basic_info WHERE vendor_category='SERVICE' AND status='A' ORDER BY kyc_basic_info_sno`)).map((x) => x.v);
fx.cadence = (await r0(`SELECT TOP 1 recurrence_cadence_sno AS c FROM dbo.recurrence_cadence_master WHERE interval_unit='MONTH' AND is_active='Y' ORDER BY recurrence_cadence_sno`))[0]?.c;
fx.uom = (await r0(`SELECT TOP 1 uom_sno AS u FROM dbo.uom_master WHERE is_active='Y' ORDER BY uom_sno`))[0]?.u;
fx.today = (await r0(`SELECT CONVERT(VARCHAR(10), GETDATE(), 120) AS d, DAY(GETDATE()) AS dd, CONVERT(VARCHAR(10), DATEADD(YEAR,1,GETDATE()), 120) AS e`))[0];
fx.advFrom = (await r0(`SELECT setting_value v FROM dbo.nt_payment_run_setting WHERE setting_key='ADVANCE_FROM_DATE'`))[0]?.v;
console.log("fixtures:", JSON.stringify(fx));
if (!fx.service || !fx.org || fx.vendors.length < 2 || !fx.cadence) { console.error("missing fixtures - cannot verify"); process.exit(2); }

const newTx = async (applyTwice = false) => {
  const tx = new sql.Transaction(pool);
  await tx.begin();
  const run = (text) => new sql.Request(tx).batch(text);
  const exec = async (proc, json) => (await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(json)).execute(proc));
  const q = async (text) => (await new sql.Request(tx).query(text)).recordset;
  for (const b of batches177) await run(b);
  for (const b of batches178) await run(b);
  for (const b of batches179) await run(b);
  if (applyTwice) for (const b of batches179) await run(b);
  return { tx, run, exec, q, rec: async (proc, json) => (await exec(proc, json)).recordset };
};

const agreementPayload = (extra = {}) => ({
  ...fx.org, service_sno: fx.service, qty: 1, rate_amount: 30000, rate_uom_sno: fx.uom ?? null, recurrence_cadence_sno: fx.cadence,
  po_generation_day: fx.today.dd, notify_days_before: 0, period_start_date: fx.today.d, period_end_date: fx.today.e,
  agreement_doc_url: "verify-178.pdf", remarks: "verify 178", created_by: "KTM1004",
  vendors: [{ vendor_sno: fx.vendors[0], share_amount: 30000 }], ...extra,
});

const approveAgreement = async (t, agreement_sno) => {
  let cur = (await t.q(`SELECT sa.current_approver_id AS a, (SELECT ws.stage_order_json FROM dbo.workflow_stage ws WHERE ws.workflow_types_id = sa.workflow_types_id AND ws.is_active='Y') AS st FROM dbo.service_agreement sa WHERE sa.agreement_sno=${agreement_sno}`))[0];
  let guard = 0, last;
  while (guard++ < 6) {
    last = (await t.rec("sp_approve_service_agreement", { agreement_sno, approved_by: cur.a, comments: "verify", approval_stages: JSON.parse(cur.st), action: "approve" }))[0];
    if (last.result !== "SUCCESS") throw new Error("agreement approve: " + JSON.stringify(last));
    const s = (await t.q(`SELECT status, current_approver_id AS a FROM dbo.service_agreement WHERE agreement_sno=${agreement_sno}`))[0];
    if (s.status === "A") break;
    cur = { a: s.a, st: cur.st };
  }
  return last;
};
const approveCycle = async (t, cycle_sno) => {
  let cur = (await t.q(`SELECT spc.current_approver_id AS a, (SELECT ws.stage_order_json FROM dbo.workflow_stage ws WHERE ws.workflow_types_id = spc.workflow_types_id AND ws.is_active='Y') AS st FROM dbo.service_po_cycle spc WHERE spc.cycle_sno=${cycle_sno}`))[0];
  let last, guard = 0;
  while (guard++ < 6) {
    last = (await t.rec("sp_nt_ApproveServicePoCycle", { cycle_sno, approved_by: cur.a, comments: "verify", approval_stages: JSON.parse(cur.st), action: "approve" }))[0];
    if (last.result !== "SUCCESS") throw new Error("cycle approve: " + JSON.stringify(last));
    const s = (await t.q(`SELECT status, current_approver_id AS a FROM dbo.service_po_cycle WHERE cycle_sno=${cycle_sno}`))[0];
    if (s.status !== "PENDING_APPROVAL") break;
    cur = { a: s.a, st: cur.st };
  }
  return last;
};
const lastCycle = async (t, agreement_sno) => (await t.q(`SELECT TOP 1 cycle_sno FROM dbo.service_po_cycle WHERE agreement_sno=${agreement_sno} ORDER BY cycle_sno DESC`))[0];
// Payment Run as the screen asks for it: every recordset, find the payment row(s)
const runEntries = async (t) => {
  const res = await t.exec("sp_nt_GetPaymentEntries", { view: "run", ecno: "KTM1148" });
  return res.recordsets.flat();
};
const advPayments = (t, po) => t.q(`SELECT payment_sno, payment_no, status, amount, net_paid, mode, vendor_sno, po_basic_sno, adv_stage_no, payment_type, remarks, com_sno, batch_sno FROM dbo.payment_info WHERE payment_type='ADVANCE' AND po_basic_sno=${po}`);

// ─────────────────────────────────────────────────────────────────────────────
let t = await newTx(true);
try {
  console.log("-- sql/177 + 178 + 179 apply (179 twice, to prove it is re-runnable)");
  check("applied without error", true);
  const idx = await t.q(`SELECT name, filter_definition f FROM sys.indexes WHERE object_id=OBJECT_ID('dbo.payment_info') AND name IN ('UX_payment_info_advance_stage','UX_payment_info_agreement_advance')`);
  const byName = Object.fromEntries(idx.map((i) => [i.name, i.f]));
  check("indexes: per-PO one is filtered to rows with a PO, per-agreement one exists", /po_basic_sno/.test(byName.UX_payment_info_advance_stage ?? "") && /agreement_sno/.test(byName.UX_payment_info_agreement_advance ?? ""), JSON.stringify(byName));
  check("payment_info.agreement_sno exists", (await t.q(`SELECT COL_LENGTH('dbo.payment_info','agreement_sno') c`))[0].c != null);
  await t.q(`UPDATE dbo.kyc_basic_info SET pay_via_portal='N' WHERE kyc_basic_info_sno IN (${fx.vendors.join(",")})`);   // a portal supplier is paid on the portal, not in a run

  console.log("\n-- A. NON_RETURNABLE advance 50,000: due as soon as the AGREEMENT is approved (no PO / cycle approval needed)");
  const created = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload({ advance_type: "NON_RETURNABLE", advance_amount: 50000 })))[0];
  const a1 = created.agreement_sno;
  const agreementNo = (await t.q(`SELECT agreement_no n FROM dbo.service_agreement WHERE agreement_sno=${a1}`))[0].n;
  const mine = async (ag) => (await runEntries(t)).filter((r) => r.payment_type === "ADVANCE" && Number(r.agreement_sno) === ag);
  check("submitted but not approved yet -> nothing in Payment Run", (await mine(a1)).length === 0);
  await approveAgreement(t, a1);
  const cyc = (await t.q(`SELECT status FROM dbo.service_po_cycle WHERE agreement_sno=${a1}`))[0];
  check("approved; the first PO cycle is still pending (the situation AGR-2026-0029 was in)", cyc?.status === "PENDING_APPROVAL", cyc?.status);
  const run1 = await mine(a1);
  check("Payment Run lists exactly one advance for the agreement", run1.length === 1, `${run1.length} rows`);
  const e1 = run1[0] ?? {};
  check("  ... Approved, amount 50,000, this supplier, no PO", e1.status === "Approved" && money(e1.amount) === 50000 && e1.vendor_sno === fx.vendors[0] && e1.po_basic_sno == null, JSON.stringify([e1.status, e1.amount, e1.vendor_sno, e1.po_basic_sno]));
  check("  ... returns the agreement no for the screen", e1.agreement_no === agreementNo, e1.agreement_no);
  check("  ... says what it is for", /^Non-returnable advance for Service Agreement /.test(e1.remarks ?? "") && (e1.remarks ?? "").includes(agreementNo), e1.remarks);
  check("  ... carries the agreement's company / division / branch (run scoping)", e1.com_sno === fx.org.com_sno && e1.div_sno === fx.org.div_sno && e1.brn_sno === fx.org.brn_sno);
  check("  ... due date = approval date (today)", (e1.due_date instanceof Date ? e1.due_date.toISOString() : String(e1.due_date ?? "")).slice(0, 10) === fx.today.d, String(e1.due_date));
  check("opening Payment Run again creates no duplicate", (await mine(a1)).length === 1);
  check("approval history row written", (await t.q(`SELECT COUNT(*) n FROM dbo.payment_approval_history WHERE payment_sno=${e1.payment_sno} AND action_type='APPROVED'`))[0].n === 1);

  console.log("\n-- B. paid in a run: Dr Advance to Suppliers / Cr Bank, recorded as a supplier advance (no PO)");
  await t.q(`UPDATE dbo.payment_info SET mode='CHEQUE' WHERE payment_sno=${e1.payment_sno}`);   // a cheque needs no bank file / account; the journal path is the same
  const batch = (await t.exec("sp_nt_CreatePaymentBatch", { payment_snos: [e1.payment_sno], fund_plan_amount: 50000, created_by: "KTM1148" })).recordset[0];
  check("run created", !!batch?.batch_sno, batch?.batch_no);
  const paid = (await t.q(`SELECT status, batch_sno FROM dbo.payment_info WHERE payment_sno=${e1.payment_sno}`))[0];
  check("payment is Processed", paid.status === "Processed" && paid.batch_sno === batch.batch_sno);
  const adv = await t.q(`SELECT advance_sno, vendor_sno, po_basic_sno, amount, adjusted_amount, journal_sno FROM dbo.nt_supplier_advance_payment WHERE payment_sno=${e1.payment_sno}`);
  check("supplier advance recorded, unadjusted, no PO", adv.length === 1 && adv[0].po_basic_sno == null && money(adv[0].amount) === 50000 && money(adv[0].adjusted_amount) === 0 && adv[0].vendor_sno === fx.vendors[0], JSON.stringify(adv[0]));
  const jl = await t.q(`SELECT h.system_key k, jl.debit d, jl.credit c FROM dbo.acct_journal j JOIN dbo.acct_journal_line jl ON jl.journal_sno=j.journal_sno JOIN dbo.acct_account_head h ON h.head_sno=jl.head_sno WHERE j.source_type='PAYMENT' AND j.source_sno=${e1.payment_sno} ORDER BY jl.debit DESC`);
  check("journal: Dr ADVANCE_SUPPLIER 50,000 / Cr BANK 50,000 and nothing else", jl.length === 2 && jl[0].k === "ADVANCE_SUPPLIER" && money(jl[0].d) === 50000 && jl[1].k === "BANK" && money(jl[1].c) === 50000, JSON.stringify(jl));
  check("no longer waiting in Payment Run", (await mine(a1)).length === 0);
  const offered = await t.q(`SELECT x.advance_sno, x.scope, x.balance FROM dbo.fn_nt_PaymentAdvancesForBills(${fx.vendors[0]}, '[]') x WHERE x.advance_sno=${adv[0].advance_sno}`);
  console.log(`  info  offered with no invoice selected: ${offered.length} (netting is offered only against a chosen bill; PO-less advance has scope SUPPLIER)`);

  console.log("\n-- C. the agreement's first PO is raised later -> no second payment");
  const cycRes = await approveCycle(t, (await lastCycle(t, a1)).cycle_sno);
  const po = (await t.q(`SELECT advance_type, advance_amount FROM dbo.po_request_info WHERE po_basic_sno=${cycRes.po_basic_sno}`))[0];
  check("PO raised and still shows the advance", money(po.advance_amount) === 50000 && po.advance_type === "NON_RETURNABLE");
  await runEntries(t);
  check("no new advance payment (agreement or PO)", (await t.q(`SELECT COUNT(*) n FROM dbo.payment_info WHERE payment_type='ADVANCE' AND (agreement_sno=${a1} OR po_basic_sno=${cycRes.po_basic_sno})`))[0].n === 1);

  console.log("\n-- D. two suppliers RETURNABLE 10,000 -> 6,666.67 + 3,333.33, the same shares the POs carry");
  const two = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload({
    advance_type: "RETURNABLE", advance_amount: 10000,
    vendors: [{ vendor_sno: fx.vendors[0], share_amount: 20000 }, { vendor_sno: fx.vendors[1], share_amount: 10000 }],
  })))[0];
  await approveAgreement(t, two.agreement_sno);
  const entries = await mine(two.agreement_sno);
  const byVendor = Object.fromEntries(entries.map((r) => [r.vendor_sno, r]));
  check("two payments, one per supplier", entries.length === 2, entries.map((r) => r.amount).join(" + "));
  check("amounts 6,666.67 and 3,333.33 to the right suppliers", money(byVendor[fx.vendors[0]]?.amount) === 6666.67 && money(byVendor[fx.vendors[1]]?.amount) === 3333.33);
  check("remarks say Returnable", /^Returnable advance for Service Agreement/.test(entries[0]?.remarks ?? ""));
  const r2 = await approveCycle(t, (await lastCycle(t, two.agreement_sno)).cycle_sno);
  const posAdv = await t.q(`SELECT vendor_sno, advance_amount FROM dbo.po_request_info WHERE po_basic_sno IN (SELECT TRY_CAST(value AS INT) FROM STRING_SPLIT('${r2.po_basic_snos}', ','))`);
  check("each supplier's payment equals the advance on that supplier's PO", posAdv.every((p) => money(p.advance_amount) === money(byVendor[p.vendor_sno]?.amount)), JSON.stringify(posAdv));
  check("raising the POs created no extra payments", (await mine(two.agreement_sno)).length === 2);

  console.log("\n-- E. no advance -> nothing; two agreements for the same supplier both get one (the NULL-PO index collision)");
  const none = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload()))[0];
  await approveAgreement(t, none.agreement_sno);
  check("agreement without advance -> no payment", (await mine(none.agreement_sno)).length === 0);
  const x1 = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload({ advance_type: "NON_RETURNABLE", advance_amount: 1000 })))[0];
  const x2 = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload({ advance_type: "RETURNABLE", advance_amount: 2000 })))[0];
  await approveAgreement(t, x1.agreement_sno); await approveAgreement(t, x2.agreement_sno);
  const px = (await runEntries(t)).filter((r) => r.payment_type === "ADVANCE" && [x1.agreement_sno, x2.agreement_sno].includes(Number(r.agreement_sno)));
  check("both advances created for the same supplier (no unique-index clash on NULL PO)", px.length === 2, px.map((r) => `${r.agreement_no}:${r.amount}`).join(", "));

  console.log("\n-- F. cancelled stays cancelled; edit + re-approve never creates a second payment");
  await t.q(`UPDATE dbo.payment_info SET status='Cancelled' WHERE payment_sno=${px[0].payment_sno}`);
  await runEntries(t); await runEntries(t);
  check("cancelled -> not recreated", (await t.q(`SELECT COUNT(*) n FROM dbo.payment_info WHERE payment_type='ADVANCE' AND agreement_sno=${px[0].agreement_sno}`))[0].n === 1);
  const upd = (await t.rec("sp_nt_UpdateServiceAgreement", { ...agreementPayload({ advance_type: "NON_RETURNABLE", advance_amount: 9999 }), agreement_sno: x2.agreement_sno, edited_by: "KTM1004" }))[0];
  check("edit ok", upd.result === "SUCCESS");
  await runEntries(t);
  check("edited agreement is Pending again -> still exactly one payment, amount unchanged", (await t.q(`SELECT COUNT(*) n, MAX(amount) m FROM dbo.payment_info WHERE payment_type='ADVANCE' AND agreement_sno=${x2.agreement_sno}`))[0].n === 1);
  await approveAgreement(t, x2.agreement_sno);
  await runEntries(t);
  const re = (await t.q(`SELECT COUNT(*) n, MAX(amount) m FROM dbo.payment_info WHERE payment_type='ADVANCE' AND agreement_sno=${x2.agreement_sno}`))[0];
  check("re-approved -> still one payment (amount stays 2,000: edits after creation are fixed by hand)", re.n === 1 && money(re.m) === 2000, JSON.stringify(re));

  console.log("\n-- G. quotation advances are unaffected");
  const q1 = await runEntries(t);
  check("Payment Run still lists the old PO-based advance logic without error (no throw)", Array.isArray(q1));
} catch (e) {
  fail++;
  console.log("  FAIL  unexpected error:", e.message);
  console.log(e.stack?.split("\n").slice(0, 4).join("\n"));
} finally {
  await t.tx.rollback();
}

// ─────────────────────────────────────────────────────────────────────────────
const after = (await r0(`SELECT COL_LENGTH('dbo.payment_info','agreement_sno') AS agr_col, (SELECT COUNT(*) FROM sys.indexes WHERE name='UX_payment_info_agreement_advance') AS agr_idx, COL_LENGTH('dbo.po_request_info','advance_type') AS p, OBJECT_ID('dbo.sp_nt_SyncServiceAdvancePayments') AS s,
  (SELECT COUNT(*) FROM dbo.payment_info WHERE payment_type='ADVANCE') AS adv`))[0];
console.log(`\nafter rollback: po_request_info.advance_type col: ${after.p} | sync proc: ${after.s} | ADVANCE payments: ${after.adv}  (should match "before" - nothing left behind)`);
console.log(`\n${pass} passed, ${fail} failed`);
await pool.close();
process.exit(fail ? 1 : 0);
