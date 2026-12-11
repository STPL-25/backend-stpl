/**
 * Payment Bank master (payment_bank_master) REPLACED by "space and garsons bank account details 07.12.2026.xlsx"
 * (Space Textiles Pvt Ltd + Garsons Pvt Ltd - Account Number and Client Code Details, 21 accounts).
 * Written 2026-12-08 (user: "in dev and prod update the Payment Bank master to this excel details truncate the previous data").
 *
 *   cd backend-stpl
 *   DATABASE=Non_trade_Dev node sql/backups/payment_bank_sheet_replace_2026-12-08_import.mjs            # dry run: inside a tx, then ROLLED BACK
 *   DATABASE=Non_trade_Dev node sql/backups/payment_bank_sheet_replace_2026-12-08_import.mjs --commit
 *   DATABASE=Non_Trade     node sql/backups/payment_bank_sheet_replace_2026-12-08_import.mjs [--commit]
 *
 * Decisions taken with the user (2026-12-08):
 *   - "truncate" = every row that is active now is SWITCHED OFF (is_active = 'N', is_default = 'N'), the app's own delete - not removed:
 *     prod Payment Runs PB-2026-000001..4 point at old rows 8 / 1010 / 1011 (sender name in history, file-layout rebuild), and a
 *     TRUNCATE would restart numbering so old runs would point at the wrong new accounts.
 *   - only sheet accounts whose label matches an existing branch are loaded (same rule as 2026-12-07); the rest are listed in the log.
 *   - client code = the sheet's per-account code; file prefix SPACETEX (Space) / GARSONS (Garsons, still a PLACEHOLDER).
 *   - IFSC + bank branch are not in this sheet: taken from the 2026-12-07 HDFC sheet by account number.
 *   - the first account of a branch in sheet order becomes its default (the procedure's own rule).
 * Rows go in through sp_nt_CreatePaymentBankRecords (all its validation, default rule and applock), all in ONE transaction with the switch-off.
 * Before the change every row is saved to payment_bank_master_before_replace_2026-12-08_<db>.json; on --commit a rollback
 * script payment_bank_sheet_replace_2026-12-08_ROLLBACK_<db>.sql is written next to it (not executed).
 */
import sql from "mssql";
import { configDotenv } from "dotenv";
import { writeFileSync } from "fs";
import { dirname, join } from "path";
import { fileURLToPath } from "url";
configDotenv({ quiet: true });

const HERE = dirname(fileURLToPath(import.meta.url));
const COMMIT = process.argv.includes("--commit");
const DB = process.env.DATABASE;
if (!["Non_trade_Dev", "Non_Trade"].includes(DB)) { console.error("DATABASE must be Non_trade_Dev or Non_Trade, got:", DB); process.exit(1); }
const TAG = "SHEET_REPLACE_1208";   // created_by of the new rows
const OFF = "REPLACE_1208";         // modified_by of the switched-off rows

// ── IFSC / bank branch per account, from the 2026-12-07 sheet ────────────────────────────────────────────────────────────
const CLASSIC = { bank_branch: "Classic Towers, Trichy Road, Coimbatore", ifsc: "HDFC0000031" };
const HOSUR   = { bank_branch: "Hosur - Tamilnadu", ifsc: "HDFC0000351" };
const MTP     = { bank_branch: "Mettupalayam", ifsc: "HDFC0003045" };
const OPPA    = { bank_branch: "Oppanakara Street", ifsc: "HDFC0001971" };
const BANK_OF = {
  "00310330002572": CLASSIC, "00310460000185": CLASSIC, "57500000197353": CLASSIC, "57500000197620": CLASSIC, "00310330002589": CLASSIC,
  "50200006339329": HOSUR, "50200007482260": HOSUR, "50200006001000": HOSUR, "50200031840535": HOSUR, "50200028650236": HOSUR,
  "50200030650061": MTP,
  "19718640000015": OPPA, "19718640000093": OPPA, "50200011377311": OPPA, "50200033091900": OPPA, "50200095510622": OPPA,
  "50200107836556": OPPA, "50200108056580": OPPA, "50200039545633": OPPA, "50200112178989": OPPA, "57500000822871": OPPA,
};

