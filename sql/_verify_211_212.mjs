// Dry-runs 211, 212 and grn-service 211 on Dev inside transactions that are ALWAYS rolled back.
import fs from "node:fs"; import sql from "mssql"; import bcrypt from "bcryptjs"; import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
if (process.env.DATABASE !== "Non_trade_Dev") throw new Error("Dev only, .env says " + process.env.DATABASE);
const pool = await new sql.ConnectionPool({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER,
  database: process.env.DATABASE, port: parseInt(process.env.DB_PORT) || 1433, requestTimeout: 30000, options: { trustServerCertificate: true } }).connect();
const inTx = async (file, fn) => {
  const tx = new sql.Transaction(pool); await tx.begin(); tx.on("error", () => {});
  const q = async (t) => (await new sql.Request(tx).query(t)).recordset;
  const j = async (p, o) => (await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(o)).execute(p)).recordset;
  try {
    await q("SET LOCK_TIMEOUT 5000");
    for (const b of fs.readFileSync(file, "utf8").split(/^\s*GO\s*$/im)) if (b.replace(/--.*$/gm, "").trim()) await new sql.Request(tx).batch(b);
    await fn({ q, j, tx });
  } catch (e) { console.log("  FAIL", e.message); process.exitCode = 1; } finally { try { await tx.rollback(); } catch {} }
};
const ok = (n, c, x = "") => { console.log(c ? "  ok  " : "  FAIL", n, x); if (!c) process.exitCode = 1; };
const hash = await bcrypt.hash("Test-pass-1", 10);
console.log("211 login");
await inTx("sql/211_login_security.sql", async ({ q, j }) => {
  const cols = Object.keys((await j("sp_nt_GetLoginAccount", { ecno: "KTM1148" }))[0]);
  ok("account found with password and state", cols.includes("sign_up_pass") && cols.includes("is_active") && cols.includes("com_sno"));
  ok("unknown id gives no row", (await j("sp_nt_GetLoginAccount", { ecno: "ZZ_NOUSER" })).length === 0);
  await j("sp_nt_SetSignUpPasswordHash", { ecno: "KTM1148", password_hash: hash });
  ok("hash kept whole", (await j("sp_nt_GetLoginAccount", { ecno: "KTM1148" }))[0].sign_up_pass === hash);
  const [emp] = await q("SELECT TOP 1 v.ecno FROM vw_verified_employees v WHERE LEN(v.ecno)<=10 AND NOT EXISTS (SELECT 1 FROM nt_sign_up s WHERE s.ecno=v.ecno COLLATE DATABASE_DEFAULT)");
  await j("sp_nt_CreateSignUpAccount", { ecno: emp.ecno, sign_up_cug: "9999999999", password_hash: hash });
  const [n] = await q(`SELECT nt_sign_up_sno, is_active FROM nt_sign_up WHERE ecno='${emp.ecno}'`);
  ok("new account waits", n.is_active === "P");
  await j("sp_nt_ApproveSignUp", { user_id: n.nt_sign_up_sno });
  ok("approval activates it", (await j("sp_nt_GetLoginAccount", { ecno: emp.ecno }))[0].is_active === "Y");
});
for (const [n, body, re] of [["not an employee refused", { ecno: "ZZ_NOUSER", password_hash: hash }, /current employee/], ["second account refused", { ecno: "KTM1148", password_hash: hash }, /already exists/], ["plain password refused", { ecno: "KTM1148", password_hash: "123456" }, /password hash/]])
  await inTx("sql/211_login_security.sql", async ({ j }) => { let m = ""; try { await j("sp_nt_CreateSignUpAccount", body); } catch (e) { m = e.message; } ok(n, re.test(m), m); });
console.log("212 confirmation");
await inTx("sql/212_po_confirmation_and_split_groups.sql", async ({ q, j, tx }) => {
  const get = async (no) => (await new sql.Request(tx).input("pr_basic_sno", sql.Int, 39).input("pr_no", sql.VarChar(40), no).execute("sp_nt_GetPOConfirmation")).recordset;
  const body = { pr_basic_sno: 39, pr_no: "PR26270026", required_date: "2026-12-31T00:00:00.000Z", billing_com_sno: "1", items: [{ pr_item_sno: 5, qty: 2 }], confirmed_by: "TEST" };
  ok("nothing at first", (await get("PR26270026")).length === 0);
  await j("sp_nt_SavePOConfirmation", body); await j("sp_nt_SavePOConfirmation", { ...body, billing_com_sno: 3 });
  const r = await get("PR26270026");
  ok("saved once, last save wins", r.length === 1 && r[0].billing_com_sno === 3 && r[0].required_date === "2026-12-31" && JSON.parse(r[0].confirmation_items)[0].qty === 2);
  ok("another split part is separate", (await get("PR26270026/1")).length === 0);
  const [s] = await q("SELECT TOP 1 pr_basic_sno, COUNT(DISTINCT [group]) n FROM pr_item_details WHERE [group] IS NOT NULL AND is_active='Y' GROUP BY pr_basic_sno");
  if (s) ok("split groups", (await new sql.Request(tx).input("pr_basic_sno", sql.Int, s.pr_basic_sno).execute("sp_nt_GetSplitGroups")).recordset.length === s.n);
  else console.log("  --   no split PR on Dev to check against");
});
console.log("grn 211 cost");
const zero = "SELECT COUNT(*) n, SUM(CASE WHEN ISNULL(cost_price,0)=0 THEN 1 ELSE 0 END) z FROM nt_inventory_items WHERE current_stock>0";
console.log("  before", (await pool.request().query(zero)).recordset[0]);
await inTx("../grn-service/sql/211_backfill_batch_cost.sql", async ({ q }) => {
  console.log("  after ", (await q(zero))[0]);
  console.log("  left at 0:", (await q("SELECT i.item_sno,i.item_name,(SELECT COUNT(*) FROM nt_stock_batches b WHERE b.item_sno=i.item_sno) receipts FROM nt_inventory_items i WHERE i.current_stock>0 AND ISNULL(i.cost_price,0)=0")).map((r) => `${r.item_sno}:${r.receipts}`).join(" "));
});
console.log("left nothing behind:", (await pool.request().query("SELECT OBJECT_ID('dbo.nt_po_confirmation') t, OBJECT_ID('dbo.sp_nt_GetLoginAccount') p, COL_LENGTH('dbo.nt_sign_up','sign_up_pass') len")).recordset[0]);
await pool.close();
