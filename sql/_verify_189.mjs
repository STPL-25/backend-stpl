// Applies sql/189 inside ONE transaction that is ALWAYS rolled back, then checks sp_nt_CanViewPRTracking against the real Dev data:
//  - everyone the PR timeline itself names can open that PR (completeness, cross-checked against sp_nt_GetPRTrackingTimeline),
//  - a stranger with no org access is refused, and NULL / [] / garbage hierarchy never grants (fail closed),
//  - creator / scope / involved reasons, the base-number ('/') form, the not-found shape, and the rollback script.
//   node sql/_verify_189.mjs      (run from the backend-stpl directory)
import fs from "node:fs/promises";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
if (process.env.DATABASE !== "Non_trade_Dev") { console.error("Refusing: not Non_trade_Dev"); process.exit(1); }
console.log("DATABASE =", process.env.DATABASE);
const pool = await new sql.ConnectionPool({ user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: process.env.DATABASE,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true }, requestTimeout: 120000, pool: { max: 1, min: 0 } }).connect();
const split = (s) => s.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));
const up = split(await fs.readFile(new URL("./189_pr_tracking_access_check.sql", import.meta.url), "utf8"));
const down = split(await fs.readFile(new URL("./backups/pr_tracking_access_check_2026-12-07_ROLLBACK.sql", import.meta.url), "utf8"));

let failures = 0;
const check = (label, ok, extra = "") => { console.log(`${ok ? "PASS" : "FAIL"}  ${label}${extra ? "  " + extra : ""}`); if (!ok) failures++; };
const exists = async (tx) => (await new sql.Request(tx).query("SELECT OBJECT_ID('dbo.sp_nt_CanViewPRTracking') AS id")).recordset[0].id != null;

