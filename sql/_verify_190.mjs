// Applies sql/190 (the PDF Extraction screen + KTM1148's access) inside ONE transaction that is ALWAYS rolled back, and checks:
//  - the screen row (comp / icon / group / order), that Role Permissions lists it, and that the sidebar procedure hands it to KTM1148 with View,
//  - nobody else gets it, and nothing else about KTM1148's access changes,
//  - 190 is re-runnable (no duplicate row, no duplicate grant), and fails loudly when the person to grant has no permissions row,
//  - the rollback script retires the screen and takes it out of every user's access, leaving everything else as it was.
//   node sql/_verify_190.mjs      (run from the backend-stpl directory)
import fs from "node:fs/promises";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
if (process.env.DATABASE !== "Non_trade_Dev") { console.error("Refusing: not Non_trade_Dev"); process.exit(1); }
console.log("DATABASE =", process.env.DATABASE);
const pool = await new sql.ConnectionPool({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true }, requestTimeout: 120000, pool: { max: 1, min: 0 } }).connect();
const split = (s) => s.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));
const up = split(await fs.readFile(new URL("./190_pdf_extraction_screen.sql", import.meta.url), "utf8"));
const down = split(await fs.readFile(new URL("./backups/pdf_extraction_screen_2026-12-07_ROLLBACK.sql", import.meta.url), "utf8"));

let failures = 0;
const check = (label, ok, extra = "") => { console.log(`${ok ? "PASS" : "FAIL"}  ${label}${extra ? "  " + extra : ""}`); if (!ok) failures++; };

