// READ-ONLY preflight: data conditions that could block or break individual sync steps.
import { connect, loadCatalog, DEV, PROD, idx, key, lc, devToProd } from './lib.mjs';
const dev = await connect(DEV), prod = await connect(PROD);
const dq = async (s) => (await dev.request().query(s)).recordset;
const pq = async (s) => (await prod.request().query(s)).recordset;

console.log('prod identity:', (await pq('SELECT DB_NAME() db')).map((r) => r.db).join());
const dc = await loadCatalog((s) => dev.request().query(s)), pc = await loadCatalog((s) => prod.request().query(s));
const dTables = new Set(dc.tables.map((t) => lc(t.name))), pTables = new Set(pc.tables.map((t) => lc(t.name)));
const pcols = idx(pc.columns, 'tbl', 'col');
const rc = new Map(pc.rowcounts.map((r) => [lc(r.name), r.n]));

console.log('\n## new columns on EXISTING prod tables: nullability / default / prod row count');
for (const c of dc.columns.filter((c) => pTables.has(lc(c.tbl)) && !pcols.has(key(c, 'tbl', 'col')))) {
  const blocker = !c.is_nullable && c.df_def == null && !c.is_identity && !c.is_computed && rc.get(lc(c.tbl)) > 0;
  console.log(`  ${c.tbl}.${c.col} ${c.typ}${c.max_length} ${c.is_nullable ? 'NULL' : 'NOT NULL'} default=${c.df_def ?? '-'} rows=${rc.get(lc(c.tbl))}${blocker ? '   <<< BLOCKER (NOT NULL, no default, table has rows)' : ''}${c.is_computed ? ' COMPUTED' : ''}${c.is_identity ? ' IDENTITY' : ''}`);
}

console.log('\n## stock types');
console.log(' dev stock_type_master:', JSON.stringify(await dq('SELECT stock_type_sno, stock_type_name, stock_type_desc, is_system, is_active, created_by FROM dbo.stock_type_master ORDER BY stock_type_sno')));
console.log(' prod subcategory_master distinct subcat_stock_type:', JSON.stringify(await pq('SELECT subcat_stock_type, COUNT(*) n FROM dbo.subcategory_master GROUP BY subcat_stock_type')));
console.log(' prod CK on subcategory_master:', JSON.stringify(await pq(`SELECT name, definition FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID('dbo.subcategory_master')`)));

console.log('\n## nt_user_permissions_json duplicate login_id (blocks the unique filtered index)');
console.log(JSON.stringify(await pq('SELECT login_id, COUNT(*) n FROM dbo.nt_user_permissions_json WHERE login_id IS NOT NULL GROUP BY login_id HAVING COUNT(*)>1')));

console.log('\n## nt_supplier_login in prod: UQ + duplicate emails');
console.log(JSON.stringify(await pq(`SELECT i.name, i.is_unique_constraint FROM sys.indexes i WHERE i.object_id=OBJECT_ID('dbo.nt_supplier_login') AND i.name LIKE '%email%'`)));

console.log('\n## indexes/stats on the 4 notification columns being widened (prod)');
console.log(JSON.stringify(await pq(`SELECT OBJECT_NAME(ic.object_id) tbl, i.name idx, c.name col FROM sys.index_columns ic JOIN sys.indexes i ON i.object_id=ic.object_id AND i.index_id=ic.index_id
  JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id WHERE OBJECT_NAME(ic.object_id) IN ('nt_notifications','nt_notification_history') AND c.name IN ('title','message')`)));
console.log(' service_agreement.vendor_sno part of index?', JSON.stringify(await pq(`SELECT i.name, i.is_primary_key FROM sys.index_columns ic JOIN sys.indexes i ON i.object_id=ic.object_id AND i.index_id=ic.index_id JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id WHERE ic.object_id=OBJECT_ID('dbo.service_agreement') AND c.name='vendor_sno'`)));

console.log('\n## new tables: computed columns / defaults / checks that call functions or other objects');
const newT = dc.tables.filter((t) => !pTables.has(lc(t.name))).map((t) => lc(t.name));
const sus = (s) => /\bdbo\.|fn_|\[fn_|next value for/i.test(s ?? '');
for (const c of dc.columns.filter((c) => newT.includes(lc(c.tbl)))) {
  if (c.is_computed && sus(c.comp_def)) console.log('  computed:', c.tbl, c.col, c.comp_def);
  if (sus(c.df_def)) console.log('  default :', c.tbl, c.col, c.df_def);
}
for (const k of dc.checks.filter((k) => newT.includes(lc(k.tbl)) && sus(k.definition))) console.log('  check   :', k.tbl, k.name, k.definition);
console.log('  disabled/untrusted checks or FKs on new tables:', dc.checks.filter((k) => newT.includes(lc(k.tbl)) && (k.is_disabled || k.is_not_trusted)).length, dc.fks.filter((k) => newT.includes(lc(k.tbl)) && k.is_disabled).length);
console.log('  unsupported column types in new tables:', [...new Set(dc.columns.filter((c) => newT.includes(lc(c.tbl))).map((c) => c.typ.toLowerCase()))].join(', '));
console.log('  columns with non-default collation in new tables:', dc.columns.filter((c) => newT.includes(lc(c.tbl)) && c.collation_name && c.collation_name !== 'SQL_Latin1_General_CP1_CI_AS').length);

console.log('\n## Dev modules: encrypted (NULL definition)?', dc.modules.filter((m) => !m.definition).map((m) => m.name));
console.log('## Dev-only extras: bk_ tables:', dc.tables.filter((t) => /^bk_/i.test(t.name)).map((t) => t.name));
console.log('## prod blocking sessions right now:', JSON.stringify(await pq(`SELECT COUNT(*) AS blocked FROM sys.dm_exec_requests WHERE blocking_session_id <> 0`)));
console.log('## prod active user sessions:', JSON.stringify(await pq(`SELECT COUNT(*) AS n FROM sys.dm_exec_sessions WHERE is_user_process=1 AND database_id=DB_ID()`)));
await dev.close(); await prod.close();
