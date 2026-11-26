// Verifies sql/162 (one workflow per approval type for a company/division/branch/department).
// The migration is applied INSIDE every transaction below and every transaction is ALWAYS rolled back - nothing is left behind.
//   node sql/_verify_162.mjs            (run from the backend-stpl directory)  -> default: verify, migration applied inside each tx
//   node sql/_verify_162.mjs apply      -> only COMMITS the migration (after the verification passed, and only with the user's OK)
//   node sql/_verify_162.mjs post       -> re-runs the checks against the already-migrated Dev DB (+ the per-type lock check)
import fs from "node:fs/promises";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
if (process.env.DATABASE !== "Non_trade_Dev") { console.error("Refusing: not Non_trade_Dev (", process.env.DATABASE, ")"); process.exit(1); }
const MODE = process.argv[2] || "verify";
const cfg = { user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true }, requestTimeout: 120000, connectionTimeout: 30000, pool: { max: 1, min: 0 } };
const pool = await new sql.ConnectionPool(cfg).connect();
console.log("DB =", process.env.DATABASE, "| mode =", MODE);
const split = (s) => s.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));
const batches = split(await fs.readFile(new URL("./162_workflow_scope_unique.sql", import.meta.url), "utf8"));
const scalar = async (s) => Object.values((await pool.request().query(s)).recordset[0] ?? {})[0];

if (MODE === "apply") {
  const before = await scalar(`SELECT OBJECT_ID('dbo.sp_nt_AssertWorkflowScopeFree')`);
  console.log("check proc already there before apply:", !!before);
  const tx = new sql.Transaction(pool); await tx.begin();
  try { for (const b of batches) await new sql.Request(tx).batch(b); await tx.commit(); console.log("COMMITTED sql/162 (", batches.length, "batches )"); }
  catch (e) { try { await tx.rollback(); } catch {} console.log("APPLY FAILED, rolled back:", e.message); process.exit(1); }
  console.log("check proc after apply:", !!(await scalar(`SELECT OBJECT_ID('dbo.sp_nt_AssertWorkflowScopeFree')`)));
  await pool.close(); process.exit(0);
}

let failures = 0;
const check = (label, ok, extra = "") => { console.log(`${ok ? "PASS" : "FAIL"}  ${label}${extra ? "  " + extra : ""}`); if (!ok) failures++; };
const POST = MODE === "post";
const E1 = "VendorDrivenPurchaseRequisition", E2 = "PurchaseRequisition";

// two departments with no workflow of either approval type yet, so the scenarios cannot collide with real data
const free = (await pool.request().query(`
  SELECT TOP 2 dp.dept_sno, dp.com_sno, dp.div_sno, dp.brn_sno, dp.dept_name FROM dbo.dept_master dp
  WHERE dp.is_active='Y' AND NOT EXISTS (SELECT 1 FROM dbo.workflow_types t JOIN dbo.approval_workflow_master m ON m.workflow_id=t.workflow_id
                                         WHERE m.entity_type IN ('${E1}','${E2}') AND t.dept_sno = dp.dept_sno)
  ORDER BY dp.dept_sno`)).recordset;
if (free.length < 2) { console.log("need 2 departments free of both approval types; found", free.length); process.exit(1); }
const [X, Y] = free;
console.log("free departments used:", X.dept_name, `(${X.dept_sno})`, "and", Y.dept_name, `(${Y.dept_sno})`);
const row = (d, extra = {}) => ({ workflow_types_name: "verify", workflow_types_description: "verify", com_sno: d.com_sno, div_sno: d.div_sno, brn_sno: d.brn_sno, dept_sno: d.dept_sno, is_active: "Y", stage_order_json: "[]", ...extra });
// a department held today by an existing ACTIVE Vendor PR workflow (wf 22 TCS-Coimbatore / Canteen on Dev)
const held = (await pool.request().query(`
  SELECT TOP 1 t.workflow_id, t.workflow_types_id, t.com_sno, t.div_sno, t.brn_sno, t.dept_sno, m.workflow_name FROM dbo.workflow_types t
  JOIN dbo.approval_workflow_master m ON m.workflow_id=t.workflow_id WHERE m.entity_type='${E1}' AND m.is_active='Y' AND t.is_active='Y' ORDER BY t.workflow_types_id`)).recordset[0];
console.log("existing held scope used:", JSON.stringify(held));

const errNo = (e) => e?.number ?? e?.originalError?.info?.number ?? e?.precedingErrors?.[0]?.number;
async function inTx(name, fn, expectedNo) {
  console.log(`\n── ${name}`);
  const tx = new sql.Transaction(pool); await tx.begin();
  const R = () => new sql.Request(tx);
  const call = async (sp, obj) => { const rq = R(); rq.input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(obj)); return (await rq.execute(sp)).recordset; };
  try {
    if (!POST) for (const b of batches) await new sql.Request(tx).batch(b);
    await fn({ call, q: async (t) => (await R().query(t)).recordset });
    if (expectedNo) check(`${name}: expected error ${expectedNo} but the call succeeded`, false);
  } catch (e) {
    if (!expectedNo) check(`${name}: unexpected error`, false, e.message);
    else { check(`${name}: refused with ${expectedNo}`, errNo(e) === expectedNo, `(got ${errNo(e)})`); console.log("      message:", e.message); lastMsg = e.message; }
  } finally { try { await tx.rollback(); } catch {} }
}
let lastMsg = "";
const saveFull = (call, entity, rows, extra = {}) => call("dbo.sp_nt_SaveFullWorkflow", { workflow_name: "verify wf", entity_type: entity, description: "verify", is_active: "Y", created_by: "verify", workflow_types: rows, ...extra });

