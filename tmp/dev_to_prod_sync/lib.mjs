// Shared helpers: connections, catalog loading, normalisation, DDL builders.
import { createRequire } from 'node:module';
import fs from 'node:fs';
const require = createRequire('E:/non_trade_new1/backend-stpl/package.json');
export const sql = require('mssql');
const dotenv = require('dotenv');
export const SCR = 'C:/Users/SPACES~1/AppData/Local/Temp/claude/a29dd9b6f5d23173/57cc9091-38b1-4190-81a7-fbdbc3d48c44/scratchpad';
export const DEV = 'Non_trade_Dev', PROD = 'Non_Trade';

const env = dotenv.parse(fs.readFileSync('E:/non_trade_new1/backend-stpl/.env'));
const base = {
  user: env.DB_USER, password: env.DB_USER_PASSWORD, server: env.SERVER, port: parseInt(env.DB_PORT) || 1433,
  options: { trustServerCertificate: true, enableArithAbort: true },
  connectionTimeout: 15000, requestTimeout: 300000, pool: { max: 2, min: 0, idleTimeoutMillis: 5000 },
};
export const connect = async (database) => { const p = new sql.ConnectionPool({ ...base, database }); await p.connect(); return p; };

export const lc = (s) => String(s ?? '').toLowerCase();
export const key = (r, ...f) => f.map((x) => lc(r[x])).join('|');
export const idx = (rows, ...f) => new Map(rows.map((r) => [key(r, ...f), r]));
export const q = (n) => `[${String(n).replace(/\]/g, ']]')}]`;

// textual normalisation used to decide "same module" (liberal: header verb, brackets, whitespace, db name)
export const devToProd = (d) => String(d ?? '').replace(/non_trade_dev/gi, 'Non_Trade');
export const normLiberal = (d) => devToProd(d).replace(/\r\n/g, '\n')
  .replace(/\b(CREATE\s+OR\s+ALTER|CREATE|ALTER)\s+(PROCEDURE|PROC|VIEW|FUNCTION|TRIGGER)\b/i, 'CREATE $2')
  .replace(/\bCREATE\s+PROC\b/i, 'CREATE PROCEDURE')
  .replace(/\[dbo\]\./gi, 'dbo.').replace(/[\[\]]/g, '')
  .replace(/\s+/g, ' ').trim();

// Turn any module text into CREATE OR ALTER <kind> ... skipping leading comments.
export function toCreateOrAlter(def) {
  let i = 0; const n = def.length;
  while (i < n) {
    if (/\s/.test(def[i])) i++;
    else if (def.startsWith('--', i)) { const j = def.indexOf('\n', i); i = j < 0 ? n : j + 1; }
    else if (def.startsWith('/*', i)) { const j = def.indexOf('*/', i + 2); i = j < 0 ? n : j + 2; }
    else break;
  }
  const rest = def.slice(i);
  const m = /^(?:CREATE\s+OR\s+ALTER|CREATE|ALTER)\s+(PROCEDURE|PROC|VIEW|FUNCTION|TRIGGER)\b/i.exec(rest);
  if (!m) throw new Error('no CREATE/ALTER header found: ' + rest.slice(0, 80));
  return def.slice(0, i) + 'CREATE OR ALTER ' + m[1] + rest.slice(m[0].length);
}

