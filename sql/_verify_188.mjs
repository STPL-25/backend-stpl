// Applies sql/188 inside ONE transaction that is ALWAYS rolled back, then checks sp_nt_GetOrgPRTracking's access scoping against the
// real Dev data with an independent JS calculation. Also applies the ROLLBACK script in the same tx and checks it restores the old shape.
//   node sql/_verify_188.mjs      (run from the backend-stpl directory)
import fs from "node:fs/promises";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
if (process.env.DATABASE !== "Non_trade_Dev") { console.error("Refusing: not Non_trade_Dev"); process.exit(1); }
console.log("DATABASE =", process.env.DATABASE);
const pool = await new sql.ConnectionPool({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true }, requestTimeout: 120000, pool: { max: 1, min: 0 } }).connect();
const split = (s) => s.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));
const up = split(await fs.readFile(new URL("./188_pr_tracking_org_scope.sql", import.meta.url), "utf8"));
const down = split(await fs.readFile(new URL("./backups/pr_tracking_org_scope_2026-12-07_ROLLBACK.sql", import.meta.url), "utf8"));

let failures = 0;
const check = (label, ok, extra = "") => { console.log(`${ok ? "PASS" : "FAIL"}  ${label}${extra ? "  " + extra : ""}`); if (!ok) failures++; };

