/**
 * Verifies sql/175_amc_warranty_covers.sql WITHOUT leaving anything behind: the procedure is created inside one
 * transaction, exercised against real Dev rows (a pending GRN is "approved" inside the transaction, quotation covers are
 * rewritten inside it), and the transaction is ALWAYS rolled back.
 *
 *   cd backend-stpl && node sql/_verify_175.mjs [fixtureOutDir]
 *
 * With a fixtureOutDir the real SP output of two scenarios is dumped there (amc_covers_*.json) for the UI harness.
 */
import fs from "node:fs/promises";
import path from "node:path";
import sql from "mssql";
import { configDotenv } from "dotenv";

configDotenv();
const outDir = process.argv[2];

const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER,
  database: process.env.DATABASE, port: parseInt(process.env.DB_PORT) || 1433,
  options: { trustServerCertificate: true, enableArithAbort: true }, connectionTimeout: 15000, requestTimeout: 120000,
}).connect();
console.log("DATABASE =", process.env.DATABASE, "(everything below runs in a transaction that is rolled back)\n");

const script = await fs.readFile(path.resolve("sql/175_amc_warranty_covers.sql"), "utf8");
const batches = script.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));

let pass = 0, fail = 0;
const check = (name, ok, extra = "") => { (ok ? pass++ : fail++); console.log(`  ${ok ? "PASS" : "FAIL"}  ${name}${extra ? "  -> " + extra : ""}`); };

const before = {
  proc: (await pool.request().query(`SELECT OBJECT_ID('dbo.sp_nt_GetAmcWarrantyCovers') AS id`)).recordset[0].id,
  grn: (await pool.request().query(`SELECT status, approved_at, received_date FROM dbo.grn_basic_info WHERE grn_basic_sno = 66`)).recordset[0],
  cover: (await pool.request().query(`SELECT additional_json FROM dbo.supplier_quotation_items WHERE sq_item_sno = 73`)).recordset[0].additional_json,
};
console.log("proc exists before:", before.proc != null, "| GRN 66:", before.grn.status, "| item 73 covers:", before.cover);
const today = (await pool.request().query(`SELECT CONVERT(VARCHAR(10), GETDATE(), 120) AS d`)).recordset[0].d;

const tx = new sql.Transaction(pool);
await tx.begin();
const run = (text) => new sql.Request(tx).batch(text);
const q = async (text) => (await new sql.Request(tx).query(text)).recordset;
const covers = async (hierarchy) =>
  (await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), hierarchy === undefined ? null : JSON.stringify({ hierarchy })).execute("sp_nt_GetAmcWarrantyCovers")).recordset;
const fixtures = {};