// ── the sheet, transcribed in its own order (SL. NO 1-21) ─────────────────────────────────────────────────────────────────
const SPACE = "Space Textiles Private Limited", GARSONS = "Garsons Private Limited";
const SHEET = [
  { sl: 1,  co: SPACE,   label: "SKTM HO",         client: "93SP",     ac: "19718640000093" },
  { sl: 2,  co: SPACE,   label: "SKTM HO",         client: "SPA20RBI", ac: "57500000197620" },
  { sl: 3,  co: SPACE,   label: "SKTM HO",         client: "TEP56RBI", ac: "50200108056580" },
  { sl: 4,  co: SPACE,   label: "SKTM HO",         client: "SPA85RBI", ac: "00310460000185" },
  { sl: 5,  co: SPACE,   label: "SKTM CBE",        client: "SPA311",   ac: "50200011377311" },
  { sl: 6,  co: SPACE,   label: "SKTM HSR",        client: "60SP",     ac: "50200007482260" },
  { sl: 7,  co: SPACE,   label: "SKTM MYS",        client: "SPA22RBI", ac: "50200095510622" },
  { sl: 8,  co: SPACE,   label: "SKTM KGR",        client: "ATE19RBI", ac: "50200033091900" },
  { sl: 9,  co: SPACE,   label: "SKTM MTP",        client: "TEX50RBI", ac: "50200030650061" },
  { sl: 10, co: SPACE,   label: "TCT",             client: "HEC63RBI", ac: "50200039545633" },
  { sl: 11, co: SPACE,   label: "SPACE HO",        client: "STP72RBI", ac: "00310330002572" },
  { sl: 12, co: SPACE,   label: "TCS HO",          client: "ATE65RBI", ac: "50200107836556" },
  { sl: 13, co: SPACE,   label: "TCS HSR",         client: "S9PL",     ac: "50200006339329" },
  { sl: 14, co: SPACE,   label: "TCS CBE",         client: "ST15",     ac: "19718640000015" },
  { sl: 15, co: SPACE,   label: "SCM MILL",        client: "SPA53RBI", ac: "57500000197353" },
  { sl: 16, co: GARSONS, label: "SKTM GARSONS HO", client: "10RB",     ac: "50200006001000" },
  { sl: 17, co: GARSONS, label: "SKTM KPM",        client: "ARP98RBI", ac: "50200112178989" },
  { sl: 18, co: GARSONS, label: "GARSONS MAIN",    client: "RB89",     ac: "00310330002589" },
  { sl: 19, co: GARSONS, label: "GARSONS CSB",     client: "ARP53RBI", ac: "50200031840535" },
  { sl: 20, co: GARSONS, label: "GARSONS NT",      client: "GAR36RBI", ac: "50200028650236" },
  { sl: 21, co: GARSONS, label: "GARSONS NT CBE",  client: "RP228RBI", ac: "57500000822871" },
];

// ── sheet label -> (com_sno, div_sno, brn_sno) per database (same placements as 2026-12-07); no entry = no matching branch ──
const PLACE = {
  Non_Trade: {
    "SKTM HO": [1, 9, 8], "SPACE HO": [1, 9, 7], "TCS HO": [1, 9, 10], "SKTM CBE": [1, 1, 1], "SKTM HSR": [1, 1, 12], "SKTM KGR": [1, 1, 16],
    "SKTM MTP": [1, 1, 11], "SKTM MYS": [1, 2, 2], "TCS HSR": [1, 3, 22], "TCS CBE": [1, 3, 4], "SKTM KPM": [17, 16, 23],
  },
  Non_trade_Dev: {
    "SKTM HO": [1, 16, 8], "SPACE HO": [1, 16, 7], "TCS HO": [1, 16, 10], "SKTM CBE": [1, 1, 1],
    "SKTM MTP": [1, 1, 11], "SKTM MYS": [1, 2, 2], "TCS HSR": [1, 3, 5], "TCS CBE": [1, 3, 4], "SKTM KPM": [18, 17, 3016],
  },
}[DB];
const PREFIX = { [SPACE]: "SPACETEX", [GARSONS]: "GARSONS" }; // GARSONS = placeholder, real Garsons file prefix not known

