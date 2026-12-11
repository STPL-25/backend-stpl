/**
 * Loads the HSN master (sql/168_hsn_master.sql must be applied first).
 *
 *   cd backend-stpl && node sql/seed_hsn_master.mjs              # insert the codes that are missing, commit
 *   cd backend-stpl && node sql/seed_hsn_master.mjs --dry-run    # same, in a transaction that is always rolled back
 *
 * Data: sql/data/hsn_master_gstextract_2026-07-28.json - [code, description, gst_rate | null, rate_basis | null] per row,
 * taken from "HSN Code List with GST Rates" (gstextract.com, generated 2026-07-28); see the header of 168_hsn_master.sql for
 * what was cleaned.
 *
 * Only codes that are NOT in hsn_master yet are inserted (an edited, deactivated or user-added code is left exactly as it is),
 * so it can be re-run. Everything goes in one transaction: all rows or none. Run it from the backend-stpl directory - dotenv
 * reads .env relative to the working directory. It prints the database it is writing to before it writes.
 */
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import sql from "mssql";
import { configDotenv } from "dotenv";

configDotenv();

const dryRun = process.argv.includes("--dry-run");
const dataFile = path.join(path.dirname(fileURLToPath(import.meta.url)), "data", "hsn_master_gstextract_2026-07-28.json");

if (!process.env.SERVER || !process.env.DATABASE) {
  console.error("SERVER/DATABASE are not set - .env was not picked up. Run this from the backend-stpl directory.");
  process.exit(1);
}

const rows = JSON.parse(await fs.readFile(dataFile, "utf8"));
const isRow = (r) => Array.isArray(r) && /^\d{2,8}$/.test(r[0]) && typeof r[1] === "string" && r[1].length > 0 && r[1].length <= 500;
if (!rows.every(isRow)) {
  console.error("The data file has a malformed row - nothing was written.");
  process.exit(1);
}
if (new Set(rows.map((r) => r[0])).size !== rows.length) {
  console.error("The data file repeats a code - nothing was written.");
  process.exit(1);
}

const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER,
  password: process.env.DB_USER_PASSWORD,
  server: process.env.SERVER,
  database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433,
  options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 30000,
  requestTimeout: 120000,
  pool: { max: 2, min: 0, idleTimeoutMillis: 5000 },
}).connect();

console.log(`Database : ${process.env.DATABASE} @ ${process.env.SERVER}${dryRun ? "   (dry run: will roll back)" : ""}`);
console.log(`Data     : ${rows.length} rows from ${path.basename(dataFile)}`);

const tx = new sql.Transaction(pool);
await tx.begin();
try {
  const existing = new Set(
    (await new sql.Request(tx).query("SELECT hsn_code FROM dbo.hsn_master")).recordset.map((r) => r.hsn_code),
  );
  const missing = rows.filter((r) => !existing.has(r[0]));
  console.log(`Existing : ${existing.size} codes in hsn_master; inserting ${missing.length}`);

  if (missing.length > 0) {
    const table = new sql.Table("dbo.hsn_master");
    table.create = false;
    table.columns.add("hsn_code", sql.VarChar(8), { nullable: false });
    table.columns.add("hsn_description", sql.NVarChar(500), { nullable: false });
    table.columns.add("gst_rate", sql.Decimal(5, 2), { nullable: true });
    table.columns.add("rate_basis", sql.VarChar(20), { nullable: true });
    table.columns.add("source", sql.VarChar(10), { nullable: false });
    table.columns.add("created_by", sql.VarChar(20), { nullable: true });
    for (const [code, desc, rate, basis] of missing) table.rows.add(code, desc, rate, basis, "PDF", "system");
    await new sql.Request(tx).bulk(table);
  }

  const after = (await new sql.Request(tx).query(
    "SELECT COUNT(*) AS n, SUM(CASE WHEN source = 'PDF' THEN 1 ELSE 0 END) AS from_pdf FROM dbo.hsn_master",
  )).recordset[0];
  console.log(`After    : ${after.n} rows in hsn_master (${after.from_pdf} from the PDF)`);

  if (dryRun) {
    await tx.rollback();
    console.log("Rolled back (dry run) - nothing was saved.");
  } else {
    await tx.commit();
    console.log("Committed.");
  }
} catch (error) {
  try { await tx.rollback(); } catch { /* already rolled back */ }
  console.error("FAILED, rolled back:", error.message);
  await pool.close();
  process.exit(1);
}
await pool.close();
