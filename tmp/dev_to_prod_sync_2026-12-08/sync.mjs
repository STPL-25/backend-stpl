// Dev (Non_trade_Dev) -> prod (Non_Trade) structure sync.
//   node sync.mjs plan     : build batches + rollback script only (reads both DBs, writes NOTHING to prod)
//   node sync.mjs dry      : run everything in ONE transaction on prod, verify, then ROLLBACK
//   node sync.mjs commit   : same, but COMMIT only if verification is clean
import fs from 'node:fs';
import { sql, SCR, DEV, PROD, connect, loadCatalog, lc, key, idx, q, devToProd, normLiberal, toCreateOrAlter,
  structFn, colDef, indexDdl, fkDdl, checkDdl, isAuto, typeSql } from './lib.mjs';

const MODE = process.argv[2] ?? 'plan';
if (!['plan', 'dry', 'commit'].includes(MODE)) throw new Error('mode must be plan|dry|commit');
const OUT = 'E:/non_trade_new1/backend-stpl/sql/backups';
const TAG = '2026-12-08';
// optional config/reference rows copied from Dev in the SAME transaction: SEEDS=hsn,cond,screens
const SEEDS = new Set(String(process.env.SEEDS ?? '').split(',').map((s) => s.trim().toLowerCase()).filter(Boolean));
for (const s of SEEDS) if (!['hsn', 'cond', 'screens'].includes(s)) throw new Error('unknown seed ' + s);

// Modules where prod must keep its OWN text (2026-12-08 review):
//  - 6 procs that differ from Dev ONLY by the Dev-only stock-type rename 'Non-Regular' -> 'Asset' (sql/176). Prod's sub category
//    "Pulse" (canteen groceries) is Non-Regular; Dev's text would silently stop GRN auto-issue there.
//  - sp_nt_SyncGrnInvoicesToPayables: prod has grn sql/111 (2026-12-07), Dev still has the older proc.
const KEEP_PROD = new Set(['sp_nt_getgrnsforassettags', 'sp_nt_createsubcategoryrecords', 'sp_nt_autocreatestockissuefromgrn',
  'sp_nt_getassetregister', 'sp_nt_createassetrequest', 'sp_nt_getbusinessdashboard', 'sp_nt_syncgrninvoicestopayables']);
// Dev text applied with the stock-type literal put back to prod's name (each anchor must occur exactly once).
const RENAME_BACK = { sp_nt_getinventoryitems: [["NOT IN ('Asset', 'Perishable')", "NOT IN ('Non-Regular', 'Perishable')"]] };

const devP = await connect(DEV), prodP = await connect(PROD);
const dc = await loadCatalog((s) => devP.request().query(s));
const pc = await loadCatalog((s) => prodP.request().query(s));
console.log(`source=${dc.ident[0].db}  target=${pc.ident[0].db}  server=${pc.ident[0].srv}  mode=${MODE}  seeds=[${[...SEEDS]}]`);
if (pc.ident[0].db !== PROD || dc.ident[0].db !== DEV) throw new Error('unexpected database names');

// ------------------------------------------------------------------ plan
const SKIP_TABLES = [/^bk_/i];                                  // Dev-only backup tables
const batches = [];
const add = (phase, label, text, qi = 1, an = 1) => batches.push({ phase, label, sql: text, qi, an });
const dT = idx(dc.tables, 'name'), pT = idx(pc.tables, 'name');
const newTables = dc.tables.filter((t) => !pT.has(lc(t.name)) && !SKIP_TABLES.some((r) => r.test(t.name)));
const newTn = new Set(newTables.map((t) => lc(t.name)));
const colsOf = (cat, tbl) => cat.columns.filter((c) => lc(c.tbl) === lc(tbl)).sort((a, b) => a.column_id - b.column_id);

