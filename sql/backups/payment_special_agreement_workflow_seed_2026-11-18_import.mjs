// Copies the Payment approval workflow and the Special Agreement (product agreement) approval workflow from Non_trade_Dev
// to Non_Trade (prod) in ONE transaction. Dev ids are NOT reused (departments / users differ between the two databases):
//   * stages come from Dev (WF_PAYMENT_001 / WF_SPECIALAGREEMENT_001) with the approvers mapped for prod:
//       NSU00002 -> IA001, KTM1006 -> TC10004 (ED001 and KTM1148 unchanged). Conditions (> 50,000 / > 1,00,000) kept.
//   * scopes = every ACTIVE prod department whose company / division / branch is active (department 7 has a mismatched
//     division/branch pair in prod, so both (1,3,1,7) and (1,1,1,7) are added - prod's own GRN / PO workflows use the latter).
//   * workflows are written through sp_nt_SaveFullWorkflow (the Approval Workflows screen's own path).
//   * also copied: the 2 Payment rows of approval_condition_field, and the Special Agreement approval type (entity_master row,
//     approval_route_module / variants / routes) which prod lacks.
//   * Payment Approval screen (comp PaymentApprovalScreen, perms [2,7,8]) granted to IA001, TC10004, ED001 (KTM1148 has it).
// usage: node payment_special_agreement_workflow_seed_2026-11-18_import.mjs dry|commit
import { createRequire } from 'node:module';
import fs from 'node:fs';
const require = createRequire('E:/non_trade_new1/backend-stpl/package.json');
const sql = require('mssql');
const dotenv = require('dotenv');
const mode = process.argv[2];
if (!['dry', 'commit'].includes(mode)) throw new Error('mode must be dry|commit');
const env = dotenv.parse(fs.readFileSync('E:/non_trade_new1/backend-stpl/.env'));
const base = {
  user: env.DB_USER, password: env.DB_USER_PASSWORD, server: env.SERVER, port: parseInt(env.DB_PORT) || 1433,
  options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 15000, requestTimeout: 120000, pool: { max: 2, min: 0 },
};
const DEV = 'Non_trade_Dev', PROD = 'Non_Trade';
const MAP = { NSU00002: 'IA001', KTM1006: 'TC10004' };
const PAY_DESC = 'Supplier payment approval: IA001 for every payment, TC10004 above Rs 50,000, ED001 above Rs 1,00,000; stages can forward / send back (ED001 forward only)';

// ---- 1. read the stages from Dev (read only) --------------------------------------------------------------------------
const dev = new sql.ConnectionPool({ ...base, database: DEV });
await dev.connect();
const devRow = async (code) => (await dev.request().input('c', sql.NVarChar(100), code).query(
  `SELECT TOP 1 m.workflow_name, m.description, ws.stage_order_json s
   FROM dbo.approval_workflow_master m JOIN dbo.workflow_types wt ON wt.workflow_id = m.workflow_id
   JOIN dbo.workflow_stage ws ON ws.workflow_types_id = wt.workflow_types_id AND ws.is_active = 'Y'
   WHERE m.workflow_code = @c ORDER BY wt.workflow_types_id`)).recordset[0];
const devPay = await devRow('WF_PAYMENT_001');
const devSa = await devRow('WF_SPECIALAGREEMENT_001');
if (!devPay || !devSa) throw new Error('Dev workflows not found');
const devPayStages = JSON.parse(devPay.s);
const payStages = devPayStages.map((st) => ({
  ...st,
  approver_ecno: MAP[st.approver_ecno] ?? st.approver_ecno,
  next_approver_ecno: MAP[st.next_approver_ecno] ?? st.next_approver_ecno,
}));
const saStages = JSON.parse(devSa.s);
console.log('payment stages (prod):', payStages.map((s) => `${s.approver_ecno}${s.condition ? ' if ' + JSON.stringify(s.condition.rules) : ''}`).join(' > '));
console.log('special agreement stages:', saStages.map((s) => s.approver_ecno).join(' > '));
if (payStages.length !== 3 || saStages.length !== 1) throw new Error('unexpected stage counts in Dev');
const PAY_JSON = JSON.stringify(payStages), SA_JSON = JSON.stringify(saStages);