try {
  console.log("\n-- apply (twice, to prove it is re-runnable)");
  for (let n = 1; n <= 2; n++) for (const b of batches) await run(b);
  check("procedure created twice without error", true);

  console.log("\n-- nothing before a GRN is approved");
  let rows = await covers();
  check("PO 1136's GRN is still Pending Approval -> no rows at all", rows.length === 0, `${rows.length} rows`);

  console.log("\n-- GRN approved -> the cover appears");
  await q(`UPDATE dbo.grn_basic_info SET status = 'Approved', approved_at = GETDATE() WHERE grn_basic_sno = 66`);
  rows = await covers();
  fixtures.single = rows;
  check("exactly one row (Warranty on the Iron box line)", rows.length === 1, JSON.stringify(rows.map((r) => [r.cover_type, r.product_name])));
  const r1 = rows[0] ?? {};
  check("type / period / cost from the quotation", r1.cover_type === "Warranty" && Number(r1.period_years) === 1 && r1.cost_type === "Free", `${r1.cover_type} ${r1.period_years}y ${r1.cost_type}`);
  check("PO 1136 + GRN number formatted like the GRN list", r1.po_basic_sno === 1136 && /^GRN-\d{4}-000065$/.test(r1.grn_no ?? ""), `${r1.po_no} / ${r1.grn_no}`);
  check("supplier + product + qty resolved", !!r1.vendor_name && !!r1.product_name && Number(r1.received_qty) === 500, `${r1.vendor_name} | ${r1.product_name} | ${r1.received_qty} ${r1.unit_name ?? ""}`);
  check("start = GRN received date, end = start + 1 year", r1.start_date === "2026-10-28" && r1.end_date === "2027-10-28", `${r1.start_date} -> ${r1.end_date}`);
  check("dates are plain yyyy-mm-dd strings", typeof r1.start_date === "string" && typeof r1.end_date === "string");
  check("still running -> ACTIVE with days_left > 30", r1.cover_status === "ACTIVE" && r1.days_left > 30, `${r1.cover_status}, ${r1.days_left} days`);
  check("org names come through", !!r1.dept_name && !!r1.com_name, `${r1.com_name} / ${r1.brn_name} / ${r1.dept_name}`);

  console.log("\n-- Warranty + AMC + Others, long terms, different states");
  const longTerms = "Coverage: " + "x".repeat(2500) + " END";
  const json = JSON.stringify([
    { type: "Warranty", years: "1", cost_type: "Free", terms: "Parts and labour" },
    { type: "AMC", years: "0.5", cost_type: "Paid", terms: longTerms },
    { type: "Other", label: "Installation", years: "2", cost_type: "Semi-paid", terms: "" },
  ]);
  await q(`UPDATE dbo.supplier_quotation_items SET additional_json = N'${json.replace(/'/g, "''")}' WHERE sq_item_sno = 73`);
  // received 340 days ago: warranty (12 months) ends in ~25 days -> EXPIRING; AMC (6 months) ended -> EXPIRED; 2 years -> ACTIVE
  await q(`UPDATE dbo.grn_basic_info SET received_date = DATEADD(DAY, -340, CAST(GETDATE() AS DATE)) WHERE grn_basic_sno = 66`);
  rows = await covers();
  fixtures.multi = rows;
  const by = Object.fromEntries(rows.map((r) => [r.cover_type, r]));
  check("three covers, one row each", rows.length === 3 && !!by.Warranty && !!by.AMC && !!by.Other, rows.map((r) => r.cover_type).join(","));
  check("Warranty 12 months -> EXPIRING", by.Warranty?.cover_status === "EXPIRING" && by.Warranty.days_left > 0 && by.Warranty.days_left <= 30, `${by.Warranty?.days_left} days left`);
  check("AMC half a year -> EXPIRED (negative days_left)", by.AMC?.cover_status === "EXPIRED" && by.AMC.days_left < 0, `${by.AMC?.days_left}`);
  check("Others 2 years -> ACTIVE, named from its label", by.Other?.cover_status === "ACTIVE" && by.Other.cover_name === "Installation" && by.Other.cost_type === "Semi-paid");
  check("0.5 years = 6 months exactly", by.AMC && by.AMC.end_date === (await q(`SELECT CONVERT(VARCHAR(10), DATEADD(MONTH, 6, DATEADD(DAY, -340, CAST(GETDATE() AS DATE))), 120) AS d`))[0].d, by.AMC?.end_date);
  check("2,500-character terms are not truncated (NVARCHAR(MAX))", (by.AMC?.terms ?? "").length === longTerms.length, `${(by.AMC?.terms ?? "").length} chars`);
  check("order: running covers (soonest end first), expired last", rows.map((r) => r.cover_type).join(",") === "Warranty,Other,AMC", rows.map((r) => r.cover_type).join(","));
  check("cover_key is unique per row", new Set(rows.map((r) => r.cover_key)).size === rows.length);

  console.log("\n-- legacy / non-approved GRN statuses");
  for (const [status, expected] of [["Received", 3], ["Pending Approval", 0], ["Rejected", 0], ["Approved", 3]]) {
    await q(`UPDATE dbo.grn_basic_info SET status = '${status}' WHERE grn_basic_sno = 66`);
    rows = await covers();
    check(`GRN status '${status}' -> ${expected} rows`, rows.length === expected, `${rows.length}`);
  }

  console.log("\n-- an inactive GRN line / inactive GRN shows nothing");
  await q(`UPDATE dbo.grn_item_details SET is_active = 'N' WHERE grn_item_sno = 99`);
  check("inactive GRN line -> 0 rows", (await covers()).length === 0);
  await q(`UPDATE dbo.grn_item_details SET is_active = 'Y' WHERE grn_item_sno = 99`);
  await q(`UPDATE dbo.grn_item_details SET received_qty = 0 WHERE grn_item_sno = 99`);
  check("nothing actually received (qty 0) -> 0 rows", (await covers()).length === 0);
  await q(`UPDATE dbo.grn_item_details SET received_qty = 500 WHERE grn_item_sno = 99`);

  console.log("\n-- quotation that is not the selected/approved one is ignored");
  await q(`UPDATE dbo.supplier_quotation_info SET is_selected = '0' WHERE sq_basic_sno = 66`);
  check("unselected quotation -> 0 rows", (await covers()).length === 0);
  await q(`UPDATE dbo.supplier_quotation_info SET is_selected = '1' WHERE sq_basic_sno = 66`);
  await q(`UPDATE dbo.supplier_quotation_items SET additional_json = NULL WHERE sq_item_sno = 73`);
  check("a line with no covers -> 0 rows", (await covers()).length === 0);
  await q(`UPDATE dbo.supplier_quotation_items SET additional_json = N'not json' WHERE sq_item_sno = 73`);
  check("malformed additional_json does not break the proc", (await covers()).length === 0);
  await q(`UPDATE dbo.supplier_quotation_items SET additional_json = N'${json.replace(/'/g, "''")}' WHERE sq_item_sno = 73`);

  console.log("\n-- company / division / branch scope");
  check("hierarchy [] (no access) -> 0 rows", (await covers([])).length === 0);
  check("hierarchy of the PO's own branch -> 3 rows", (await covers([{ com_sno: 1, div_sno: 1, brn_sno: 1 }])).length === 3);
  check("whole-company row (div/brn null) -> 3 rows", (await covers([{ com_sno: 1, div_sno: null, brn_sno: null }])).length === 3);
  check("another company's access -> 0 rows", (await covers([{ com_sno: 999, div_sno: 1, brn_sno: 1 }])).length === 0);
  check("another branch's access -> 0 rows", (await covers([{ com_sno: 1, div_sno: 1, brn_sno: 999 }])).length === 0);
  check("no hierarchy argument at all = unfiltered", (await covers(undefined)).length === 3);

  console.log("\n-- second approved GRN for the same PO line (partial delivery)");
  try {
    await q(`
      DECLARE @nextNo INT = (SELECT ISNULL(MAX(grn_no), 0) + 1 FROM dbo.grn_basic_info);
      INSERT INTO dbo.grn_basic_info (grn_no, com_sno, div_sno, brn_sno, dept_sno, po_basic_sno, vendor_sno, received_date, is_active, status, created_by, created_date)
      SELECT @nextNo, com_sno, div_sno, brn_sno, dept_sno, po_basic_sno, vendor_sno, CAST(GETDATE() AS DATE), 'Y', 'Approved', created_by, GETDATE()
      FROM dbo.grn_basic_info WHERE grn_basic_sno = 66;
      DECLARE @g2 INT = SCOPE_IDENTITY();
      INSERT INTO dbo.grn_item_details (grn_basic_sno, po_item_sno, prod_sno, prod_name, po_qty, received_qty, unit_name, is_active, created_by, created_date)
      SELECT @g2, po_item_sno, prod_sno, prod_name, po_qty, 25, unit_name, 'Y', created_by, GETDATE() FROM dbo.grn_item_details WHERE grn_item_sno = 99;`);
    rows = await covers();
    const w = rows.find((r) => r.cover_type === "Warranty");
    check("still one row per cover (not one per GRN)", rows.length === 3, `${rows.length}`);
    check("period starts at the FIRST approved GRN, qty is the total, 2 GRNs counted",
      w && w.grn_basic_sno === 66 && Number(w.received_qty) === 525 && w.grn_count === 2, `${w?.grn_no} qty ${w?.received_qty} x${w?.grn_count}`);
  } catch (err) {
    console.log("  SKIP  could not clone a GRN for the partial-delivery case:", err.message);
  }
} catch (err) {
  fail++;
  console.log("  FAIL  unexpected error:", err.message);
} finally {
  await tx.rollback();
  console.log("\n-- rolled back");
}