export const Q = {
  ident: `SELECT DB_NAME() AS db, @@SERVERNAME AS srv`,
  modules: `
    SELECT s.name AS sch, o.name, RTRIM(o.type) AS type, o.modify_date, m.definition, m.uses_quoted_identifier AS qi, m.uses_ansi_nulls AS an,
           CASE WHEN o.type='TR' THEN OBJECT_NAME(o.parent_object_id) END AS parent
    FROM sys.objects o JOIN sys.schemas s ON s.schema_id=o.schema_id JOIN sys.sql_modules m ON m.object_id=o.object_id
    WHERE o.is_ms_shipped=0 AND o.type IN ('P','V','FN','IF','TF','TR')`,
  tables: `SELECT s.name AS sch, t.name FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id WHERE t.is_ms_shipped=0`,
  columns: `
    SELECT s.name AS sch, t.name AS tbl, c.name AS col, c.column_id, TYPE_NAME(c.user_type_id) AS typ,
           c.max_length, c.precision, c.scale, c.is_nullable, c.is_identity, c.is_computed,
           CAST(ic.seed_value AS varchar(40)) AS id_seed, CAST(ic.increment_value AS varchar(40)) AS id_inc,
           cc.definition AS comp_def, cc.is_persisted, c.collation_name,
           d.name AS df_name, d.definition AS df_def
    FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id JOIN sys.columns c ON c.object_id=t.object_id
    LEFT JOIN sys.identity_columns ic ON ic.object_id=c.object_id AND ic.column_id=c.column_id
    LEFT JOIN sys.computed_columns cc ON cc.object_id=c.object_id AND cc.column_id=c.column_id
    LEFT JOIN sys.default_constraints d ON d.parent_object_id=c.object_id AND d.parent_column_id=c.column_id
    WHERE t.is_ms_shipped=0`,
  defaults: `
    SELECT s.name AS sch, t.name AS tbl, c.name AS col, d.name, d.definition
    FROM sys.default_constraints d JOIN sys.tables t ON t.object_id=d.parent_object_id JOIN sys.schemas s ON s.schema_id=t.schema_id
    JOIN sys.columns c ON c.object_id=d.parent_object_id AND c.column_id=d.parent_column_id`,
  checks: `
    SELECT s.name AS sch, t.name AS tbl, k.name, k.definition, k.is_disabled, k.is_not_trusted
    FROM sys.check_constraints k JOIN sys.tables t ON t.object_id=k.parent_object_id JOIN sys.schemas s ON s.schema_id=t.schema_id`,
  fks: `
    SELECT s.name AS sch, t.name AS tbl, f.name,
           (SELECT STRING_AGG(pc.name, ',') WITHIN GROUP (ORDER BY fc.constraint_column_id) FROM sys.foreign_key_columns fc
              JOIN sys.columns pc ON pc.object_id=fc.parent_object_id AND pc.column_id=fc.parent_column_id WHERE fc.constraint_object_id=f.object_id) AS cols,
           rt.name AS ref_tbl,
           (SELECT STRING_AGG(rc.name, ',') WITHIN GROUP (ORDER BY fc.constraint_column_id) FROM sys.foreign_key_columns fc
              JOIN sys.columns rc ON rc.object_id=fc.referenced_object_id AND rc.column_id=fc.referenced_column_id WHERE fc.constraint_object_id=f.object_id) AS ref_cols,
           f.delete_referential_action AS del_act, f.update_referential_action AS upd_act, f.is_disabled
    FROM sys.foreign_keys f JOIN sys.tables t ON t.object_id=f.parent_object_id JOIN sys.schemas s ON s.schema_id=t.schema_id
    JOIN sys.tables rt ON rt.object_id=f.referenced_object_id`,
  indexes: `
    SELECT s.name AS sch, t.name AS tbl, i.name, i.type_desc, i.is_unique, i.is_primary_key, i.is_unique_constraint, i.filter_definition, i.is_disabled,
           (SELECT STRING_AGG(c.name + CASE WHEN ic.is_descending_key=1 THEN ' DESC' ELSE '' END, ',') WITHIN GROUP (ORDER BY ic.key_ordinal)
              FROM sys.index_columns ic JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
             WHERE ic.object_id=i.object_id AND ic.index_id=i.index_id AND ic.is_included_column=0 AND ic.key_ordinal>0) AS key_cols,
           (SELECT STRING_AGG(c.name, ',') WITHIN GROUP (ORDER BY c.name) FROM sys.index_columns ic JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
             WHERE ic.object_id=i.object_id AND ic.index_id=i.index_id AND ic.is_included_column=1) AS incl_cols
    FROM sys.indexes i JOIN sys.tables t ON t.object_id=i.object_id JOIN sys.schemas s ON s.schema_id=t.schema_id
    WHERE t.is_ms_shipped=0 AND i.type>0`,
  sequences: `SELECT s.name AS sch, q.name FROM sys.sequences q JOIN sys.schemas s ON s.schema_id=q.schema_id`,
  synonyms: `SELECT s.name AS sch, y.name, y.base_object_name FROM sys.synonyms y JOIN sys.schemas s ON s.schema_id=y.schema_id`,
  rowcounts: `SELECT s.name AS sch, t.name, SUM(p.rows) AS n FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id
              JOIN sys.partitions p ON p.object_id=t.object_id AND p.index_id IN (0,1) GROUP BY s.name, t.name`,
};

export async function loadCatalog(run, which = Object.keys(Q)) {
  const out = {};
  for (const k of which) out[k] = (await run(Q[k])).recordset;
  return out;
}

