// Applies sql/163_screen_menu_order.sql.
//   node sql/_apply_163.mjs <Database>            -> DRY RUN (everything in a transaction that is rolled back)
//   node sql/_apply_163.mjs <Database> --commit   -> writes the ROLLBACK script, then really applies it
import sql from "mssql";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });

const db = process.argv[2];
const commit = process.argv.includes("--commit");
if (!db) { console.error("usage: node sql/_apply_163.mjs <Database> [--commit]"); process.exit(2); }

const here = path.dirname(fileURLToPath(import.meta.url));
const body = fs.readFileSync(path.join(here, "163_screen_menu_order.sql"), "utf8");
const pool = await new sql.ConnectionPool({
  user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD,
  server: process.env.SERVER, database: db,
  port: parseInt(process.env.DB_PORT) || 1433,
  options: { trustServerCertificate: true }, connectionTimeout: 15000, requestTimeout: 60000,
}).connect();
const q = async (t) => (await pool.request().query(t)).recordset;

console.log("TARGET DATABASE:", (await q("SELECT DB_NAME() d"))[0].d, "| mode:", commit ? "COMMIT" : "DRY RUN (rolled back)");

// The sidebar for a user who has every screen, exactly as the proc + SideBar.tsx build it.
const SIDEBAR = `SELECT s.screen_id, s.screen_name, s.display_order, s.group_id, g.group_name
  FROM dbo.screens s INNER JOIN dbo.screen_group g ON g.group_id = s.group_id
  WHERE s.is_active = 'Y' AND s.comp IS NOT NULL AND s.comp NOT LIKE 'masters.%'
  ORDER BY s.display_order ASC, s.screen_id ASC`;

function renderSidebar(rows) {
  const groups = [], idx = new Map();
  for (const r of rows) {
    if (!idx.has(r.group_id)) { idx.set(r.group_id, groups.length); groups.push({ name: r.group_name.trim(), items: [] }); }
    groups[idx.get(r.group_id)].items.push(`${r.screen_name.trim()} [${r.screen_id}/${r.display_order}]`);
  }
  groups.forEach((g, i) => console.log(`${String(i + 1).padStart(2)}. ${g.name}\n      ${g.items.join("\n      ")}`));
  const orders = rows.map(r => r.display_order);
  const dup = orders.filter((o, i) => orders.indexOf(o) !== i);
  console.log(dup.length ? `!! TIED display_order values: ${[...new Set(dup)].join(",")}` : `display_order unique across ${rows.length} menu screens: OK`);
  const split = [...idx.keys()].length !== new Set(rows.map(r => r.group_id)).size;
  // a group is "contiguous" if its items are adjacent in the sorted order
  let broken = [];
  for (const g of idx.keys()) {
    const pos = rows.map((r, i) => r.group_id === g ? i : -1).filter(i => i >= 0);
    if (pos[pos.length - 1] - pos[0] + 1 !== pos.length) broken.push(rows[pos[0]].group_name.trim());
  }
  console.log(broken.length ? `note: groups interleaved by display_order (sidebar pulls them together): ${broken.join(", ")}` : "every group is contiguous: OK");
}

// ---- before snapshot ---------------------------------------------------------
const planIds = [...body.matchAll(/^\s*\((\d+),\s*\d+,\s*(?:NULL|@\w+)\)/gm)].map(m => +m[1]);
console.log("plan screens parsed from the .sql:", planIds.length);
const before = await q(`SELECT screen_id, screen_name, display_order, group_id, is_active FROM dbo.screens WHERE screen_id IN (${planIds.join(",")}) ORDER BY screen_id`);
const missing = planIds.filter(id => !before.some(b => b.screen_id === id));
console.log("plan screens missing from this DB:", missing.length ? missing.join(",") : "none");
const beforeAll = await q(`SELECT screen_id, display_order, group_id FROM dbo.screens ORDER BY screen_id`);
const hadAgreements = (await q(`SELECT 1 x FROM dbo.screen_group WHERE group_name = N'Service Agreements'`)).length > 0;
const hadAsset = (await q(`SELECT 1 x FROM dbo.screen_group WHERE group_name = N'Asset'`)).length > 0;
console.log("\n--- BEFORE: sidebar for an all-access user ---");
renderSidebar(await q(SIDEBAR));

if (!commit) {
  const res = await pool.request().batch(`BEGIN TRANSACTION;\n${body}\n${SIDEBAR};\nSELECT @@TRANCOUNT tc;\nROLLBACK TRANSACTION;`);
  const rs = res.recordsets;
  console.log("\n--- AFTER (dry run, then rolled back) ---");
  renderSidebar(rs[rs.length - 2]);
  console.log("trancount inside dry run:", rs[rs.length - 1][0].tc);
  console.log("trancount now:", (await q("SELECT @@TRANCOUNT tc"))[0].tc);
  const still = await q(`SELECT COUNT(*) n FROM dbo.screen_group WHERE group_name IN (N'Service Agreements', N'Asset')`);
  console.log("new groups persisted after rollback (expected", (hadAgreements ? 1 : 0) + (hadAsset ? 1 : 0), "):", still[0].n);
  await pool.close();
  process.exit(0);
}

// ---- commit path: rollback script first ---------------------------------------
const q1 = (v) => (v === null || v === undefined ? "NULL" : String(v));
let rb = `-- ROLLBACK for sql/163_screen_menu_order.sql, generated ${new Date().toISOString()} against [${db}].\n`;
rb += `-- Restores display_order + group_id of EVERY screens row to what it was just before the change,\n`;
rb += `-- and soft-deactivates the groups this run created (nothing references them after the restore).\n`;
rb += `SET NOCOUNT ON;\nBEGIN TRANSACTION;\n`;
for (const r of beforeAll) rb += `UPDATE dbo.screens SET display_order = ${q1(r.display_order)}, group_id = ${q1(r.group_id)} WHERE screen_id = ${r.screen_id};\n`;
if (!hadAgreements) rb += `UPDATE dbo.screen_group SET is_active = 'N' WHERE group_name = N'Service Agreements';\n`;
if (!hadAsset) rb += `UPDATE dbo.screen_group SET is_active = 'N' WHERE group_name = N'Asset';\n`;
rb += `COMMIT TRANSACTION;\n`;
const rbPath = path.join(here, "backups", "screen_order_2026-11-12_ROLLBACK.sql");
fs.writeFileSync(rbPath, rb);
console.log("\nrollback script written:", rbPath, `(${beforeAll.length} rows)`);

await pool.request().batch(body);
console.log("\n--- AFTER (committed) ---");
renderSidebar(await q(SIDEBAR));
console.log("trancount:", (await q("SELECT @@TRANCOUNT tc"))[0].tc);
await pool.close();