await inTx("1 new workflow with a scope an existing Vendor PR workflow holds", async ({ call }) => {
  await saveFull(call, E1, [row(held)]);
}, 56210);
check("1 message names the holding workflow and the department", lastMsg.includes(`workflow #${held.workflow_id}`) && /already has a workflow for/.test(lastMsg), "");

await inTx("2 new workflow on free departments is saved", async ({ call, q }) => {
  const r = await saveFull(call, E1, [row(X), row(Y)]);
  check("2 returns the new workflow id", !!r?.[0]?.workflow_id && r[0].status === "SUCCESS");
  const n = (await q(`SELECT COUNT(*) n FROM dbo.workflow_types WHERE workflow_id=${r[0].workflow_id} AND is_active='Y'`))[0].n;
  check("2 both rows written", n === 2, `(${n})`);
});

await inTx("3 the same department twice in one new workflow", async ({ call }) => {
  await saveFull(call, E1, [row(X), row(X, { workflow_types_name: "other card" })]);
}, 56212);

await inTx("4 second workflow of the same approval type on the same department", async ({ call }) => {
  await saveFull(call, E1, [row(X)]);
  await saveFull(call, E1, [row(X)]);
}, 56210);

await inTx("5 same department under a DIFFERENT approval type is allowed", async ({ call }) => {
  const a = await saveFull(call, E1, [row(X)]);
  const b = await saveFull(call, E2, [row(X)]);
  check("5 both saved", !!a?.[0]?.workflow_id && !!b?.[0]?.workflow_id);
});

await inTx("6 an INACTIVE new workflow holds nothing", async ({ call }) => {
  await saveFull(call, E1, [row(X)]);
  const r = await saveFull(call, E1, [row(X)], { is_active: "N" });
  check("6 inactive duplicate saved", r?.[0]?.status === "SUCCESS");
});

await inTx("7 add a department another workflow holds (SaveWorkflowType)", async ({ call }) => {
  const a = await saveFull(call, E1, [row(X)]);
  await call("dbo.sp_nt_SaveWorkflowType", { workflow_id: a[0].workflow_id, workflow_types_name: "t", com_sno: held.com_sno, div_sno: held.div_sno, brn_sno: held.brn_sno, dept_sno: held.dept_sno, created_by: "verify" });
}, 56210);

await inTx("8 add a free department (SaveWorkflowType), then add it AGAIN", async ({ call }) => {
  const a = await saveFull(call, E1, [row(X)]);
  const r = await call("dbo.sp_nt_SaveWorkflowType", { workflow_id: a[0].workflow_id, workflow_types_name: "t", com_sno: Y.com_sno, div_sno: Y.div_sno, brn_sno: Y.brn_sno, dept_sno: Y.dept_sno, created_by: "verify" });
  check("8 first add works", r?.[0]?.status === "SUCCESS");
  await call("dbo.sp_nt_SaveWorkflowType", { workflow_id: a[0].workflow_id, workflow_types_name: "t", com_sno: Y.com_sno, div_sno: Y.div_sno, brn_sno: Y.brn_sno, dept_sno: Y.dept_sno, created_by: "verify" });
}, 56210);

await inTx("9 retire a row, another workflow takes the department, then SaveWorkflowType tries to re-activate it", async ({ call, q }) => {
  const a = await saveFull(call, E1, [row(X)]);
  const wtId = (await q(`SELECT workflow_types_id id FROM dbo.workflow_types WHERE workflow_id=${a[0].workflow_id}`))[0].id;
  await call("dbo.sp_nt_DeleteWorkflowType", { workflow_types_id: wtId, modified_by: "verify" });
  const b = await saveFull(call, E1, [row(X)]);
  check("9 department is free once retired", !!b?.[0]?.workflow_id);
  await call("dbo.sp_nt_SaveWorkflowType", { workflow_id: a[0].workflow_id, workflow_types_name: "t", com_sno: X.com_sno, div_sno: X.div_sno, brn_sno: X.brn_sno, dept_sno: X.dept_sno, created_by: "verify" });
}, 56210);

