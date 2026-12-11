/**
 * Verifies sql/177_service_agreement_advance.sql WITHOUT leaving anything behind: the migration is applied inside one
 * transaction, a Service Agreement with an advance is created -> approved -> its first Service PO cycle is approved (PO raised),
 * every screen's procedure is read back, and the transaction is ALWAYS rolled back.
 *
 *   cd backend-stpl && node sql/_verify_177.mjs [fixtureOutDir]
 *
 * With a fixtureOutDir the real SP output is dumped there (advance_*.json) for the UI harness.
 * Negative cases each run in their own transaction (a proc's own ROLLBACK unwinds the whole outer transaction).
 */
import fs from "node:fs/promises";
import path from "node:path";
import sql from "mssql";
import { configDotenv } from "dotenv";

configDotenv();
const outDir = process.argv[2];

const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER,
  database: process.env.DATABASE, port: parseInt(process.env.DB_PORT) || 1433,
  options: { trustServerCertificate: true, enableArithAbort: true }, connectionTimeout: 15000, requestTimeout: 120000,
}).connect();
console.log("DATABASE =", process.env.DATABASE, "(everything below runs in a transaction that is rolled back)\n");

const script = await fs.readFile(path.resolve("sql/177_service_agreement_advance.sql"), "utf8");
const batches = script.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));

let pass = 0, fail = 0;
const check = (name, ok, extra = "") => { (ok ? pass++ : fail++); console.log(`  ${ok ? "PASS" : "FAIL"}  ${name}${extra ? "  -> " + extra : ""}`); };
const money = (n) => (n == null ? null : Number(n));

const before = (await pool.request().query(`SELECT COL_LENGTH('dbo.service_agreement','advance_type') AS a, COL_LENGTH('dbo.po_request_info','advance_type') AS p,
  (SELECT COUNT(*) FROM dbo.service_agreement) AS agr, (SELECT COUNT(*) FROM dbo.po_request_info) AS pos`)).recordset[0];
console.log("before: service_agreement.advance_type col:", before.a, "| po_request_info.advance_type col:", before.p, "| agreements:", before.agr, "| POs:", before.pos);

// ── fixtures that already exist on Dev ───────────────────────────────────────
const fx = {};
{
  const r = (t) => pool.request().query(t).then((x) => x.recordset);
  fx.service = (await r(`SELECT TOP 1 sm.service_sno FROM dbo.service_master sm JOIN dbo.service_type_master st ON st.service_type_sno=sm.service_type_sno WHERE sm.is_active='Y' AND st.service_type_code='FIXED_RECURRING' ORDER BY sm.service_sno`))[0]?.service_sno;
  fx.serviceVar = (await r(`SELECT TOP 1 sm.service_sno FROM dbo.service_master sm JOIN dbo.service_type_master st ON st.service_type_sno=sm.service_type_sno WHERE sm.is_active='Y' AND st.service_type_code='VARIABLE_RECURRING' ORDER BY sm.service_sno`))[0]?.service_sno;
  fx.org = (await r(`SELECT TOP 1 com_sno, div_sno, brn_sno, dept_sno FROM dbo.service_agreement WHERE status='A' ORDER BY agreement_sno DESC`))[0];
  fx.vendors = (await r(`SELECT TOP 2 kyc_basic_info_sno AS v FROM dbo.kyc_basic_info WHERE vendor_category='SERVICE' AND status='A' ORDER BY kyc_basic_info_sno`)).map((x) => x.v);
  fx.cadence = (await r(`SELECT TOP 1 recurrence_cadence_sno AS c FROM dbo.recurrence_cadence_master WHERE interval_unit='MONTH' AND is_active='Y' ORDER BY recurrence_cadence_sno`))[0]?.c;
  fx.uom = (await r(`SELECT TOP 1 uom_sno AS u FROM dbo.uom_master WHERE is_active='Y' ORDER BY uom_sno`))[0]?.u;
  fx.today = (await r(`SELECT CONVERT(VARCHAR(10), GETDATE(), 120) AS d, DAY(GETDATE()) AS dd, CONVERT(VARCHAR(10), DATEADD(YEAR,1,GETDATE()), 120) AS e`))[0];
}
console.log("fixtures:", JSON.stringify(fx));
if (!fx.service || !fx.org || fx.vendors.length < 2 || !fx.cadence) { console.error("missing fixtures - cannot verify"); process.exit(2); }

const newTx = async () => {
  const tx = new sql.Transaction(pool);
  await tx.begin();
  const run = (text) => new sql.Request(tx).batch(text);
  const exec = async (proc, json) => (await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(json)).execute(proc)).recordset;
  const q = async (text) => (await new sql.Request(tx).query(text)).recordset;
  for (const b of batches) await run(b);
  return { tx, run, exec, q };
};

