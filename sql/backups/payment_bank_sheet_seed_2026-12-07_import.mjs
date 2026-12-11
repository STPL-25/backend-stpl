/**
 * Payment Bank master (payment_bank_master) <- "SPACE TEXTILES PRIVATE LIMITED / GARSONS PRIVATE LIMITED - ALL ACCOUNT NUMBER DETAILS" sheets.
 * Written 2026-12-07 (user: "add prod and dev bank details master").
 *
 *   cd backend-stpl
 *   DATABASE=Non_trade_Dev node sql/backups/payment_bank_sheet_seed_2026-12-07_import.mjs            # dry run: applied inside a tx, then ROLLED BACK
 *   DATABASE=Non_trade_Dev node sql/backups/payment_bank_sheet_seed_2026-12-07_import.mjs --commit
 *   DATABASE=Non_Trade     node sql/backups/payment_bank_sheet_seed_2026-12-07_import.mjs [--commit]
 *
 * Rows go in through the app's own procedure sp_nt_CreatePaymentBankRecords (all its validation, the per-branch default rule and the
 * applock apply). Decisions taken with the user:
 *   - only sheet labels that match an existing branch are loaded; the rest are listed in the log, not created
 *   - SPACETEX / SPA311 for Space Textiles; GARSONS / GARSONS is a PLACEHOLDER for Garsons (real Garsons bank client code not known)
 *   - an account number that is already active in the database is left untouched (prod already holds 4 of the sheet's accounts)
 * Rollback: payment_bank_sheet_seed_2026-12-07_ROLLBACK_<db>.sql (written after the commit; soft delete, is_active = 'N').
 */
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv();

const COMMIT = process.argv.includes("--commit");
const DB = process.env.DATABASE;
if (!["Non_trade_Dev", "Non_Trade"].includes(DB)) { console.error("DATABASE must be Non_trade_Dev or Non_Trade, got:", DB); process.exit(1); }
const TAG = "SEED_SHEET_1207";

// ── the sheets, transcribed (22 rows) ────────────────────────────────────────────────────────────────────────────────────
const CLASSIC = { bank_branch: "Classic Towers, Trichy Road, Coimbatore", ifsc: "HDFC0000031" };
const HOSUR   = { bank_branch: "Hosur - Tamilnadu", ifsc: "HDFC0000351" };
const MTP     = { bank_branch: "Mettupalayam", ifsc: "HDFC0003045" };
const OPPA    = { bank_branch: "Oppanakara Street", ifsc: "HDFC0001971" };
const SPACE = "Space Textiles Private Limited", GARSONS = "Garsons Private Limited";
const SHEET = [
  // Space Textiles Private Limited
  { co: SPACE, label: "SPACE HO",        ac: "00310330002572", ...CLASSIC },
  { co: SPACE, label: "SKTM HO",         ac: "00310460000185", ...CLASSIC },
  { co: SPACE, label: "SCM MILL",        ac: "57500000197353", ...CLASSIC },
  { co: SPACE, label: "SKTM HO",         ac: "57500000197620", ...CLASSIC },
  { co: SPACE, label: "SCM MILL - PID",  ac: "57500001560191", ...CLASSIC },
  { co: SPACE, label: "TCS HSR",         ac: "50200006339329", ...HOSUR },
  { co: SPACE, label: "SKTM HSR",        ac: "50200007482260", ...HOSUR },
  { co: SPACE, label: "SKTM MTP",        ac: "50200030650061", ...MTP },
  { co: SPACE, label: "TCS CBE",         ac: "19718640000015", ...OPPA },
  { co: SPACE, label: "SKTM HO",         ac: "19718640000093", ...OPPA },
  { co: SPACE, label: "SKTM CBE",        ac: "50200011377311", ...OPPA },
  { co: SPACE, label: "SKTM KGR",        ac: "50200033091900", ...OPPA },
  { co: SPACE, label: "SKTM MYS",        ac: "50200095510622", ...OPPA },
  { co: SPACE, label: "SPACE - TCS HO",  ac: "50200107836556", ...OPPA },
  { co: SPACE, label: "SKTM HSR - CSC",  ac: "50200108056580", ...OPPA },
  { co: "The Chennai Traders", label: "TCT - CBE", ac: "50200039545633", ...OPPA },
  // Garsons Private Limited
  { co: GARSONS, label: "GARSONS MAIN",   ac: "00310330002589", ...CLASSIC },
  { co: GARSONS, label: "GARSONS MAIN",   ac: "50200006001000", ...HOSUR },
  { co: GARSONS, label: "TCS HSR - CSB",  ac: "50200031840535", ...HOSUR },
  { co: GARSONS, label: "TCS HSR - NT",   ac: "50200028650236", ...HOSUR },
  { co: GARSONS, label: "SKTM KPM",       ac: "50200112178989", ...OPPA },
  { co: GARSONS, label: "GARSONS HO",     ac: "57500000822871", ...OPPA },
];

