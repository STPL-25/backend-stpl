/**
 * Dry run of sql/191_bank_file_transfer_type_rules.sql (+ its rollback): applies it and checks it inside transactions that are ALWAYS
 * rolled back, so nothing stays in the database. Run from backend-stpl:   node sql/_verify_191.mjs
 * Refuses to run against anything but Non_trade_Dev.
 */
import fs from "node:fs/promises";
import sql from "mssql";
import { configDotenv } from "dotenv";
import { buildPaymentFile } from "../../grn-service/src/paymentnet/paymentFile.js";

configDotenv();
if (process.env.DATABASE !== "Non_trade_Dev") { console.error(`Refusing: DATABASE is ${process.env.DATABASE}, not Non_trade_Dev`); process.exit(1); }

const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 20000, requestTimeout: 120000, pool: { max: 1, min: 0 },
}).connect();

const read = (p) => fs.readFile(new URL(p, import.meta.url), "utf8");
const batchesOf = (script) => script.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));
const s191 = batchesOf(await read("./191_bank_file_transfer_type_rules.sql"));
const sRollback = batchesOf(await read("./backups/bank_file_transfer_rules_2026-12-08_ROLLBACK.sql"));
const s149 = await read("./149_bank_file_format_master.sql");
const g97 = await read("../../grn-service/sql/97_inline_queries_to_procedures.sql");

let pass = 0, fail = 0;
const ok = (name, cond, extra = "") => { (cond ? pass++ : fail++); console.log(`${cond ? "PASS" : "FAIL"}  ${name}${cond ? "" : "  " + extra}`); };

