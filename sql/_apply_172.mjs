// Applies sql/172_vendor_category_from_supplier_category.sql to the database in .env (DATABASE) inside ONE transaction,
// verifies it (mapping function, trigger, backfill, the four pickers, the Service Agreement guard) and then either
//   MODE=dry     (default) -> always ROLLBACK, nothing is kept
//   MODE=commit            -> COMMIT only if every check passed, and write backups/172_ROLLBACK_<db>.sql first
// Test rows are inserted behind a SAVE TRANSACTION and rolled back to it, so they never reach a commit.
// Run from backend-stpl:   DATABASE=Non_Trade MODE=dry node sql/_apply_172.mjs
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv();

const MODE = process.env.MODE === "commit" ? "commit" : "dry";
const here = path.dirname(fileURLToPath(import.meta.url));
const script = await fs.readFile(path.join(here, "172_vendor_category_from_supplier_category.sql"), "utf8");
const batches = script.split(/^\s*GO\s*$/gim).map((b) => b.trim())
  .filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));

const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 30000, requestTimeout: 120000, pool: { max: 2, min: 0 },
}).connect();
const DB = process.env.DATABASE;
console.log("Database:", DB, "| mode:", MODE, "| batches:", batches.length);

const tx = new sql.Transaction(pool);
await tx.begin();
const q = async (text) => (await new sql.Request(tx).query(text)).recordset;
const run = async (text) => { await new sql.Request(tx).batch(text); };
let ok = 0, bad = 0;
const check = (name, cond, detail = "") => { cond ? ok++ : bad++; console.log(`${cond ? "PASS" : "FAIL"}  ${name}${detail ? "  -> " + detail : ""}`); };
const errNo = (e) => e?.number ?? e?.originalError?.info?.number;
const snoSet = (rows) => new Set(rows.map((r) => Number(r.kyc_basic_info_sno)));
const idents = (v) => (v == null ? "NULL" : `N'${String(v).replace(/'/g, "''")}'`);