const tx = new sql.Transaction(pool); await tx.begin();
try {
  const R = () => new sql.Request(tx);
  const q = async (t) => (await R().query(t)).recordset;
  check("pre-189: procedure does not exist", !(await exists(tx)));
  for (const b of up) await R().batch(b);
  check("189 applied: procedure exists", await exists(tx));

  const can = async (pr_no, ecno, hier /* undefined = omit */) => {
    const rq = R(); rq.input("pr_no", sql.VarChar(30), pr_no); rq.input("ecno", sql.VarChar(50), ecno);
    if (hier !== undefined) rq.input("HierarchyJson", sql.NVarChar(sql.MAX), hier === null ? null : typeof hier === "string" ? hier : JSON.stringify(hier));
    return (await rq.execute("sp_nt_CanViewPRTracking")).recordset[0];
  };
  const timeline = async (pr_no) => (await R().input("pr_no", sql.VarChar(30), pr_no).execute("sp_nt_GetPRTrackingTimeline")).recordsets;

  const prs = await q("SELECT pr_basic_sno, pr_no, created_by, current_approver_id, com_sno, div_sno, brn_sno, dept_sno, status FROM dbo.pr_basic_info WHERE is_active = 'Y' ORDER BY pr_basic_sno");
  console.log(`active PRs on Dev: ${prs.length}`);

  // not found
  const nf = await can("PR_DOES_NOT_EXIST", "KTM1148", [{ com_sno: 1 }]);
  check("unknown PR -> found 0 / allowed 0", nf.found === false && nf.allowed === false, JSON.stringify(nf));

  // 1. completeness: everyone the timeline names can open that PR, even with NO org access at all
  const PERSON_COLS = new Set(["created_by", "approver_ecno", "status_by", "selected_by", "transferred_from", "transferred_to",
    "current_approver_id", "receiver_ecno"]);
  let pairs = 0, missed = [];
  for (const p of prs) {
    const sets = await timeline(p.pr_no);
    const people = new Set();
    // RS6/RS7 (dispatch) and RS11 (inventory movements, actors like 'system-reconcile') are not people the timeline names (#codes)
    sets.forEach((rs, i) => { if ([5, 6, 10].includes(i)) return;
      for (const row of rs) for (const [k, v] of Object.entries(row)) {
        if (PERSON_COLS.has(k) && typeof v === "string" && v.trim()) people.add(v.trim());
      } });
    for (const person of people) {
      pairs++;
      const r = await can(p.pr_no, person, []);
      if (!r.allowed) missed.push(`${p.pr_no}:${person}`);
    }
  }
  check(`all ${pairs} (PR, person-named-in-its-timeline) pairs are allowed with no org access`, missed.length === 0, missed.slice(0, 8).join(" "));

  // 2. a stranger is refused, however the hierarchy is (not) supplied
  const stranger = "ZZZ999";
  const sample = prs.slice(0, 40);
  let leaked = 0;
  for (const p of sample) for (const h of [undefined, null, [], "[]", "not json", "{}", [{ com_sno: null, div_sno: 1 }], [{ com_sno: 999 }]]) {
    if ((await can(p.pr_no, stranger, h)).allowed) leaked++;
  }
  check(`stranger refused for ${sample.length} PRs x 8 hierarchy shapes (NULL, [], garbage, other company, no company)`, leaked === 0, `leaks=${leaked}`);
  check("empty / blank ecno refused even with a covering hierarchy", !(await can(prs[0].pr_no, "", [{ com_sno: prs[0].com_sno }])).allowed && !(await can(prs[0].pr_no, null, [{ com_sno: prs[0].com_sno }])).allowed);

  // 3. creator
  const mine = prs.find((p) => p.created_by);
  const c1 = await can(mine.pr_no, mine.created_by, []);
  check("creator allowed (reason CREATOR) with no org access", c1.allowed && c1.reason === "CREATOR", JSON.stringify(c1));
  check("creator match tolerates stray spaces / case in the caller's id", (await can(mine.pr_no, ` ${mine.created_by.toLowerCase()} `, [])).allowed);

  // 4. org scope - against an independent calculation, stranger id, every distinct org tuple
  const covers = (h, o) => h.com_sno != null && +h.com_sno === o.com_sno && (h.div_sno == null || +h.div_sno === o.div_sno)
    && (h.brn_sno == null || +h.brn_sno === o.brn_sno) && (h.dept_sno == null || +h.dept_sno === o.dept_sno);
  let scopeChecked = 0, scopeBad = [];
  const tuples = [...new Map(prs.filter((p) => p.com_sno != null).map((p) => [`${p.com_sno}/${p.div_sno}/${p.brn_sno}/${p.dept_sno}`, p])).values()];
  for (const t of tuples) {
    for (const lvl of ["com", "div", "brn", "dept"]) {
      const h = { com_sno: String(t.com_sno), div_sno: lvl === "com" ? null : t.div_sno, brn_sno: ["com", "div"].includes(lvl) ? null : t.brn_sno, dept_sno: lvl === "dept" ? t.dept_sno : null };
      for (const p of prs.slice(0, 60)) {
        const r = await can(p.pr_no, stranger, [h]);
        const expect = covers(h, p);
        scopeChecked++;
        if (r.allowed !== expect || (expect && r.reason !== "SCOPE")) scopeBad.push(`${p.pr_no}@${JSON.stringify(h)}`);
      }
    }
  }
  check(`${scopeChecked} scope checks (stranger + one grant row, string ids) match the independent calculation`, scopeBad.length === 0, scopeBad.slice(0, 5).join(" "));
  const dept16 = prs.find((p) => p.dept_sno === 16), other = prs.find((p) => p.brn_sno === dept16?.brn_sno && p.dept_sno !== 16);
  if (dept16 && other) {
    const g = [{ com_sno: dept16.com_sno, div_sno: dept16.div_sno, brn_sno: dept16.brn_sno, dept_sno: 16 }];
    check("department-only grant opens its own department's PR", (await can(dept16.pr_no, stranger, g)).allowed);
    check("department-only grant does NOT open another department's PR in the same branch", !(await can(other.pr_no, stranger, g)).allowed);
  }

  // 5. involvement paths, one by one, with NO org access
  const pending = prs.find((p) => p.current_approver_id);
  if (pending) {
    const r = await can(pending.pr_no, pending.current_approver_id, []);
    check("current approver allowed with no org access (reason INVOLVED unless also creator)", r.allowed && ["INVOLVED", "CREATOR"].includes(r.reason), JSON.stringify(r));
  }
  const alt = (await q(`SELECT TOP 1 i.entity_ref_id, a.value AS alt FROM dbo.approval_instance i CROSS APPLY OPENJSON(i.stages_json) s
                        CROSS APPLY OPENJSON(JSON_QUERY(s.value, '$.alternates')) a WHERE i.entity_type = 'PurchaseRequisition'`))[0];
  if (alt) {
    const pr = prs.find((p) => p.pr_basic_sno === alt.entity_ref_id);
    const r = pr && await can(pr.pr_no, alt.alt, []);
    check("an ALTERNATE approver (engine stage snapshot) is allowed with no org access", !!r && r.allowed, JSON.stringify(r));
  } else console.log("SKIP  no PR with alternates in the engine snapshot on Dev");
  const logged = (await q("SELECT TOP 1 l.entity_ref_id, l.acted_by FROM dbo.approval_action_log l WHERE l.entity_type = 'PurchaseRequisition' AND l.acted_by IS NOT NULL"))[0];
  if (logged) {
    const pr = prs.find((p) => p.pr_basic_sno === logged.entity_ref_id);
    const r = pr && await can(pr.pr_no, logged.acted_by, []);
    check("someone who acted in the engine log is allowed with no org access", !!r && r.allowed, JSON.stringify(r));
  }
  const withSq = (await q("SELECT TOP 1 pr_basic_sno, approver_ecno FROM dbo.supplier_quotation_info WHERE approver_ecno IS NOT NULL"))[0];
  if (withSq) {
    const pr = prs.find((p) => p.pr_basic_sno === withSq.pr_basic_sno);
    check("a quotation approver is allowed on that PR with no org access", !!pr && (await can(pr.pr_no, withSq.approver_ecno, [])).allowed);
  }

  // 6. '/' form and a non-staff approver id
  check("'PR…/1' form resolves to the base PR", (await can(`${mine.pr_no}/1`, mine.created_by, [])).allowed);
  const ns = (await q("SELECT TOP 1 login_id FROM dbo.nt_nonstaff_login WHERE login_id IS NOT NULL"))[0];
  if (ns) {
    const involvedNs = (await q(`SELECT TOP 1 p.pr_no FROM dbo.pr_basic_info p JOIN dbo.workflow_stage ws ON ws.workflow_types_id = p.workflow_types_id AND ws.is_active='Y'
                                 CROSS APPLY OPENJSON(ws.stage_order_json) s WHERE p.is_active='Y' AND JSON_VALUE(s.value,'$.approver_ecno') = '${ns.login_id.replace(/'/g, "''")}'`))[0];
    if (involvedNs) check(`non-staff id ${ns.login_id} (stage approver) is allowed`, (await can(involvedNs.pr_no, ns.login_id, [])).allowed);
    else console.log(`SKIP  non-staff ${ns.login_id} is not a stage approver of any PR workflow on Dev`);
  }

  // 7. the four screen admins, with their REAL hierarchy exactly as Node resolves it
  for (const u of ["KTM1148", "KTM1006", "SHO185", "KTM1132"]) {
    const hier = (await R().input("Ecno", sql.VarChar(50), u).execute("sp_nt_GetUserHierarchy")).recordset;
    let opened = 0, refused = 0, disagree = 0;
    for (const p of prs) {
      const r = await can(p.pr_no, u, hier);
      r.allowed ? opened++ : refused++;
      if (!r.allowed && hier.some((h) => covers(h, p))) disagree++;
    }
    check(`${u}: ${opened} PRs openable, ${refused} refused (none refused that their own grants cover)`, disagree === 0);
  }

  // 8. rollback script
  for (const b of down) await R().batch(b);
  check("rollback script drops the procedure", !(await exists(tx)));
} catch (e) {
  console.error("ERROR", e.message); failures++;
} finally {
  await tx.rollback();
  const left = (await pool.request().query("SELECT OBJECT_ID('dbo.sp_nt_CanViewPRTracking') AS id")).recordset[0].id;
  console.log(`rolled back; procedure exists on the live DB afterwards = ${left != null} (must be false)`);
  await pool.close();
}
console.log(failures ? `\n${failures} FAILURE(S)` : "\nALL PASS");
process.exit(failures ? 1 : 0);