// 1. new tables (columns, defaults, PK, UQ inline)
for (const t of newTables) {
  const defs = colsOf(dc, t.name).map((c) => colDef(c));
  const cons = dc.indexes.filter((i) => lc(i.tbl) === lc(t.name) && (i.is_primary_key || i.is_unique_constraint)).map((i) => indexDdl(i));
  add('1-tables', `CREATE TABLE ${t.name}`, `CREATE TABLE ${q(t.sch)}.${q(t.name)} (\n  ${[...defs, ...cons].join(',\n  ')}\n);`);
}
// 2. checks + plain indexes on new tables
for (const c of dc.checks.filter((c) => newTn.has(lc(c.tbl)))) add('2-new-table-checks', `CHECK ${c.tbl}.${c.name}`, checkDdl(c));
for (const i of dc.indexes.filter((i) => newTn.has(lc(i.tbl)) && !i.is_primary_key && !i.is_unique_constraint)) add('3-new-table-indexes', `INDEX ${i.tbl}.${i.name}`, indexDdl(i));
// 3. optional seeds (cross-database INSERT..SELECT from Dev on the same server; natural-key guarded so re-runs insert nothing)
const seedInfo = {};
if (SEEDS.has('hsn')) {
  // reference list (CBIC GST rates, sql/168). Without it the Dev product procs reject every HSN code on create.
  const cols = colsOf(dc, 'hsn_master').filter((c) => !c.is_computed).map((c) => q(c.col)).join(', ');
  add('4-seed', 'seed hsn_master from Dev (all rows, same hsn_sno)', `SET IDENTITY_INSERT dbo.hsn_master ON;
INSERT INTO dbo.hsn_master (${cols})
SELECT ${cols} FROM [${DEV}].dbo.hsn_master s WHERE NOT EXISTS (SELECT 1 FROM dbo.hsn_master t WHERE t.hsn_sno = s.hsn_sno);
SET IDENTITY_INSERT dbo.hsn_master OFF;`);
  seedInfo.hsn = (await devP.request().query('SELECT COUNT(*) n FROM dbo.hsn_master')).recordset[0].n;
}
if (SEEDS.has('cond')) {
  // approval condition fields for the entity types added by sql/181-183 + grn 109 (no org ids in these rows)
  const cols = colsOf(dc, 'approval_condition_field').filter((c) => !c.is_identity && !c.is_computed).map((c) => q(c.col)).join(', ');
  add('4-seed', 'seed approval_condition_field rows missing in prod (by entity_type+field_key)', `INSERT INTO dbo.approval_condition_field (${cols})
SELECT ${cols} FROM [${DEV}].dbo.approval_condition_field s
WHERE NOT EXISTS (SELECT 1 FROM dbo.approval_condition_field t WHERE t.entity_type = s.entity_type AND t.field_key = s.field_key)
ORDER BY s.field_id;`);
  seedInfo.cond = (await prodP.request().query(`SELECT COUNT(*) n FROM [${DEV}].dbo.approval_condition_field s WHERE NOT EXISTS (SELECT 1 FROM dbo.approval_condition_field t WHERE t.entity_type = s.entity_type AND t.field_key = s.field_key)`)).recordset[0].n;
}
if (SEEDS.has('screens')) {
  // the 3 ACTIVE Dev screens prod lacks (403 HSN Master, 427 Supplier Onboarding Link, 430 PDF Extraction); same screen_id as Dev.
  // display_order = the last slot of the same group in prod, so prod's own menu order (sql/163) is not reshuffled. No grants given.
  const ids = (await prodP.request().query(`SELECT s.screen_id FROM [${DEV}].dbo.screens s WHERE s.is_active='Y' AND NOT EXISTS (SELECT 1 FROM dbo.screens t WHERE t.screen_id=s.screen_id)`)).recordset.map((r) => r.screen_id);
  const ident = (await prodP.request().query(`SELECT COLUMNPROPERTY(OBJECT_ID('dbo.screens'),'screen_id','IsIdentity') i`)).recordset[0].i === 1;
  const cols = colsOf(dc, 'screens').filter((c) => !c.is_computed).map((c) => c.col);
  const sel = cols.map((c) => (c === 'display_order' ? `ISNULL((SELECT MAX(p.display_order) FROM dbo.screens p WHERE p.group_id = s.group_id AND p.is_active='Y'), s.display_order)` : `s.${q(c)}`)).join(', ');
  add('4-seed', `seed ${ids.length} active Dev screens missing in prod (${ids.join(', ')})`, `${ident ? 'SET IDENTITY_INSERT dbo.screens ON;\n' : ''}INSERT INTO dbo.screens (${cols.map(q).join(', ')})
SELECT ${sel} FROM [${DEV}].dbo.screens s
WHERE s.screen_id IN (${ids.join(', ') || 'NULL'}) AND NOT EXISTS (SELECT 1 FROM dbo.screens t WHERE t.screen_id = s.screen_id);${ident ? '\nSET IDENTITY_INSERT dbo.screens OFF;' : ''}`);
  seedInfo.screens = ids;
}
// 4. new columns on existing tables
const pCols = idx(pc.columns, 'tbl', 'col');
const missingCols = dc.columns.filter((c) => pT.has(lc(c.tbl)) && !pCols.has(key(c, 'tbl', 'col')));
const missingByTbl = new Map();
for (const c of missingCols) (missingByTbl.get(c.tbl) ?? missingByTbl.set(c.tbl, []).get(c.tbl)).push(c);
for (const [tbl, cols] of missingByTbl) {
  cols.sort((a, b) => a.column_id - b.column_id);
  add('5-add-columns', `ADD ${cols.length} column(s) to ${tbl}`, `ALTER TABLE dbo.${q(tbl)} ADD\n  ${cols.map((c) => colDef(c)).join(',\n  ')};`);
}
// 5. column alterations on existing columns (expected: relax NULL / widen to nvarchar only)
const EXPECTED_ALTER = new Set([]);   // 2026-12-08: no existing column differs
const alterCols = [];
for (const d of dc.columns) {
  const p = pCols.get(key(d, 'tbl', 'col'));
  if (!p) continue;
  const diff = ['typ', 'max_length', 'precision', 'scale', 'is_nullable'].some((f) => d[f] !== p[f]);
  if (!diff) continue;
  const id = `${d.tbl}.${d.col}`;
  if (!EXPECTED_ALTER.has(id)) throw new Error('unexpected column difference ' + id);
  alterCols.push({ d, p });
  add('6-alter-columns', `ALTER COLUMN ${id}`, `ALTER TABLE dbo.${q(d.tbl)} ALTER COLUMN ${q(d.col)} ${typeSql(d)} ${d.is_nullable ? 'NULL' : 'NOT NULL'};`);
}
// 6. drop prod constraints that Dev replaced
const dropped = [];
{
  // payment_info advance index: Dev (sql/179) narrowed the filter to rows WITH a PO and not Rejected/Cancelled, so agreement-level
  // advances (po_basic_sno NULL) don't collide. Same name in both DBs -> drop prod's, the missing-index step creates Dev's.
  const ix = pc.indexes.find((i) => lc(i.tbl) === 'payment_info' && lc(i.name) === 'ux_payment_info_advance_stage');
  const dx = dc.indexes.find((i) => lc(i.tbl) === 'payment_info' && lc(i.name) === 'ux_payment_info_advance_stage');
  if (!ix || !dx) throw new Error('UX_payment_info_advance_stage not found in both DBs');
  if (structFn.indexes(ix) !== structFn.indexes(dx)) {
    dropped.push({ kind: 'IX', tbl: 'payment_info', name: ix.name, ddl: indexDdl(ix) });
    add('7-drop-replaced', `DROP INDEX ${ix.name} (prod filter; Dev's narrower filter is re-created below)`, `DROP INDEX ${q(ix.name)} ON dbo.payment_info;`);
  }
}
// 7. constraints / indexes missing on EXISTING tables
const missingOf = (what) => {
  const pset = new Set(pc[what].map((r) => structFn[what](r).toLowerCase()));
  return dc[what].filter((r) => pT.has(lc(r.tbl)) && !pset.has(structFn[what](r).toLowerCase()));
};
const SKIPPED = [];
for (const c of missingOf('checks')) {
  if (lc(c.tbl) === 'service_agreement' && /\[status\]|\[notify_days_before\]/i.test(c.definition)) { SKIPPED.push(`CHECK ${c.tbl} ${c.definition}  (prod keeps its own equivalent/superset: status 'D', notify_days NULL-or->=0)`); continue; }
  add('8-existing-checks', `CHECK ${c.tbl}.${c.name}`, checkDdl(c));
}
for (const i of missingOf('indexes')) {
  if (pc.indexes.some((p) => lc(p.tbl) === lc(i.tbl) && lc(p.name) === lc(i.name)) && !dropped.some((x) => lc(x.name) === lc(i.name)))
    throw new Error(`index ${i.tbl}.${i.name} exists in prod with a different definition and is not in the drop list`);
  if (lc(i.tbl) === 'nt_user_permissions_json') {
    const dup = (await prodP.request().query('SELECT TOP 1 login_id FROM dbo.nt_user_permissions_json WHERE login_id IS NOT NULL GROUP BY login_id HAVING COUNT(*)>1')).recordset;
    if (dup.length) { SKIPPED.push(`UNIQUE INDEX ${i.name} on nt_user_permissions_json(login_id): prod still has duplicate login_id rows`); continue; }
  }
  add('9-existing-indexes', `INDEX ${i.tbl}.${i.name}`, indexDdl(i));
}
const missingDefaults = missingOf('defaults').filter((r) => !pCols.has(key(r, 'tbl', 'col')) === false);
if (missingDefaults.length) throw new Error('defaults missing on existing columns: ' + missingDefaults.map((d) => d.tbl + '.' + d.col));
// 8. FKs (new tables + existing)
for (const f of dc.fks.filter((f) => newTn.has(lc(f.tbl)))) {
  if (SKIP_TABLES.some((r) => r.test(f.ref_tbl))) continue;
  add('10-foreign-keys', `FK ${f.tbl}.${f.name}`, fkDdl(f));
}
for (const f of missingOf('fks')) add('10-foreign-keys', `FK ${f.tbl}.${f.name}`, fkDdl(f));

