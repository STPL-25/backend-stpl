/**
 * 213 - financial-year document numbers from 1 April 2027.
 *
 * Before dbo.fn_nt_FyNoFrom() every number looks exactly as it did.
 * From that date: no '-', financial year, sequence restarts at 1 each 1 April.
 *   PO   STPLSKTMCBE3033 -> SKTMCBE32728001 (division + branch + FY + seq)
 *   GRN  GRN-2027-000123 -> GRN2728000001
 *   GE, SR, PAY, PB, ...   GE2728000001
 *   PR is already PR<FY>nnnn; VPR2627-0001 -> VPR27280001
 * Numbers already issued are not changed.
 *
 * The procedures are patched from their LIVE definitions in the target database,
 * so the same script is safe for Dev and prod (no stale copies are applied).
 *
 *   node sql/213_fy_document_numbers.mjs                      dry run on Non_trade_Dev (rolled back)
 *   node sql/213_fy_document_numbers.mjs --apply              commit on Non_trade_Dev
 *   node sql/213_fy_document_numbers.mjs --db Non_Trade --apply
 */
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import dotenv from "dotenv";
import sql from "mssql";

const here = path.dirname(fileURLToPath(import.meta.url));
dotenv.config({ path: path.join(here, "..", ".env"), quiet: true });

const args = process.argv.slice(2);
const APPLY = args.includes("--apply");
const db = args.includes("--db") ? args[args.indexOf("--db") + 1] : "Non_trade_Dev";

export const FY_FROM = "2027-04-01";

const FUNCTIONS = [
  `CREATE OR ALTER FUNCTION dbo.fn_nt_FyNoFrom() RETURNS DATE AS
BEGIN
    RETURN '${FY_FROM}';
END`,
  // 'GE-2026-' before the switch date, 'GE2728' from it.
  `CREATE OR ALTER FUNCTION dbo.fn_nt_DocPrefix(@kind VARCHAR(10), @d DATE) RETURNS VARCHAR(20) AS
BEGIN
    RETURN CASE WHEN @d >= dbo.fn_nt_FyNoFrom()
                THEN @kind + dbo.fn_GetFinancialYear(@d)
                ELSE @kind + '-' + CAST(YEAR(@d) AS VARCHAR(4)) + '-' END;
END`,
  // grn_no stays one running integer; the printed number restarts each financial year.
  `CREATE OR ALTER FUNCTION dbo.fn_nt_GrnLabel(@created DATE, @grn_no INT) RETURNS VARCHAR(30) AS
BEGIN
    IF @created IS NULL OR @created < dbo.fn_nt_FyNoFrom()
        RETURN 'GRN-' + CAST(YEAR(@created) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(@grn_no AS VARCHAR(6)), 6);
    DECLARE @start DATE = DATEFROMPARTS(YEAR(@created) - CASE WHEN MONTH(@created) <= 3 THEN 1 ELSE 0 END, 4, 1);
    RETURN 'GRN' + dbo.fn_GetFinancialYear(@created)
         + RIGHT('000000' + CAST(@grn_no - ISNULL((SELECT MAX(grn_no) FROM dbo.grn_basic_info WHERE created_date < @start), 0) AS VARCHAR(10)), 6);
END`,
  ...[
    ["fn_nt_JournalNo", "JV", "acct_journal", "journal_sno", 6],
    ["fn_nt_AdvanceNo", "ADV", "nt_supplier_advance_payment", "advance_sno", 6],
    ["fn_nt_RfqNo", "RFQ", "rfq_info", "rfq_sno", 5],
  ].map(([fn, kind, table, key, width]) => `CREATE OR ALTER FUNCTION dbo.${fn}(@sno INT) RETURNS VARCHAR(30) AS
BEGIN
    DECLARE @d DATE = ISNULL((SELECT created_at FROM dbo.${table} WHERE ${key} = @sno), GETDATE());
    IF @d < dbo.fn_nt_FyNoFrom()
        RETURN '${kind}-' + RIGHT(REPLICATE('0', ${width}) + CAST(@sno AS VARCHAR(10)), ${width});
    DECLARE @start DATE = DATEFROMPARTS(YEAR(@d) - CASE WHEN MONTH(@d) <= 3 THEN 1 ELSE 0 END, 4, 1);
    RETURN '${kind}' + dbo.fn_GetFinancialYear(@d)
         + RIGHT(REPLICATE('0', ${width}) + CAST(@sno - ISNULL((SELECT MAX(${key}) FROM dbo.${table} WHERE created_at < @start), 0) AS VARCHAR(10)), ${width});
END`),
];