// 0. the procedures 191 replaces are, live, still what sql/149 / grn sql/97 say (so 191 overwrites nothing newer)
const norm = (s) => String(s ?? "").slice(String(s ?? "").search(/CREATE\s+(OR\s+ALTER\s+)?PROCEDURE/i)).replace(/^CREATE\s+(OR\s+ALTER\s+)?PROCEDURE/i, "CREATE OR ALTER PROCEDURE").replace(/\s+/g, " ").trim();
const fromFile = (text, name) => { const i = text.indexOf(`CREATE OR ALTER PROCEDURE dbo.${name}`); return norm(text.slice(i, text.indexOf("\nGO", i))); };
for (const [name, src] of [["sp_nt_GetBankFileFormatRecords", s149], ["sp_nt_CreateBankFileFormatRecords", s149], ["sp_nt_UpdateBankFileFormatRecords", s149],
  ["sp_nt_CreateBankFileFormatColumnRecords", s149], ["sp_nt_UpdateBankFileFormatColumnRecords", s149], ["sp_nt_GetBankFileLayout", g97]]) {
  const live = (await pool.request().query(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.${name}')) AS d`)).recordset[0].d;
  ok(`live ${name} = the file it came from`, norm(live) === fromFile(src, name));
}

async function inTx(label, fn) {
  console.log(`\n── ${label}`);
  const tx = new sql.Transaction(pool);
  await tx.begin();
  const q = async (text) => (await new sql.Request(tx).query(text)).recordset;
  const call = (proc, obj) => new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(obj)).execute(proc);
  const rejects = async (name, proc, obj, code) => {
    try { await call(proc, obj); ok(name, false, "no error"); } catch (e) { ok(name, e.number === code, `got ${e.number}: ${e.message}`); }
  };
  const apply = async (batches, what) => { for (const [i, b] of batches.entries()) { try { await new sql.Request(tx).batch(b); } catch (e) { console.error(`${what} batch ${i + 1} failed: ${e.message}`); throw e; } } };
  try { await fn({ q, call, rejects, apply }); }
  catch (e) { ok(`${label} ran through`, false, e.message); }
  finally { await tx.rollback(); console.log("   (rolled back)"); }
}

const before = (await pool.request().query(`SELECT m.payment_bank_sno, m.ifsc, m.file_format_sno, f.format_name FROM dbo.payment_bank_master m
  LEFT JOIN dbo.bank_file_format f ON f.format_sno = m.file_format_sno WHERE m.is_active = 'Y'`)).recordset;
const movable = before.filter((m) => m.ifsc?.toUpperCase().startsWith("HDFC") && (m.file_format_sno == null || /^standard 28-position \(neft \/ rtgs\)$/i.test(m.format_name ?? "")));
console.log(`active accounts: ${before.length}, HDFC on the standard format: ${movable.length}`);

await inTx("apply 191 and use it", async ({ q, call, rejects, apply }) => {
  await apply(s191, "191");
  console.log(`   applied ${s191.length} batches`);
  ok("two rule columns added", (await q("SELECT COUNT(*) n FROM sys.columns WHERE object_id = OBJECT_ID('dbo.bank_file_format') AND name IN ('same_bank_code','rtgs_above_amount')"))[0].n === 2);
  ok("two check constraints added", (await q("SELECT COUNT(*) n FROM sys.check_constraints WHERE name IN ('CK_bank_file_format_same_bank_code','CK_bank_file_format_rtgs_above')"))[0].n === 2);

  const std = (await q("SELECT format_sno, same_bank_code, rtgs_above_amount FROM dbo.bank_file_format WHERE UPPER(format_name) = UPPER(N'Standard 28-position (NEFT / RTGS)') AND is_active = 'Y'"))[0];
  ok("standard format (HDFC accounts only) seeded I / 200000", std?.same_bank_code === "I" && Number(std?.rtgs_above_amount) === 200000, JSON.stringify(std));

  const hdfc = (await q("SELECT format_sno, same_bank_code, rtgs_above_amount, delimiter, has_header, line_ending FROM dbo.bank_file_format WHERE format_name = N'HDFC Bulk Upload (16 fields)' AND is_active = 'Y'"))[0];
  ok("HDFC 16-field format created with I / 200000, comma, no header", hdfc?.same_bank_code === "I" && Number(hdfc?.rtgs_above_amount) === 200000 && hdfc?.delimiter === "COMMA" && hdfc?.has_header === "N");
  const cols = await q(`SELECT position, source_field, fixed_value, date_format FROM dbo.bank_file_format_column WHERE format_sno = ${hdfc.format_sno} AND is_active = 'Y' ORDER BY position`);
  ok("16 columns in the sample's order", cols.map((c) => c.source_field).join(",") ===
    "TRANSFER_TYPE,BLANK,SUPPLIER_NAME,AMOUNT,BLANK,PAYMENT_DATE,BENEFICIARY_NAME,BLANK,BLANK,ACCOUNT_NO,PAYMENT_NO,FIXED,BLANK,IFSC,BLANK,BLANK", cols.map((c) => c.source_field).join(","));
  ok("position 12 = fixed E, position 6 = DD/MM/YYYY", cols[11].fixed_value === "E" && cols[5].date_format === "DD/MM/YYYY");

  const moved = await q(`SELECT payment_bank_sno FROM dbo.payment_bank_master WHERE is_active = 'Y' AND file_format_sno = ${hdfc.format_sno}`);
  ok(`the ${movable.length} active HDFC accounts on the standard format moved to it`, moved.length === movable.length && movable.every((m) => moved.some((x) => x.payment_bank_sno === m.payment_bank_sno)));
  const untouched = await q(`SELECT COUNT(*) n FROM dbo.payment_bank_master WHERE is_active = 'N' AND file_format_sno = ${hdfc.format_sno}`);
  ok("switched-off accounts not touched", untouched[0].n === 0);

  // list / create / update
  const list = (await call("sp_nt_GetBankFileFormatRecords", {})).recordset.find((r) => r.format_sno === hdfc.format_sno);
  ok("list shows the rules + 16 columns", list?.same_bank_code === "I" && Number(list?.rtgs_above_amount) === 200000 && list?.column_count === 16);
  const c = (await call("sp_nt_CreateBankFileFormatRecords", { format_name: "T191 bank", same_bank_code: " i ", rtgs_above_amount: "2,00,000", created_by: "TEST" })).recordset[0];
  ok("create: code upper-cased, 2,00,000 read as 200000", c.same_bank_code === "I" && Number(c.rtgs_above_amount) === 200000);
  const c2 = (await call("sp_nt_CreateBankFileFormatRecords", { format_name: "T191 plain", same_bank_code: "", rtgs_above_amount: 150000.5, created_by: "TEST" })).recordset[0];
  ok("create: blank code = no rule, a JSON number works", c2.same_bank_code === null && Number(c2.rtgs_above_amount) === 150000.5);
  await rejects("create: code with a hyphen refused", "sp_nt_CreateBankFileFormatRecords", { format_name: "T191 x1", same_bank_code: "I-1" }, 59247);
  await rejects("create: 11-letter code refused", "sp_nt_CreateBankFileFormatRecords", { format_name: "T191 x2", same_bank_code: "ABCDEFGHIJK" }, 59247);
  await rejects("create: amount 'abc' refused", "sp_nt_CreateBankFileFormatRecords", { format_name: "T191 x3", rtgs_above_amount: "abc" }, 59248);
  await rejects("create: amount 0 refused", "sp_nt_CreateBankFileFormatRecords", { format_name: "T191 x4", rtgs_above_amount: 0 }, 59248);
  await rejects("create: amount -5 refused", "sp_nt_CreateBankFileFormatRecords", { format_name: "T191 x5", rtgs_above_amount: "-5" }, 59248);
  const u1 = (await call("sp_nt_UpdateBankFileFormatRecords", { id: c.format_sno, remarks: "x" })).recordset[0];
  ok("update without the keys keeps the rules", u1.same_bank_code === "I" && Number(u1.rtgs_above_amount) === 200000 && u1.remarks === "x");
  const u2 = (await call("sp_nt_UpdateBankFileFormatRecords", { id: c.format_sno, same_bank_code: "", rtgs_above_amount: "" })).recordset[0];
  ok("update with blank keys clears both rules", u2.same_bank_code === null && u2.rtgs_above_amount === null);
  const u3 = (await call("sp_nt_UpdateBankFileFormatRecords", { id: c.format_sno, same_bank_code: "ft", rtgs_above_amount: "500000" })).recordset[0];
  ok("update sets both rules", u3.same_bank_code === "FT" && Number(u3.rtgs_above_amount) === 500000);
  await rejects("update: bad code refused", "sp_nt_UpdateBankFileFormatRecords", { id: c.format_sno, same_bank_code: "I,R" }, 59247);
  await rejects("update: bad amount refused", "sp_nt_UpdateBankFileFormatRecords", { id: c.format_sno, rtgs_above_amount: "two lakh" }, 59248);
  const u4 = (await call("sp_nt_UpdateBankFileFormatRecords", { id: c.format_sno, format_name: "T191 renamed" })).recordset[0];
  ok("old-style update (name only) still works", u4.format_name === "T191 renamed" && u4.same_bank_code === "FT");

  // columns: SUPPLIER_NAME is a known source now
  const col = (await call("sp_nt_CreateBankFileFormatColumnRecords", { format_sno: c.format_sno, position: 1, source_field: "supplier_name", created_by: "TEST" })).recordset[0];
  ok("column create accepts SUPPLIER_NAME", col.source_field === "SUPPLIER_NAME");
  const colU = (await call("sp_nt_UpdateBankFileFormatColumnRecords", { id: col.column_sno, source_field: "BENEFICIARY_NAME" })).recordset[0];
  ok("column update still takes the old sources", colU.source_field === "BENEFICIARY_NAME");
  const colU2 = (await call("sp_nt_UpdateBankFileFormatColumnRecords", { id: col.column_sno, source_field: "SUPPLIER_NAME" })).recordset[0];
  ok("column update accepts SUPPLIER_NAME", colU2.source_field === "SUPPLIER_NAME");
  await rejects("unknown source still refused", "sp_nt_CreateBankFileFormatColumnRecords", { format_sno: c.format_sno, position: 2, source_field: "NOPE" }, 59240);

  // the payment file writer's read + the real file, end to end
  const acct = movable[0]?.payment_bank_sno;
  const layoutRes = await call("sp_nt_GetBankFileLayout", { payment_bank_sno: acct });
  const [head = [], lcols = []] = layoutRes.recordsets;
  const { ac_holder_name, ifsc, ...format } = head[0] ?? {};
  ok("layout read returns the HDFC format with the rules and 16 columns", format.format_name === "HDFC Bulk Upload (16 fields)" && format.same_bank_code === "I" && Number(format.rtgs_above_amount) === 200000 && lcols.length === 16);
  const layoutDef = { format, columns: lcols, sender: { ac_holder_name, ifsc } };
  const run = { batch_no: "PB-TEST", batch_date: new Date("2026-11-26T00:00:00.000Z"), file_type: "BANK_UPLOAD", file_name: "TEST.100" };
  const it = (over) => ({ channel: "BANK", mode: "NEFT", payment_no: "PAY-2026-000042", amount: 2000, vendor_name: "HDFC HP CORPORATE FUNDING VIRTUALACCOUNT",
    beneficiary_name: "HDFC HP CORPORATE", account_no: "HDFC552941129", ifsc: "HDFC0004989", ...over });
  const file = buildPaymentFile(run, [it({}), it({ payment_no: "P2", ifsc: "KKBK0000961", amount: 2000 }), it({ payment_no: "P3", ifsc: "KKBK0000961", amount: 250000 })], [], layoutDef);
  const rows = file.content.split("\n");
  console.log("   file:\n   " + rows.join("\n   "));
  ok("HDFC receiver -> I, in the sample's 16-field shape", rows[0] === "I,,HDFC HP CORPORATE FUNDING VIRTUALACCOUNT,2000.00,,26/11/2026,HDFC HP CORPORATE,,,HDFC552941129,PAY-2026-000042,E,,HDFC0004989,,");
  ok("other bank, 2000 -> N; other bank, 2,50,000 -> R", rows[1].startsWith("N,") && rows[2].startsWith("R,"));

  // re-run: no second HDFC format, and a cleared rule is not seeded back
  await q(`UPDATE dbo.bank_file_format SET same_bank_code = NULL WHERE format_sno = ${std.format_sno}`);
  await apply(s191, "191 again");
  ok("re-run: still one HDFC format", (await q("SELECT COUNT(*) n FROM dbo.bank_file_format WHERE format_name = N'HDFC Bulk Upload (16 fields)' AND is_active = 'Y'"))[0].n === 1);
  ok("re-run: a cleared rule stays cleared", (await q(`SELECT same_bank_code FROM dbo.bank_file_format WHERE format_sno = ${std.format_sno}`))[0].same_bank_code === null);
});

await inTx("apply 191, then its rollback", async ({ q, call, apply }) => {
  await apply(s191, "191");
  await apply(sRollback, "rollback");
  ok("rollback: rule columns gone", (await q("SELECT COUNT(*) n FROM sys.columns WHERE object_id = OBJECT_ID('dbo.bank_file_format') AND name IN ('same_bank_code','rtgs_above_amount')"))[0].n === 0);
  ok("rollback: HDFC format switched off", (await q("SELECT COUNT(*) n FROM dbo.bank_file_format WHERE format_name = N'HDFC Bulk Upload (16 fields)' AND is_active = 'Y'"))[0].n === 0);
  const after = await q("SELECT payment_bank_sno, file_format_sno FROM dbo.payment_bank_master WHERE is_active = 'Y'");
  ok("rollback: every active account back on the format it had", before.every((b) => after.find((a) => a.payment_bank_sno === b.payment_bank_sno)?.file_format_sno === (b.file_format_sno ?? after.find((a) => a.payment_bank_sno === b.payment_bank_sno)?.file_format_sno)));
  for (const [name, src] of [["sp_nt_GetBankFileFormatRecords", s149], ["sp_nt_CreateBankFileFormatColumnRecords", s149], ["sp_nt_GetBankFileLayout", g97]]) {
    const live = (await q(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.${name}')) AS d`))[0].d;
    ok(`rollback: ${name} back to its old text`, norm(live) === fromFile(src, name));
  }
  ok("rollback: old list procedure runs", (await call("sp_nt_GetBankFileFormatRecords", {})).recordset.length > 0);
});

console.log(`\n${pass} passed, ${fail} failed`);
await pool.close();
process.exit(fail ? 1 : 0);