const config = {
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: DB,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 15000, requestTimeout: 120000, pool: { max: 1, min: 0 },
};
const pool = await new sql.ConnectionPool(config).connect();
console.log(`Database: ${DB} @ ${config.server}   mode: ${COMMIT ? "COMMIT" : "DRY RUN (rolled back)"}`);
const one = async (text) => (await pool.request().query(text)).recordset;

if ((await one(`SELECT COUNT(*) n FROM dbo.payment_bank_master WHERE created_by = '${TAG}' AND is_active = 'Y'`))[0].n > 0) {
  console.error(`Already applied: active rows tagged ${TAG} exist in ${DB}. Nothing done.`); await pool.close(); process.exit(1);
}
if (!(await one("SELECT 1 x FROM dbo.bank_file_format WHERE format_sno = 1 AND is_active = 'Y'")).length) { console.error("bank_file_format 1 not found"); process.exit(1); }

// ── snapshot every row before the change ─────────────────────────────────────────────────────────────────────────────────
const snapshot = await one("SELECT * FROM dbo.payment_bank_master ORDER BY payment_bank_sno");
const activeBefore = snapshot.filter((r) => r.is_active === "Y");
const snapFile = join(HERE, `payment_bank_master_before_replace_2026-12-08_${DB}.json`);
if (COMMIT) writeFileSync(snapFile, JSON.stringify(snapshot, null, 1));
console.log(`payment_bank_master before: ${snapshot.length} rows, ${activeBefore.length} active (sno ${activeBefore.map((r) => r.payment_bank_sno).join(",")})`);

// ── decide each sheet row ─────────────────────────────────────────────────────────────────────────────────────────────────
const toLoad = [], skipped = [];
for (const s of SHEET) {
  const at = PLACE[s.label];
  if (!at) { skipped.push(s); continue; }
  const bank = BANK_OF[s.ac];
  if (!bank) throw new Error(`no IFSC for ${s.ac}`);
  toLoad.push({
    com_sno: at[0], div_sno: at[1], brn_sno: at[2],
    profile_name: `${s.label} - HDFC ${s.ac.slice(-4)}`,
    bank_name: "HDFC Bank", branch_name: bank.bank_branch, ac_holder_name: s.co, ac_number: s.ac, ifsc: bank.ifsc,
    file_type: "BANK_UPLOAD", file_format_sno: 1, file_prefix: PREFIX[s.co], client_code: s.client, file_code: 100,
    is_default: "N", created_by: TAG,
  });
}
skipped.forEach((s) => console.log(`  NO BRANCH MATCH: #${String(s.sl).padEnd(2)} ${s.label.padEnd(16)} ${s.ac}  [${s.client}]  - not loaded`));
console.log(`to load: ${toLoad.length} of ${SHEET.length} sheet rows`);