const SWITCHED = "GETDATE() >= dbo.fn_nt_FyNoFrom()";
const YEAR_EXPR = String.raw`(?:@year|@yr|@po_year|CAST\(\s*YEAR\(\s*GETDATE\(\)\s*\)\s+AS\s+VARCHAR\(4\)\s*\))`;

// Rules that apply to any module.
const COMMON = [
  // derived GRN label
  [new RegExp(String.raw`'GRN-'\s*\+\s*CAST\(\s*YEAR\(\s*([\w.@]+)\s*\)\s+AS\s+VARCHAR\(4\)\s*\)\s*\+\s*'-'\s*\+\s*RIGHT\(\s*'000000'\s*\+\s*CAST\(\s*([\w.@]+)\s+AS\s+VARCHAR\(\d+\)\s*\)\s*,\s*6\s*\)`, "gi"),
    "dbo.fn_nt_GrnLabel($1, $2)"],
  [/CONCAT\('GRN-',\s*YEAR\(\s*([\w.]+)\s*\),\s*'-',\s*RIGHT\(CONCAT\('000000',\s*([\w.]+)\),\s*6\)\)/gi,
    "dbo.fn_nt_GrnLabel($1, $2)"],
  // 'GE-' + @year + '-'   and   'GE-' + @year + '-%'
  [new RegExp(String.raw`'([A-Z]+)-'\s*\+\s*${YEAR_EXPR}\s*\+\s*'-(%?)'`, "gi"),
    (_, kind, like) => `dbo.fn_nt_DocPrefix('${kind}', GETDATE())${like ? " + '%'" : ""}`],
  [new RegExp(String.raw`'(JV|ADV)-'\s*\+\s*RIGHT\(\s*'000000'\s*\+\s*CAST\(\s*(@\w+)\s+AS\s+VARCHAR\(6\)\s*\)\s*,\s*6\s*\)`, "gi"),
    (_, kind, v) => `dbo.${kind.toUpperCase() === "JV" ? "fn_nt_JournalNo" : "fn_nt_AdvanceNo"}(${v})`],
  [/'RFQ-'\s*\+\s*RIGHT\(\s*'00000'\s*\+\s*CAST\(\s*(@\w+)\s+AS\s+VARCHAR\(10\)\s*\)\s*,\s*5\s*\)/gi,
    "dbo.fn_nt_RfqNo($1)"],
];

// PO-numbered debit notes join the yearly DN series after the switch.
const debitNoteOverride = (numberVar) => `
        IF ${SWITCHED}
        BEGIN
            SET @prefix = dbo.fn_nt_DocPrefix('DN', GETDATE());
            SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(debit_note_no, 6) AS INT)), 0) + 1
            FROM dbo.debit_note_basic_info WITH (UPDLOCK, HOLDLOCK) WHERE debit_note_no LIKE @prefix + '%';
            SET ${numberVar} = @prefix + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
        END`;
const afterLine = (numberVar) => [
  new RegExp(String.raw`(DECLARE ${numberVar} VARCHAR\(60\) = @prefix \+ RIGHT\('000' \+ CAST\(@seq AS VARCHAR\(3\)\), 3\);)`),
  `$1${debitNoteOverride(numberVar)}`,
];