const agreementPayload = (extra = {}) => ({
  ...fx.org, service_sno: fx.service, qty: 1, rate_amount: 30000, rate_uom_sno: fx.uom ?? null, recurrence_cadence_sno: fx.cadence,
  po_generation_day: fx.today.dd, notify_days_before: 0, period_start_date: fx.today.d, period_end_date: fx.today.e,
  agreement_doc_url: "verify-177.pdf", remarks: "verify 177", created_by: "KTM1004",
  vendors: [{ vendor_sno: fx.vendors[0], share_amount: 30000 }], ...extra,
});

const fixtures = {};
const approveAgreement = async (t, agreement_sno) => {
  const rows = await t.q(`SELECT sa.current_approver_id AS a, (SELECT ws.stage_order_json FROM dbo.workflow_stage ws WHERE ws.workflow_types_id = sa.workflow_types_id AND ws.is_active='Y') AS st FROM dbo.service_agreement sa WHERE sa.agreement_sno=${agreement_sno}`);
  let guard = 0, last;
  let cur = rows[0];
  while (guard++ < 6) {
    last = (await t.exec("sp_approve_service_agreement", { agreement_sno, approved_by: cur.a, comments: "verify", approval_stages: JSON.parse(cur.st), action: "approve" }))[0];
    if (last.result !== "SUCCESS") throw new Error("agreement approve: " + JSON.stringify(last));
    const status = (await t.q(`SELECT status, current_approver_id AS a FROM dbo.service_agreement WHERE agreement_sno=${agreement_sno}`))[0];
    if (status.status === "A") break;
    cur = { a: status.a, st: cur.st };
  }
  return last;
};
const approveCycle = async (t, cycle_sno) => {
  const c = (await t.q(`SELECT spc.current_approver_id AS a, (SELECT ws.stage_order_json FROM dbo.workflow_stage ws WHERE ws.workflow_types_id = spc.workflow_types_id AND ws.is_active='Y') AS st FROM dbo.service_po_cycle spc WHERE spc.cycle_sno=${cycle_sno}`))[0];
  let cur = c, last, guard = 0;
  while (guard++ < 6) {
    last = (await t.exec("sp_nt_ApproveServicePoCycle", { cycle_sno, approved_by: cur.a, comments: "verify", approval_stages: JSON.parse(cur.st), action: "approve" }))[0];
    if (last.result !== "SUCCESS") throw new Error("cycle approve: " + JSON.stringify(last));
    const s = (await t.q(`SELECT status, current_approver_id AS a FROM dbo.service_po_cycle WHERE cycle_sno=${cycle_sno}`))[0];
    if (s.status !== "PENDING_APPROVAL") break;
    cur = { a: s.a, st: cur.st };
  }
  return last;
};