// ── switch off + load, one transaction ───────────────────────────────────────────────────────────────────────────────────
const tx = new sql.Transaction(pool);
await tx.begin();
let ok = false;
try {
  const q = async (t) => (await new sql.Request(tx).query(t)).recordset;
  const off = await q(`UPDATE dbo.payment_bank_master SET is_active = 'N', is_default = 'N', modified_at = GETDATE(), modified_by = '${OFF}'
                       OUTPUT INSERTED.payment_bank_sno WHERE is_active = 'Y'`);
  console.log(`switched off: ${off.length} rows`);
  const added = (await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(toLoad)).execute("dbo.sp_nt_CreatePaymentBankRecords")).recordset;
  console.log(`procedure returned ${added.length} rows`);

  const checks = [];
  const chk = (name, pass, detail = "") => { checks.push(pass); console.log(`  ${pass ? "PASS" : "FAIL"}  ${name}${detail ? "  " + detail : ""}`); };
  const all = await q("SELECT * FROM dbo.payment_bank_master ORDER BY payment_bank_sno");
  const fresh = all.filter((r) => r.created_by === TAG);
  const active = all.filter((r) => r.is_active === "Y");

  chk("every previously active row switched off", off.length === activeBefore.length, `${off.length}/${activeBefore.length}`);
  chk("procedure added one row per loadable sheet account", added.length === toLoad.length && fresh.length === toLoad.length, `${added.length}/${toLoad.length}`);
  chk("only the new rows are active", active.length === toLoad.length && active.every((r) => r.created_by === TAG));
  chk("every new row matches the sheet (account, client code, IFSC, prefix, scope)", toLoad.every((t) => fresh.some((r) =>
    r.ac_number === t.ac_number && r.client_code === t.client_code && r.ifsc === t.ifsc && r.file_prefix === t.file_prefix &&
    r.com_sno === t.com_sno && r.div_sno === t.div_sno && r.brn_sno === t.brn_sno && r.file_format_sno === 1 && r.file_code === 100)));
  const scopes = [...new Set(toLoad.map((t) => `${t.com_sno}/${t.div_sno}/${t.brn_sno}`))];
  const firstOf = (sc) => toLoad.find((t) => `${t.com_sno}/${t.div_sno}/${t.brn_sno}` === sc).ac_number;
  chk("each branch has exactly one default = its first sheet account", scopes.every((sc) => {
    const d = active.filter((r) => `${r.com_sno}/${r.div_sno}/${r.brn_sno}` === sc && r.is_default === "Y");
    return d.length === 1 && d[0].ac_number === firstOf(sc);
  }), `${scopes.length} branches`);
  const before = new Map(snapshot.map((r) => [r.payment_bank_sno, r]));
  const same = (a, b) => (a instanceof Date ? a.getTime() === b?.getTime() : a === b);
  chk("old rows kept (not removed), only active/default/modified changed", snapshot.every((o) => {
    const n = all.find((r) => r.payment_bank_sno === o.payment_bank_sno);
    return n && Object.keys(o).every((k) => ["is_active", "is_default", "modified_at", "modified_by"].includes(k) || same(o[k], n[k])) && n.is_active === "N";
  }) && all.length === snapshot.length + toLoad.length, `${all.length} rows = ${snapshot.length} + ${toLoad.length}`);
  chk("new numbers are above every old number", Math.min(...fresh.map((r) => r.payment_bank_sno)) > Math.max(0, ...snapshot.map((r) => r.payment_bank_sno)));
  const dangling = await q(`SELECT 'payment_batch' t, x.payment_bank_sno FROM dbo.payment_batch x WHERE x.payment_bank_sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.payment_bank_master m WHERE m.payment_bank_sno = x.payment_bank_sno)
                            UNION ALL SELECT 'statutory_batch', x.payment_bank_sno FROM dbo.statutory_batch x WHERE x.payment_bank_sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.payment_bank_master m WHERE m.payment_bank_sno = x.payment_bank_sno)
                            UNION ALL SELECT 'payment_file_creation_no', x.payment_bank_sno FROM dbo.payment_file_creation_no x WHERE x.payment_bank_sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.payment_bank_master m WHERE m.payment_bank_sno = x.payment_bank_sno)`);
  chk("past runs still find their sender row", dangling.length === 0, dangling.length ? JSON.stringify(dangling) : "");
  const histSnos = (await q("SELECT DISTINCT payment_bank_sno FROM dbo.payment_batch WHERE payment_bank_sno IS NOT NULL UNION SELECT DISTINCT payment_bank_sno FROM dbo.statutory_batch WHERE payment_bank_sno IS NOT NULL")).map((r) => r.payment_bank_sno);
  let layoutsOk = true;
  for (const sno of histSnos) {
    const lay = await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify({ payment_bank_sno: sno })).execute("dbo.sp_nt_GetBankFileLayout");
    if (lay.recordsets[0].length !== 1 || lay.recordsets[1].length === 0) layoutsOk = false;
  }
  chk("past runs' bank file layout still resolves (file rebuild)", layoutsOk, `${histSnos.length} sender rows used by past runs`);
  const hist = (await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify({ limit: 500 })).execute("dbo.sp_nt_GetPaymentBatches")).recordsets[0];
  chk("Payment Run history keeps its sender names", hist.filter((b) => b.payment_bank_sno != null).every((b) => b.sender_name), `${hist.length} runs`);
  const listed = (await new sql.Request(tx).execute("dbo.sp_nt_GetPaymentBankRecords")).recordset;
  chk("Payment Bank screen lists exactly the new rows", listed.length === toLoad.length && listed.every((r) => fresh.some((f) => f.payment_bank_sno === r.payment_bank_sno)), `${listed.length}`);
  const ho = PLACE["SKTM HO"];
  const senders = (await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify({ com_sno: ho[0], div_sno: ho[1], brn_sno: ho[2] })).execute("dbo.sp_nt_GetPaymentSenders")).recordset;
  chk("Payment Run 'Pay from' for SKTM HO: 4 sheet accounts, default first", senders.length === 4 && senders[0].is_default === "Y" && senders[0].ac_last4 === "0093",
      senders.map((s) => `${s.ac_last4}${s.is_default === "Y" ? "*" : ""}[${s.client_code}]`).join(" "));

  console.log("\n  sno   company / division / branch                              def account          ifsc         prefix/client   profile");
  for (const r of await q(`SELECT m.payment_bank_sno, c.com_name, d.div_name, b.brn_name, m.is_default, m.ac_number, m.ifsc, m.profile_name, m.file_prefix, m.client_code
                           FROM dbo.payment_bank_master m JOIN dbo.company_master c ON c.com_sno=m.com_sno JOIN dbo.division_master d ON d.div_sno=m.div_sno JOIN dbo.branch_master b ON b.brn_sno=m.brn_sno
                           WHERE m.created_by='${TAG}' ORDER BY m.com_sno, m.div_sno, m.brn_sno, m.payment_bank_sno`))
    console.log(`  ${String(r.payment_bank_sno).padEnd(5)} ${(r.com_name + " / " + r.div_name + " / " + r.brn_name).slice(0, 56).padEnd(56)} ${r.is_default}   ${r.ac_number.padEnd(16)} ${r.ifsc}  ${(r.file_prefix + "/" + r.client_code).padEnd(15)} ${r.profile_name}`);

  ok = checks.every(Boolean);
  if (ok && COMMIT) { await tx.commit(); console.log("\nCOMMITTED"); }
  else { await tx.rollback(); console.log(ok ? "\nROLLED BACK (dry run) - all checks passed" : "\nROLLED BACK - a check failed"); }
} catch (e) {
  console.error("ERROR:", e.message);
  try { await tx.rollback(); } catch {}
  console.log("ROLLED BACK");
  process.exitCode = 1;
}