// ---- 2. prod transaction ------------------------------------------------------------------------------------------------
const pool = new sql.ConnectionPool({ ...base, database: PROD });
await pool.connect();
const tx = new sql.Transaction(pool);
let committed = false;
const result = {};
try {
  await tx.begin();
  const run = (s, params = {}) => {
    const r = new sql.Request(tx);
    for (const [k, v] of Object.entries(params)) r.input(k, sql.NVarChar(sql.MAX), v);
    return r.query(s).then((x) => x.recordset);
  };
  const db = (await run('SELECT DB_NAME() db'))[0].db;
  if (db !== PROD) throw new Error('connected to ' + db + ', expected ' + PROD);
  console.log('target database:', db, '| mode:', mode);

  const existing = (await run(`SELECT COUNT(*) n FROM dbo.approval_workflow_master WHERE entity_type IN ('Payment','SpecialAgreement')`))[0].n;
  if (existing) throw new Error('prod already has ' + existing + ' Payment / SpecialAgreement workflow(s) - aborting');
  const before = await run(`SELECT m.entity_type, COUNT(DISTINCT m.workflow_id) masters, COUNT(DISTINCT wt.workflow_types_id) wts, COUNT(ws.stage_id) stages
    FROM dbo.approval_workflow_master m LEFT JOIN dbo.workflow_types wt ON wt.workflow_id = m.workflow_id LEFT JOIN dbo.workflow_stage ws ON ws.workflow_types_id = wt.workflow_types_id
    GROUP BY m.entity_type ORDER BY m.entity_type`);

  // approvers must exist in prod
  const who = await run(`SELECT 'IA001' id, (SELECT COUNT(*) FROM dbo.nt_user_permissions_json WHERE login_id='IA001' AND is_active='Y') n
    UNION ALL SELECT 'ED001', (SELECT COUNT(*) FROM dbo.nt_user_permissions_json WHERE login_id='ED001' AND is_active='Y')
    UNION ALL SELECT 'TC10004', (SELECT COUNT(*) FROM dbo.nt_user_permissions_json WHERE ecno='TC10004' AND is_active='Y')
    UNION ALL SELECT 'KTM1148', (SELECT COUNT(*) FROM dbo.nt_user_permissions_json WHERE ecno='KTM1148' AND is_active='Y')`);
  console.table(who);
  if (who.some((w) => w.n === 0)) throw new Error('an approver has no active permission row in prod');

  // ---- a. Payment condition fields (from Dev) ----
  await run(`INSERT INTO dbo.approval_condition_field (entity_type, field_key, field_label, value_kind, option_source, unit, help_text, sort_order, is_active)
    SELECT d.entity_type, d.field_key, d.field_label, d.value_kind, d.option_source, d.unit, d.help_text, d.sort_order, d.is_active
    FROM ${DEV}.dbo.approval_condition_field d
    WHERE d.entity_type = 'Payment' AND NOT EXISTS (SELECT 1 FROM dbo.approval_condition_field p WHERE p.entity_type = d.entity_type AND p.field_key = d.field_key)`);

  // ---- b. Special Agreement approval type + routing (from Dev) ----
  await run(`INSERT INTO dbo.entity_master (entity_name, entity_code, entity_desc, is_active, created_by, created_at, route_module_code)
    SELECT d.entity_name, d.entity_code, d.entity_desc, d.is_active, d.created_by, d.created_at, d.route_module_code
    FROM ${DEV}.dbo.entity_master d WHERE d.entity_code = 'SpecialAgreement' AND NOT EXISTS (SELECT 1 FROM dbo.entity_master p WHERE p.entity_code = d.entity_code)`);
  await run(`INSERT INTO dbo.approval_route_module (module_code, module_label, variant_label, description, sort_order, variants_from_master)
    SELECT d.module_code, d.module_label, d.variant_label, d.description, d.sort_order, d.variants_from_master
    FROM ${DEV}.dbo.approval_route_module d WHERE d.module_code = 'SpecialAgreement' AND NOT EXISTS (SELECT 1 FROM dbo.approval_route_module p WHERE p.module_code = d.module_code)`);
  await run(`INSERT INTO dbo.approval_route_variant (module_code, variant_code, variant_label, sort_order)
    SELECT d.module_code, d.variant_code, d.variant_label, d.sort_order
    FROM ${DEV}.dbo.approval_route_variant d WHERE d.module_code = 'SpecialAgreement'
      AND NOT EXISTS (SELECT 1 FROM dbo.approval_route_variant p WHERE p.module_code = d.module_code AND p.variant_code = d.variant_code)`);
  await run(`INSERT INTO dbo.approval_entity_route (module_code, variant_code, entity_code, is_active, modified_by, modified_at)
    SELECT d.module_code, d.variant_code, d.entity_code, d.is_active, d.modified_by, d.modified_at
    FROM ${DEV}.dbo.approval_entity_route d WHERE d.module_code = 'SpecialAgreement'
      AND NOT EXISTS (SELECT 1 FROM dbo.approval_entity_route p WHERE p.module_code = d.module_code AND p.variant_code = d.variant_code)`);

  // ---- c. scopes ----
  const depts = await run(`SELECT d.com_sno, d.div_sno, d.brn_sno, d.dept_sno, d.dept_name, b.brn_name, dv.div_name
    FROM dbo.dept_master d
    JOIN dbo.company_master c  ON c.com_sno = d.com_sno AND c.is_active = 'Y'
    JOIN dbo.division_master dv ON dv.div_sno = d.div_sno AND dv.is_active = 'Y'
    JOIN dbo.branch_master b   ON b.brn_sno = d.brn_sno AND b.is_active = 'Y'
    WHERE d.is_active = 'Y' ORDER BY d.com_sno, d.div_sno, d.brn_sno, d.dept_sno`);
  const scopes = depts.map((d) => ({ com: d.com_sno, div: d.div_sno, brn: d.brn_sno, dept: d.dept_sno, label: `${d.div_name} / ${d.brn_name} / ${d.dept_name}` }));
  // dept 7 sits under division 3 but its branch (1) belongs to division 1: add the (1,1,1,7) scope that prod's GRN / PO workflows use
  const odd = await run(`SELECT d.com_sno, b.div_sno, d.brn_sno, d.dept_sno, d.dept_name, b.brn_name, dv.div_name FROM dbo.dept_master d
    JOIN dbo.branch_master b ON b.brn_sno = d.brn_sno JOIN dbo.division_master dv ON dv.div_sno = b.div_sno
    WHERE d.is_active = 'Y' AND b.div_sno <> d.div_sno AND b.is_active = 'Y' AND dv.is_active = 'Y'`);
  for (const o of odd) scopes.push({ com: o.com_sno, div: o.div_sno, brn: o.brn_sno, dept: o.dept_sno, label: `${o.div_name} / ${o.brn_name} / ${o.dept_name} (branch's own division)` });
  console.log('scopes:', scopes.length, '(' + depts.length + ' active departments + ' + odd.length + ' extra for a mismatched division/branch)');
  result.scopes = scopes.length;

  const types = (name, desc, stagesJson) => scopes.map((s) => ({
    workflow_types_name: name, workflow_types_description: desc, brn_sno: s.brn, dept_sno: s.dept, com_sno: s.com, div_sno: s.div,
    is_active: 'Y', stage_order_json: stagesJson,
  }));
  const entity = (await run(`SELECT dbo.fn_resolve_approval_entity('Payment', 'STANDARD') e`))[0].e;
  const saEntity = (await run(`SELECT dbo.fn_resolve_approval_entity('SpecialAgreement', 'FIXED') e`))[0].e;
  console.log('entity routing: Payment ->', entity, '| SpecialAgreement ->', saEntity);
  if (entity !== 'Payment' || saEntity !== 'SpecialAgreement') throw new Error('entity routing did not resolve as expected');

  // ---- d. workflows through the app's own save procedure ----
  const save = async (name, ent, desc, typesArr) => {
    const payload = JSON.stringify({ workflow_name: name, entity_type: ent, description: desc, is_active: 'Y', created_by: 'system', workflow_types: typesArr });
    const r = await run(`EXEC dbo.sp_nt_SaveFullWorkflow @jsonInput = @j`, { j: payload });
    console.log('saved:', JSON.stringify(r[0]));
    return r[0];
  };
  result.pay = await save('Payment Approval Workflow', entity, PAY_DESC, types('PAYMENT WORK FLOWS', 'IA001 every payment; TC10004 above Rs 50,000; ED001 above Rs 1,00,000', PAY_JSON));
  result.sa = await save(devSa.workflow_name, 'SpecialAgreement', devSa.description, types('Special Agreement Approval', 'Single-stage approval', SA_JSON));

  // ---- e. Payment Approval screen for the three payment approvers ----
  const sid = (await run(`SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'PaymentApprovalScreen' AND is_active = 'Y'`))[0].screen_id;
  await run(`DECLARE @j NVARCHAR(MAX) = (SELECT 'TC10004' AS ecno, ${sid} AS screen_id, JSON_QUERY('[2,7,8]') AS permission_ids FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
             EXEC dbo.sp_nt_GrantScreenToUser @jsonInput = @j;`);
  for (const login of ['IA001', 'ED001']) {
    // the row the login actually uses (newest active) - same rule as sp_nt_GrantScreenToUser
    await run(`DECLARE @row INT, @sj NVARCHAR(MAX);
      SELECT TOP 1 @row = user_perm_json_sno, @sj = RTRIM(screens_json) FROM dbo.nt_user_permissions_json WHERE login_id = '${login}' AND is_active = 'Y' ORDER BY user_perm_json_sno DESC;
      IF @row IS NULL THROW 58240, 'no active permission row', 1;
      IF NOT EXISTS (SELECT 1 FROM OPENJSON(@sj) WITH (screen_id INT '$.screen_id') WHERE screen_id = ${sid})
      BEGIN
        DECLARE @entry NVARCHAR(MAX) = (SELECT ${sid} AS screen_id, JSON_QUERY('[2,7,8]') AS permissions FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        UPDATE dbo.nt_user_permissions_json
        SET screens_json = CASE WHEN @sj IS NULL OR @sj IN ('[]','') THEN '[' + @entry + ']' ELSE LEFT(@sj, LEN(@sj) - 1) + ',' + @entry + ']' END, updated_date = GETDATE()
        WHERE user_perm_json_sno = @row;
      END`);
  }

  // ---- f. verification inside the transaction ----
  const checks = [];
  const chk = (name, ok, extra = '') => { checks.push({ check: name, ok: !!ok, detail: String(extra) }); };

  const wfs = await run(`SELECT m.workflow_id, m.workflow_code, m.entity_type, m.is_active, COUNT(DISTINCT wt.workflow_types_id) wts, COUNT(ws.stage_id) stages
    FROM dbo.approval_workflow_master m JOIN dbo.workflow_types wt ON wt.workflow_id = m.workflow_id
    LEFT JOIN dbo.workflow_stage ws ON ws.workflow_types_id = wt.workflow_types_id AND ws.is_active = 'Y'
    WHERE m.entity_type IN ('Payment','SpecialAgreement') GROUP BY m.workflow_id, m.workflow_code, m.entity_type, m.is_active ORDER BY m.workflow_id`);
  console.table(wfs);
  result.wfs = wfs;
  chk('Payment: 1 active workflow with one type + one stage row per scope', wfs.filter((w) => w.entity_type === 'Payment').length === 1 && wfs.find((w) => w.entity_type === 'Payment')?.wts === scopes.length && wfs.find((w) => w.entity_type === 'Payment')?.stages === scopes.length, JSON.stringify(wfs.find((w) => w.entity_type === 'Payment')));
  chk('SpecialAgreement: 1 active workflow with one type + one stage row per scope', wfs.filter((w) => w.entity_type === 'SpecialAgreement').length === 1 && wfs.find((w) => w.entity_type === 'SpecialAgreement')?.wts === scopes.length && wfs.find((w) => w.entity_type === 'SpecialAgreement')?.stages === scopes.length, JSON.stringify(wfs.find((w) => w.entity_type === 'SpecialAgreement')));

  // stage JSON stored == what we meant (and == Dev's with the approver mapping)
  const bad = await run(`SELECT COUNT(*) n FROM dbo.workflow_stage ws JOIN dbo.workflow_types wt ON wt.workflow_types_id = ws.workflow_types_id JOIN dbo.approval_workflow_master m ON m.workflow_id = wt.workflow_id
    WHERE m.entity_type = 'Payment' AND (ws.stage_order_json <> @p OR ISJSON(ws.stage_order_json) = 0)`, { p: PAY_JSON });
  chk('Payment stage JSON identical on every scope', bad[0].n === 0, bad[0].n);
  const badSa = await run(`SELECT COUNT(*) n FROM dbo.workflow_stage ws JOIN dbo.workflow_types wt ON wt.workflow_types_id = ws.workflow_types_id JOIN dbo.approval_workflow_master m ON m.workflow_id = wt.workflow_id
    WHERE m.entity_type = 'SpecialAgreement' AND (ws.stage_order_json <> @p OR ISJSON(ws.stage_order_json) = 0)`, { p: SA_JSON });
  chk('Special Agreement stage JSON identical on every scope', badSa[0].n === 0, badSa[0].n);

  // the Payment lookup of sp_nt_SubmitPaymentForApproval finds exactly one workflow for every scope
  const lookup = await run(`SELECT s.com_sno, s.div_sno, s.brn_sno, s.dept_sno,
      (SELECT COUNT(*) FROM dbo.workflow_types wt JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id AND awm.is_active = 'Y'
        WHERE wt.is_active = 'Y' AND awm.entity_type = 'Payment' AND wt.com_sno = s.com_sno AND wt.div_sno = s.div_sno AND wt.brn_sno = s.brn_sno AND wt.dept_sno = s.dept_sno) n
    FROM (SELECT DISTINCT wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno FROM dbo.workflow_types wt JOIN dbo.approval_workflow_master m ON m.workflow_id = wt.workflow_id WHERE m.entity_type = 'Payment') s`);
  chk('Payment lookup resolves exactly one workflow per scope', lookup.length === scopes.length && lookup.every((l) => l.n === 1), lookup.length + ' scopes');
  const spLookup = await run(`SELECT COUNT(*) n FROM (SELECT wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno FROM dbo.workflow_types wt JOIN dbo.approval_workflow_master m ON m.workflow_id = wt.workflow_id AND m.is_active = 'Y' WHERE wt.is_active = 'Y' AND m.entity_type = 'SpecialAgreement' GROUP BY wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno HAVING COUNT(*) = 1) x`);
  chk('Special Agreement scopes unique', spLookup[0].n === scopes.length, spLookup[0].n);

  // the real engine functions on a prod stage JSON, for 3 amounts
  const eng = [];
  for (const amt of [30000, 60000, 150000]) {
    const ctx = `{"amount":${amt},"gross_amount":${amt}}`;
    const r = (await run(`DECLARE @s NVARCHAR(MAX) = @p, @c NVARCHAR(MAX) = @ctx;
       DECLARE @a INT = dbo.fn_approval_next_seq(@s, -1, @c);
       DECLARE @b INT = CASE WHEN @a IS NULL THEN NULL ELSE dbo.fn_approval_next_seq(@s, @a, @c) END;
       DECLARE @d INT = CASE WHEN @b IS NULL THEN NULL ELSE dbo.fn_approval_next_seq(@s, @b, @c) END;
       SELECT @a a, @b b, @d d`, { p: PAY_JSON, ctx }))[0];
    eng.push({ amount: amt, first: r.a, second: r.b, third: r.d });
  }
  console.table(eng);
  chk('engine: Rs 30,000 -> stage 0 only; Rs 60,000 -> stages 0,1; Rs 1,50,000 -> stages 0,1,2',
    eng[0].first === 0 && eng[0].second === null && eng[1].first === 0 && eng[1].second === 1 && eng[1].third === null && eng[2].first === 0 && eng[2].second === 1 && eng[2].third === 2, JSON.stringify(eng));

  // access
  const acc = [];
  for (const [id, comp, perm] of [['IA001', 'PaymentApprovalScreen', 7], ['TC10004', 'PaymentApprovalScreen', 7], ['ED001', 'PaymentApprovalScreen', 7], ['KTM1148', 'PaymentApprovalScreen', 7], ['KTM1148', 'SpecialAgreementApprovalScreen', 7]]) {
    const r = (await run(`EXEC dbo.sp_nt_UserHasScreenPermission @jsonInput = @j`, { j: JSON.stringify({ user_id: id, comp, permission_id: perm }) }))[0];
    acc.push({ user: id, screen: comp, approve_perm: perm, allowed: r.allowed });
  }
  console.table(acc);
  chk('approvers hold the approval screens', acc.every((a) => a.allowed === true || a.allowed === 1), JSON.stringify(acc.filter((a) => !a.allowed)));

  const cf = await run(`SELECT field_key, is_active FROM dbo.approval_condition_field WHERE entity_type = 'Payment' ORDER BY sort_order`);
  chk('Payment condition fields registered (amount, gross_amount)', cf.length === 2 && cf.every((c) => c.is_active === 'Y'), JSON.stringify(cf));
  const route = await run(`SELECT (SELECT COUNT(*) FROM dbo.entity_master WHERE entity_code = 'SpecialAgreement' AND is_active = 'Y') em,
      (SELECT COUNT(*) FROM dbo.approval_route_module WHERE module_code = 'SpecialAgreement') rm,
      (SELECT COUNT(*) FROM dbo.approval_route_variant WHERE module_code = 'SpecialAgreement') rv,
      (SELECT COUNT(*) FROM dbo.approval_entity_route WHERE module_code = 'SpecialAgreement' AND is_active = 'Y') rt,
      dbo.fn_resolve_approval_entity('SpecialAgreement','FIXED') f, dbo.fn_resolve_approval_entity('SpecialAgreement','UNFIXED') u`);
  chk('Special Agreement type + routing registered', route[0].em === 1 && route[0].rm === 1 && route[0].rv === 2 && route[0].rt === 2 && route[0].f === 'SpecialAgreement' && route[0].u === 'SpecialAgreement', JSON.stringify(route[0]));

  // nothing else moved
  const after = await run(`SELECT m.entity_type, COUNT(DISTINCT m.workflow_id) masters, COUNT(DISTINCT wt.workflow_types_id) wts, COUNT(ws.stage_id) stages
    FROM dbo.approval_workflow_master m LEFT JOIN dbo.workflow_types wt ON wt.workflow_id = m.workflow_id LEFT JOIN dbo.workflow_stage ws ON ws.workflow_types_id = wt.workflow_types_id
    GROUP BY m.entity_type ORDER BY m.entity_type`);
  const unchanged = before.every((b) => { const a = after.find((x) => x.entity_type === b.entity_type); return a && a.masters === b.masters && a.wts === b.wts && a.stages === b.stages; });
  chk('workflows of every other approval type unchanged', unchanged, '');

  console.table(checks);
  const clean = checks.every((c) => c.ok);
  console.log('verification clean:', clean);
  if (mode === 'commit' && clean) {
    await tx.commit(); committed = true;
    console.log('COMMITTED');
  } else {
    await tx.rollback();
    console.log(mode === 'dry' ? 'DRY RUN - rolled back' : 'NOT clean - rolled back');
  }
} catch (e) {
  console.error('ERROR:', e.message);
  if (!committed) { try { await tx.rollback(); console.log('rolled back'); } catch {} }
  process.exitCode = 1;
}
const fin = await pool.request().query(`SELECT COUNT(*) n FROM dbo.approval_workflow_master WHERE entity_type IN ('Payment','SpecialAgreement')`);
console.log('prod Payment / SpecialAgreement workflow masters now:', fin.recordset[0].n);
await pool.close();
await dev.close();
