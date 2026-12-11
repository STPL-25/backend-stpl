/**
 * Verifies sql/170_branch_contact_mobile_email.sql WITHOUT leaving anything behind: the whole migration is applied inside one
 * transaction, every changed procedure is exercised, and the transaction is ALWAYS rolled back.
 *
 *   cd backend-stpl && node sql/_verify_170.mjs
 */
import fs from "node:fs/promises";
import path from "node:path";
import sql from "mssql";
import { configDotenv } from "dotenv";

configDotenv();

const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER,
  database: process.env.DATABASE, port: parseInt(process.env.DB_PORT) || 1433,
  options: { trustServerCertificate: true, enableArithAbort: true }, connectionTimeout: 15000, requestTimeout: 120000,
}).connect();
console.log("DATABASE =", process.env.DATABASE, "(everything below runs in a transaction that is rolled back)\n");

const script = await fs.readFile(path.resolve("sql/170_branch_contact_mobile_email.sql"), "utf8");
const batches = script.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));

let pass = 0, fail = 0;
const check = (name, ok, extra = "") => { (ok ? pass++ : fail++); console.log(`  ${ok ? "PASS" : "FAIL"}  ${name}${extra ? "  -> " + extra : ""}`); };

const colsBefore = (await pool.request().query(`SELECT COUNT(*) n FROM sys.columns WHERE object_id = OBJECT_ID('dbo.branch_master') AND name IN ('brn_mobile','brn_email')`)).recordset[0].n;
console.log("brn_mobile/brn_email columns before:", colsBefore);
const oldDef = (await pool.request().query(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.sp_nt_ApproveSupplierQuotation')) AS d`)).recordset[0].d;

const tx = new sql.Transaction(pool);
await tx.begin();
const run = (text) => new sql.Request(tx).batch(text);
const q = async (text) => (await new sql.Request(tx).query(text)).recordset;

try {
  console.log("\n-- apply migration (twice, to prove it is re-runnable)");
  for (let pass2 = 1; pass2 <= 2; pass2++) for (const b of batches) await run(b);
  check("migration applied twice without error", true);

  const cols = await q(`SELECT name, max_length, is_nullable FROM sys.columns WHERE object_id = OBJECT_ID('dbo.branch_master') AND name IN ('brn_mobile','brn_email') ORDER BY name`);
  check("branch_master.brn_email VARCHAR(100) NULL / brn_mobile VARCHAR(20) NULL",
    cols.length === 2 && cols[0].name === "brn_email" && cols[0].max_length === 100 && cols[1].name === "brn_mobile" && cols[1].max_length === 20 && cols.every((c) => c.is_nullable));

  console.log("\n-- list: sp_nt_GetBranchesRecords");
  const activeCount = (await q(`SELECT COUNT(*) n FROM dbo.branch_master WHERE is_active = 'Y'`))[0].n;
  const list = (await new sql.Request(tx).execute("sp_nt_GetBranchesRecords")).recordset;
  check("returns every active branch", list.length === activeCount, `${list.length} rows vs ${activeCount} active`);
  check("rows carry brn_mobile and brn_email", "brn_mobile" in list[0] && "brn_email" in list[0]);
  check("existing ActiveBranches columns still there", ["brn_sno", "brn_name", "com_name", "div_name", "add_city"].every((c) => c in list[0]));

  console.log("\n-- edit: sp_nt_UpdateBranchRecords");
  const upd = (json) => new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(json)).execute("sp_nt_UpdateBranchRecords");
  let r = (await upd({ brn_sno: 1, brn_mobile: " +91 98765 43210 ", brn_email: "store@space.example" })).recordset[0];
  check("sets mobile (trimmed) and email", r.brn_mobile === "+91 98765 43210" && r.brn_email === "store@space.example", `${r.brn_mobile} / ${r.brn_email}`);
  r = (await upd({ brn_sno: 1, brn_name: r.brn_name })).recordset[0];
  check("a payload without the keys leaves them alone", r.brn_mobile === "+91 98765 43210" && r.brn_email === "store@space.example");
  r = (await upd({ brn_sno: 1, brn_mobile: "" })).recordset[0];
  check("an empty value clears only that field", r.brn_mobile === null && r.brn_email === "store@space.example", `${r.brn_mobile} / ${r.brn_email}`);
  await upd({ brn_sno: 1, brn_mobile: "9876543210" });

  console.log("\n-- add: sp_nt_CreateBranchRecords");
  const parent = (await q(`SELECT TOP 1 com_sno, div_sno FROM dbo.branch_master WHERE is_active = 'Y' ORDER BY brn_sno`))[0];
  const created = (await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify([
    { brn_name: "ZZ-Verify-A", brn_prefix: "ZA", ...parent, brn_mobile: "+91 90000 11111", brn_email: "a@verify.example", add_city: "Coimbatore", add_state: "Tamil Nadu", add_state_code: "33", add_pin_code: "641012" },
    { brn_name: "ZZ-Verify-B", brn_prefix: "ZB", ...parent, add_city: "Coimbatore", add_state: "Tamil Nadu", add_state_code: "33", add_pin_code: "641012" },
  ])).execute("sp_nt_CreateBranchRecords")).recordset;
  check("creates both rows (bulk)", created.length === 2);
  check("row with contact keeps it", created[0].brn_mobile === "+91 90000 11111" && created[0].brn_email === "a@verify.example");
  check("row without contact gets NULL (existing payloads still work)", created[1].brn_mobile === null && created[1].brn_email === null);
  const listed = (await new sql.Request(tx).execute("sp_nt_GetBranchesRecords")).recordset.find((b) => b.brn_name === "ZZ-Verify-A");
  check("new branch appears in the list with its contact", listed?.brn_mobile === "+91 90000 11111" && listed?.brn_email === "a@verify.example");

  console.log("\n-- PO header: sp_nt_ApproveSupplierQuotation");
  const newDef = (await q(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.sp_nt_ApproveSupplierQuotation')) AS d`))[0].d;
  const added = /\r\n {16}\(SELECT bm\.brn_mobile[^\r\n]*\r\n {16}\(SELECT bm\.brn_email [^\r\n]*/;
  // SQL Server re-spaces the stored "CREATE [OR ALTER]   PROCEDURE" line, so that one line is compared with its spacing collapsed
  // (only the real CREATE line - the one starting a line - is touched; the header comment also contains the words "CREATE OR ALTER").
  const collapseCreateLine = (s) => s.replace(/(\r?\n)CREATE\s+(?:OR\s+ALTER\s+)?PROCEDURE/, "$1CREATE PROCEDURE");
  const undone = collapseCreateLine(newDef.replace(added, ""));
  let firstDiff = -1;
  const oldNorm = collapseCreateLine(oldDef);
  for (let i = 0; i < Math.max(undone.length, oldNorm.length); i++) if (undone[i] !== oldNorm[i]) { firstDiff = i; break; }
  check("definition differs from the old one by exactly the two header lines (nothing else in the proc changed)",
    undone === oldNorm, firstDiff >= 0 ? `first difference at ${firstDiff}: ...${JSON.stringify(undone.slice(Math.max(0, firstDiff - 30), firstDiff + 40))} vs ${JSON.stringify(oldNorm.slice(Math.max(0, firstDiff - 30), firstDiff + 40))}` : "");
  check("anchor patched once", (newDef.match(/AS brn_mobile/g) ?? []).length === 1 && (newDef.match(/AS brn_email/g) ?? []).length === 1);

  const po = (await q(`SELECT TOP 1 po.po_basic_sno, po.brn_sno FROM dbo.po_request_info po JOIN dbo.vw_ActiveDeptRecords v ON v.brn_sno = po.brn_sno AND v.dept_sno = po.dept_sno JOIN dbo.pr_basic_info pr ON pr.pr_basic_sno = po.pr_basic_sno ORDER BY po.po_basic_sno DESC`))[0];
  await upd({ brn_sno: po.brn_sno, brn_mobile: "9123456780", brn_email: "dock@space.example" });
  const frag = newDef.match(/SELECT @po_header_json = \(([\s\S]*?)FOR JSON PATH, WITHOUT_ARRAY_WRAPPER\s*\);/);
  check("po_header SELECT found in the new definition", !!frag);
  const hdrJson = (await q(`DECLARE @po_basic_sno INT = ${po.po_basic_sno}; DECLARE @po_header_json NVARCHAR(MAX);
    SELECT @po_header_json = (${frag[1]} FOR JSON PATH, WITHOUT_ARRAY_WRAPPER); SELECT @po_header_json AS j;`))[0].j;
  const hdr = JSON.parse(hdrJson);
  check(`po_header of PO ${po.po_basic_sno} carries its branch contact`, hdr.brn_mobile === "9123456780" && hdr.brn_email === "dock@space.example", `${hdr.brn_mobile} / ${hdr.brn_email}`);
  check("po_header still has the fields the PDF already reads", ["po_df_no", "com_name", "div_name", "branch_address", "company_address", "brn_name"].every((k) => k in hdr));
} catch (error) {
  fail++;
  console.error("\nERROR:", error.message);
} finally {
  await tx.rollback();
  console.log("\n-- rolled back");
}

const colsAfter = (await pool.request().query(`SELECT COUNT(*) n FROM sys.columns WHERE object_id = OBJECT_ID('dbo.branch_master') AND name IN ('brn_mobile','brn_email')`)).recordset[0].n;
const defAfter = (await pool.request().query(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.sp_nt_ApproveSupplierQuotation')) AS d`)).recordset[0].d;
const zz = (await pool.request().query(`SELECT COUNT(*) n FROM dbo.branch_master WHERE brn_name LIKE 'ZZ-Verify-%'`)).recordset[0].n;
check("nothing left behind: columns as before, approve proc unchanged, no test branches", colsAfter === colsBefore && defAfter === oldDef && zz === 0, `columns ${colsBefore}->${colsAfter}`);

console.log(`\n${pass} passed, ${fail} failed`);
await pool.close();
process.exit(fail ? 1 : 0);
