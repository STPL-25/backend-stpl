// Applies 199 in ONE transaction, verifies, then MODE=dry (default) ROLLBACK or MODE=commit COMMIT.
// Run from backend-stpl:  DATABASE=Non_trade_Dev MODE=dry node sql/_apply_199.mjs
import fs from "node:fs/promises"; import path from "node:path"; import { fileURLToPath } from "node:url";
import sql from "mssql"; import { configDotenv } from "dotenv"; configDotenv({ quiet: true });
const MODE = process.env.MODE === "commit" ? "commit" : "dry";
const here = path.dirname(fileURLToPath(import.meta.url));
const pool = await new sql.ConnectionPool({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER,
  database: process.env.DATABASE, port: 1433, options: { trustServerCertificate: true }, connectionTimeout: 30000, requestTimeout: 120000 }).connect();
console.log("Database:", process.env.DATABASE, "| mode:", MODE);
const tx = new sql.Transaction(pool); await tx.begin();
const batches = (await fs.readFile(path.join(here, "199_service_sno_on_rfq_and_quotation_items.sql"), "utf8")).split(/^\s*GO\s*$/gim).map(s => s.trim()).filter(s => s && !s.split("\n").every(l => !l.trim() || l.trim().startsWith("--")));
let bad = 0;
try {
  for (const b of batches) await new sql.Request(tx).batch(b);
  const q = async (t) => (await new sql.Request(tx).query(t)).recordset;
  for (const t of ["rfq_item", "rfq_response_item", "supplier_quotation_items"]) {
    const r = (await q(`select count(*) n, sum(case when prod_sno is null then 1 else 0 end) nullprod, sum(case when prod_sno is null and service_sno is null then 1 else 0 end) unmapped, sum(case when prod_sno is not null and service_sno is not null then 1 else 0 end) both_set from ${t}`))[0];
    const ok = r.unmapped === 0 && r.both_set === 0; if (!ok) bad++; console.log(ok ? "PASS" : "FAIL", t, JSON.stringify(r));
  }
  const tr = await q(`select name from sys.triggers where name like 'trg[_]%service[_]sno'`); console.log("triggers:", tr.map(x => x.name).join(", "));
  if (tr.length !== 3) bad++;
  // trigger proof: insert a copy of a service-bearing quotation item with service_sno NULL, then roll back to savepoint
  await new sql.Request(tx).query("SAVE TRANSACTION sp_trg");
  const src = await q(`select top 1 sq_item_sno from supplier_quotation_items where service_sno is not null`);
  if (src.length) {
    const cols = (await q(`select string_agg(quotename(name),',') c from sys.columns where object_id=object_id('supplier_quotation_items') and is_identity=0 and name<>'service_sno' and is_computed=0 and system_type_id<>189`))[0].c;
    await new sql.Request(tx).query(`insert into supplier_quotation_items (${cols}) select ${cols} from supplier_quotation_items where sq_item_sno=${src[0].sq_item_sno}`);
    const n = (await q(`select top 1 service_sno, prod_sno from supplier_quotation_items order by sq_item_sno desc`))[0];
    const ok = n.service_sno != null; if (!ok) bad++; console.log(ok ? "PASS" : "FAIL", "trigger fills new row", JSON.stringify(n));
  } else console.log("SKIP trigger proof (no service quotation item)");
  await new sql.Request(tx).query("ROLLBACK TRANSACTION sp_trg");
  if (MODE === "commit" && bad === 0) { await tx.commit(); console.log("COMMITTED"); } else { await tx.rollback(); console.log(bad ? "FAILED - rolled back" : "DRY RUN OK - rolled back"); }
} catch (e) { console.error("ERROR", e.message); await tx.rollback().catch(() => {}); process.exitCode = 1; }
await pool.close();
