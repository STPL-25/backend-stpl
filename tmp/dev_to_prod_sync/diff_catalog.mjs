// READ-ONLY catalog comparison: Non_trade_Dev (source) vs Non_Trade (production target).
// Only SELECTs against system catalogs. Never prints credentials.
import { createRequire } from 'node:module';
import fs from 'node:fs';
const require = createRequire('E:/non_trade_new1/backend-stpl/package.json');
const sql = require('mssql');
const dotenv = require('dotenv');
const SCR = 'C:/Users/SPACES~1/AppData/Local/Temp/claude/a29dd9b6f5d23173/57cc9091-38b1-4190-81a7-fbdbc3d48c44/scratchpad';

const env = dotenv.parse(fs.readFileSync('E:/non_trade_new1/backend-stpl/.env'));
const base = {
  user: env.DB_USER, password: env.DB_USER_PASSWORD, server: env.SERVER,
  port: parseInt(env.DB_PORT) || 1433,
  options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 15000, requestTimeout: 120000, pool: { max: 2, min: 0, idleTimeoutMillis: 5000 },
};
const DEV = 'Non_trade_Dev', PROD = 'Non_Trade';
const connect = async (database) => { const p = new sql.ConnectionPool({ ...base, database }); await p.connect(); return p; };

const Q = {
  ident: `SELECT DB_NAME() AS db, @@SERVERNAME AS srv`,
  modules: `
    SELECT s.name AS sch, o.name, RTRIM(o.type) AS type, o.modify_date, o.create_date,
           m.definition, m.uses_quoted_identifier AS qi, m.uses_ansi_nulls AS an,
           CASE WHEN o.type='TR' THEN OBJECT_NAME(o.parent_object_id) END AS parent
    FROM sys.objects o
    JOIN sys.schemas s ON s.schema_id=o.schema_id
    JOIN sys.sql_modules m ON m.object_id=o.object_id
    WHERE o.is_ms_shipped=0 AND o.type IN ('P','V','FN','IF','TF','TR')`,
  tables: `SELECT s.name AS sch, t.name FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id WHERE t.is_ms_shipped=0`,
  columns: `
    SELECT s.name AS sch, t.name AS tbl, c.name AS col, c.column_id, TYPE_NAME(c.user_type_id) AS typ,
           c.max_length, c.precision, c.scale, c.is_nullable, c.is_identity, c.is_computed,
           cc.definition AS comp_def, c.collation_name
    FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id
    JOIN sys.columns c ON c.object_id=t.object_id
    LEFT JOIN sys.computed_columns cc ON cc.object_id=c.object_id AND cc.column_id=c.column_id
    WHERE t.is_ms_shipped=0`,
  defaults: `
    SELECT s.name AS sch, t.name AS tbl, c.name AS col, d.definition
    FROM sys.default_constraints d JOIN sys.tables t ON t.object_id=d.parent_object_id
    JOIN sys.schemas s ON s.schema_id=t.schema_id
    JOIN sys.columns c ON c.object_id=d.parent_object_id AND c.column_id=d.parent_column_id`,
  checks: `
    SELECT s.name AS sch, t.name AS tbl, k.name, k.definition, k.is_disabled
    FROM sys.check_constraints k JOIN sys.tables t ON t.object_id=k.parent_object_id
    JOIN sys.schemas s ON s.schema_id=t.schema_id`,
  fks: `
    SELECT s.name AS sch, t.name AS tbl, f.name,
           (SELECT STRING_AGG(pc.name, ',') WITHIN GROUP (ORDER BY fc.constraint_column_id)
              FROM sys.foreign_key_columns fc JOIN sys.columns pc ON pc.object_id=fc.parent_object_id AND pc.column_id=fc.parent_column_id
             WHERE fc.constraint_object_id=f.object_id) AS cols,
           rt.name AS ref_tbl,
           (SELECT STRING_AGG(rc.name, ',') WITHIN GROUP (ORDER BY fc.constraint_column_id)
              FROM sys.foreign_key_columns fc JOIN sys.columns rc ON rc.object_id=fc.referenced_object_id AND rc.column_id=fc.referenced_column_id
             WHERE fc.constraint_object_id=f.object_id) AS ref_cols,
           f.delete_referential_action AS del_act, f.update_referential_action AS upd_act, f.is_disabled
    FROM sys.foreign_keys f JOIN sys.tables t ON t.object_id=f.parent_object_id
    JOIN sys.schemas s ON s.schema_id=t.schema_id
    JOIN sys.tables rt ON rt.object_id=f.referenced_object_id`,
  indexes: `
    SELECT s.name AS sch, t.name AS tbl, i.name, i.type_desc, i.is_unique, i.is_primary_key, i.is_unique_constraint,
           i.filter_definition,
           (SELECT STRING_AGG(c.name + CASE WHEN ic.is_descending_key=1 THEN ' DESC' ELSE '' END, ',') WITHIN GROUP (ORDER BY ic.key_ordinal)
              FROM sys.index_columns ic JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
             WHERE ic.object_id=i.object_id AND ic.index_id=i.index_id AND ic.is_included_column=0 AND ic.key_ordinal>0) AS key_cols,
           (SELECT STRING_AGG(c.name, ',') WITHIN GROUP (ORDER BY c.name)
              FROM sys.index_columns ic JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
             WHERE ic.object_id=i.object_id AND ic.index_id=i.index_id AND ic.is_included_column=1) AS incl_cols
    FROM sys.indexes i JOIN sys.tables t ON t.object_id=i.object_id JOIN sys.schemas s ON s.schema_id=t.schema_id
    WHERE t.is_ms_shipped=0 AND i.type>0`,
  sequences: `SELECT s.name AS sch, q.name, TYPE_NAME(q.user_type_id) AS typ, CAST(q.start_value AS varchar(40)) AS start_value, CAST(q.increment AS varchar(40)) AS inc FROM sys.sequences q JOIN sys.schemas s ON s.schema_id=q.schema_id`,
  synonyms: `SELECT s.name AS sch, y.name, y.base_object_name FROM sys.synonyms y JOIN sys.schemas s ON s.schema_id=y.schema_id`,
  types: `SELECT s.name AS sch, t.name, t.is_table_type, TYPE_NAME(t.system_type_id) AS base FROM sys.types t JOIN sys.schemas s ON s.schema_id=t.schema_id WHERE t.is_user_defined=1`,
  xdb: `SELECT DISTINCT OBJECT_SCHEMA_NAME(referencing_id) AS sch, OBJECT_NAME(referencing_id) AS name, referenced_database_name AS db
        FROM sys.sql_expression_dependencies WHERE referenced_database_name IS NOT NULL`,
  rowcounts: `SELECT s.name AS sch, t.name, SUM(p.rows) AS n FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id
              JOIN sys.partitions p ON p.object_id=t.object_id AND p.index_id IN (0,1) GROUP BY s.name, t.name`,
};

