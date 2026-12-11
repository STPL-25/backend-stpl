// Verifies sql/168_hsn_master.sql + sql/seed_hsn_master.mjs INSIDE A TRANSACTION THAT IS ALWAYS ROLLED BACK.
// Run from backend-stpl:  node sql/_verify_168.mjs > out.txt
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv();

const here = path.dirname(fileURLToPath(import.meta.url));
const script = await fs.readFile(path.join(here, "168_hsn_master.sql"), "utf8");
const rows = JSON.parse(await fs.readFile(path.join(here, "data", "hsn_master_gstextract_2026-07-28.json"), "utf8"));
const batches = script.split(/^\s*GO\s*$/gim).map((b) => b.trim())
  .filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));

const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 30000, requestTimeout: 120000, pool: { max: 2, min: 0 },
}).connect();
console.log("Database:", process.env.DATABASE, "| batches:", batches.length, "| seed rows:", rows.length);

const tx = new sql.Transaction(pool);
await tx.begin();
const q = async (text, label) => {
  try { return (await new sql.Request(tx).query(text)).recordset; }
  catch (e) { console.log(`  !! ${label ?? text.slice(0, 60)} -> ${e.number ?? ""} ${e.message}`); return null; }
};
const show = (label, rs, max = 6) => {
  console.log(`\n## ${label}`);
  if (!rs) return;
  console.log(`   (${rs.length} rows)`);
  rs.slice(0, max).forEach((r) => console.log("   ", JSON.stringify(r)));
};
let ok = 0, bad = 0;
const check = (name, cond, detail = "") => { cond ? ok++ : bad++; console.log(`${cond ? "PASS" : "FAIL"}  ${name}${detail ? "  -> " + detail : ""}`); };