// ─────────────────────────────────────────────────────────────────────────────
let t = await newTx();
try {
  console.log("\n-- migration applies (twice, to prove it is re-runnable)");
  for (const b of batches) await t.run(b);
  check("applied twice without error", true);

  console.log("\n-- A. single supplier, RETURNABLE advance 50,000");
  const created = (await t.exec("sp_nt_CreateServiceAgreement", agreementPayload({ advance_type: "RETURNABLE", advance_amount: 50000 })))[0];
  const a1 = created.agreement_sno;
  check("agreement created", created.result === "SUCCESS", created.agreement_no);
  let row = (await t.q(`SELECT advance_type, advance_amount FROM dbo.service_agreement WHERE agreement_sno=${a1}`))[0];
  check("advance stored on the agreement", row.advance_type === "RETURNABLE" && money(row.advance_amount) === 50000, JSON.stringify(row));
  const terms = JSON.parse((await t.q(`SELECT terms_json FROM dbo.service_agreement_version WHERE agreement_sno=${a1}`))[0].terms_json);
  check("version 1 snapshot keeps the advance", terms.advance_type === "RETURNABLE" && money(terms.advance_amount) === 50000, `${terms.advance_type} ${terms.advance_amount}`);
  let list = (await t.exec("sp_nt_GetServiceAgreements", {})).find((r) => r.agreement_sno === a1);
  check("agreement list returns it", list?.advance_type === "RETURNABLE" && money(list?.advance_amount) === 50000);
  const appr = (await new sql.Request(t.tx).input("Ecno", sql.VarChar(50), row ? (await t.q(`SELECT current_approver_id a FROM dbo.service_agreement WHERE agreement_sno=${a1}`))[0].a : "").execute("sp_nt_GetServiceAgreementsForApproval")).recordset.find((r) => r.agreement_sno === a1);
  check("approver list returns it", appr?.advance_type === "RETURNABLE" && money(appr?.advance_amount) === 50000);
  fixtures.agreementList = list; fixtures.agreementApproval = appr;

  const approved = await approveAgreement(t, a1);
  check("agreement approved", approved.result === "SUCCESS", `auto_po_result=${approved.auto_po_result}`);
  const cycle = (await t.q(`SELECT TOP 1 cycle_sno, status FROM dbo.service_po_cycle WHERE agreement_sno=${a1} ORDER BY cycle_sno DESC`))[0];
  check("first cycle issued", !!cycle, JSON.stringify(cycle));
  const cyc = (await t.exec("sp_nt_GetServicePoCycles", {})).find((r) => r.cycle_sno === cycle.cycle_sno);
  check("Service PO list returns the advance (before the PO exists)", cyc?.advance_type === "RETURNABLE" && money(cyc?.advance_amount) === 50000);
  const cAppr = (await new sql.Request(t.tx).input("Ecno", sql.VarChar(50), (await t.q(`SELECT current_approver_id a FROM dbo.service_po_cycle WHERE cycle_sno=${cycle.cycle_sno}`))[0].a).execute("sp_nt_GetServicePoCyclesForApproval")).recordset.find((r) => r.cycle_sno === cycle.cycle_sno);
  check("Service PO approval list returns the advance", cAppr?.advance_type === "RETURNABLE" && money(cAppr?.advance_amount) === 50000);
  fixtures.cycleBeforePo = cyc; fixtures.cycleApproval = cAppr;

  const cycRes = await approveCycle(t, cycle.cycle_sno);
  check("cycle approved -> PO raised", !!cycRes.po_basic_sno, `po ${cycRes.po_no}`);
  const po = (await t.q(`SELECT po_basic_sno, po_df_no, advance_type, advance_amount FROM dbo.po_request_info WHERE po_basic_sno=${cycRes.po_basic_sno}`))[0];
  check("PO row carries the advance", po.advance_type === "RETURNABLE" && money(po.advance_amount) === 50000, JSON.stringify(po));
  const details = JSON.parse(cycRes.po_details)[0];
  check("PO PDF payload (po_header) carries the advance", details.po_header.advance_type === "RETURNABLE" && money(details.po_header.advance_amount) === 50000, JSON.stringify(details.po_header).slice(0, 120));
  fixtures.poDetails = JSON.parse(cycRes.po_details);

  const vendorSno = (await t.q(`SELECT vendor_sno v FROM dbo.po_request_info WHERE po_basic_sno=${po.po_basic_sno}`))[0].v;
  // the supplier portal only lists/shows APPROVED POs (status 'A'): Service POs are raised approved
  const sup = (await new sql.Request(t.tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify({ kyc_basic_info_sno: vendorSno, po_basic_sno: po.po_basic_sno })).execute("sp_nt_GetPODetailForSupplier")).recordset[0];
  check("supplier login: PO detail shows the advance", sup?.advance_type === "RETURNABLE" && money(sup?.advance_amount) === 50000, JSON.stringify([sup?.advance_type, sup?.advance_amount]));
  const supList = (await new sql.Request(t.tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify({ kyc_basic_info_sno: vendorSno })).execute("sp_nt_GetPOsForSupplier")).recordset.find((r) => r.po_basic_sno === po.po_basic_sno);
  check("supplier login: PO list shows the advance", supList?.advance_type === "RETURNABLE" && money(supList?.advance_amount) === 50000);
  fixtures.supplierDetail = sup; fixtures.supplierList = supList;
  const grn = (await t.exec("sp_nt_GetPendingServiceGrnPOs", {})).find((r) => r.po_basic_sno === po.po_basic_sno);
  check("Service GRN pending list shows the advance", grn?.advance_type === "RETURNABLE" && money(grn?.advance_amount) === 50000);
  fixtures.grnPending = grn;
  const cyc2 = (await t.exec("sp_nt_GetServicePoCycles", {})).find((r) => r.cycle_sno === cycle.cycle_sno);
  const sup0 = JSON.parse(cyc2.vendors_json)[0];
  check("Service PO list: per-supplier PO advance", sup0.po_advance_type === "RETURNABLE" && money(sup0.po_advance_amount) === 50000, JSON.stringify(sup0));
  fixtures.cycleAfterPo = cyc2;
  const hist = (await new sql.Request(t.tx).input("agreement_sno", sql.Int, a1).execute("sp_nt_GetServiceAgreementHistory")).recordset[0];
  const v1 = JSON.parse(hist.versions_json)[0];
  check("History: header + version terms carry the advance", hist.advance_type === "RETURNABLE" && v1.terms.advance_type === "RETURNABLE");
  fixtures.history = hist;

  console.log("\n-- B. edit (resubmit) the approved agreement -> NON_RETURNABLE 20,000, then remove it");
  const upd = (await t.exec("sp_nt_UpdateServiceAgreement", { ...agreementPayload({ advance_type: "NON_RETURNABLE", advance_amount: 20000 }), agreement_sno: a1, edited_by: "KTM1004" }))[0];
  check("update ok", upd.result === "SUCCESS", `version ${upd.version_no}`);
  row = (await t.q(`SELECT advance_type, advance_amount FROM dbo.service_agreement WHERE agreement_sno=${a1}`))[0];
  check("advance changed", row.advance_type === "NON_RETURNABLE" && money(row.advance_amount) === 20000, JSON.stringify(row));
  const v2 = JSON.parse((await t.q(`SELECT terms_json FROM dbo.service_agreement_version WHERE agreement_sno=${a1} AND version_no=2`))[0].terms_json);
  check("version 2 snapshot has the new advance (history diff can show it)", v2.advance_type === "NON_RETURNABLE" && money(v2.advance_amount) === 20000);
  const prev = (await new sql.Request(t.tx).input("Ecno", sql.VarChar(50), (await t.q(`SELECT current_approver_id a FROM dbo.service_agreement WHERE agreement_sno=${a1}`))[0].a).execute("sp_nt_GetServiceAgreementsForApproval")).recordset.find((r) => r.agreement_sno === a1);
  check("approver sees v1 advance in prev_terms to diff against", JSON.parse(prev.prev_terms_json).advance_type === "RETURNABLE");
  fixtures.agreementApprovalEdited = prev;
  // an edit resubmits for approval, and only an Approved / Rejected / Expired agreement can be edited again
  await approveAgreement(t, a1);
  await t.exec("sp_nt_UpdateServiceAgreement", { ...agreementPayload(), agreement_sno: a1, edited_by: "KTM1004" });
  row = (await t.q(`SELECT advance_type, advance_amount FROM dbo.service_agreement WHERE agreement_sno=${a1}`))[0];
  check("no advance on the edit -> cleared (NULL/NULL)", row.advance_type === null && row.advance_amount === null);

  console.log("\n-- C. two suppliers (20,000 + 10,000), NON_RETURNABLE advance 10,000 -> POs carry 6,666.67 + 3,333.33");
  const two = (await t.exec("sp_nt_CreateServiceAgreement", agreementPayload({
    advance_type: "NON_RETURNABLE", advance_amount: 10000,
    vendors: [{ vendor_sno: fx.vendors[0], share_amount: 20000 }, { vendor_sno: fx.vendors[1], share_amount: 10000 }],
  })))[0];
  await approveAgreement(t, two.agreement_sno);
  const cy2 = (await t.q(`SELECT TOP 1 cycle_sno FROM dbo.service_po_cycle WHERE agreement_sno=${two.agreement_sno} ORDER BY cycle_sno DESC`))[0];
  const r2 = await approveCycle(t, cy2.cycle_sno);
  const pos = await t.q(`SELECT po_basic_sno, vendor_sno, advance_type, advance_amount FROM dbo.po_request_info WHERE po_basic_sno IN (SELECT TRY_CAST(value AS INT) FROM STRING_SPLIT('${r2.po_basic_snos}', ','))  ORDER BY po_basic_sno`);
  const sum = pos.reduce((s, p) => s + Number(p.advance_amount || 0), 0);
  check("two POs raised", pos.length === 2, r2.po_basic_snos);
  check("shares are 6666.67 and 3333.33 and add back to 10,000", money(pos[0]?.advance_amount) === 6666.67 && money(pos[1]?.advance_amount) === 3333.33 && Math.abs(sum - 10000) < 0.001, JSON.stringify(pos.map((p) => p.advance_amount)));
  fixtures.splitPos = pos;

  console.log("\n-- D. no advance -> PO has none, and nothing breaks");
  const none = (await t.exec("sp_nt_CreateServiceAgreement", agreementPayload()))[0];
  const nrow = (await t.q(`SELECT advance_type, advance_amount FROM dbo.service_agreement WHERE agreement_sno=${none.agreement_sno}`))[0];
  check("agreement without advance stores NULL/NULL", nrow.advance_type === null && nrow.advance_amount === null);
  await approveAgreement(t, none.agreement_sno);
  const cy3 = (await t.q(`SELECT TOP 1 cycle_sno FROM dbo.service_po_cycle WHERE agreement_sno=${none.agreement_sno} ORDER BY cycle_sno DESC`))[0];
  const r3 = await approveCycle(t, cy3.cycle_sno);
  const p3 = (await t.q(`SELECT advance_type, advance_amount FROM dbo.po_request_info WHERE po_basic_sno=${r3.po_basic_sno}`))[0];
  check("PO without advance has NULL/NULL", p3.advance_type === null && p3.advance_amount === null);

  console.log("\n-- E. an amount typed with no type is ignored (the form only posts it with a type)");
  const orphan = (await t.exec("sp_nt_CreateServiceAgreement", agreementPayload({ advance_amount: 999 })))[0];
  const orow = (await t.q(`SELECT advance_type, advance_amount FROM dbo.service_agreement WHERE agreement_sno=${orphan.agreement_sno}`))[0];
  check("stored as no advance", orow.advance_type === null && orow.advance_amount === null);

  console.log("\n-- F. other PO paths unaffected (a regular PO row still readable with the new columns)");
  const reg = await t.q(`SELECT TOP 1 po_basic_sno, advance_type, advance_amount FROM dbo.po_request_info WHERE po_df_no NOT LIKE 'SVO-%' ORDER BY po_basic_sno DESC`);
  check("regular PO: advance columns are NULL", reg.length === 0 || (reg[0].advance_type === null && reg[0].advance_amount === null));
} catch (e) {
  fail++;
  console.log("  FAIL  unexpected error:", e.message);
} finally {
  await t.tx.rollback().catch(() => {});
}

