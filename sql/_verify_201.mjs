// Applies sql/201 inside ONE transaction that is ALWAYS rolled back, then checks sp_nt_GetBillStatusReport on real Dev data.
//   node sql/_verify_201.mjs      (run from the backend-stpl directory)
import fs from "node:fs/promises";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
if (process.env.DATABASE !== "Non_trade_Dev") { console.error("Refusing: not Non_trade_Dev"); process.exit(1); }
const pool = await new sql.ConnectionPool({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true }, requestTimeout: 120000, pool: { max: 1, min: 0 } }).connect();
const up = (await fs.readFile(new URL("./201_bill_status_report.sql", import.meta.url), "utf8"))
  .split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter(Boolean);

let failures = 0;
const check = (label, ok, extra = "") => { console.log(`${ok ? "PASS" : "FAIL"}  ${label}${extra ? "  " + extra : ""}`); if (!ok) failures++; };

const tx = new sql.Transaction(pool); await tx.begin();
try {
  const R = () => new sql.Request(tx);
  const q = async (t) => (await R().query(t)).recordset;
  for (const b of up) await R().batch(b);
  const call = async (ecno, stage, hierarchy) => {
    const rq = R();
    rq.input("Ecno", sql.VarChar(50), ecno); rq.input("Stage", sql.VarChar(10), stage);
    rq.input("HierarchyJson", sql.NVarChar(sql.MAX), hierarchy === null ? null : JSON.stringify(hierarchy));
    const rs = (await rq.execute("sp_nt_GetBillStatusReport")).recordsets;
    return { allowed: !!rs[0][0].allowed, rows: rs[1] ?? [] };
  };
  const all = (await q("SELECT com_sno FROM dbo.company_master")).map((c) => ({ com_sno: c.com_sno }));
  const mine = (await R().execute("sp_nt_GetUserHierarchy").catch(() => null)) && null;
  const h = R(); h.input("Ecno", sql.VarChar(50), "KTM1148");
  const own = (await h.execute("sp_nt_GetUserHierarchy")).recordset;
  console.log("KTM1148 access rows:", own.length, mine ?? "");

  const denied = await call("NOSUCHUSER", "PR", all);
  check("no screen grant -> not allowed, no rows", !denied.allowed && denied.rows.length === 0);

  const expect = {
    PR: (await q("SELECT COUNT(*) n FROM dbo.pr_basic_info WHERE is_active='Y' AND com_sno IS NOT NULL"))[0].n,
    "Purchase Order": (await q("SELECT COUNT(*) n FROM dbo.po_request_info WHERE is_active='Y' AND com_sno IS NOT NULL"))[0].n,
    GRN: (await q("SELECT COUNT(*) n FROM dbo.grn_basic_info WHERE is_active='Y' AND com_sno IS NOT NULL"))[0].n,
    Payment: (await q("SELECT COUNT(*) n FROM dbo.payment_info WHERE is_active='Y' AND com_sno IS NOT NULL"))[0].n,
  };
  for (const stage of ["PR", "PO", "GRN", "PAY", "REC", "STAT"]) {
    const { allowed, rows } = await call("KTM1148", stage, all);
    check(`${stage}: allowed and returns rows`, allowed && rows.length > 0, `rows=${rows.length}`);
    check(`${stage}: row_key unique`, new Set(rows.map((r) => r.row_key)).size === rows.length);
    const tally = {};
    for (const r of rows) { const k = `${r.doc_type} | ${r.status_group} | ${r.current_status}`; tally[k] = (tally[k] ?? 0) + 1; }
    console.table(tally);
    check(`${stage}: every pending row says why`, rows.filter((r) => r.status_group === "Pending" && !r.pending_reason).length === 0);
    const noOne = rows.filter((r) => r.status_group === "Pending" && !r.pending_name && !r.pending_login);
    check(`${stage}: every pending row says who`, noOne.length === 0, noOne.map((r) => r.doc_no).join(","));
    const rejected = rows.filter((r) => r.status_group === "Rejected");
    console.log(`${stage} rejected sample:`, rejected.slice(0, 2).map((r) => [r.doc_no, r.rejected_by_name, r.reject_reason]));
    console.log(`${stage} pending sample:`, rows.filter((r) => r.pending_login).slice(0, 2).map((r) => [r.doc_no, r.pending_login, r.pending_name, r.pending_reason, r.pending_days]));
    const count = (t) => rows.filter((r) => r.doc_type === t || (t === "Payment" && r.doc_type === "Advance Payment")).length;
    if (stage === "PR") check("PR count matches table", rows.length === expect.PR, `${rows.length}/${expect.PR}`);
    if (stage === "PO") check("PO count matches table", count("Purchase Order") === expect["Purchase Order"], `${count("Purchase Order")}/${expect["Purchase Order"]}`);
    if (stage === "GRN") check("GRN count matches table", count("GRN") === expect.GRN, `${count("GRN")}/${expect.GRN}`);
    if (stage === "PAY") check("Payment count matches table", count("Payment") === expect.Payment, `${count("Payment")}/${expect.Payment}`);

    check(`${stage}: NULL access returns nothing`, (await call("KTM1148", stage, null)).rows.length === 0);
    check(`${stage}: empty access returns nothing`, (await call("KTM1148", stage, [])).rows.length === 0);
    const scoped = (await call("KTM1148", stage, own)).rows;
    check(`${stage}: own access is a subset`, scoped.length <= rows.length, `own=${scoped.length}`);
  }
  const depts = await q("SELECT TOP 1 com_sno, div_sno, brn_sno, dept_sno, COUNT(*) n FROM dbo.pr_basic_info WHERE is_active='Y' GROUP BY com_sno, div_sno, brn_sno, dept_sno ORDER BY COUNT(*) DESC");
  const one = (await call("KTM1148", "PR", [depts[0]])).rows;
  check("department-level access returns just that department's PRs", one.length === depts[0].n, `${one.length}/${depts[0].n}`);
} catch (e) {
  failures++; console.error("ERROR", e.message, e.lineNumber ?? "", e.procName ?? "");
} finally {
  await tx.rollback().catch(() => {});
  await pool.close();
  console.log(failures ? `${failures} FAILED` : "ALL PASS", "(rolled back, nothing changed)");
  process.exit(failures ? 1 : 0);
}