try {
  // ── before-state, for the rollback file ───────────────────────────────────────────────
  const OLD_PROCS = ["sp_nt_GetApprovedVendors", "sp_nt_GetApprovedServiceKycVendorsForPicker", "sp_nt_SaveServiceAgreementSuppliers"];
  const oldDefs = {};
  for (const n of OLD_PROCS) oldDefs[n] = (await q(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.${n}')) d`))[0].d;
  check("old procedure bodies readable", OLD_PROCS.every((n) => oldDefs[n]));
  const beforeRows = await q("SELECT kyc_basic_info_sno, vendor_category FROM dbo.kyc_basic_info");
  const hadKycVisible = (await q("SELECT OBJECT_ID('dbo.fn_nt_KycVisible') o"))[0].o != null;
  console.log("   variant:", hadKycVisible ? "company-scoped (Dev vintage)" : "unscoped (Non_Trade vintage)", "| kyc rows:", beforeRows.length);

  // ── apply ─────────────────────────────────────────────────────────────────────────────
  for (const b of batches) await run(b);
  console.log("   migration applied in tx");

  const afterRows = await q("SELECT kyc_basic_info_sno, vendor_category FROM dbo.kyc_basic_info");
  const beforeMap = new Map(beforeRows.map((r) => [r.kyc_basic_info_sno, r.vendor_category]));
  const changed = afterRows.filter((r) => (beforeMap.get(r.kyc_basic_info_sno) ?? null) !== (r.vendor_category ?? null))
    .map((r) => ({ sno: r.kyc_basic_info_sno, old: beforeMap.get(r.kyc_basic_info_sno) ?? null, now: r.vendor_category }));
  console.log(`   backfill changed ${changed.length} row(s) of ${afterRows.length}`);

  // ── 1. mapping function ───────────────────────────────────────────────────────────────
  const codes = (await q(`SELECT
      (SELECT TOP 1 supp_cat_code FROM dbo.supplier_category WHERE supp_cat_name = 'Product' AND is_active = 'Y') p,
      (SELECT TOP 1 supp_cat_code FROM dbo.supplier_category WHERE supp_cat_name = 'Service' AND is_active = 'Y') s,
      (SELECT TOP 1 supp_cat_code FROM dbo.supplier_category WHERE supp_cat_name LIKE 'Product%Service%' AND is_active = 'Y') b,
      (SELECT TOP 1 supp_cat_code FROM dbo.supplier_category WHERE is_active = 'N' ORDER BY supp_cat_sno) legacy`))[0];
  console.log("   category codes:", JSON.stringify(codes));
  check("master has Product / Service / Product & Service", !!(codes.p && codes.s && codes.b));
  const fn = async (c) => (await q(`SELECT dbo.fn_nt_VendorCategoryFromSupplierCat(${idents(c)}) v`))[0].v;
  check("fn: Product code -> PRODUCT", (await fn(codes.p)) === "PRODUCT");
  check("fn: Service code -> SERVICE", (await fn(codes.s)) === "SERVICE");
  check("fn: Product & Service code -> BOTH", (await fn(codes.b)) === "BOTH");
  if (codes.legacy) check("fn: legacy goods category -> PRODUCT", (await fn(codes.legacy)) === "PRODUCT", codes.legacy);
  check("fn: literal PRODUCT/SERVICE/BOTH accepted", (await fn("PRODUCT")) === "PRODUCT" && (await fn("service")) === "SERVICE" && (await fn("BOTH")) === "BOTH");
  check("fn: NULL / blank / unknown code -> NULL", (await fn(null)) === null && (await fn("  ")) === null && (await fn("ZZ-NO-SUCH")) === null);

  // ── 2. backfill state ─────────────────────────────────────────────────────────────────
  const mismatch = (await q(`SELECT COUNT(*) n FROM dbo.kyc_basic_info k
      WHERE dbo.fn_nt_VendorCategoryFromSupplierCat(k.supplier_cat_code) IS NOT NULL
        AND ISNULL(k.vendor_category, '') COLLATE Latin1_General_BIN2 <> dbo.fn_nt_VendorCategoryFromSupplierCat(k.supplier_cat_code) COLLATE Latin1_General_BIN2`))[0].n;
  check("every row with a known category has the matching vendor_category", mismatch === 0, `${mismatch} mismatched`);
  const strange = (await q("SELECT COUNT(*) n FROM dbo.kyc_basic_info WHERE vendor_category IS NOT NULL AND vendor_category COLLATE Latin1_General_BIN2 NOT IN ('PRODUCT','SERVICE','BOTH')"))[0].n;
  check("no vendor_category outside PRODUCT / SERVICE / BOTH / NULL", strange === 0, `${strange} odd`);
  console.log("   distribution (supplier_cat_code x vendor_category x status):");
  for (const r of await q("SELECT supplier_cat_code c, vendor_category v, status s, COUNT(*) n FROM dbo.kyc_basic_info GROUP BY supplier_cat_code, vendor_category, status ORDER BY 1,2,3")) console.log("     ", JSON.stringify(r));

  // ── 3. trigger + pickers + guard, on test rows that never reach a commit ──────────────
  await run("SAVE TRANSACTION vc_tests");
  const mk = (tag, code) => run(`INSERT dbo.kyc_basic_info (company_name, status, is_active, supplier_cat_code, pay_via_portal, created_by)
                                 VALUES (N'ZZ_VC_TEST_${tag}', 'A', 'Y', ${idents(code)}, 'N', 'vc-test')`);
  await mk("P", codes.p); await mk("S", codes.s); await mk("B", codes.b);
  const rowsT = await q("SELECT kyc_basic_info_sno, company_name, vendor_category FROM dbo.kyc_basic_info WHERE company_name LIKE 'ZZ_VC_TEST_%'");
  const by = Object.fromEntries(rowsT.map((r) => [r.company_name.slice(-1), r]));
  check("trigger on INSERT: Product -> PRODUCT", by.P?.vendor_category === "PRODUCT", by.P?.vendor_category);
  check("trigger on INSERT: Service -> SERVICE", by.S?.vendor_category === "SERVICE", by.S?.vendor_category);
  check("trigger on INSERT: Product & Service -> BOTH", by.B?.vendor_category === "BOTH", by.B?.vendor_category);

  const P = by.P.kyc_basic_info_sno, S = by.S.kyc_basic_info_sno, B = by.B.kyc_basic_info_sno;
  const vcOf = async (sno) => (await q(`SELECT vendor_category v FROM dbo.kyc_basic_info WHERE kyc_basic_info_sno = ${sno}`))[0].v;

  // pickers, with the three rows in place
  const exec = async (name, inputs = {}) => { const r = new sql.Request(tx); for (const [k, v] of Object.entries(inputs)) r.input(k, v); return (await r.execute(name)).recordset ?? []; };
  const purchaseList = snoSet(await exec("sp_nt_GetApprovedVendors"));
  const productPick = snoSet(await exec("sp_nt_GetApprovedProductVendorsForPicker"));
  const servicePick = snoSet(await exec("sp_nt_GetApprovedServiceKycVendorsForPicker"));
  check("Purchase page list (sp_nt_GetApprovedVendors): Product + Both shown, Service hidden", purchaseList.has(P) && purchaseList.has(B) && !purchaseList.has(S));
  check("ProductVendorMaster picker: Product + Both shown, Service hidden", productPick.has(P) && productPick.has(B) && !productPick.has(S));
  check("Service Agreement picker: Service + Both shown, Product hidden", servicePick.has(S) && servicePick.has(B) && !servicePick.has(P));
  const legacyNull = (await q("SELECT TOP 1 kyc_basic_info_sno FROM dbo.kyc_basic_info WHERE vendor_category IS NULL AND status = 'A' AND is_active = 'Y'"))[0];
  if (legacyNull) check("legacy supplier with no category still on the Purchase page", purchaseList.has(legacyNull.kyc_basic_info_sno) && productPick.has(legacyNull.kyc_basic_info_sno) && !servicePick.has(legacyNull.kyc_basic_info_sno), `kyc ${legacyNull.kyc_basic_info_sno}`);
  console.log(`   picker sizes: purchase list ${purchaseList.size}, product picker ${productPick.size}, service picker ${servicePick.size}`);

  // Service Agreement guard: 58153 for a Product-only vendor, passes (FK failure on the fake agreement) for Service / Both
  const guard = async (vendor) => {
    try {
      await exec("sp_nt_SaveServiceAgreementSuppliers", { agreement_sno: -1, vendors_json: JSON.stringify([{ vendor_sno: vendor, share_amount: 100 }]), fallback_vendor_sno: null, total_amount: 100 });
      return "ok";
    } catch (e) { return errNo(e); }
  };
  check("Service Agreement guard rejects a Product-only supplier (58153)", (await guard(P)) === 58153);
  const gS = await guard(S), gB = await guard(B);
  check("Service Agreement guard accepts a Service supplier", gS !== 58153, String(gS));
  check("Service Agreement guard accepts a Product & Service supplier", gB !== 58153, String(gB));

  // trigger on UPDATE
  await run(`UPDATE dbo.kyc_basic_info SET supplier_cat_code = ${idents(codes.s)} WHERE kyc_basic_info_sno = ${P}`);
  check("trigger on UPDATE of supplier_cat_code: Product -> Service gives SERVICE", (await vcOf(P)) === "SERVICE");
  await run(`UPDATE dbo.kyc_basic_info SET supplier_cat_code = ${idents(codes.b)} WHERE kyc_basic_info_sno = ${P}`);
  check("... and -> Product & Service gives BOTH", (await vcOf(P)) === "BOTH");
  await run(`UPDATE dbo.kyc_basic_info SET vendor_category = 'PRODUCT' WHERE kyc_basic_info_sno = ${B}`);
  check("a direct vendor_category fix is not overridden", (await vcOf(B)) === "PRODUCT");
  await run(`UPDATE dbo.kyc_basic_info SET company_name = N'ZZ_VC_TEST_B' WHERE kyc_basic_info_sno = ${B}`);
  check("an unrelated column update leaves it alone", (await vcOf(B)) === "PRODUCT");
  await run(`INSERT dbo.kyc_basic_info (company_name, status, is_active, vendor_category, pay_via_portal, created_by) VALUES (N'ZZ_VC_TEST_N', 'A', 'Y', 'SERVICE', 'N', 'vc-test')`);
  check("a row with no category keeps its explicit vendor_category", (await q("SELECT vendor_category v FROM dbo.kyc_basic_info WHERE company_name = N'ZZ_VC_TEST_N'"))[0].v === "SERVICE");

  await run("ROLLBACK TRANSACTION vc_tests");
  const left = (await q("SELECT COUNT(*) n FROM dbo.kyc_basic_info WHERE company_name LIKE 'ZZ_VC_TEST_%'"))[0].n;
  check("test rows rolled back", left === 0, `${left} left`);

  // ── rollback file ─────────────────────────────────────────────────────────────────────
  const createOrAlter = (def) => def.replace(/\bCREATE(\s+)(PROC(?:EDURE)?)\b/i, "CREATE OR ALTER$1$2");
  const rb = [];
  rb.push(`-- Rollback of sql/172_vendor_category_from_supplier_category.sql on ${DB}, generated ${new Date().toISOString()}.`);
  rb.push(`-- Restores the 3 procedures it changed, the ${changed.length} vendor_category value(s) the backfill changed, and drops what it added.`);
  rb.push("SET NOCOUNT ON;\nGO");
  rb.push("DROP TRIGGER IF EXISTS dbo.trg_kyc_basic_info_vendor_category;\nGO");
  if (changed.length) {
    const lines = changed.map((c) => `UPDATE dbo.kyc_basic_info SET vendor_category = ${c.old == null ? "NULL" : idents(c.old)} WHERE kyc_basic_info_sno = ${c.sno};   -- was ${c.old ?? "NULL"}, 172 set ${c.now}`);
    rb.push(lines.join("\n") + "\nGO");
  }
  for (const n of OLD_PROCS) rb.push(createOrAlter(oldDefs[n]).trimEnd() + "\nGO");
  rb.push("DROP PROCEDURE IF EXISTS dbo.sp_nt_GetApprovedProductVendorsForPicker;\nGO");
  rb.push("DROP FUNCTION IF EXISTS dbo.fn_nt_VendorCategoryFromSupplierCat;\nGO");
  const rbText = rb.join("\n\n") + "\n";
  console.log(`   rollback script: ${rbText.split("\n").length} lines, ${changed.length} row restore(s)`);

  console.log(`\n${ok} passed, ${bad} failed`);
  if (bad > 0) { console.log("-> NOT committing (a check failed)"); await tx.rollback(); }
  else if (MODE !== "commit") { console.log("-> dry run: ROLLED BACK, nothing kept"); await tx.rollback(); }
  else {
    const rbFile = path.join(here, "backups", `172_ROLLBACK_${DB}.sql`);
    await fs.mkdir(path.dirname(rbFile), { recursive: true });
    await fs.writeFile(rbFile, rbText, "utf8");
    await tx.commit();
    console.log("-> COMMITTED. rollback script:", rbFile);
    const fin = await pool.request().query("SELECT supplier_cat_code c, vendor_category v, COUNT(*) n FROM dbo.kyc_basic_info GROUP BY supplier_cat_code, vendor_category ORDER BY 1,2");
    console.log("   committed distribution:"); fin.recordset.forEach((r) => console.log("     ", JSON.stringify(r)));
    const objs = await pool.request().query("SELECT name, type_desc FROM sys.objects WHERE name IN ('fn_nt_VendorCategoryFromSupplierCat','trg_kyc_basic_info_vendor_category','sp_nt_GetApprovedProductVendorsForPicker')");
    console.log("   objects:", objs.recordset.map((r) => r.name).join(", "));
  }
} catch (e) {
  console.log("!! error:", e.number ?? "", e.message);
  try { await tx.rollback(); console.log("-> rolled back"); } catch {}
  process.exitCode = 1;
} finally {
  await pool.close();
}