const tx = new sql.Transaction(pool); await tx.begin();
try {
  const R = () => new sql.Request(tx);
  const q = async (t) => (await R().query(t)).recordset;
  const apply = async (batches) => { for (const b of batches) await R().batch(b); };

  const screenRows = () => q("SELECT screen_id, screen_name, screen_code, comp, comp_img, group_id, display_order, is_active, staff_only FROM dbo.screens WHERE comp = 'PdfExtractionPage'");
  const perms = async () => Object.fromEntries((await q("SELECT ecno, RTRIM(CAST(screens_json AS NVARCHAR(MAX))) AS j FROM dbo.nt_user_permissions_json WHERE is_active = 'Y' AND ecno IS NOT NULL")).map((r) => [r.ecno + "", r.j]));
  const entries = (j) => (j ? JSON.parse(j) : []);
  const sidebar = async (ecno) => (await R().input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify({ ecno })).execute("sp_nt_GetUserScreensAndPermissionsJson")).recordset;

  // ---- before
  check("pre-190: no PDF Extraction screen row", (await screenRows()).length === 0);
  const before = await perms();
  check("KTM1148 has an active permissions row", before.KTM1148 != null);
  const ktmBefore = entries(before.KTM1148);

  // ---- apply
  await apply(up);
  const rows = await screenRows();
  check("190 applied: exactly one screen row", rows.length === 1);
  const s = rows[0] ?? {};
  check("row: name / code / comp", s.screen_name === "PDF Extraction" && s.screen_code === "PDFEXT" && s.comp === "PdfExtractionPage", JSON.stringify(s));
  check("row: icon is ScanText (a lucide-react icon the sidebar can resolve)", s.comp_img === "ScanText");
  check("row: active, for everyone (staff_only N), in group 11 after Journals", s.is_active === "Y" && s.staff_only === "N" && s.group_id === 11 && s.display_order === 8);
  const journals = (await q("SELECT display_order FROM dbo.screens WHERE comp = 'JournalsPage'"))[0];
  check("it sorts after Journals (display_order)", journals && s.display_order > journals.display_order);
  const lowest = (await q("SELECT MIN(display_order) AS m FROM dbo.screens WHERE group_id = 11 AND is_active = 'Y' AND comp <> 'PdfExtractionPage'"))[0].m;
  check("the group's place in the menu is unchanged (the new screen is not its lowest display_order)", lowest < s.display_order, `lowest=${lowest}`);

  const matrix = (await R().execute("sp_get_screen_groups_with_screens")).recordset;
  check("Role Permissions lists it (sp_get_screen_groups_with_screens)", matrix.some((m) => m.screen_id === s.screen_id && m.group_id === 11 && m.screen_name === "PDF Extraction"));

  const after = await perms();
  const ktmAfter = entries(after.KTM1148);
  const mine = ktmAfter.filter((e) => e.screen_id === s.screen_id);
  check("KTM1148 got exactly one entry for it, with View (2) only", mine.length === 1 && JSON.stringify(mine[0].permissions) === "[2]", JSON.stringify(mine));
  check("KTM1148's other access is untouched", JSON.stringify(ktmAfter.filter((e) => e.screen_id !== s.screen_id)) === JSON.stringify(ktmBefore));
  const others = Object.keys(before).filter((k) => k !== "KTM1148");
  check(`nobody else changed (${others.length} other users)`, others.every((k) => after[k] === before[k]));

  const side = await sidebar("KTM1148");
  const sideRows = side.filter((r) => (r.comp ?? r.screen_comp) === "PdfExtractionPage");
  console.log("    sidebar columns:", Object.keys(side[0] ?? {}).join(", "));
  // The procedure answers once per organisation (company / division / branch) the person covers, so several rows are expected —
  // every one of them must be this screen with View and nothing else (the frontend de-duplicates them into one menu item).
  check(`sidebar procedure returns the screen for KTM1148 with View only (${sideRows.length} rows, one per organisation scope)`,
    sideRows.length >= 1 && sideRows.every((r) => Number(r.permission_id) === 2 && r.permission_name === "View" && r.screen_id === s.screen_id));
  check("sidebar procedure gives its icon, group and name", sideRows.length >= 1
    && sideRows.every((r) => r.comp_img === "ScanText" && Number(r.group_id) === 11 && r.group_name === "Accounts and Payment" && r.screen_name === "PDF Extraction"));
  const other = others.find((k) => before[k] && entries(before[k]).length);
  if (other) check(`another user (${other}) does not see it in the sidebar`, !(await sidebar(other)).some((r) => (r.comp ?? r.screen_comp) === "PdfExtractionPage"));

  // ---- re-run: idempotent
  await apply(up);
  check("re-run: still one screen row", (await screenRows()).length === 1);
  const again = entries((await perms()).KTM1148).filter((e) => e.screen_id === s.screen_id);
  check("re-run: still one grant (ALREADY_GRANTED, no duplicate)", again.length === 1);

  // ---- a person with no permissions row: loud failure, not a silent skip
  await R().query("UPDATE dbo.nt_user_permissions_json SET is_active = 'N' WHERE ecno = 'KTM1148'");
  let failed = null;
  try { await apply(up); } catch (e) { failed = e; }
  check("no active permissions row for KTM1148 -> 190 throws 51902", failed && /51902|no active nt_user_permissions_json row/i.test(String(failed.message)), failed ? failed.message : "no error");
  await R().query("UPDATE dbo.nt_user_permissions_json SET is_active = 'Y' WHERE ecno = 'KTM1148'");

  // ---- rollback script
  await apply(down);
  const gone = await screenRows();
  check("rollback: screen retired (is_active N), row kept", gone.length === 1 && gone[0].is_active === "N");
  const rolled = await perms();
  check("rollback: removed from KTM1148's access, the rest as it was", JSON.stringify(entries(rolled.KTM1148)) === JSON.stringify(ktmBefore));
  check("rollback: every other user untouched", others.every((k) => rolled[k] === before[k]));
  check("rollback: gone from Role Permissions", !(await R().execute("sp_get_screen_groups_with_screens")).recordset.some((m) => m.screen_id === s.screen_id));
  check("rollback: gone from the sidebar", !(await sidebar("KTM1148")).some((r) => (r.comp ?? r.screen_comp) === "PdfExtractionPage"));

  // ---- 190 after a rollback brings it back
  await apply(up);
  check("190 after a rollback re-activates it with the grant", (await screenRows())[0]?.is_active === "Y"
    && entries((await perms()).KTM1148).filter((e) => e.screen_id === s.screen_id).length === 1);
} finally {
  await tx.rollback();
  const left = (await pool.request().query("SELECT COUNT(*) AS n FROM dbo.screens WHERE comp = 'PdfExtractionPage'")).recordset[0].n;
  console.log(`rolled back: ${left} PdfExtractionPage rows left in the database (expect 0 before 190 is applied for real)`);
  await pool.close();
}
console.log(failures ? `\n${failures} FAILED` : "\nALL PASSED");
process.exit(failures ? 1 : 0);