// ── negative cases, one transaction each ─────────────────────────────────────
const negative = async (name, payload, expectNo) => {
  const nt = await newTx();
  try {
    await nt.exec("sp_nt_CreateServiceAgreement", payload);
    check(name, false, "no error was raised");
  } catch (e) {
    check(name, e.number === expectNo || String(e.message).includes(String(expectNo)), `${e.number}: ${e.message}`);
  } finally {
    await nt.tx.rollback().catch(() => {});
  }
};
console.log("\n-- G. validation (each in its own transaction)");
await negative("unknown advance type is refused", agreementPayload({ advance_type: "BOGUS", advance_amount: 100 }), 58113);
await negative("type without a positive amount is refused", agreementPayload({ advance_type: "RETURNABLE" }), 58114);
await negative("zero amount is refused", agreementPayload({ advance_type: "NON_RETURNABLE", advance_amount: 0 }), 58114);
{
  const nt = await newTx();
  try {
    const x = (await nt.exec("sp_nt_CreateServiceAgreement", agreementPayload({ advance_type: "returnable", advance_amount: 100 })))[0];
    const r = (await nt.q(`SELECT advance_type FROM dbo.service_agreement WHERE agreement_sno=${x.agreement_sno}`))[0];
    check("type is case-insensitive (stored upper-case)", r.advance_type === "RETURNABLE");
  } catch (e) { check("type is case-insensitive", false, e.message); }
  finally { await nt.tx.rollback().catch(() => {}); }
}
{
  // the table CHECK is the last line of defence: a hand-written INSERT/UPDATE with a bad pair must fail
  const nt = await newTx();
  try {
    await nt.q(`UPDATE TOP (1) dbo.service_agreement SET advance_type='RETURNABLE', advance_amount=NULL`);
    check("table CHECK rejects a type with no amount", false, "no error");
  } catch (e) { check("table CHECK rejects a type with no amount", /CK_service_agreement_advance/.test(e.message), e.message.slice(0, 90)); }
  finally { await nt.tx.rollback().catch(() => {}); }
}

const after = (await pool.request().query(`SELECT COL_LENGTH('dbo.service_agreement','advance_type') AS a, COL_LENGTH('dbo.po_request_info','advance_type') AS p,
  (SELECT COUNT(*) FROM dbo.service_agreement) AS agr, (SELECT COUNT(*) FROM dbo.po_request_info) AS pos`)).recordset[0];
check("rollback left Dev exactly as it was (columns + row counts)", after.a === before.a && after.p === before.p && after.agr === before.agr && after.pos === before.pos, JSON.stringify(after));

if (outDir) {
  await fs.mkdir(outDir, { recursive: true });
  for (const [k, v] of Object.entries(fixtures)) await fs.writeFile(path.join(outDir, `advance_${k}.json`), JSON.stringify(v, null, 2));
  console.log("\nfixtures written to", outDir);
}
console.log(`\n${pass} passed, ${fail} failed`);
await pool.close();
process.exit(fail ? 1 : 0);