const after = {
  proc: (await pool.request().query(`SELECT OBJECT_ID('dbo.sp_nt_GetAmcWarrantyCovers') AS id`)).recordset[0].id,
  grn: (await pool.request().query(`SELECT status, approved_at, received_date FROM dbo.grn_basic_info WHERE grn_basic_sno = 66`)).recordset[0],
  cover: (await pool.request().query(`SELECT additional_json FROM dbo.supplier_quotation_items WHERE sq_item_sno = 73`)).recordset[0].additional_json,
  extraGrn: (await pool.request().query(`SELECT COUNT(*) n FROM dbo.grn_basic_info`)).recordset[0].n,
};
check("rollback left no procedure behind", (after.proc != null) === (before.proc != null));
check("rollback restored GRN 66 and the quotation covers",
  after.grn.status === before.grn.status && String(after.grn.received_date) === String(before.grn.received_date) && after.cover === before.cover);

if (outDir) {
  await fs.mkdir(outDir, { recursive: true });
  for (const [name, data] of Object.entries(fixtures)) await fs.writeFile(path.join(outDir, `amc_covers_${name}.json`), JSON.stringify(data, null, 1));
  console.log("fixtures written to", outDir, "| today =", today);
}
console.log(`\n${pass} passed, ${fail} failed`);
await pool.close();
process.exit(fail ? 1 : 0);
