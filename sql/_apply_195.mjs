// Applies 195 inside ONE transaction on the DB in .env, runs checks behind savepoints, then MODE=dry (default) ROLLBACK
// or MODE=commit (only if every check passed; writes backups/195_{ROLLBACK,applied}_<db>.sql first).
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import sql from "mssql";
import { configDotenv } from "dotenv";
import { PATCHES, PATCH_ORDER, PRE_SQL, ADD_PR_LINES_PROC } from "./195_grn_rate_vendor_driven_services_lr_quotation_items_patches.mjs";
configDotenv();
const MODE = process.env.MODE === "commit" ? "commit" : "dry";
const here = path.dirname(fileURLToPath(import.meta.url));
const DB = process.env.DATABASE || process.env.DB_NAME;
const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: DB,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 30000, requestTimeout: 120000, pool: { max: 2, min: 0 },
}).connect();
console.log("Database:", DB, "| mode:", MODE);
const tx = new sql.Transaction(pool);
await tx.begin();
const q = async (t) => (await new sql.Request(tx).query(t)).recordset;
const run = async (t) => { await new sql.Request(tx).batch(t); };
let ok = 0, bad = 0;
const check = (n, c, d = "") => { c ? ok++ : bad++; console.log(`${c ? "PASS" : "FAIL"}  ${n}${d ? "  -> " + d : ""}`); };
const expectErr = async (n, fn, re) => { try { await fn(); check(n, false, "no error"); } catch (e) { check(n, re.test(e.message), e.message.slice(0, 120)); } };
const createOrAlter = (def) => {
  const lines = def.split("\n"); let i = 0;
  while (i < lines.length && (!lines[i].trim() || lines[i].trim().startsWith("--"))) i++;
  const rest = lines.slice(i).join("\n");
  if (/^\s*CREATE\s+OR\s+ALTER\b/i.test(rest)) return rest;
  return rest.replace(/^(\s*)CREATE(\s+)(PROC(?:EDURE)?|VIEW|FUNCTION)\b/i, "$1CREATE OR ALTER$2$3");
};
const rollback = [], applied = [];
try {
  for (const s of PRE_SQL) await run(s);
  await run(ADD_PR_LINES_PROC); applied.push(ADD_PR_LINES_PROC);
  for (const name of PATCH_ORDER) {
    const [r] = await q(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.${name}')) d`);
    if (!r.d) throw new Error(`${name} not found`);
    rollback.push(createOrAlter(r.d.replace(/\r\n/g, "\n")));
    const patched = createOrAlter(PATCHES[name](r.d));
    await run(patched); applied.push(patched);
    check(`patched ${name}`, true);
  }
  await run("EXEC sp_refreshview 'dbo.vw_PR_Basic_Info'");
  const cols = await q("SELECT name FROM sys.columns WHERE object_id=OBJECT_ID('dbo.vw_PR_Basic_Info') AND name='lr_no'");
  check("view exposes lr_no", cols.length === 1);

  if (process.env.TESTS !== "0") {
    const t = await import("./_tests_195.mjs");
    await run("SAVE TRANSACTION before_tests"); // test rows must never be committed, even in commit mode
    await t.runTests({ q, run, check, expectErr, sql, tx });
    if (process.env.MODE === "commit") await run("ROLLBACK TRANSACTION before_tests");
  }
} catch (e) { bad++; console.error("ERROR:", e.message); }
console.log(`\n${ok} passed, ${bad} failed`);
if (MODE === "commit" && bad === 0) {
  await fs.mkdir(path.join(here, "backups"), { recursive: true });
  await fs.writeFile(path.join(here, "backups", `195_ROLLBACK_${DB}.sql`), rollback.join("\nGO\n") + "\nGO\n");
  await fs.writeFile(path.join(here, "backups", `195_applied_${DB}.sql`), applied.join("\nGO\n") + "\nGO\n");
  await tx.commit(); console.log("COMMITTED");
} else { try { await tx.rollback(); } catch { /* the GRN over-rate test's own ROLLBACK already ended the transaction */ } console.log(MODE === "commit" ? "NOT committed (failures)" : "ROLLED BACK (dry run)"); }
await pool.close();
process.exit(bad ? 1 : 0);