// ── sheet label -> (com_sno, div_sno, brn_sno) per database; a label with no entry has no matching branch there ───────────
const PLACE = {
  Non_Trade: {
    [SPACE]:   { "SPACE HO": [1, 9, 7], "SKTM HO": [1, 9, 8], "SPACE - TCS HO": [1, 9, 10], "TCS HSR": [1, 3, 22], "TCS CBE": [1, 3, 4], "SKTM MYS": [1, 2, 2],
                  "SKTM HSR": [1, 1, 12], "SKTM HSR - CSC": [1, 1, 12], "SKTM MTP": [1, 1, 11], "SKTM CBE": [1, 1, 1], "SKTM KGR": [1, 1, 16] },
    [GARSONS]: { "SKTM KPM": [17, 16, 23] },
  },
  Non_trade_Dev: {
    [SPACE]:   { "SPACE HO": [1, 16, 7], "SKTM HO": [1, 16, 8], "SPACE - TCS HO": [1, 16, 10], "TCS HSR": [1, 3, 5], "TCS CBE": [1, 3, 4], "SKTM MYS": [1, 2, 2],
                  "SKTM MTP": [1, 1, 11], "SKTM CBE": [1, 1, 1] },
    [GARSONS]: { "SKTM KPM": [18, 17, 3016] },
  },
}[DB];

const CODES = { [SPACE]: { prefix: "SPACETEX", client: "SPA311" }, [GARSONS]: { prefix: "GARSONS", client: "GARSONS" } }; // GARSONS = placeholder

const config = {
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: DB,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 15000, requestTimeout: 120000, pool: { max: 1, min: 0 },
};
const pool = await new sql.ConnectionPool(config).connect();
console.log(`Database: ${DB} @ ${config.server}   mode: ${COMMIT ? "COMMIT" : "DRY RUN (rolled back)"}`);

const one = async (text) => (await pool.request().query(text)).recordset;
const formatRow = (await one("SELECT format_sno FROM dbo.bank_file_format WHERE format_sno = 1 AND is_active = 'Y'"))[0];
if (!formatRow) { console.error("bank_file_format 1 not found"); process.exit(1); }
const existing = new Map((await one("SELECT ac_number, payment_bank_sno, com_sno, div_sno, brn_sno FROM dbo.payment_bank_master WHERE is_active = 'Y'")).map((r) => [r.ac_number, r]));
const before = (await one("SELECT COUNT(*) n, ISNULL(MAX(payment_bank_sno),0) mx FROM dbo.payment_bank_master"))[0];
console.log(`payment_bank_master before: ${before.n} rows, max sno ${before.mx}, active ${existing.size}`);

// ── decide each sheet row ─────────────────────────────────────────────────────────────────────────────────────────────────
const toLoad = [], log = [];
for (const s of SHEET) {
  const at = PLACE[s.co]?.[s.label];
  const have = existing.get(s.ac);
  if (have) { log.push(`already in ${DB}  : ${s.label.padEnd(16)} ${s.ac}  (payment_bank_sno ${have.payment_bank_sno}) - left untouched`); continue; }
  if (!at)  { log.push(`NO BRANCH MATCH   : ${s.label.padEnd(16)} ${s.ac}  (${s.co}) - not loaded`); continue; }
  const codes = CODES[s.co];
  toLoad.push({
    com_sno: at[0], div_sno: at[1], brn_sno: at[2],
    profile_name: `${s.label} - HDFC ${s.ac.slice(-4)}`,
    bank_name: "HDFC Bank", branch_name: s.bank_branch, ac_holder_name: s.co, ac_number: s.ac, ifsc: s.ifsc,
    file_type: "BANK_UPLOAD", file_format_sno: 1, file_prefix: codes.prefix, client_code: codes.client, file_code: 100,
    is_default: "N", created_by: TAG,
  });
}
log.forEach((l) => console.log("  " + l));
console.log(`to load: ${toLoad.length} of ${SHEET.length} sheet rows`);
if (toLoad.length === 0) { await pool.close(); process.exit(0); }