const tx = new sql.Transaction(pool); await tx.begin();
try {
  const R = () => new sql.Request(tx);
  const q = async (t) => (await R().query(t)).recordset;
  const call = async ({ com, div = null, brn = null, dept = null }, hierarchy /* undefined = omit param (legacy call) */) => {
    const rq = R();
    rq.input("com_sno", sql.Int, com); rq.input("div_sno", sql.Int, div); rq.input("brn_sno", sql.Int, brn); rq.input("dept_sno", sql.Int, dept);
    if (hierarchy !== undefined) rq.input("HierarchyJson", sql.NVarChar(sql.MAX), hierarchy === null ? null : JSON.stringify(hierarchy));
    return (await rq.execute("sp_nt_GetOrgPRTracking")).recordset;
  };
  const prNos = (rows) => rows.map((r) => r.pr_no).sort();
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

  // org of every PR, for the independent expectation
  const orgOf = new Map((await q("SELECT pr_no, com_sno, div_sno, brn_sno, dept_sno FROM dbo.pr_basic_info")).map((r) => [r.pr_no, r]));
  const covers = (h, o) => o && h.com_sno != null && +h.com_sno === o.com_sno
    && (h.div_sno == null || +h.div_sno === o.div_sno) && (h.brn_sno == null || +h.brn_sno === o.brn_sno) && (h.dept_sno == null || +h.dept_sno === o.dept_sno);
  const expected = (baseNos, hier) => baseNos.filter((n) => hier.some((h) => covers(h, orgOf.get(n))));

  // 1. BEFORE 188: legacy behaviour of the live procedure, per company that has PRs
  const companies = (await q("SELECT DISTINCT com_sno FROM dbo.pr_basic_info WHERE com_sno IS NOT NULL")).map((r) => r.com_sno);
  const before = {};
  for (const c of companies) before[c] = prNos(await call({ com: c }));
  console.log("legacy (live, pre-188) visible PRs per company:", JSON.stringify(Object.fromEntries(companies.map((c) => [c, before[c].length]))));
  const p0 = (await q("SELECT COUNT(*) n FROM sys.parameters WHERE object_id = OBJECT_ID('dbo.sp_nt_GetOrgPRTracking') AND name = '@HierarchyJson'"))[0].n;
  check("pre-188: procedure has no @HierarchyJson (confirms the gap)", p0 === 0);

  // apply 188
  for (const b of up) await R().batch(b);
  const p1 = (await q("SELECT COUNT(*) n FROM sys.parameters WHERE object_id = OBJECT_ID('dbo.sp_nt_GetOrgPRTracking') AND name = '@HierarchyJson'"))[0].n;
  check("188 applied: @HierarchyJson parameter exists", p1 === 1);

  // companies with data in the Org view, for picking test scopes
  const big = companies.filter((c) => before[c].length > 0);
  check("test data: at least two companies have visible PRs", big.length >= 2, `companies=${big.join(",")}`);
  const [cA, cB] = big;

  // 2. unchanged for old callers / internal NULL
  for (const c of companies) {
    check(`legacy call without the parameter == old result (com ${c})`, same(prNos(await call({ com: c })), before[c]));
    check(`NULL hierarchy == old result (com ${c})`, same(prNos(await call({ com: c }, null)), before[c]));
  }

  // 3. fail closed
  check("[] sees nothing", (await call({ com: cA }, [])).length === 0);
  check("[] sees nothing (other company)", (await call({ com: cB }, [])).length === 0);

  // 4. whole-company grant == everything in that company, and nothing from another company
  check("whole-company grant sees the whole company", same(prNos(await call({ com: cA }, [{ com_sno: cA, div_sno: null, brn_sno: null, dept_sno: null }])), before[cA]));
  check("company A grant asking for company B -> nothing", (await call({ com: cB }, [{ com_sno: cA }])).length === 0);
  check("grant JSON with string ids (as stored in hierarchy_json) works", same(prNos(await call({ com: cA }, [{ com_sno: String(cA), div_sno: null, brn_sno: null, dept_sno: null }])), before[cA]));

  // 5. narrower grants - compare against the independent calculation, over every distinct org tuple present in the data
  const tuples = [...new Map([...orgOf.values()].filter((o) => o.com_sno != null).map((o) => [`${o.com_sno}/${o.div_sno}/${o.brn_sno}/${o.dept_sno}`, o])).values()];
  let narrowChecked = 0;
  for (const o of tuples) {
    for (const level of ["div", "brn", "dept"]) {
      const h = { com_sno: o.com_sno, div_sno: o.div_sno, brn_sno: level === "div" ? null : o.brn_sno, dept_sno: level === "dept" ? o.dept_sno : null };
      if (level === "div") { h.brn_sno = null; h.dept_sno = null; }
      if (level === "brn") { h.dept_sno = null; }
      const got = prNos(await call({ com: o.com_sno }, [h]));
      const want = expected(before[o.com_sno], [h]);
      narrowChecked++;
      if (!same(got, want)) check(`narrow grant ${JSON.stringify(h)}`, false, `got ${got.length} want ${want.length}`);
    }
  }
  check(`every ${narrowChecked} division/branch/department-level grant matches the independent calculation`, true);

  // a department-only grant really is narrower than its branch, wherever the data shows both
  const multiDeptBranch = tuples.find((o) => tuples.some((p) => p.com_sno === o.com_sno && p.div_sno === o.div_sno && p.brn_sno === o.brn_sno && p.dept_sno !== o.dept_sno));
  if (multiDeptBranch) {
    const o = multiDeptBranch;
    const dept = prNos(await call({ com: o.com_sno }, [{ com_sno: o.com_sno, div_sno: o.div_sno, brn_sno: o.brn_sno, dept_sno: o.dept_sno }]));
    const brn = prNos(await call({ com: o.com_sno }, [{ com_sno: o.com_sno, div_sno: o.div_sno, brn_sno: o.brn_sno, dept_sno: null }]));
    check("department-only grant is narrower than the branch grant", dept.length > 0 && dept.length < brn.length, `dept=${dept.length} branch=${brn.length}`);
    check("department grant never returns a PR of another department", dept.every((n) => orgOf.get(n).dept_sno === o.dept_sno));
  }

  // 6. union of two grants, and the request filters still narrow further
  if (tuples.length >= 2) {
    const [o1, o2] = [tuples.find((t) => t.com_sno === cA), tuples.find((t) => t.com_sno === cB)];
    const hs = [o1, o2].map((o) => ({ com_sno: o.com_sno, div_sno: o.div_sno, brn_sno: o.brn_sno, dept_sno: o.dept_sno }));
    for (const c of [cA, cB]) check(`two grants, request company ${c}: exactly that company's covered PRs`, same(prNos(await call({ com: c }, hs)), expected(before[c], hs)));
  }
  const oneDivReq = tuples.find((o) => o.com_sno === cA);
  const askDiv = prNos(await call({ com: cA, div: oneDivReq.div_sno }, [{ com_sno: cA }]));
  check("requested division filter still applies on top of a whole-company grant", same(askDiv, before[cA].filter((n) => orgOf.get(n).div_sno === oneDivReq.div_sno)));

  // 7. junk grant rows (com_sno NULL, e.g. KTM1006's {"com_sno":null,"div_sno":"9"}) grant nothing
  check("a grant row with no company grants nothing", (await call({ com: cA }, [{ com_sno: null, div_sno: oneDivReq.div_sno, brn_sno: null, dept_sno: null }])).length === 0);

  // 8. real users, exactly as the Node layer will call it (sp_nt_GetUserHierarchy -> @HierarchyJson)
  for (const u of ["KTM1148", "KTM1006", "SHO185", "KTM1132"]) {
    const rq = R(); rq.input("Ecno", sql.VarChar(50), u);
    const hier = (await rq.execute("sp_nt_GetUserHierarchy")).recordset;
    for (const c of companies) {
      const got = prNos(await call({ com: c }, hier));
      const want = expected(before[c], hier);
      check(`${u} -> company ${c}: ${got.length} PRs (matches independent calc)`, same(got, want));
    }
  }

  // 9. the ROLLBACK script restores the old shape
  for (const b of down) await R().batch(b);
  const p2 = (await q("SELECT COUNT(*) n FROM sys.parameters WHERE object_id = OBJECT_ID('dbo.sp_nt_GetOrgPRTracking') AND name = '@HierarchyJson'"))[0].n;
  check("rollback script removes @HierarchyJson again", p2 === 0);
  for (const c of companies) check(`after rollback: old result restored (com ${c})`, same(prNos(await call({ com: c })), before[c]));
} catch (e) {
  console.error("ERROR", e.message); failures++;
} finally {
  await tx.rollback();
  const left = (await pool.request().query("SELECT COUNT(*) n FROM sys.parameters WHERE object_id = OBJECT_ID('dbo.sp_nt_GetOrgPRTracking') AND name = '@HierarchyJson'")).recordset[0].n;
  console.log(`rolled back; @HierarchyJson on the live procedure after rollback = ${left} (must be 0)`);
  await pool.close();
}
console.log(failures ? `\n${failures} FAILURE(S)` : "\nALL PASS");
process.exit(failures ? 1 : 0);