// 9. modules
const pM = idx(pc.modules, 'name');
const applyMods = [];
const prodRefFix = [];
for (const d of dc.modules) {
  const p = pM.get(lc(d.name));
  if (KEEP_PROD.has(lc(d.name))) continue;
  if (p && normLiberal(p.definition) === normLiberal(d.definition) && p.qi === d.qi && p.an === d.an) {
    // same as Dev, but prod's own text still names Non_trade_Dev (header comments) -> re-create prod's text with the name fixed
    if (/non_trade_dev/i.test(p.definition)) {
      prodRefFix.push(d.name);
      applyMods.push({ name: d.name, type: d.type, status: 'CHANGED', qi: p.qi, an: p.an, text: toCreateOrAlter(devToProd(p.definition).replace(/\r\n/g, '\n')), prod: p, refFixOnly: true });
    }
    continue;
  }
  let text = devToProd(d.definition).replace(/\r\n/g, '\n');
  for (const [from, to] of RENAME_BACK[lc(d.name)] ?? []) {
    const n = text.split(from).length - 1;
    if (n !== 1) throw new Error(`${d.name}: anchor ${JSON.stringify(from)} found ${n} times (want 1)`);
    text = text.replace(from, to);
  }
  if (/'Asset'/.test(text) && pM.get(lc(d.name)) && /Non-Regular/i.test(pM.get(lc(d.name)).definition)) throw new Error(`${d.name}: would introduce the 'Asset' stock-type literal`);
  if (lc(d.name) === 'sp_nt_approvesupplierquotation') {
    const re = /(\n[ \t]*)@transfer_to\s+VARCHAR\(30\)\s*=\s*NULLIF\(LTRIM\(RTRIM\(JSON_VALUE\(@jsonInput,\s*'\$\.transfer_to_ecno'\)\)\),\s*''\),[ \t]*\n[ \t]*(@action\s+VARCHAR\(30\)\s*=\s*LOWER\(LTRIM\(RTRIM\(JSON_VALUE\(@jsonInput,\s*'\$\.action'\)\)\)\);)/;
    if (!re.test(text)) throw new Error('override anchor for sp_nt_ApproveSupplierQuotation not found');
    text = text.replace(re, (m, ind, act) =>
      `${ind}${act}\n\n        -- kept from the Non_Trade version (2026-10-13 hotfix): the approval screen may send forward_to / backward_to\n        -- instead of transfer_to_ecno. Superset of the Dev behaviour.\n        DECLARE @transfer_to VARCHAR(30) = COALESCE(\n            CASE @action\n                WHEN 'forward'  THEN NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.forward_to'))), '')\n                WHEN 'backward' THEN NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.backward_to'))), '')\n            END,\n            NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.transfer_to_ecno'))), ''));`);
  }
  text = toCreateOrAlter(text);
  applyMods.push({ name: d.name, type: d.type, status: p ? 'CHANGED' : 'NEW', qi: d.qi, an: d.an, text, prod: p ?? null });
}
const kindOrder = (m) => (m.type === 'TR' ? 3 : m.type === 'P' ? 2 : 1);   // views/functions, then procs, then triggers
for (const m of applyMods.sort((a, b) => kindOrder(a) - kindOrder(b))) add(`11-modules-${kindOrder(m)}`, `${m.status} ${m.type} ${m.name}`, m.text, m.qi ? 1 : 0, m.an ? 1 : 0);
// 10. refresh views (stale metadata after base-table column adds)
add('12-refresh-views', 'sp_refreshview on all user views', `
DECLARE @v NVARCHAR(300), @n INT = 0, @bad NVARCHAR(MAX) = N'';
DECLARE cv CURSOR LOCAL FAST_FORWARD FOR SELECT QUOTENAME(SCHEMA_NAME(schema_id)) + N'.' + QUOTENAME(name) FROM sys.views WHERE is_ms_shipped = 0;
OPEN cv; FETCH NEXT FROM cv INTO @v;
WHILE @@FETCH_STATUS = 0 BEGIN
  BEGIN TRY EXEC sys.sp_refreshview @v; SET @n += 1; END TRY BEGIN CATCH SET @bad += @v + N' ; '; END CATCH
  FETCH NEXT FROM cv INTO @v;
END
CLOSE cv; DEALLOCATE cv;
SELECT @n AS refreshed, @bad AS failed;`);