// ── after a commit: write the rollback script (not executed) ─────────────────────────────────────────────────────────────
if (COMMIT && ok) {
  const mine = (await one(`SELECT payment_bank_sno FROM dbo.payment_bank_master WHERE created_by='${TAG}' ORDER BY payment_bank_sno`)).map((r) => r.payment_bank_sno);
  const wasDefault = activeBefore.filter((r) => r.is_default === "Y").map((r) => r.payment_bank_sno);
  const rb = [
    `-- Rollback of payment_bank_sheet_replace_2026-12-08 on ${DB}: switches the ${mine.length} new rows off and turns the ${activeBefore.length} switched-off rows back on`,
    `-- with their old default flags (snapshot: payment_bank_master_before_replace_2026-12-08_${DB}.json). Run only against ${DB}.`,
    `BEGIN TRAN;`,
    `UPDATE dbo.payment_bank_master SET is_active = 'N', is_default = 'N', modified_at = GETDATE(), modified_by = 'ROLLBACK_1208'`,
    `WHERE created_by = '${TAG}' AND payment_bank_sno IN (${mine.join(", ")});`,
    `UPDATE dbo.payment_bank_master SET is_active = 'Y', is_default = CASE WHEN payment_bank_sno IN (${wasDefault.join(", ") || "-1"}) THEN 'Y' ELSE 'N' END, modified_at = GETDATE(), modified_by = 'ROLLBACK_1208'`,
    `WHERE modified_by = '${OFF}' AND payment_bank_sno IN (${activeBefore.map((r) => r.payment_bank_sno).join(", ")});`,
    `COMMIT;`,
    `GO`,
    ``,
  ].join("\n");
  writeFileSync(join(HERE, `payment_bank_sheet_replace_2026-12-08_ROLLBACK_${DB}.sql`), rb);
  console.log(`new ids: ${mine.join(",")}\nsnapshot: ${snapFile}\nrollback written (not executed): payment_bank_sheet_replace_2026-12-08_ROLLBACK_${DB}.sql`);
}
await pool.close();