await inTx("10 move a row onto a department another workflow holds (UpdateWorkflowType)", async ({ call, q }) => {
  const a = await saveFull(call, E1, [row(X)]);
  const b = await saveFull(call, E1, [row(Y)]);
  const bType = (await q(`SELECT workflow_types_id id FROM dbo.workflow_types WHERE workflow_id=${b[0].workflow_id}`))[0].id;
  await call("dbo.sp_nt_UpdateWorkflowType", { workflow_types_id: bType, com_sno: X.com_sno, div_sno: X.div_sno, brn_sno: X.brn_sno, dept_sno: X.dept_sno, modified_by: "verify" });
  void a;
}, 56210);

await inTx("11 renaming / re-describing an existing row is never blocked, even next to a legacy duplicate", async ({ call, q }) => {
  const a = await saveFull(call, E1, [row(X)]);
  // simulate an OLD duplicate that predates this migration: raw insert, bypassing the procedures
  await q(`INSERT INTO dbo.workflow_types (workflow_types_name, workflow_id, workflow_name, is_active, brn_sno, dept_sno, com_sno, div_sno, created_by)
           SELECT 'legacy dup', ${a[0].workflow_id}, 'legacy', 'Y', ${X.brn_sno}, ${X.dept_sno}, ${X.com_sno}, ${X.div_sno}, 'verify'`);
  const ids = (await q(`SELECT workflow_types_id id FROM dbo.workflow_types WHERE workflow_id=${a[0].workflow_id} ORDER BY workflow_types_id`)).map((r) => r.id);
  const r = await call("dbo.sp_nt_UpdateWorkflowType", { workflow_types_id: ids[0], workflow_types_name: "renamed", workflow_types_description: "x", is_active: "Y", modified_by: "verify" });
  check("11 rename of an already-active row succeeds", r?.[0]?.status === "SUCCESS" && r[0].workflow_types_name === "renamed");
  // ...and the legacy duplicate can be retired
  const d = await call("dbo.sp_nt_DeleteWorkflowType", { workflow_types_id: ids[1], modified_by: "verify" });
  check("11 retiring the duplicate succeeds", d?.[0]?.status === "SUCCESS");
});

await inTx("12 an existing real row can still be renamed", async ({ call }) => {
  const r = await call("dbo.sp_nt_UpdateWorkflowType", { workflow_types_id: held.workflow_types_id, workflow_types_name: "verify-rename", is_active: "Y", modified_by: "verify" });
  check("12 update of a live row succeeds", r?.[0]?.status === "SUCCESS");
});

await inTx("13 changing a workflow's approval type onto a scope that type already holds", async ({ call }) => {
  const a = await saveFull(call, E1, [row(X)]);
  await saveFull(call, E2, [row(X)]);
  await call("dbo.sp_nt_UpdateWorkflowMaster", { workflow_id: a[0].workflow_id, entity_type: E2, modified_by: "verify" });
}, 56210);

await inTx("14 renaming a workflow (no approval-type change) works", async ({ call }) => {
  const a = await saveFull(call, E1, [row(X)]);
  const r = await call("dbo.sp_nt_UpdateWorkflowMaster", { workflow_id: a[0].workflow_id, workflow_name: "renamed wf", description: "d", is_active: "Y", modified_by: "verify" });
  check("14 workflow renamed", r?.[0]?.workflow_name === "renamed wf");
});

if (POST) {
  console.log("\n── 15 the per-approval-type lock is consulted (a second connection holds it, the save must wait then fail with 56211)");
  const poolB = await new sql.ConnectionPool(cfg).connect();
  const txA = new sql.Transaction(poolB); await txA.begin();
  const txB = new sql.Transaction(pool); await txB.begin();
  try {
    const rq = new sql.Request(txA);
    rq.input("r", sql.NVarChar(255), "wf_scope:" + E1.toUpperCase());
    const lk = await rq.query(`DECLARE @rc INT; EXEC @rc = sys.sp_getapplock @Resource=@r, @LockMode='Exclusive', @LockOwner='Transaction', @LockTimeout=0; SELECT @rc AS rc;`);
    check("15 test holds the lock", lk.recordset[0].rc >= 0);
    const t0 = Date.now();
    try {
      const rq2 = new sql.Request(txB);
      rq2.input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify({ workflow_name: "verify wf", entity_type: E1, is_active: "Y", created_by: "verify", workflow_types: [row(X)] }));
      await rq2.execute("dbo.sp_nt_SaveFullWorkflow");
      check("15 save was blocked by the lock", false);
    } catch (e) {
      const waited = Date.now() - t0;
      check("15 save waited for the lock and then failed with 56211", errNo(e) === 56211 && waited >= 12000, `(no ${errNo(e)}, waited ${waited} ms)`);
    }
  } finally { try { await txB.rollback(); } catch {} try { await txA.rollback(); } catch {} await poolB.close(); }
}

console.log("\nresidue check (must be 0 rows with created_by='verify'):", await scalar(`SELECT COUNT(*) FROM dbo.workflow_types WHERE created_by='verify'`), "types,",
  await scalar(`SELECT COUNT(*) FROM dbo.approval_workflow_master WHERE created_by='verify'`), "workflows");
console.log(failures ? `\n${failures} FAILURE(S)` : "\nALL CHECKS PASSED");
await pool.close();
process.exit(failures ? 1 : 0);