// ------------------------------------------------------------------ rollback script
const rb = [`-- ROLLBACK for the ${TAG} Dev -> Non_Trade structure sync (run against Non_Trade, top to bottom).`,
  `-- 1) restores the previous text of every CHANGED module, 2) drops every NEW module, 3) undoes constraint/column changes, 4) drops the new tables.`,
  `-- Steps 3-4 destroy any data written to the new columns/tables since the sync. ALTER COLUMN back to varchar can lose non-Latin text.`, 'GO'];
const setOpts = (qi, an) => `SET QUOTED_IDENTIFIER ${qi ? 'ON' : 'OFF'};\nSET ANSI_NULLS ${an ? 'ON' : 'OFF'};\nGO`;
const kind = { P: 'PROCEDURE', V: 'VIEW', FN: 'FUNCTION', IF: 'FUNCTION', TF: 'FUNCTION', TR: 'TRIGGER' };
for (const m of applyMods.filter((m) => m.status === 'NEW').reverse()) rb.push(`DROP ${kind[m.type]} IF EXISTS dbo.${q(m.name)};\nGO`);
for (const m of applyMods.filter((m) => m.status === 'CHANGED')) rb.push(setOpts(m.prod.qi, m.prod.an), toCreateOrAlter(m.prod.definition.replace(/\r\n/g, '\n')), 'GO');
rb.push(setOpts(1, 1));
for (const f of [...dc.fks.filter((f) => newTn.has(lc(f.tbl))), ...missingOf('fks')].reverse()) rb.push(`IF OBJECT_ID(N'dbo.${f.name}') IS NOT NULL ALTER TABLE dbo.${q(f.tbl)} DROP CONSTRAINT ${q(f.name)};\nGO`);
for (const i of missingOf('indexes').filter((i) => !SKIPPED.some((s) => s.includes(i.name)))) rb.push(`DROP INDEX IF EXISTS ${q(i.name)} ON dbo.${q(i.tbl)};\nGO`);
for (const c of missingOf('checks').filter((c) => !SKIPPED.some((s) => s.includes(c.definition)))) rb.push(`ALTER TABLE dbo.${q(c.tbl)} DROP CONSTRAINT IF EXISTS ${q(c.name)};\nGO`);
if (SEEDS.has('cond')) rb.push(`-- seeded approval_condition_field rows are switched off (not deleted)\nUPDATE dbo.approval_condition_field SET is_active = 'N' WHERE field_id > ${Math.max(0, ...(await prodP.request().query('SELECT ISNULL(MAX(field_id),0) m FROM dbo.approval_condition_field')).recordset.map((r) => r.m))};\nGO`);
if (SEEDS.has('screens') && seedInfo.screens.length) rb.push(`-- seeded screens are switched off (not deleted)\nUPDATE dbo.screens SET is_active = 'N' WHERE screen_id IN (${seedInfo.screens.join(', ')});\nGO`);
for (const [tbl, cols] of missingByTbl) {
  for (const c of cols.filter((c) => c.df_def != null)) rb.push(`ALTER TABLE dbo.${q(tbl)} DROP CONSTRAINT IF EXISTS ${q(c.df_name)};\nGO`);
  rb.push(`ALTER TABLE dbo.${q(tbl)} DROP COLUMN ${cols.map((c) => q(c.col)).join(', ')};\nGO`);
}
for (const { d, p } of alterCols) rb.push(`ALTER TABLE dbo.${q(d.tbl)} ALTER COLUMN ${q(d.col)} ${typeSql(p)} ${p.is_nullable ? 'NULL' : 'NOT NULL'};   -- fails if NULLs were written\nGO`);
for (const x of dropped) rb.push(x.kind === 'IX'
  ? `${x.ddl};   -- prod's original filter; fails if two ADVANCE rows now share (po_basic_sno, adv_stage_no)\nGO`
  : `-- unexpected drop kind ${x.kind}`);
