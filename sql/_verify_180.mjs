// Dry-run of sql/180 inside ONE transaction that is always rolled back.
import sql from "mssql"; import { configDotenv } from "dotenv"; import fs from "fs";
configDotenv({ quiet: true });
const pool = await new sql.ConnectionPool({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE, port: parseInt(process.env.DB_PORT)||1433, options:{trustServerCertificate:true}, connectionTimeout:15000, requestTimeout:60000 }).connect();
console.log("DATABASE =", process.env.DATABASE);
const batches = f => fs.readFileSync(f, "utf8").split(/^\s*GO\s*$/im).map(s=>s.trim()).filter(Boolean);
const q = async (r, t) => (await r.query(t)).recordset;
let pass = 0, fail = 0; const ok = (c, m) => { c ? pass++ : fail++; console.log((c ? "ok   " : "FAIL ") + m); };
const before = (await q(pool.request(), `SELECT COUNT(*) n FROM dbo.nt_supplier_advance_payment`))[0].n;
const tx = new sql.Transaction(pool); await tx.begin();
try {
  for (const b of batches("sql/180_backfill_advance_supplier_rows.sql")) await new sql.Request(tx).batch(b);
  const rows = await q(new sql.Request(tx), `SELECT * FROM dbo.nt_supplier_advance_payment WHERE payment_sno IN (53148,59187) ORDER BY payment_sno`);
  ok(rows.length === 2, "two rows inserted");
  const a = rows[0], b = rows[1];
  ok(a.vendor_sno === 122 && a.po_basic_sno === 1137 && Number(a.amount) === 975 && a.journal_sno === 93 && a.reference_no === "PAY-2026-000020", "row for PAY-2026-000020 correct");
  ok(b.vendor_sno === 96 && b.po_basic_sno === 1138 && Number(b.amount) === 55997.38 && b.journal_sno === 211 && b.reference_no === "PAY-2026-000029", "row for PAY-2026-000029 correct");
  ok(rows.every(r => /^ADV-\d{6}$/.test(r.advance_no) && Number(r.adjusted_amount) === 0 && r.is_active === "Y" && r.mode === "NEFT"), "numbers ADV-nnnnnn, nothing adjusted, active, NEFT");
  ok(rows.every(r => /\[backfilled sql\/180\]$/.test(r.remarks)), "remarks carry the backfill marker");
  const idsBefore = rows.map(r => r.advance_sno).join();
  for (const bb of batches("sql/180_backfill_advance_supplier_rows.sql")) await new sql.Request(tx).batch(bb);
  const again = await q(new sql.Request(tx), `SELECT advance_sno FROM dbo.nt_supplier_advance_payment WHERE payment_sno IN (53148,59187) ORDER BY payment_sno`);
  ok(again.length === 2 && again.map(r => r.advance_sno).join() === idsBefore, "second run inserts nothing (idempotent)");
  const offered = await q(new sql.Request(tx), `SELECT advance_no, balance, scope FROM dbo.fn_nt_PaymentAdvancesForBills(96, N'[]')`);
  ok(Array.isArray(offered), "netting function still evaluates (no invoices -> nothing offered)");
  // the rollback file's guard + delete pattern, still inside the tx
  for (const rb of batches("sql/backups/backfill_advance_supplier_rows_2026-12-02_ROLLBACK.sql")) await new sql.Request(tx).batch(rb);
  const gone = await q(new sql.Request(tx), `SELECT COUNT(*) n FROM dbo.nt_supplier_advance_payment WHERE payment_sno IN (53148,59187)`);
  ok(gone[0].n === 0, "rollback file removes exactly the two backfilled rows");
} finally { await tx.rollback(); }
const after = (await q(pool.request(), `SELECT COUNT(*) n FROM dbo.nt_supplier_advance_payment`))[0].n;
ok(after === before, `database unchanged after rollback (${before} rows)`);
console.log(`${pass} passed, ${fail} failed`);
await pool.close(); process.exit(fail ? 1 : 0);