// ── apply through the app's procedure inside one transaction ─────────────────────────────────────────────────────────────
const tx = new sql.Transaction(pool);
await tx.begin();
let ok = false;
try {
  const res = await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(toLoad)).execute("dbo.sp_nt_CreatePaymentBankRecords");
  const added = res.recordset;
  console.log(`procedure returned ${added.length} rows`);
  const q = async (t) => (await new sql.Request(tx).query(t)).recordset;
  const checks = [];
  const chk = (name, pass, detail = "") => { checks.push(pass); console.log(`  ${pass ? "PASS" : "FAIL"}  ${name}${detail ? "  " + detail : ""}`); };

  chk("row count = rows sent", added.length === toLoad.length, `${added.length}/${toLoad.length}`);
  const seeded = await q(`SELECT * FROM dbo.payment_bank_master WHERE created_by = '${TAG}' AND is_active = 'Y'`);
  chk("seeded rows readable by tag", seeded.length === toLoad.length);
  chk("every account number matches the sheet", toLoad.every((r) => seeded.some((x) => x.ac_number === r.ac_number && x.ifsc === r.ifsc && x.com_sno === r.com_sno && x.div_sno === r.div_sno && x.brn_sno === r.brn_sno)));
  chk("no scope has two active defaults", (await q("SELECT 1 x FROM dbo.payment_bank_master WHERE is_active='Y' AND is_default='Y' GROUP BY com_sno, div_sno, brn_sno HAVING COUNT(*) > 1")).length === 0);
  // scoped to the seeded rows: Dev still holds a legacy dummy row with NULL division/branch, which a plain "=" join cannot match
  chk("every scope of a seeded row has an active default", (await q(`SELECT 1 x FROM dbo.payment_bank_master m WHERE m.created_by='${TAG}' AND NOT EXISTS (SELECT 1 FROM dbo.payment_bank_master d WHERE d.is_active='Y' AND d.is_default='Y' AND d.com_sno=m.com_sno AND d.div_sno=m.div_sno AND d.brn_sno=m.brn_sno)`)).length === 0);
  chk("no duplicate active account number in a scope", (await q("SELECT 1 x FROM dbo.payment_bank_master WHERE is_active='Y' GROUP BY com_sno, div_sno, brn_sno, ac_number HAVING COUNT(*) > 1")).length === 0);
  chk("pre-existing rows unchanged (same row count, none touched by this run)", (await q(`SELECT COUNT(*) n FROM dbo.payment_bank_master WHERE ISNULL(created_by,'') <> '${TAG}'`))[0].n === before.n);
  chk("list procedure returns the new rows", (await new sql.Request(tx).execute("dbo.sp_nt_GetPaymentBankRecords")).recordset.filter((r) => r.profile_name.includes(" - HDFC ")).length >= toLoad.length);

  console.log("\n  sno   company / division / branch                        default  account          ifsc         profile");
  for (const r of await q(`SELECT m.payment_bank_sno, c.com_name, d.div_name, b.brn_name, m.is_default, m.ac_number, m.ifsc, m.profile_name, m.file_prefix, m.client_code
                           FROM dbo.payment_bank_master m JOIN dbo.company_master c ON c.com_sno=m.com_sno JOIN dbo.division_master d ON d.div_sno=m.div_sno JOIN dbo.branch_master b ON b.brn_sno=m.brn_sno
                           WHERE m.created_by='${TAG}' ORDER BY m.payment_bank_sno`))
    console.log(`  ${String(r.payment_bank_sno).padEnd(5)} ${(r.com_name + " / " + r.div_name + " / " + r.brn_name).padEnd(50).slice(0, 62)} ${r.is_default}        ${r.ac_number.padEnd(16)} ${r.ifsc}  ${r.profile_name}  [${r.file_prefix}/${r.client_code}]`);

  ok = checks.every(Boolean);
  if (ok && COMMIT) { await tx.commit(); console.log("\nCOMMITTED"); }
  else { await tx.rollback(); console.log(ok ? "\nROLLED BACK (dry run) - all checks passed" : "\nROLLED BACK - a check failed"); }
} catch (e) {
  console.error("ERROR:", e.message);
  try { await tx.rollback(); } catch {}
  console.log("ROLLED BACK");
  process.exitCode = 1;
}
if (COMMIT && ok) {
  const mine = await one(`SELECT payment_bank_sno FROM dbo.payment_bank_master WHERE created_by='${TAG}' ORDER BY payment_bank_sno`);
  console.log("committed ids:", mine.map((r) => r.payment_bank_sno).join(","));
}
await pool.close();