const load = async (db) => {
  const pool = await connect(db);
  const out = {};
  for (const [k, q] of Object.entries(Q)) out[k] = (await pool.request().query(q)).recordset;
  await pool.close();
  return out;
};

const [dev, prod] = [await load(DEV), await load(PROD)];
console.log('connected to:', dev.ident[0].db, '&', prod.ident[0].db, 'on', dev.ident[0].srv);

const lc = (s) => String(s ?? '').toLowerCase();
const key = (r, ...f) => f.map((x) => lc(r[x])).join('|');
const norm = (d) => String(d ?? '').replace(/non_trade_dev/gi, 'Non_Trade').replace(/\r\n/g, '\n')
  .replace(/\bCREATE\s+OR\s+ALTER\s+(PROCEDURE|PROC|VIEW|FUNCTION|TRIGGER)\b/i, 'CREATE $1')
  .replace(/\bCREATE\s+(PROC)\b/i, 'CREATE PROCEDURE')
  .replace(/\s+/g, ' ').trim();
const devRef = /non_trade_dev/i;

const idx = (rows, ...f) => new Map(rows.map((r) => [key(r, ...f), r]));
const R = {};

// ---- modules
{
  const dm = idx(dev.modules, 'sch', 'name'), pm = idx(prod.modules, 'sch', 'name');
  const missing = [], differs = [], same = [], prodOnly = [], prodNewer = [];
  for (const [k, d] of dm) {
    const p = pm.get(k);
    if (!p) { missing.push({ k, type: d.type }); continue; }
    if (norm(d.definition) === norm(p.definition) && d.qi === p.qi && d.an === p.an) same.push(k);
    else {
      const e = { k, type: d.type, devMod: d.modify_date, prodMod: p.modify_date, qiDiff: d.qi !== p.qi || d.an !== p.an };
      differs.push(e);
      if (p.modify_date > d.modify_date) prodNewer.push(e);
    }
  }
  for (const [k, p] of pm) if (!dm.has(k)) prodOnly.push({ k, type: p.type, mod: p.modify_date });
  R.modules = { missing, differs, same: same.length, prodOnly, prodNewer };
  R.prodDevRefs = prod.modules.filter((m) => devRef.test(m.definition)).map((m) => `${m.sch}.${m.name}(${m.type})`);
  R.devDevRefs = dev.modules.filter((m) => devRef.test(m.definition)).length;
}
// ---- tables / columns
{
  const dt = idx(dev.tables, 'sch', 'name'), pt = idx(prod.tables, 'sch', 'name');
  R.tablesMissing = [...dt.keys()].filter((k) => !pt.has(k));
  R.tablesProdOnly = [...pt.keys()].filter((k) => !dt.has(k));
  const dc = idx(dev.columns, 'sch', 'tbl', 'col'), pc = idx(prod.columns, 'sch', 'tbl', 'col');
  const colsMissing = [], colsDiff = [], colsProdOnly = [];
  for (const [k, d] of dc) {
    if (!pt.has(key(d, 'sch', 'tbl'))) continue; // whole table missing, reported above
    const p = pc.get(k);
    if (!p) { colsMissing.push(k); continue; }
    const diffs = [];
    for (const f of ['typ', 'max_length', 'precision', 'scale', 'is_nullable', 'is_identity', 'is_computed'])
      if (d[f] !== p[f]) diffs.push(`${f}: dev=${d[f]} prod=${p[f]}`);
    if (d.is_computed && norm(d.comp_def) !== norm(p.comp_def)) diffs.push('computed def');
    if (diffs.length) colsDiff.push({ k, diffs });
  }
  for (const [k, p] of pc) if (dt.has(key(p, 'sch', 'tbl')) && !dc.has(k)) colsProdOnly.push(k);
  R.colsMissing = colsMissing; R.colsDiff = colsDiff; R.colsProdOnly = colsProdOnly;
}
// ---- constraints / indexes (structural, never by auto-generated name)
const struct = {
  defaults: (r) => `${r.sch}.${r.tbl}.${r.col} := ${norm(r.definition)}`,
  checks: (r) => `${r.sch}.${r.tbl} CHECK ${norm(r.definition)}`,
  fks: (r) => `${r.sch}.${r.tbl}(${r.cols}) -> ${r.ref_tbl}(${r.ref_cols}) del=${r.del_act} upd=${r.upd_act}`,
  indexes: (r) => `${r.sch}.${r.tbl} ${r.is_primary_key ? 'PK' : r.is_unique_constraint ? 'UQ' : r.is_unique ? 'UIX' : 'IX'} ${r.type_desc} (${r.key_cols}) incl(${r.incl_cols ?? ''}) where(${r.filter_definition ?? ''})`,
};
for (const [what, fn] of Object.entries(struct)) {
  const dTables = new Set(dev.tables.map((t) => key(t, 'sch', 'name'))), pTables = new Set(prod.tables.map((t) => key(t, 'sch', 'name')));
  const dset = new Map(dev[what].map((r) => [lc(fn(r)), { s: fn(r), name: r.name, tbl: key(r, 'sch', 'tbl') }]));
  const pset = new Map(prod[what].map((r) => [lc(fn(r)), { s: fn(r), name: r.name }]));
  R[what + 'Missing'] = [...dset].filter(([k, v]) => !pset.has(k) && pTables.has(v.tbl)).map(([, v]) => v.s);
  R[what + 'MissingOnNewTables'] = [...dset].filter(([k, v]) => !pset.has(k) && !pTables.has(v.tbl)).length;
  R[what + 'ProdOnly'] = [...pset].filter(([k]) => !dset.has(k)).map(([, v]) => v.s);
}
for (const w of ['sequences', 'synonyms', 'types']) {
  const d = idx(dev[w], 'sch', 'name'), p = idx(prod[w], 'sch', 'name');
  R[w + 'Missing'] = [...d.keys()].filter((k) => !p.has(k));
  R[w + 'ProdOnly'] = [...p.keys()].filter((k) => !d.has(k));
}
R.prodXdb = prod.xdb.filter((x) => lc(x.db) !== lc(PROD)).map((x) => `${x.sch}.${x.name} -> ${x.db}`);
R.prodDevRefsOther = {
  defaults: prod.defaults.filter((r) => devRef.test(r.definition)).length,
  checks: prod.checks.filter((r) => devRef.test(r.definition)).length,
  computed: prod.columns.filter((r) => devRef.test(r.comp_def ?? '')).length,
  synonyms: prod.synonyms.filter((r) => devRef.test(r.base_object_name)).length,
};
R.counts = { devTables: dev.tables.length, prodTables: prod.tables.length, devModules: dev.modules.length, prodModules: prod.modules.length };

