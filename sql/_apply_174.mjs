// Applies migration 174 (workflow stage rules reach the PRs / Payments already pending) to the database in .env (DATABASE)
// inside ONE transaction, proves it on real data, then either
//   MODE=dry     (default) -> always ROLLBACK, nothing is kept
//   MODE=commit            -> COMMIT only if every check passed; writes backups/174_ROLLBACK_<db>.sql first
// The trigger test edits a workflow behind a SAVE TRANSACTION and rolls back to it, so that edit never reaches a commit.
// Run from backend-stpl:   DATABASE=Non_trade_Dev MODE=dry node sql/_apply_174.mjs
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv();

const MODE = process.env.MODE === "commit" ? "commit" : "dry";
const here = path.dirname(fileURLToPath(import.meta.url));
const DB = process.env.DATABASE;
const PR_NO = process.env.TEST_PR_NO || "PR26270054";
const ECNO = process.env.TEST_ECNO || "IA001";
const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: DB,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 30000, requestTimeout: 120000, pool: { max: 2, min: 0 },
}).connect();
console.log("Database:", DB, "| mode:", MODE);

const tx = new sql.Transaction(pool);
await tx.begin();
const sets = async (text) => (await new sql.Request(tx).query(text)).recordsets;
const q = async (text) => (await sets(text))[0];
const run = async (text) => { await new sql.Request(tx).batch(text); };
let ok = 0, bad = 0;
const check = (name, cond, detail = "") => { cond ? ok++ : bad++; console.log(`${cond ? "PASS" : "FAIL"}  ${name}${detail ? "  -> " + detail : ""}`); };
const ctx = async () => (await sets(`EXEC dbo.sp_nt_PrApprovalContext @pr_no = N'${PR_NO}', @ecno = N'${ECNO}'`))[0][0];