// Rules that must each match in the named module.
const SPECIFIC = {
  sp_nt_ApproveSupplierQuotation: [
    [/ISNULL\(vadr\.com_prefix,\s*''\)/,
      `CASE WHEN ${SWITCHED} THEN '' ELSE ISNULL(vadr.com_prefix, '') END`],
    [/(\n[^\n]*SELECT @next_seq = ISNULL\(MAX\()/,
      `\n            IF ${SWITCHED}\n                SET @po_prefix = @po_prefix + dbo.fn_GetFinancialYear(GETDATE());\n$1`],
    // past 999 the old RIGHT(...,3) cut the number to '000' and repeated it
    [/RIGHT\('000' \+ CAST\(@next_seq AS VARCHAR\(10\)\), 3\)/,
      "CASE WHEN @next_seq > 999 THEN CAST(@next_seq AS VARCHAR(10)) ELSE RIGHT('000' + CAST(@next_seq AS VARCHAR(10)), 3) END"],
  ],
  usp_InsertVendorDrivenPurchaseRequest: [
    [/'VPR' \+ @financial_year \+ '-%'/,
      `'VPR' + @financial_year + CASE WHEN ${SWITCHED} THEN '' ELSE '-' END + '%'`],
    [/'VPR' \+ @financial_year \+ '-' \+/,
      `'VPR' + @financial_year + CASE WHEN ${SWITCHED} THEN '' ELSE '-' END +`],
  ],
  sp_nt_CreatePOFromQuotation: [
    [/'PO-' \+ CAST\(YEAR\(@po_date\) AS VARCHAR\(4\)\) \+ '-'/, "dbo.fn_nt_DocPrefix('PO', @po_date)"],
  ],
  sp_nt_CreateAssetRequest: [
    [/CASE WHEN @type = 'RETURN' THEN 'ARR-' ELSE 'ASV-' END \+ @yr \+ '-'/,
      "dbo.fn_nt_DocPrefix(CASE WHEN @type = 'RETURN' THEN 'ARR' ELSE 'ASV' END, GETDATE())"],
  ],
  sp_nt_CreateDebitNote: [afterLine("@debit_note_no")],
  sp_nt_AssetRequestAction: [afterLine("@dn_no")],
};

export function patch(name, definition) {
  let text = definition;
  const missed = [];
  // already patched by an earlier run: patching again would add the blocks twice
  const done = /fn_nt_(FyNoFrom|DocPrefix)/.test(definition);
  for (const [re, to] of done ? [] : SPECIFIC[name] ?? []) {
    if (text.search(re) < 0) missed.push(String(re));
    else text = text.replace(re, to);
  }
  for (const [re, to] of COMMON) text = text.replace(re, to);
  return { text, missed };
}

const asAlter = (definition) =>
  definition.replace(/^([ \t]*)CREATE\s+(?:OR\s+ALTER\s+)?(PROCEDURE|PROC|FUNCTION|VIEW|TRIGGER)\b/im, "$1CREATE OR ALTER $2");

async function main() {
  const pool = await sql.connect({
    user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.DB_HOST,
    port: Number(process.env.DB_PORT) || 1433, database: db,
    options: { encrypt: false, trustServerCertificate: true }, requestTimeout: 120000,
  });
  const modules = (await pool.request().query(`
    SELECT o.name, m.definition, m.uses_quoted_identifier qi, m.uses_ansi_nulls an
    FROM sys.sql_modules m JOIN sys.objects o ON o.object_id = m.object_id
    WHERE o.name NOT IN ('fn_nt_FyNoFrom','fn_nt_DocPrefix','fn_nt_GrnLabel','fn_nt_JournalNo','fn_nt_AdvanceNo','fn_nt_RfqNo')`)).recordset;

  const changes = [];
  const problems = [];
  for (const m of modules) {
    const { text, missed } = patch(m.name, m.definition);
    if (missed.length) problems.push(`${m.name}: pattern not found ${missed.join(" , ")}`);
    if (text !== m.definition) changes.push({ ...m, text });
    // anything still building a year/GRN number by hand
    const left = text.split(/\r?\n/).filter((l) => !/^\s*--/.test(l) && /'GRN-'\s*(\+|,\s*YEAR)|'[A-Z]+-'\s*\+\s*(@year|@yr|@po_year|CAST\(YEAR)/i.test(l));
    if (left.length) problems.push(`${m.name}: still hand-built -> ${left.map((l) => l.trim()).join(" | ")}`);
  }
  for (const name of Object.keys(SPECIFIC)) {
    if (!modules.some((m) => m.name === name)) console.log(`note: ${name} does not exist in ${db}, skipped`);
  }
  console.log(`${db}: ${changes.length} modules to patch`);
  console.log(changes.map((c) => c.name).join(", "));
  if (problems.length) {
    console.error("\nPROBLEMS (nothing changed):\n" + problems.join("\n"));
    process.exitCode = 1;
    return pool.close();
  }

  const tx = new sql.Transaction(pool);
  await tx.begin();
  const run = (q) => new sql.Request(tx).batch(q);
  const grnLabels = async (expr) => (await run(`SELECT ${expr} v FROM dbo.grn_basic_info g ORDER BY g.grn_basic_sno`)).recordset.map((r) => r.v);
  try {
    await run("SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;");
    for (const f of FUNCTIONS) await run(f);
    for (const c of changes) {
      await run(`SET QUOTED_IDENTIFIER ${c.qi ? "ON" : "OFF"}; SET ANSI_NULLS ${c.an ? "ON" : "OFF"};`);
      try { await run(asAlter(c.text)); }
      catch (e) { throw new Error(`${c.name}: ${e.message}`); }
    }
    await run("SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;");

    // Existing GRN numbers must print exactly as before.
    const before = await grnLabels("'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6)");
    const after = await grnLabels("dbo.fn_nt_GrnLabel(g.created_date, g.grn_no)");
    const differ = before.filter((v, i) => v !== after[i]).length;
    console.log(`existing GRN numbers: ${before.length}, changed: ${differ}`);
    if (differ) throw new Error("existing GRN numbers would change");

    const show = async (title) => {
      console.log(title);
      console.table((await run(`SELECT d, dbo.fn_nt_DocPrefix('GE', d) gate_entry, dbo.fn_nt_DocPrefix('PAY', d) payment,
        dbo.fn_GetFinancialYear(d) fy
        FROM (VALUES (CAST('2027-01-01' AS DATE)), ('2027-03-31'), ('2027-04-01'), ('2028-04-01')) x(d)`)).recordset);
    };
    await show("prefixes by date:");

    if (!APPLY) {
      // trial only: pretend the switch already happened and look at real numbers
      await run(FUNCTIONS[0].replace(FY_FROM, "2026-04-01"));
      console.table((await run(`SELECT TOP 3 g.grn_no, g.created_date, dbo.fn_nt_GrnLabel(g.created_date, g.grn_no) label
        FROM dbo.grn_basic_info g ORDER BY g.grn_no DESC`)).recordset);
      console.table((await run(`SELECT dbo.fn_nt_JournalNo((SELECT MAX(journal_sno) FROM dbo.acct_journal)) journal,
        dbo.fn_nt_RfqNo((SELECT MAX(rfq_sno) FROM dbo.rfq_info)) rfq,
        dbo.fn_nt_AdvanceNo((SELECT MAX(advance_sno) FROM dbo.nt_supplier_advance_payment)) advance`)).recordset);
      await tx.rollback();
      console.log("DRY RUN - rolled back, nothing changed.");
    } else {
      const backup = path.join(here, "backups", `213_ROLLBACK_${db}.sql`);
      fs.writeFileSync(backup, changes.map((c) =>
        `SET QUOTED_IDENTIFIER ${c.qi ? "ON" : "OFF"};\nSET ANSI_NULLS ${c.an ? "ON" : "OFF"};\nGO\n${asAlter(c.definition)}\nGO\n`).join("\n"), { flag: "wx" });
      await tx.commit();
      console.log(`APPLIED to ${db}. Originals saved in ${backup}`);
    }
  } catch (e) {
    try { await tx.rollback(); } catch { /* already aborted */ }
    console.error("FAILED, rolled back:", e.message);
    process.exitCode = 1;
  }
  await pool.close();
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) await main();