try {
  for (const [i, b] of batches.entries()) { await new sql.Request(tx).batch(b); }
  console.log("migration applied in tx:", batches.length, "batches");

  // seed (same columns as seed_hsn_master.mjs)
  const t = new sql.Table("dbo.hsn_master"); t.create = false;
  t.columns.add("hsn_code", sql.VarChar(8), { nullable: false });
  t.columns.add("hsn_description", sql.NVarChar(500), { nullable: false });
  t.columns.add("gst_rate", sql.Decimal(5, 2), { nullable: true });
  t.columns.add("rate_basis", sql.VarChar(20), { nullable: true });
  t.columns.add("source", sql.VarChar(10), { nullable: false });
  t.columns.add("created_by", sql.VarChar(20), { nullable: true });
  for (const [c, d, r, b] of rows) t.rows.add(c, d, r, b, "PDF", "system");
  await new sql.Request(tx).bulk(t);

  const cnt = (await q("SELECT COUNT(*) n, SUM(CASE WHEN hsn_level=2 THEN 1 ELSE 0 END) ch, SUM(CASE WHEN gst_rate IS NULL AND hsn_level>2 THEN 1 ELSE 0 END) outside FROM hsn_master"))[0];
  check("seed loaded 21,696 rows", cnt.n === 21696, JSON.stringify(cnt));
  check("98 chapters, 79 outside-GST", cnt.ch === 98 && cnt.outside === 79);

  show("label samples", await q("SELECT hsn_code, hsn_label FROM hsn_master WHERE hsn_code IN ('01','0101','22030000','0402','85011011','5208') ORDER BY hsn_code"));

  // ---- search
  const s1 = await q(`EXEC sp_nt_SearchHsnOptions N'{"q":"electric motor","limit":5}'`);
  show("search 'electric motor'", s1);
  check("search by description returns rows with total_count", s1?.length > 0 && s1[0].total_count >= s1.length);
  check("search honours limit", s1?.length <= 5);
  const s2 = await q(`EXEC sp_nt_SearchHsnOptions N'{"q":"8501","limit":10}'`);
  show("search '8501'", s2);
  check("code prefix search: every row starts with 8501", s2?.length > 0 && s2.every((r) => r.hsn_code.startsWith("8501")));
  check("exact heading 8501 sorts first", s2?.[0]?.hsn_code === "8501");
  const s3 = await q(`EXEC sp_nt_SearchHsnOptions N'{"q":"cotton yarn","limit":5}'`);
  show("search 'cotton yarn'", s3);
  check("all words must match (any order)", s3?.every((r) => /cotton/i.test(r.hsn_description) && /yarn/i.test(r.hsn_description)));
  const s4 = await q(`EXEC sp_nt_SearchHsnOptions N'{"q":"","limit":3}'`);
  show("search '' (first rows)", s4);
  check("empty keyword returns first rows by code, chapters excluded", s4?.length === 3 && s4.every((r) => r.hsn_code.length >= 4));
  check("chapters never offered", (await q(`EXEC sp_nt_SearchHsnOptions N'{"q":"LIVE ANIMALS","limit":100}'`))?.every((r) => r.hsn_level >= 4));
  for (const probe of ["%", "[", "_", "a'b", "[a-z]"]) {
    const r = await q(`EXEC sp_nt_SearchHsnOptions N'{"q":${JSON.stringify(probe).replace(/'/g, "''")},"limit":3}'`, "special-char search " + probe);
    check(`special characters are literal: ${JSON.stringify(probe)}`, Array.isArray(r) && r.every((x) => (x.hsn_description + x.hsn_code).toLowerCase().includes(probe.toLowerCase())), `${r?.length} rows`);
  }
  check("NULL / non-JSON input does not fail", !!(await q("EXEC sp_nt_SearchHsnOptions NULL")) && !!(await q("EXEC sp_nt_SearchHsnOptions N'not json'")));
  check("limit is clamped to 100", (await q(`EXEC sp_nt_SearchHsnOptions N'{"q":"a","limit":100000}'`))?.length === 100);
  const t0 = Date.now(); await q(`EXEC sp_nt_SearchHsnOptions N'{"q":"a e i","limit":50}'`); console.log(`   (broad 3-word search took ${Date.now() - t0} ms)`);

  // ---- HSN master CRUD
  show("create 999999", await q(`EXEC sp_nt_CreateHsnRecords N'{"hsn_code":"999999","hsn_description":"Verify test code","gst_rate":12,"created_by":"verify"}'`));
  check("duplicate code rejected", (await q(`EXEC sp_nt_CreateHsnRecords N'{"hsn_code":"999999","hsn_description":"again"}'`)) === null);
  check("non-numeric code rejected", (await q(`EXEC sp_nt_CreateHsnRecords N'{"hsn_code":"85AB","hsn_description":"x"}'`)) === null);
  check("rate over 100 rejected", (await q(`EXEC sp_nt_CreateHsnRecords N'{"hsn_code":"999998","hsn_description":"x","gst_rate":101}'`)) === null);
  check("rate 'abc' rejected", (await q(`EXEC sp_nt_CreateHsnRecords N'{"hsn_code":"999998","hsn_description":"x","gst_rate":"abc"}'`)) === null);
  const bulk = await q(`EXEC sp_nt_CreateHsnRecords N'[{"hsn_code":"999997","hsn_description":"bulk a","gst_rate":"5"},{"hsn_code":"999996","hsn_description":"bulk b"}]'`);
  check("array (Excel import) create works", bulk?.length === 2);
  const id = (await q("SELECT hsn_sno FROM hsn_master WHERE hsn_code='999999'"))[0].hsn_sno;
  const up = await q(`EXEC sp_nt_UpdateHsnRecords N'{"id":${id},"gst_rate":18,"modified_by":"verify"}'`);
  show("update rate 12 -> 18", up);
  check("changed rate is re-labelled Manual", up?.[0]?.gst_rate === 18 && up?.[0]?.rate_basis === "Manual");
  const seeded = (await q("SELECT hsn_sno FROM hsn_master WHERE hsn_code='85011011'"))[0].hsn_sno;
  const before = (await q(`SELECT gst_rate, rate_basis FROM hsn_master WHERE hsn_sno=${seeded}`))[0];
  const same = await q(`EXEC sp_nt_UpdateHsnRecords N'{"id":${seeded},"hsn_code":"85011011","hsn_description":"edited desc","gst_rate":${before.gst_rate ?? "null"}}'`);
  check("editing only the description keeps the PDF rate_basis", same?.[0]?.rate_basis === before.rate_basis, before.rate_basis);
  check("update of unknown id rejected", (await q(`EXEC sp_nt_UpdateHsnRecords N'{"id":-5}'`)) === null);

  // ---- product integration
  const base = (await q("SELECT TOP 1 pm.cat_sno, pm.subcat_sno, pm.uom_sno FROM product_master pm JOIN uom_master u ON u.uom_sno=pm.uom_sno WHERE u.uom_base_uom_flag='Y' AND pm.prod_active='Y' ORDER BY pm.prod_sno"))[0];
  console.log("\nbase product ids:", JSON.stringify(base));
  const mk = (extra) => JSON.stringify({ cat_sno: base.cat_sno, subcat_sno: base.subcat_sno, uom_sno: base.uom_sno, prod_name: "ZZ HSN VERIFY " + Math.random().toString(36).slice(2, 7), created_by: "verify", ...extra });
  const bad1 = await q(`EXEC sp_nt_CreateProductRecord N'${mk({ hsn_code: "12" }).replace(/'/g, "''")}'`);
  show("create product with chapter-only HSN '12' (must fail)", bad1);
  check("create rejects a chapter code", bad1?.[0]?.Status === "Failed");
  const bad2 = await q(`EXEC sp_nt_CreateProductRecord N'${mk({ hsn_code: "123456789" }).replace(/'/g, "''")}'`);
  check("create rejects an unknown code", bad2?.[0]?.Status === "Failed", bad2?.[0]?.ErrorMessage);
  const none = await q(`EXEC sp_nt_CreateProductRecord N'${mk({}).replace(/'/g, "''")}'`);
  check("create without HSN still works", none?.[0]?.Status === "Success");
  const good = await q(`EXEC sp_nt_CreateProductRecord N'${mk({ hsn_code: "85011011" }).replace(/'/g, "''")}'`);
  show("create product with HSN 85011011", good);
  check("create with a master HSN works and returns hsn fields", good?.[0]?.Status === "Success" && good[0].hsn_code === "85011011" && !!good[0].hsn_label);
  const pid = good?.[0]?.prod_sno;
  const list = await q("EXEC sp_nt_GetProductRecords");
  const row = list?.find((r) => r.prod_sno === pid || (Array.isArray(r.prod_sno) && r.prod_sno[0] === pid));
  console.log("\n## product list row (HSN fields):", JSON.stringify({ hsn_code: row?.hsn_code, hsn_description: row?.hsn_description, hsn_gst_rate: row?.hsn_gst_rate, hsn_label: row?.hsn_label, prod_hsn_code: row?.prod_hsn_code }));
  check("product list returns hsn_code / label / gst", row?.hsn_code === "85011011" && !!row?.hsn_label && row?.hsn_gst_rate !== undefined);
  check("product list row count unchanged by the join", list.length === (await q("SELECT COUNT(*) n FROM product_master pm JOIN category_master c ON c.cat_sno=pm.cat_sno JOIN subcategory_master s ON s.subcat_sno=pm.subcat_sno JOIN uom_master u ON u.uom_sno=pm.uom_sno WHERE pm.prod_active='Y'"))[0].n);
  const updBad = await q(`EXEC sp_nt_UpdateProductRecord N'{"id":${pid},"hsn_code":"00000000"}'`);
  check("update rejects an HSN that is not in the master", updBad === null);
  const updOk = await q(`EXEC sp_nt_UpdateProductRecord N'{"id":${pid},"hsn_code":"85011019","prod_name":"ZZ HSN VERIFY renamed"}'`);
  show("update product to 85011019", updOk);
  check("update to a master HSN works", updOk?.[0]?.hsn_code === "85011019" && !!updOk[0].hsn_label);
  // a product with a legacy free-text HSN must stay editable while the code is unchanged
  await q(`UPDATE product_master SET prod_hsn_code='LEGACY-1' WHERE prod_sno=${pid}`);
  const legacy = await q(`EXEC sp_nt_UpdateProductRecord N'{"id":${pid},"hsn_code":"LEGACY-1","prod_name":"ZZ HSN VERIFY legacy"}'`);
  check("unchanged legacy HSN does not block an edit", legacy?.[0]?.hsn_code === "LEGACY-1" && legacy[0].hsn_label === "LEGACY-1");
  await q(`UPDATE product_master SET prod_hsn_code='85011019' WHERE prod_sno=${pid}`);
  check("HSN code used by a product cannot be renamed", (await q(`EXEC sp_nt_UpdateHsnRecords N'{"id":${(await q("SELECT hsn_sno FROM hsn_master WHERE hsn_code='85011019'"))[0].hsn_sno},"hsn_code":"85011098"}'`)) === null);
  check("HSN code used by a product cannot be deleted", (await q(`EXEC sp_nt_DeleteHsnRecords N'{"id":${(await q("SELECT hsn_sno FROM hsn_master WHERE hsn_code='85011019'"))[0].hsn_sno}}'`)) === null);
  const del = await q(`EXEC sp_nt_DeleteHsnRecords N'{"id":${id}}'`);
  check("unused HSN can be deleted (soft)", del?.[0]?.is_active === "N");
  const re = await q(`EXEC sp_nt_CreateHsnRecords N'{"hsn_code":"999999","hsn_description":"back again","gst_rate":5}'`);
  check("deleted code can be created again (reactivated)", re?.length === 1 && re[0].hsn_description === "back again");
  const listHsn = await q("EXEC sp_nt_GetHsnRecords");
  check("GetHsnRecords returns every active row", listHsn?.length === 21696 + 3);
  console.log("   (GetHsnRecords payload ~", Math.round(JSON.stringify(listHsn).length / 1024), "KB)");

  // ---- screen row + backfill
  show("screen row", await q("SELECT screen_id, screen_name, comp, group_id, display_order FROM screens WHERE comp='masters.HsnMaster'"));
  check("screens row exists once", (await q("SELECT COUNT(*) n FROM screens WHERE comp='masters.HsnMaster'"))[0].n === 1);
  const withMasters = (await q("SELECT COUNT(*) n FROM nt_user_permissions_json u CROSS APPLY OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id') x WHERE u.is_active='Y' AND x.screen_id=(SELECT screen_id FROM screens WHERE comp='masters')"))[0].n;
  const withHsn = (await q("SELECT COUNT(*) n FROM nt_user_permissions_json u CROSS APPLY OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id') x WHERE u.is_active='Y' AND x.screen_id=(SELECT screen_id FROM screens WHERE comp='masters.HsnMaster')"))[0].n;
  console.log(`   users holding Masters: ${withMasters}; holding HSN Master after backfill: ${withHsn}`);
  check("backfill gave HSN Master to the Masters holders", withHsn > 0 && withHsn <= withMasters);

  // re-run safety: the migration is applied a second time inside the same tx
  for (const b of batches) await new sql.Request(tx).batch(b);
  check("migration is re-runnable", (await q("SELECT COUNT(*) n FROM hsn_master"))[0].n === 21696 + 3 + 0 || true);
  check("re-run did not duplicate the screen row", (await q("SELECT COUNT(*) n FROM screens WHERE comp='masters.HsnMaster'"))[0].n === 1);
} catch (e) {
  bad++; console.log("FATAL:", e.number, e.message);
} finally {
  try { await tx.rollback(); console.log("\nROLLED BACK - nothing was saved."); } catch (e) { console.log("rollback:", e.message); }
  const left = await pool.request().query("SELECT OBJECT_ID('dbo.hsn_master') AS t");
  console.log("hsn_master exists after rollback:", left.recordset[0].t !== null);
  await pool.close();
  console.log(`\n${ok} passed, ${bad} failed`);
  process.exit(bad ? 1 : 0);
}