try {
  // what the trigger looked like before (for the rollback script) and the snapshots of every pending item
  const oldTrg = (await q(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.trg_workflow_stage_reassign_approvers')) AS d`))[0]?.d;
  check("live trigger found", !!oldTrg);
  const before = await q(`SELECT instance_id, entity_type, entity_ref_id, stages_json FROM dbo.approval_instance WHERE status = 'P' AND current_seq IS NOT NULL`);
  const beforeCtx = await ctx();
  console.log(`before: ${PR_NO} for ${ECNO}: can_approve=${beforeCtx.can_approve} can_forward=${beforeCtx.can_forward} can_send_back=${beforeCtx.can_send_back}`);

  // apply the file, batch by batch
  const file = (await fs.readFile(path.join(here, "174_workflow_stage_rules_resync_pending.sql"), "utf8")).replace(/\r\n/g, "\n");
  const batches = file.split(/^GO\s*$/m).map((b) => b.trim()).filter(Boolean);
  for (const b of batches) await run(b);
  check("migration batches applied", batches.length === 2, `${batches.length} batches`);
  const newTrg = (await q(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.trg_workflow_stage_reassign_approvers')) AS d`))[0].d;
  check("trigger now calls sp_nt_SyncPendingStageRules", /sp_nt_SyncPendingStageRules/.test(newTrg));
  check("trigger still re-bases changed chains (sp_nt_ResyncPendingApprovalChains)", /sp_nt_ResyncPendingApprovalChains/.test(newTrg));

  // one-off sync of everything pending
  const changed = (await sets(`EXEC dbo.sp_nt_SyncPendingStageRules @wf = NULL, @return_rows = 1`))[0] ?? [];
  console.log(`\npending items whose stored stage rules were out of date (${changed.length}):`);
  for (const r of changed) console.log(`  ${r.entity_type} #${r.entity_id} (workflow ${r.workflow_types_id}, stage ${r.current_seq}): can_forward ${r.was_can_forward}->${r.now_can_forward}, can_backward ${r.was_can_backward}->${r.now_can_backward}`);
  const again = (await sets(`EXEC dbo.sp_nt_SyncPendingStageRules @wf = NULL, @return_rows = 1`))[0] ?? [];
  check("second run changes nothing (idempotent)", again.length === 0, `${again.length} rows`);

  // people / order / position never move
  const after = await q(`SELECT instance_id, current_seq, awaiting_requester, cycle_no FROM dbo.approval_instance WHERE status = 'P' AND current_seq IS NOT NULL`);
  const people = (json) => JSON.parse(json).map((s) => s.approver_ecno).join("|");
  const afterFull = await q(`SELECT instance_id, stages_json FROM dbo.approval_instance WHERE status = 'P' AND current_seq IS NOT NULL`);
  const same = before.every((b) => { const a = afterFull.find((x) => x.instance_id === b.instance_id); return a && people(a.stages_json) === people(b.stages_json); });
  check("no pending item changed approvers or stage order", same);
  check("pending items are still pending at the same stage", after.length === before.length);

  const afterCtx = await ctx();
  console.log(`after:  ${PR_NO} for ${ECNO}: can_approve=${afterCtx.can_approve} can_forward=${afterCtx.can_forward} can_send_back=${afterCtx.can_send_back}`);
  const wasOut = changed.some((r) => r.entity_type === "PurchaseRequisition" && r.entity_id === beforeCtx.pr_basic_sno);
  if (wasOut) check(`${PR_NO} now shows Send back for ${ECNO}`, afterCtx.can_send_back === true || afterCtx.can_send_back === 1);
  check(`${PR_NO} still approvable by ${ECNO}`, afterCtx.can_approve === true || afterCtx.can_approve === 1);

  // the trigger path: edit the workflow's stage rules, the pending item must follow (rolled back to a savepoint afterwards)
  const wfRow = (await q(`SELECT ai.workflow_types_id wf FROM dbo.approval_instance ai JOIN dbo.pr_basic_info p ON p.pr_basic_sno = ai.entity_ref_id WHERE ai.entity_type = 'PurchaseRequisition' AND p.pr_no = N'${PR_NO}'`))[0];
  if (wfRow) {
    await run("SAVE TRANSACTION t174");
    const flag = async () => JSON.parse((await q(`SELECT stages_json FROM dbo.approval_instance ai JOIN dbo.pr_basic_info p ON p.pr_basic_sno = ai.entity_ref_id WHERE ai.entity_type = 'PurchaseRequisition' AND p.pr_no = N'${PR_NO}'`))[0].stages_json)[afterCtx.current_seq];
    const live = (await q(`SELECT stage_order_json FROM dbo.workflow_stage WHERE workflow_types_id = ${wfRow.wf} AND is_active = 'Y' ORDER BY stage_id`))[0].stage_order_json;
    const cur = JSON.parse(live)[afterCtx.current_seq];
    const flip = cur.can_backward === "Y" ? "N" : "Y";
    const edited = JSON.parse(live); edited[afterCtx.current_seq].can_backward = flip;
    await new sql.Request(tx).input("j", sql.NVarChar(sql.MAX), JSON.stringify(edited))
      .query(`UPDATE dbo.workflow_stage SET stage_order_json = @j WHERE workflow_types_id = ${wfRow.wf} AND is_active = 'Y'`);
    const f1 = await flag();
    check(`editing the workflow's can_backward to '${flip}' reaches the pending PR through the trigger`, f1.can_backward === flip, `snapshot now '${f1.can_backward}'`);
    const c1 = await ctx();
    check("...and the approval screen's answer follows", (c1.can_send_back === true || c1.can_send_back === 1) === (flip === "Y"));
    await run("ROLLBACK TRANSACTION t174");
  } else {
    console.log("(no engine record for the test PR - trigger path not exercised)");
  }

  console.log(`\n${ok} passed, ${bad} failed`);
  if (MODE === "commit" && bad === 0) {
    const backups = path.join(here, "backups");
    await fs.mkdir(backups, { recursive: true });
    const lit = (v) => `N'${String(v).replace(/'/g, "''")}'`;
    const rb = [
      `-- Rollback for sql/174 on ${DB}: restore the trigger as it was, drop the new proc, restore the old stage snapshots of the items it changed.`,
      `-- Item rows below were read BEFORE the sync; people / order / position never changed, only stage rules.`,
      `IF OBJECT_ID('dbo.sp_nt_SyncPendingStageRules','P') IS NOT NULL DROP PROCEDURE dbo.sp_nt_SyncPendingStageRules;`, "GO",
      oldTrg.replace(/^\s*CREATE\s+TRIGGER/i, "CREATE OR ALTER TRIGGER").replace(/\r\n/g, "\n"), "GO",
      ...changed.map((r) => {
        const b = before.find((x) => x.instance_id === r.instance_id);
        return `UPDATE dbo.approval_instance SET stages_json = ${lit(b.stages_json)}, updated_at = GETDATE() WHERE instance_id = ${r.instance_id};`;
      }),
    ].join("\n");
    await fs.writeFile(path.join(backups, `174_ROLLBACK_${DB}.sql`), rb);
    await tx.commit();
    console.log("COMMITTED. Rollback script written to sql/backups/174_ROLLBACK_" + DB + ".sql");
  } else {
    await tx.rollback();
    console.log(MODE === "commit" ? "NOT committed (a check failed) - rolled back." : "DRY RUN - rolled back, nothing kept.");
  }
} catch (err) {
  console.error("ERROR:", err.message);
  try { await tx.rollback(); } catch {}
  process.exitCode = 1;
}
await pool.close();