for (const t of [...newTables].reverse()) rb.push(`DROP TABLE IF EXISTS dbo.${q(t.name)};\nGO`);

fs.writeFileSync(`${OUT}/dev_to_non_trade_sync_${TAG}_ROLLBACK.sql`, rb.join('\n') + '\n');
fs.writeFileSync(`${OUT}/dev_to_non_trade_sync_${TAG}_batches.json`, JSON.stringify(batches, null, 1));

const phases = {};
for (const b of batches) phases[b.phase] = (phases[b.phase] ?? 0) + 1;
console.log('\nplan:', JSON.stringify(phases));
console.log(`new tables: ${newTables.length}; new columns on existing tables: ${missingCols.length}; modules: ${applyMods.filter((m) => m.status === 'NEW').length} new + ${applyMods.filter((m) => m.status === 'CHANGED' && !m.refFixOnly).length} changed + ${prodRefFix.length} prod name-fix only (${prodRefFix.join(', ')})`);
console.log('kept as prod has them:', [...KEEP_PROD].join(', '));
console.log('Dev text with stock-type name put back:', Object.keys(RENAME_BACK).join(', '), '| seeds:', JSON.stringify(seedInfo));
console.log('skipped by design:'); for (const s of SKIPPED) console.log('  -', s);
console.log('  - table(s) not copied:', dc.tables.filter((t) => SKIP_TABLES.some((r) => r.test(t.name))).map((t) => t.name).join(', '));
console.log(`rollback + batches saved under ${OUT}  (${TAG})`);
if (MODE === 'plan') { await devP.close(); await prodP.close(); process.exit(0); }

