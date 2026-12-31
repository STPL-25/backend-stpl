// Dry run of 217_user_official_mail.sql in ONE transaction that is always rolled back.
import fs from "node:fs/promises";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
const pool = await new sql.ConnectionPool({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE, port: +(process.env.DB_PORT || 1433),
  options: { trustServerCertificate: true }, connectionTimeout: 30000, requestTimeout: 60000 }).connect();
console.log("db:", process.env.DATABASE);
const tx = new sql.Transaction(pool); await tx.begin();
const run = (s) => new sql.Request(tx).batch(s);
const call = async (proc, obj) => (await new sql.Request(tx).input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(obj)).execute(proc)).recordset;
try {
  const file = await fs.readFile(new URL("./217_user_official_mail.sql", import.meta.url), "utf8");
  for (const b of file.split(/^\s*GO\s*$/im).map((x) => x.trim()).filter(Boolean)) await run(b);
  const ecno = (await run("SELECT TOP 1 ecno FROM dbo.nt_sign_up WHERE is_active='Y'")).recordset[0].ecno;
  console.log("set:", (await call("sp_nt_SetUserOfficialMail", { ecno, official_mail: " a@x.test " }))[0]);
  console.log("listed:", (await new sql.Request(tx).execute("sp_nt_GetUserOfficialMails")).recordset.find((r) => r.ecno === ecno));
  console.log("cleared:", (await call("sp_nt_SetUserOfficialMail", { ecno, official_mail: "" }))[0]);
  try { await call("sp_nt_SetUserOfficialMail", { ecno: "NOPE", official_mail: "a@x.test" }); console.log("FAIL"); } catch (e) { console.log("unknown user ->", e.number); }
} finally {
  await tx.rollback().catch(() => {});
  console.log("after ROLLBACK proc:", (await pool.request().query("SELECT OBJECT_ID('dbo.sp_nt_SetUserOfficialMail') id")).recordset[0]);
  await pool.close();
}