fs.writeFileSync(`${SCR}/diff_result.json`, JSON.stringify(R, null, 1));
// Console summary
const show = (t, a, n = 25) => console.log(`\n## ${t}: ${a.length}${a.length ? '\n  ' + a.slice(0, n).map((x) => (typeof x === 'string' ? x : JSON.stringify(x))).join('\n  ') + (a.length > n ? `\n  ...(+${a.length - n} more)` : '') : ''}`);
console.log('counts', R.counts, 'identical modules:', R.modules.same);
show('modules MISSING in prod', R.modules.missing.map((m) => `${m.k} [${m.type}]`), 200);
show('modules DIFFERENT (dev vs prod, after Non_trade_Dev->Non_Trade)', R.modules.differs.map((m) => `${m.k} [${m.type}] dev=${m.devMod.toISOString().slice(0, 10)} prod=${m.prodMod.toISOString().slice(0, 10)}${m.qiDiff ? ' QI/ANSI' : ''}`), 300);
show('  of which PROD is NEWER than dev (possible prod-only hotfix!)', R.modules.prodNewer.map((m) => `${m.k} dev=${m.devMod.toISOString()} prod=${m.prodMod.toISOString()}`), 100);
show('modules only in prod', R.modules.prodOnly.map((m) => `${m.k} [${m.type}] ${m.mod.toISOString().slice(0, 10)}`), 60);
show('PROD modules that mention Non_trade_Dev today', R.prodDevRefs, 60);
console.log('Dev modules that mention Non_trade_Dev (will be rewritten):', R.devDevRefs);
show('cross-db refs in prod modules (not Non_Trade)', R.prodXdb, 30);
console.log('other prod objects mentioning Non_trade_Dev:', R.prodDevRefsOther);
show('tables missing in prod', R.tablesMissing, 100);
show('tables only in prod', R.tablesProdOnly, 60);
show('columns missing in prod (existing tables)', R.colsMissing, 100);
show('columns that differ', R.colsDiff.map((c) => `${c.k}: ${c.diffs.join('; ')}`), 100);
show('columns only in prod', R.colsProdOnly, 60);
for (const w of ['defaults', 'checks', 'fks', 'indexes']) {
  show(`${w} missing in prod (on existing tables)`, R[w + 'Missing'], 40);
  console.log(`  (${w} on tables missing in prod: ${R[w + 'MissingOnNewTables']})`);
}
for (const w of ['sequences', 'synonyms', 'types']) show(`${w} missing in prod`, R[w + 'Missing'], 20);
