// Verifies sql/159. Part 1 runs inside a transaction that is ALWAYS rolled back. Part 2 calls the real
// sp_nt_CreateSupplierQuotation ONLY at a scope with no PO workflow, where it THROWs before any INSERT.
import sql from 'mssql';
import fs from 'node:fs';

const DB = process.env.PROBE_DB || 'Non_trade_Dev';
const pool = await new sql.ConnectionPool({
  user: 'admin', password: 'admin123', server: '10.0.21.8', port: 1433, database: DB,
  options: { trustServerCertificate: true, encrypt: false }, requestTimeout: 60000,
}).connect();
console.log('DB =', DB);

const file = fs.readFileSync(new URL('./159_po_workflow_check.sql', import.meta.url), 'utf8');
const batches = file.split(/^\s*GO\s*$/im).map(s => s.trim()).filter(Boolean);

let pass = 0, fail = 0;
const check = (name, ok, extra = '') => { (ok ? pass++ : fail++); console.log(ok ? 'PASS' : 'FAIL', name, extra); };
const scalar = async (s) => Object.values((await pool.request().query(s)).recordset[0])[0];

const existedBefore = !!(await scalar(`select object_id('dbo.sp_nt_CheckPoWorkflow')`));
const maxSqBefore = await scalar(`select max(sq_basic_sno) from supplier_quotation_info`);
console.log('proc existed before:', existedBefore, '| max sq_basic_sno:', maxSqBefore);

// ── Part 1: the new proc, in a rolled-back transaction ──
const tx = new sql.Transaction(pool);
await tx.begin();
try {
  for (const b of batches) await new sql.Request(tx).batch(b);
  const call = async (c, d, b, p) => (await new sql.Request(tx)
    .input('com_sno', sql.Int, c).input('div_sno', sql.Int, d).input('brn_sno', sql.Int, b).input('dept_sno', sql.Int, p)
    .execute('dbo.sp_nt_CheckPoWorkflow')).recordset[0];

  const bad = await call(1, 16, 8, 18);
  check('IT-Hardware scope (the bug report) reports NOT configured', bad.configured === false && bad.workflow_types_id === null, JSON.stringify(bad));
  check('scope label names the department', typeof bad.scope_label === 'string' && bad.scope_label.includes('It-Hardware'));

  const good = await call(1, 1, 1, 1);
  check('com1/div1/brn1/dept1 reports configured', good.configured === true && good.workflow_types_id != null, JSON.stringify(good));

  // Same id the existing quotations at that scope were really routed to
  const used = await scalar(`select top 1 workflow_types_id from supplier_quotation_info where com_sno=1 and div_sno=1 and brn_sno=1 and dept_sno=1 and workflow_types_id is not null order by sq_basic_sno desc`);
  check('workflow id matches what real quotations at that scope use', good.workflow_types_id === used, `check=${good.workflow_types_id} real=${used}`);

  const none = await call(999, 999, 999, 999);
  check('unknown scope: NOT configured, null label', none.configured === false && none.scope_label === null);

  // Every approved PR scope: the check must agree with the independent lookup used in the first probe
  const scopes = (await new sql.Request(tx).query(`select distinct com_sno, div_sno, brn_sno, dept_sno from pr_basic_info where status='A' and is_active='Y'`)).recordset;
  let agree = 0, disagree = 0;
  for (const s of scopes) {
    const viaProc = (await call(s.com_sno, s.div_sno, s.brn_sno, s.dept_sno)).configured;
    const viaSql = (await new sql.Request(tx).query(`select case when exists (select 1 from workflow_types wt join approval_workflow_master awm on awm.workflow_id=wt.workflow_id
        where wt.com_sno=${s.com_sno} and wt.div_sno=${s.div_sno} and wt.brn_sno=${s.brn_sno} and wt.dept_sno=${s.dept_sno}
          and awm.entity_type=dbo.fn_resolve_approval_entity('PurchaseOrder','STANDARD') and wt.is_active='Y' and awm.is_active='Y'
          and exists (select 1 from workflow_stage ws where ws.workflow_types_id=wt.workflow_types_id and ws.is_active='Y')) then 1 else 0 end v`)).recordset[0].v === 1;
    viaProc === viaSql ? agree++ : disagree++;
  }
  check(`agrees with the raw lookup on all ${scopes.length} approved-PR scopes`, disagree === 0, `agree=${agree} disagree=${disagree}`);
} finally {
  await tx.rollback();
}
check('rolled back: proc not left behind', !!(await scalar(`select object_id('dbo.sp_nt_CheckPoWorkflow')`)) === existedBefore);

// ── Part 2: the real SP at the broken scope (no outer tx; it throws before INSERT and rolls itself back) ──
const j = JSON.stringify({
  pr_basic_sno: 5151, pr_no: 'ZZ-VERIFY-159', vendor_sno: 96, quotation_ref_no: 'ZZ-159', quotation_date: '2026-11-11',
  com_sno: 1, div_sno: 16, brn_sno: 8, dept_sno: 18, created_by: 'KTM1148',
  items: [{ pr_item_sno: 1, prod_sno: 1, qty: 1, unit: 1, unit_price: 1, total_amount: 1 }],
});
const row = (await pool.request().input('jsonInput', sql.NVarChar(sql.MAX), j).execute('dbo.sp_nt_CreateSupplierQuotation')).recordset[0];
console.log('real SP @ broken scope ->', row);
check('real SP reports the missing workflow as a ROW (success=0, 52112) - not an exception', row.success === 0 && row.error_number === 52112);
check('no quotation was inserted', (await scalar(`select count(*) from supplier_quotation_info where pr_no='ZZ-VERIFY-159'`)) === 0
  && (await scalar(`select max(sq_basic_sno) from supplier_quotation_info`)) === maxSqBefore);

console.log(`\n${pass} passed, ${fail} failed`);
await pool.close();
process.exit(fail ? 1 : 0);