// ---------- structural keys ----------
export const structFn = {
  defaults: (r) => `${r.sch}.${r.tbl}.${r.col} := ${devToProd(r.definition)}`,
  checks: (r) => `${r.sch}.${r.tbl} CHECK ${devToProd(r.definition)}`,
  fks: (r) => `${r.sch}.${r.tbl}(${r.cols}) -> ${r.ref_tbl}(${r.ref_cols}) del=${r.del_act} upd=${r.upd_act}`,
  indexes: (r) => `${r.sch}.${r.tbl} ${r.is_primary_key ? 'PK' : r.is_unique_constraint ? 'UQ' : r.is_unique ? 'UIX' : 'IX'} ${r.type_desc} (${r.key_cols}) incl(${r.incl_cols ?? ''}) where(${r.filter_definition ?? ''})`,
};

// ---------- DDL builders ----------
const AUTO = /^(PK|UQ|DF|CK|FK)__.+_[0-9A-F]{8,16}$/i;
export const isAuto = (n) => AUTO.test(n ?? '');

export function typeSql(c) {
  const t = c.typ.toLowerCase();
  switch (t) {
    case 'varchar': case 'char': case 'varbinary': case 'binary': return `${t}(${c.max_length === -1 ? 'max' : c.max_length})`;
    case 'nvarchar': case 'nchar': return `${t}(${c.max_length === -1 ? 'max' : c.max_length / 2})`;
    case 'decimal': case 'numeric': return `${t}(${c.precision},${c.scale})`;
    case 'datetime2': case 'datetimeoffset': case 'time': return `${t}(${c.scale})`;
    case 'float': return c.precision === 53 ? 'float' : `float(${c.precision})`;
    default: return t;
  }
}
export function colDef(c, { forAdd = false } = {}) {
  if (c.is_computed) return `${q(c.col)} AS ${devToProd(c.comp_def)}${c.is_persisted ? ' PERSISTED' : ''}`;
  let s = `${q(c.col)} ${typeSql(c)}`;
  if (c.collation_name && c.collation_name !== 'SQL_Latin1_General_CP1_CI_AS' && /char|text/i.test(c.typ)) s += ` COLLATE ${c.collation_name}`;
  if (c.is_identity) s += ` IDENTITY(${c.id_seed},${c.id_inc})`;
  s += c.is_nullable ? ' NULL' : ' NOT NULL';
  if (c.df_def != null) s += `${isAuto(c.df_name) ? '' : ` CONSTRAINT ${q(c.df_name)}`} DEFAULT ${devToProd(c.df_def)}`;
  return s;
}
const keyList = (s) => String(s ?? '').split(',').map((p) => { const m = /^(.*?)( DESC)?$/.exec(p); return q(m[1]) + (m[2] ? ' DESC' : ''); }).join(', ');
export const colList = (s) => String(s ?? '').split(',').map((p) => q(p)).join(', ');

export function indexDdl(i, { inline = false } = {}) {
  const cl = /^CLUSTERED/i.test(i.type_desc) ? 'CLUSTERED' : 'NONCLUSTERED';
  if (i.is_primary_key) return `${isAuto(i.name) ? '' : `CONSTRAINT ${q(i.name)} `}PRIMARY KEY ${cl} (${keyList(i.key_cols)})`;
  if (i.is_unique_constraint) return `${isAuto(i.name) ? '' : `CONSTRAINT ${q(i.name)} `}UNIQUE ${cl} (${keyList(i.key_cols)})`;
  return `CREATE ${i.is_unique ? 'UNIQUE ' : ''}${cl} INDEX ${q(i.name)} ON ${q(i.sch)}.${q(i.tbl)} (${keyList(i.key_cols)})` +
    (i.incl_cols ? ` INCLUDE (${colList(i.incl_cols)})` : '') + (i.filter_definition ? ` WHERE ${devToProd(i.filter_definition)}` : '');
}
export const fkDdl = (f) => {
  const act = ['NO ACTION', 'CASCADE', 'SET NULL', 'SET DEFAULT'];
  return `ALTER TABLE ${q(f.sch)}.${q(f.tbl)} ADD ${isAuto(f.name) ? '' : `CONSTRAINT ${q(f.name)} `}FOREIGN KEY (${colList(f.cols)}) REFERENCES ${q(f.sch)}.${q(f.ref_tbl)} (${colList(f.ref_cols)}) ON DELETE ${act[f.del_act]} ON UPDATE ${act[f.upd_act]};`;
};
export const checkDdl = (c) => `ALTER TABLE ${q(c.sch)}.${q(c.tbl)} ADD ${isAuto(c.name) ? '' : `CONSTRAINT ${q(c.name)} `}CHECK ${devToProd(c.definition)};`;
