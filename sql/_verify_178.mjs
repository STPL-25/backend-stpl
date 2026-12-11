/**
 * Verifies sql/178_service_advance_payment.sql WITHOUT leaving anything behind: sql/177 + sql/178 are applied inside one transaction,
 * a Service Agreement with an advance is created -> approved -> its first Service PO cycle approved (PO raised), the advance must then
 * appear in Payment Run as an Approved ADVANCE payment, be payable in a run (journal + supplier advance recorded), and be created ONCE.
 * The transaction is ALWAYS rolled back.
 *
 *   cd backend-stpl && node sql/_verify_178.mjs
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
  if (applyTwice) for (const b of batches178) await run(b);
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
  console.log("-- sql/177 + sql/178 apply (178 twice, to prove it is re-runnable)");
  check("applied without error", true);
  const defs = await t.q(`SELECT OBJECT_ID('dbo.sp_nt_SyncServiceAdvancePayments') AS s,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID('dbo.sp_nt_GetPaymentEntries')) LIKE '%sp_nt_SyncServiceAdvancePayments%' THEN 1 ELSE 0 END AS e,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID('dbo.sp_nt_CreatePaymentBatch')) LIKE '%nt_supplier_advance_payment%' THEN 1 ELSE 0 END AS b`);
  check("new sync exists; entries calls it; batch records the advance", !!defs[0].s && defs[0].e === 1 && defs[0].b === 1, JSON.stringify(defs[0]));

  console.log("\n-- A. NON_RETURNABLE advance 50,000: nothing due until the PO is raised, then one Approved ADVANCE payment");
  await t.q(`UPDATE dbo.kyc_basic_info SET pay_via_portal='N' WHERE kyc_basic_info_sno IN (${fx.vendors.join(",")})`);   // a portal supplier is paid on the portal, not in a run
  const created = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload({ advance_type: "NON_RETURNABLE", advance_amount: 50000 })))[0];
  const a1 = created.agreement_sno;
  check("agreement created", created.result === "SUCCESS", created.agreement_no);
  const agreementNo = (await t.q(`SELECT agreement_no n FROM dbo.service_agreement WHERE agreement_sno=${a1}`))[0].n;
  await approveAgreement(t, a1);
  const cyc1 = await lastCycle(t, a1);
  const before = (await runEntries(t)).filter((r) => r.payment_type === "ADVANCE" && String(r.remarks ?? "").includes(agreementNo));
  check("agreement approved, PO not raised yet -> no advance payment yet", before.length === 0, `${before.length} rows`);
  const firstApprover = (await t.q(`SELECT current_approver_id a, workflow_types_id w FROM dbo.service_po_cycle WHERE cycle_sno=${cyc1.cycle_sno}`))[0];

  const cycRes = await approveCycle(t, cyc1.cycle_sno);
  const po1 = cycRes.po_basic_sno;
  check("cycle approved -> PO raised with the advance", !!po1, `po ${cycRes.po_no}`);
  const run1 = (await runEntries(t)).filter((r) => r.payment_type === "ADVANCE" && Number(r.po_basic_sno) === po1);
  check("Payment Run lists exactly one advance for the PO", run1.length === 1, `${run1.length} rows`);
  const e1 = run1[0] ?? {};
  check("  ... Approved, amount 50,000, this supplier, ADVANCE", e1.status === "Approved" && money(e1.amount) === 50000 && e1.vendor_sno === fx.vendors[0] && e1.payment_type === "ADVANCE", JSON.stringify([e1.status, e1.amount, e1.vendor_sno, e1.payment_type]));
  check("  ... says what it is for (type, PO, agreement)", /Non-returnable advance for Service PO SVO-/.test(e1.remarks ?? "") && (e1.remarks ?? "").includes(agreementNo), e1.remarks);
  check("  ... carries the PO's company / division / branch (run scoping)", e1.com_sno === fx.org.com_sno && e1.div_sno === fx.org.div_sno && e1.brn_sno === fx.org.brn_sno);
  const again = (await runEntries(t)).filter((r) => r.payment_type === "ADVANCE" && Number(r.po_basic_sno) === po1);
  check("opening Payment Run again creates no duplicate", again.length === 1);
  const hist = await t.q(`SELECT COUNT(*) n FROM dbo.payment_approval_history WHERE payment_sno=${e1.payment_sno} AND action_type='APPROVED'`);
  check("approval history row written", hist[0].n === 1);

  console.log("\n-- B. paid in a run: Dr Advance to Suppliers / Cr Bank, recorded as a supplier advance");
  await t.q(`UPDATE dbo.payment_info SET mode='CHEQUE' WHERE payment_sno=${e1.payment_sno}`);   // a cheque needs no bank file / account, the journal path is the same
  const batch = (await t.exec("sp_nt_CreatePaymentBatch", { payment_snos: [e1.payment_sno], fund_plan_amount: 50000, created_by: "KTM1148" })).recordset[0];
  check("run created", !!batch?.batch_sno, batch?.batch_no);
  const paid = (await advPayments(t, po1))[0];
  check("payment is Processed", paid.status === "Processed" && paid.batch_sno === batch.batch_sno, paid.status);
  const adv = (await t.q(`SELECT advance_sno, advance_no, vendor_sno, po_basic_sno, amount, adjusted_amount, payment_sno, journal_sno, is_active FROM dbo.nt_supplier_advance_payment WHERE payment_sno=${e1.payment_sno}`));
  check("supplier advance recorded against this PO, unadjusted", adv.length === 1 && adv[0].po_basic_sno === po1 && money(adv[0].amount) === 50000 && money(adv[0].adjusted_amount) === 0 && adv[0].vendor_sno === fx.vendors[0], JSON.stringify(adv[0]));
  const jl = await t.q(`SELECT h.system_key k, jl.debit d, jl.credit c FROM dbo.acct_journal j JOIN dbo.acct_journal_line jl ON jl.journal_sno=j.journal_sno JOIN dbo.acct_account_head h ON h.head_sno=jl.head_sno WHERE j.source_type='PAYMENT' AND j.source_sno=${e1.payment_sno} ORDER BY jl.debit DESC`);
  const dr = jl.find((l) => l.k === "ADVANCE_SUPPLIER"), cr = jl.find((l) => l.k === "BANK");
  check("journal: Dr ADVANCE_SUPPLIER 50,000 / Cr BANK 50,000 and nothing else", jl.length === 2 && money(dr?.d) === 50000 && money(cr?.c) === 50000, JSON.stringify(jl));
  check("advance row points at that journal", adv[0]?.journal_sno != null && adv[0].journal_sno === (await t.q(`SELECT journal_sno j FROM dbo.payment_info WHERE payment_sno=${e1.payment_sno}`))[0].j);
  const gone = (await runEntries(t)).filter((r) => r.payment_sno === e1.payment_sno);
  check("no longer waiting in Payment Run", gone.length === 0);
  const offered = await t.q(`SELECT i.invoice_sno FROM dbo.invoice_info i WHERE i.po_basic_sno=${po1}`);
  check("(no bill on this PO yet - netting itself is the existing sql/69-70 logic)", offered.length === 0);

  console.log("\n-- C. a recurring agreement's SECOND PO shows the advance but does not pay it again");
  const c1 = (await t.q(`SELECT * FROM dbo.service_po_cycle WHERE cycle_sno=${cyc1.cycle_sno}`))[0];
  const ins = await t.q(`INSERT INTO dbo.service_po_cycle (agreement_sno, com_sno, div_sno, brn_sno, dept_sno, billing_period_start, pr_basic_sno, pr_no, qty, rate_amount, discount_pct, gst_pct, net_cost, remarks, status, workflow_types_id, current_approver_id, entered_by, entered_at)
    OUTPUT INSERTED.cycle_sno
    SELECT agreement_sno, com_sno, div_sno, brn_sno, dept_sno, DATEADD(MONTH, 1, billing_period_start), pr_basic_sno, pr_no, qty, rate_amount, discount_pct, gst_pct, net_cost, remarks, 'PENDING_APPROVAL', ${firstApprover.w ?? "NULL"}, '${firstApprover.a}', entered_by, entered_at
    FROM dbo.service_po_cycle WHERE cycle_sno=${cyc1.cycle_sno}`);
  const cyc2 = ins[0].cycle_sno;
  await t.q(`INSERT INTO dbo.service_po_cycle_vendor (cycle_sno, vendor_sno, share_pct, rate_amount, net_cost) SELECT ${cyc2}, vendor_sno, share_pct, rate_amount, net_cost FROM dbo.service_po_cycle_vendor WHERE cycle_sno=${cyc1.cycle_sno}`);
  const cycRes2 = await approveCycle(t, cyc2);
  const po2 = cycRes2.po_basic_sno;
  const p2 = (await t.q(`SELECT advance_type, advance_amount FROM dbo.po_request_info WHERE po_basic_sno=${po2}`))[0];
  check("second cycle's PO also carries the advance (shown on every PO)", !!po2 && po2 !== po1 && p2.advance_type === "NON_RETURNABLE" && money(p2.advance_amount) === 50000, `po ${cycRes2.po_no}`);
  const run2 = (await runEntries(t)).filter((r) => r.payment_type === "ADVANCE" && (Number(r.po_basic_sno) === po2 || Number(r.po_basic_sno) === po1) && r.status === "Approved");
  check("... but no second advance payment is created", run2.length === 0 && (await advPayments(t, po2)).length === 0, `${run2.length} waiting`);

  console.log("\n-- D. two suppliers: each PO's share becomes its own payment (6,666.67 + 3,333.33), paid once per supplier");
  const two = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload({
    advance_type: "RETURNABLE", advance_amount: 10000,
    vendors: [{ vendor_sno: fx.vendors[0], share_amount: 20000 }, { vendor_sno: fx.vendors[1], share_amount: 10000 }],
  })))[0];
  await approveAgreement(t, two.agreement_sno);
  const r2 = await approveCycle(t, (await lastCycle(t, two.agreement_sno)).cycle_sno);
  const pos = (await t.q(`SELECT po_basic_sno, vendor_sno FROM dbo.po_request_info WHERE po_basic_sno IN (SELECT TRY_CAST(value AS INT) FROM STRING_SPLIT('${r2.po_basic_snos}', ',')) ORDER BY po_basic_sno`));
  const entries = (await runEntries(t)).filter((r) => r.payment_type === "ADVANCE" && pos.some((p) => p.po_basic_sno === Number(r.po_basic_sno)));
  const byPo = Object.fromEntries(entries.map((r) => [Number(r.po_basic_sno), r]));
  check("two payments, one per supplier PO", entries.length === 2, entries.map((r) => r.amount).join(" + "));
  check("amounts 6,666.67 and 3,333.33", money(byPo[pos[0].po_basic_sno]?.amount) === 6666.67 && money(byPo[pos[1].po_basic_sno]?.amount) === 3333.33);
  check("each to its own supplier, remarks say Returnable", byPo[pos[0].po_basic_sno]?.vendor_sno === pos[0].vendor_sno && byPo[pos[1].po_basic_sno]?.vendor_sno === pos[1].vendor_sno && /^Returnable advance for Service PO/.test(byPo[pos[0].po_basic_sno]?.remarks ?? ""));

  console.log("\n-- E. no advance -> nothing in Payment Run");
  const none = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload()))[0];
  await approveAgreement(t, none.agreement_sno);
  const r3 = await approveCycle(t, (await lastCycle(t, none.agreement_sno)).cycle_sno);
  check("PO without advance gets no payment", (await runEntries(t)).filter((r) => Number(r.po_basic_sno) === r3.po_basic_sno).length === 0 && (await advPayments(t, r3.po_basic_sno)).length === 0);

  console.log("\n-- F. a cancelled advance stays cancelled; a PO dated before ADVANCE_FROM_DATE is left alone");
  const a4 = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload({ advance_type: "NON_RETURNABLE", advance_amount: 1000 })))[0];
  await approveAgreement(t, a4.agreement_sno);
  const r4 = await approveCycle(t, (await lastCycle(t, a4.agreement_sno)).cycle_sno);
  const p4 = (await runEntries(t)).find((r) => r.payment_type === "ADVANCE" && Number(r.po_basic_sno) === r4.po_basic_sno);
  check("advance created", !!p4, p4?.payment_no);
  await t.q(`UPDATE dbo.payment_info SET status='Cancelled' WHERE payment_sno=${p4.payment_sno}`);
  await runEntries(t); await runEntries(t);
  check("cancelled -> not recreated", (await advPayments(t, r4.po_basic_sno)).length === 1);
  const a5 = (await t.rec("sp_nt_CreateServiceAgreement", agreementPayload({ advance_type: "NON_RETURNABLE", advance_amount: 2000 })))[0];
  await approveAgreement(t, a5.agreement_sno);
  const r5 = await approveCycle(t, (await lastCycle(t, a5.agreement_sno)).cycle_sno);
  await t.q(`UPDATE dbo.po_request_info SET po_date = DATEADD(DAY, -400, po_date) WHERE po_basic_sno=${r5.po_basic_sno}`);
  await runEntries(t);
  check("PO dated before ADVANCE_FROM_DATE (" + fx.advFrom + ") -> no payment (old POs never flood the run)", (await advPayments(t, r5.po_basic_sno)).length === 0);

  console.log("\n-- info: quotation advances already paid on Dev WITHOUT a supplier-advance row (the lost-branch symptom sql/178 stops from now on)");
  const lost = await t.q(`SELECT p.payment_no, p.po_basic_sno, p.amount FROM dbo.payment_info p WHERE p.payment_type='ADVANCE' AND p.status='Processed' AND NOT EXISTS (SELECT 1 FROM dbo.nt_supplier_advance_payment a WHERE a.payment_sno=p.payment_sno) AND p.po_basic_sno NOT IN (${[po1, po2].join(",")}) ORDER BY p.payment_sno`);
  console.log("  ", JSON.stringify(lost));
} catch (e) {
  fail++;
  console.log("  FAIL  unexpected error:", e.message);
  console.log(e.stack?.split("\n").slice(0, 4).join("\n"));
} finally {
  await t.tx.rollback();
}

// ─────────────────────────────────────────────────────────────────────────────
const after = (await r0(`SELECT COL_LENGTH('dbo.po_request_info','advance_type') AS p, OBJECT_ID('dbo.sp_nt_SyncServiceAdvancePayments') AS s,
  (SELECT COUNT(*) FROM dbo.payment_info WHERE payment_type='ADVANCE') AS adv`))[0];
console.log(`\nafter rollback: po_request_info.advance_type col: ${after.p} | sync proc: ${after.s} | ADVANCE payments: ${after.adv}  (should match "before" - nothing left behind)`);
console.log(`\n${pass} passed, ${fail} failed`);
await pool.close();
process.exit(fail ? 1 : 0);