// ------------------------------------------------------------------ execute in ONE transaction
const tx = new sql.Transaction(prodP);
const t0 = Date.now();
await tx.begin();
const run = (text) => new sql.Request(tx).batch(text);
const rq = (text) => new sql.Request(tx).query(text);
let ok = false; let report = {};
try {
  await run('SET LOCK_TIMEOUT 20000; SET XACT_ABORT OFF;');
  const before = (await rq(Q_ROWS())).recordset;
  let cur = { qi: 1, an: 1 }, applied = 0;
  const setSess = async (qi, an) => { if (cur.qi !== qi || cur.an !== an) { await run(`SET QUOTED_IDENTIFIER ${qi ? 'ON' : 'OFF'}; SET ANSI_NULLS ${an ? 'ON' : 'OFF'};`); cur = { qi, an }; } };
  const retry = [];
  for (const b of batches) {
    const isMod = b.phase.startsWith('11-modules-1') || b.phase.startsWith('11-modules-2') || b.phase.startsWith('11-modules-3');
    await setSess(b.qi, b.an);
    try {
      const r = await run(b.sql);
      if (b.phase === '12-refresh-views') console.log('  refresh views:', JSON.stringify(r.recordset?.[0] ?? {}));
      applied++;
    } catch (e) {
      const alive = (await rq('SELECT @@TRANCOUNT AS n')).recordset[0].n;
      if (isMod && b.phase.startsWith('11-modules-1') && alive === 1) { retry.push({ b, err: e.message }); continue; }
      throw new Error(`[${b.phase}] ${b.label}: ${e.message}  (tran alive=${alive})`);
    }
  }
  // multi-pass for views/functions that depend on each other
  for (let pass = 2; retry.length && pass <= 8; pass++) {
    const left = [];
    for (const { b, err } of retry.splice(0)) {
      await setSess(b.qi, b.an);
      try { await run(b.sql); applied++; } catch (e) { left.push({ b, err: e.message }); }
    }
    retry.push(...left);
    if (left.length) console.log(`  pass ${pass}: ${left.length} view/function(s) still waiting`);
  }
  if (retry.length) throw new Error('views/functions failed: ' + retry.map((r) => `${r.b.label}: ${r.err}`).join(' | '));
  await setSess(1, 1);
  console.log(`  applied ${applied}/${batches.length} batches in ${((Date.now() - t0) / 1000).toFixed(1)}s`);

  // ---------------- in-transaction verification (catalog of prod as it would be after commit)
  const after = await loadCatalog((s) => rq(s));
  const v = {};
  v.badDevRefs = after.modules.filter((m) => /non_trade_dev/i.test(m.definition ?? '')).map((m) => m.name);
  const aM = idx(after.modules, 'name');
  v.moduleMismatch = [];
  for (const m of applyMods) {
    const a = aM.get(lc(m.name));
    if (!a) { v.moduleMismatch.push(`${m.name}: MISSING`); continue; }
    // SQL Server stores "CREATE OR ALTER <kind>" as "CREATE   <kind>"; compare with that header unified, byte-exact otherwise
    const hdr = (s) => s.replace(/\r\n/g, '\n').replace(/\bCREATE\s+(?:OR\s+ALTER\s+)?(?=(?:PROCEDURE|PROC|VIEW|FUNCTION|TRIGGER)\b)/gi, 'CREATE ');
    const got = hdr(a.definition), want = hdr(m.text);
    if (got !== want) {
      let i = 0; while (i < got.length && i < want.length && got[i] === want[i]) i++;
      v.moduleMismatch.push(`${m.name}: text differs at ${i} (got len ${got.length}, sent len ${want.length}) got=${JSON.stringify(got.slice(Math.max(0, i - 15), i + 25))} sent=${JSON.stringify(want.slice(Math.max(0, i - 15), i + 25))}`);
    }
    if (a.qi !== m.qi || a.an !== m.an) v.moduleMismatch.push(`${m.name}: QI/ANSI ${a.qi}/${a.an} != ${m.qi}/${m.an}`);
  }
  const leftover = [];
  for (const d of dc.modules) {
    const a = aM.get(lc(d.name));
    if (!a) { leftover.push(`${d.name}: missing`); continue; }
    if (lc(d.name) === 'sp_nt_approvesupplierquotation') continue;   // intentional superset
    if (KEEP_PROD.has(lc(d.name)) || RENAME_BACK[lc(d.name)]) continue;   // intentional prod differences (checked separately below)
    if (normLiberal(a.definition) !== normLiberal(d.definition) || a.qi !== d.qi || a.an !== d.an) leftover.push(`${d.name}: still differs from Dev`);
  }
  v.moduleLeftover = leftover;
  const aT = idx(after.tables, 'name');
  v.tablesStillMissing = dc.tables.filter((t) => !aT.has(lc(t.name)) && !SKIP_TABLES.some((r) => r.test(t.name))).map((t) => t.name);
  const aC = idx(after.columns, 'tbl', 'col');
  v.colsMissing = dc.columns.filter((c) => aT.has(lc(c.tbl)) && !aC.has(key(c, 'tbl', 'col'))).map((c) => `${c.tbl}.${c.col}`);
  v.colsDiff = dc.columns.filter((c) => { const a = aC.get(key(c, 'tbl', 'col')); return a && ['typ', 'max_length', 'precision', 'scale', 'is_nullable', 'is_identity', 'is_computed'].some((f) => a[f] !== c[f]); }).map((c) => `${c.tbl}.${c.col}`);
  for (const w of ['defaults', 'checks', 'fks', 'indexes']) {
    const aset = new Set(after[w].map((r) => structFn[w](r).toLowerCase()));
    v[w + 'Missing'] = dc[w].filter((r) => aT.has(lc(r.tbl)) && !aset.has(structFn[w](r).toLowerCase())).map((r) => structFn[w](r));
  }
  // prod-kept modules must be byte-identical to what prod had before; the stock-type literal 'Asset' must appear nowhere in prod
  v.keptChanged = [...KEEP_PROD].filter((n) => { const a = aM.get(n), p = pM.get(n); return !a || !p || a.definition !== p.definition; });
  v.assetLiteral = after.modules.filter((m) => /stock_type[^\n]*'Asset'|IN \('Asset'|WHEN 'Asset'/.test(m.definition ?? '')).map((m) => m.name);
  v.nonRegularInventory = /NOT IN \('Non-Regular', 'Perishable'\)/.test(aM.get('sp_nt_getinventoryitems')?.definition ?? '');
  v.quotationHotfix = /\$\.forward_to/.test(aM.get('sp_nt_approvesupplierquotation')?.definition ?? '');
  v.stockTypes = (await rq('SELECT COUNT(*) n FROM dbo.stock_type_master')).recordset[0].n;
  if (SEEDS.has('hsn')) v.hsnRows = (await rq('SELECT COUNT(*) n FROM dbo.hsn_master')).recordset[0].n;
  if (SEEDS.has('cond')) v.condMissing = (await rq(`SELECT COUNT(*) n FROM [${DEV}].dbo.approval_condition_field s WHERE NOT EXISTS (SELECT 1 FROM dbo.approval_condition_field t WHERE t.entity_type = s.entity_type AND t.field_key = s.field_key)`)).recordset[0].n;
  if (SEEDS.has('screens')) v.screensMissing = (await rq(`SELECT COUNT(*) n FROM [${DEV}].dbo.screens s WHERE s.is_active='Y' AND NOT EXISTS (SELECT 1 FROM dbo.screens t WHERE t.screen_id = s.screen_id)`)).recordset[0].n;
  const bm = new Map(before.map((r) => [lc(r.name), r.n]));
  v.rowCountChanges = (await rq(Q_ROWS())).recordset.filter((r) => bm.has(lc(r.name)) && bm.get(lc(r.name)) !== r.n).map((r) => `${r.name}: ${bm.get(lc(r.name))} -> ${r.n}`);
  report = v;
  const seededTables = new Set([...(SEEDS.has('cond') ? ['approval_condition_field'] : []), ...(SEEDS.has('screens') ? ['screens'] : [])]);
  const unexpectedRowChanges = v.rowCountChanges.filter((s) => !seededTables.has(lc(s.split(':')[0])));
  const isSkipped = (s) => SKIPPED.some((k) => (/nt_user_permissions_json/i.test(s) && /nt_user_permissions_json/i.test(k)) || (/service_agreement CHECK/i.test(s) && k.includes(s.replace(/^.*? CHECK /, ''))));
  v.unexpectedChecksMissing = v.checksMissing.filter((s) => !isSkipped(s));
  v.unexpectedIndexesMissing = v.indexesMissing.filter((s) => !isSkipped(s));
  ok = v.badDevRefs.length === 0 && v.moduleMismatch.length === 0 && v.moduleLeftover.length === 0 && v.tablesStillMissing.length === 0 &&
    v.colsMissing.length === 0 && v.colsDiff.length === 0 && v.defaultsMissing.length === 0 && v.stockTypes === 7 &&
    v.unexpectedChecksMissing.length === 0 && v.unexpectedIndexesMissing.length === 0 && v.fksMissing.length === 0 &&
    v.keptChanged.length === 0 && v.assetLiteral.length === 0 && v.nonRegularInventory && v.quotationHotfix && unexpectedRowChanges.length === 0 &&
    (!SEEDS.has('hsn') || v.hsnRows === seedInfo.hsn) && (!SEEDS.has('cond') || v.condMissing === 0) && (!SEEDS.has('screens') || v.screensMissing === 0);
  // ---- runtime smoke test (dry run only): read-only Get* procs that are new/changed, on Dev vs prod-in-tx
  if (MODE === 'dry') {
    const cands = applyMods.filter((m) => m.type === 'P' && /^(sp_nt_Get|sp_get_)/i.test(m.name) && !/XACT_ABORT\s+ON/i.test(m.text) && !/Claim|Mark|Fire|Pending/i.test(m.name));
    const params = (await devP.request().query(`SELECT OBJECT_NAME(object_id) AS p, name FROM sys.parameters WHERE object_id IN (SELECT object_id FROM sys.procedures)`)).recordset;
    const pm = new Map(); for (const r of params) (pm.get(lc(r.p)) ?? pm.set(lc(r.p), []).get(lc(r.p))).push(r.name);
    const call = (m) => `SET NOCOUNT ON; EXEC dbo.${q(m.name)} ${(pm.get(lc(m.name)) ?? []).map((n) => `${n} = ${/jsoninput/i.test(n) ? "N'{}'" : 'NULL'}`).join(', ')};`;
    const smoke = { runDev: 0, bothOk: 0, bothErr: 0, prodOnlyErr: [], devOnlyErr: [], skipped: 0 };
    for (const m of cands) {
      let de = null, pe = null;
      try { await devP.request().batch(call(m)); } catch (e) { de = e.message; }
      try { await run(call(m)); } catch (e) { pe = e.message; }
      smoke.runDev++;
      if (pe && /transaction cannot be committed|cannot support operations that write to the log/i.test(pe)) { smoke.stoppedAt = m.name; break; }
      if (!de && !pe) smoke.bothOk++;
      else if (de && pe) { smoke.bothErr++; if (/invalid (column|object) name|could not find|must declare/i.test(pe) && pe !== de) smoke.prodOnlyErr.push(`${m.name}: ${pe}`); }
      else if (pe) smoke.prodOnlyErr.push(`${m.name}: ${pe}`);
      else smoke.devOnlyErr.push(`${m.name}: ${de}`);
    }
    smoke.candidates = cands.length;
    report.smoke = smoke;
    console.log('\nSMOKE TEST (Get* procs, new/changed; Dev vs prod-in-transaction):', JSON.stringify(smoke, null, 1));
  }
  console.log('\nVERIFICATION (inside the transaction):');
  const brief = Object.fromEntries(Object.entries(v).map(([k, x]) => [k, Array.isArray(x) && x.length > 6 ? [`(${x.length} items)`, ...x.slice(0, 4)] : x]));
  console.log(JSON.stringify(brief, null, 1));
} catch (e) {
  console.log('\nFAILED:', e.message);
}
if (MODE === 'commit' && ok) {
  await tx.commit();
  console.log('\n*** COMMITTED ***  total', ((Date.now() - t0) / 1000).toFixed(1), 's');
} else {
  await tx.rollback();
  console.log(`\n--- ROLLED BACK (${MODE === 'commit' ? 'verification not clean / error' : 'dry run'}) --- clean=${ok}`);
}
await devP.close(); await prodP.close();

function Q_ROWS() {
  return `SELECT t.name, SUM(p.rows) AS n FROM sys.tables t JOIN sys.partitions p ON p.object_id=t.object_id AND p.index_id IN (0,1) WHERE t.is_ms_shipped=0 GROUP BY t.name`;
}
