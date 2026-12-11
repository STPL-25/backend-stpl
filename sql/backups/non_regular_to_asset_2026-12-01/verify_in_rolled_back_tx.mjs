// Dry-runs sql/176_stock_type_non_regular_to_asset.sql (and its ROLLBACK.sql) against Non_trade_Dev inside
// transactions that are ALWAYS rolled back - nothing is left behind.
//   node verify_in_rolled_back_tx.mjs
// Every case re-applies the migration in its own transaction (a proc with BEGIN TRAN..CATCH ROLLBACK ends the
// outer test transaction on error, so one expected error per case).
import { createRequire } from 'node:module';
import fs from 'node:fs';
const require = createRequire('E:/non_trade_new1/backend-stpl/package.json');
const sql = require('mssql');
const env = require('dotenv').parse(fs.readFileSync('E:/non_trade_new1/backend-stpl/.env'));
const DIR = 'E:/non_trade_new1/backend-stpl/sql';
const BK = `${DIR}/backups/non_regular_to_asset_2026-12-01`;
const NAMES = ['sp_nt_AutoCreateStockIssueFromGRN', 'sp_nt_CreateAssetRequest', 'sp_nt_CreateSubCategoryRecords', 'sp_nt_GetAssetRegister',
  'sp_nt_GetBusinessDashboard', 'sp_nt_GetGRNsForAssetTags', 'sp_nt_GetInventoryItems'];

const pool = new sql.ConnectionPool({
  user: env.DB_USER, password: env.DB_USER_PASSWORD, server: env.SERVER, port: parseInt(env.DB_PORT) || 1433, database: 'Non_trade_Dev',
  options: { trustServerCertificate: true, enableArithAbort: true }, connectionTimeout: 15000, requestTimeout: 120000, pool: { max: 2, min: 0 },
});
await pool.connect();

const batchesOf = (file) => fs.readFileSync(file, 'utf8').split(/^\s*GO\s*$/gim).map((b) => b.trim())
  .filter((b) => b.split('\n').some((l) => l.trim() && !l.trim().startsWith('--')));
const MIGRATION = batchesOf(`${DIR}/176_stock_type_non_regular_to_asset.sql`);
const ROLLBACK = batchesOf(`${BK}/ROLLBACK.sql`);

let failures = 0;
const check = (ok, msg) => { console.log(`  ${ok ? 'PASS' : 'FAIL'}  ${msg}`); if (!ok) failures++; };

async function runCase(title, fn) {
  console.log(`\n== ${title}`);
  const tx = new sql.Transaction(pool);
  await tx.begin();
  const q = async (s) => (await new sql.Request(tx).query(s)).recordset;
  const exec = async (proc, json) => {
    const r = new sql.Request(tx);
    if (json !== undefined) r.input('jsonInput', sql.NVarChar(sql.MAX), json);
    return (await r.execute(`dbo.${proc}`)).recordsets;
  };
  const apply = async (batches) => { for (const b of batches) await new sql.Request(tx).batch(b); };
  try {
    check((await q('SELECT DB_NAME() d'))[0].d === 'Non_trade_Dev', 'connected to Non_trade_Dev');
    await fn({ q, exec, apply });
  } catch (e) {
    console.log('  FAIL  unexpected error:', e.message); failures++;
  } finally {
    try { await tx.rollback(); } catch { /* the proc already ended the transaction */ }
  }
  const tc = (await pool.request().query('SELECT @@TRANCOUNT t')).recordset[0].t;
  check(tc === 0, 'rolled back (nothing left behind)');
}

const J = (x) => JSON.stringify(x);
const defOf = async (q, n) => (await q(`SELECT OBJECT_DEFINITION(OBJECT_ID('dbo.${n}')) d`))[0].d;
// one request at a time on a transaction - parallel requests on it hang / fail
const defsOf = async (q) => { const o = {}; for (const n of NAMES) o[n] = await defOf(q, n); return o; };

// ---------- 1. everything the migration changes, before vs after ----------
await runCase('migration: before vs after', async ({ q, exec, apply }) => {
  const coms = (await q('SELECT com_sno FROM dbo.company_master')).map((r) => ({ com_sno: r.com_sno }));
  const dash = J({ hierarchy: coms });
  const snap = async () => ({
    types: await q('SELECT stock_type_sno, stock_type_name, stock_type_desc, is_system, is_active FROM dbo.stock_type_master ORDER BY 1'),
    subs: await q('SELECT subcat_stock_type t, COUNT(*) n FROM dbo.subcategory_master GROUP BY subcat_stock_type ORDER BY 1'),
    reg: await exec('sp_nt_GetAssetRegister'),
    regInUse: await exec('sp_nt_GetAssetRegister', J({ only_in_use: true })),
    inv: await exec('sp_nt_GetInventoryItems', J({})),
    invEx: await exec('sp_nt_GetInventoryItems', J({ exclude_non_regular: 1 })),
    tags: await exec('sp_nt_GetGRNsForAssetTags'),
    dash: await exec('sp_nt_GetBusinessDashboard', dash),
    typeList: await exec('sp_nt_GetStockTypeRecords'),
  });
  const before = await snap();
  const beforeDefs = await defsOf(q);
  console.log(`  before: subcats ${J(before.subs)} | asset register rows ${before.reg[0]?.length} | inventory ${before.inv[0]?.length} (excluding non-regular ${before.invEx[0]?.length})`);

  await apply(MIGRATION);
  const after = await snap();

  check(after.types.find((t) => t.stock_type_sno === 2)?.stock_type_name === 'Asset', 'stock_type_master row 2 is now "Asset"');
  check(!after.types.some((t) => t.stock_type_name === 'Non-Regular'), 'no "Non-Regular" left in the master');
  check(after.types.find((t) => t.stock_type_sno === 2)?.is_system === 'Y' && after.types.length === before.types.length, 'still a locked system type; same number of types');
  check(J(after.types.filter((t) => t.stock_type_sno !== 2)) === J(before.types.filter((t) => t.stock_type_sno !== 2)), 'other stock types untouched');
  const bs = Object.fromEntries(before.subs.map((r) => [r.t, r.n])); const as = Object.fromEntries(after.subs.map((r) => [r.t, r.n]));
  check(as['Asset'] === bs['Non-Regular'] && as['Non-Regular'] === undefined && as['Regular'] === bs['Regular'] && as['Perishable'] === bs['Perishable'], `sub categories followed by the FK cascade: ${J(after.subs)}`);

  for (const n of NAMES) {
    const d = await defOf(q, n);
    check(!/Non-Regular/.test(d) && d !== beforeDefs[n], `${n}: no "Non-Regular" left, definition updated`);
    const bl = beforeDefs[n].split('\n'), al = d.split('\n');
    // SQL Server stores "CREATE OR ALTER PROCEDURE" as "CREATE   PROCEDURE", so the CREATE line itself is unchanged
    const diff = bl.reduce((c, l, i) => c + (l !== al[i] ? 1 : 0), 0), want = bl.filter((l) => /Non-Regular/.test(l)).length;
    check(bl.length === al.length && diff === want, `${n}: only the ${want} lines holding the literal changed (lines ${bl.length}->${al.length}, changed ${diff})`);
    if (bl.length === al.length && diff !== want) bl.forEach((l, i) => { if (l !== al[i] && !/Non-Regular/.test(l)) console.log('        unexpected change at line', i + 1, JSON.stringify(l.slice(0, 80)), '=>', JSON.stringify(al[i].slice(0, 80))); });
  }

  check(J(after.reg) === J(before.reg), `Asset register identical (${after.reg[0]?.length} rows)`);
  check(J(after.regInUse) === J(before.regInUse), 'Asset register (only in use) identical');
  // the Inventory rows carry the sub category's stock type as a column, so it reads "Asset" now - nothing else may change
  check(J(after.inv) === J(before.inv).replace(/Non-Regular/g, 'Asset'), `Inventory identical apart from the stock-type label (${after.inv[0]?.length} rows, ${J(before.inv).split('Non-Regular').length - 1} renamed)`);
  check(J(after.invEx) === J(before.invEx), `Inventory with exclude_non_regular identical (${after.invEx[0]?.length} rows)`);
  check(J(after.tags) === J(before.tags), 'GRNs for asset tags identical');
  const dashRenamed = J(before.dash).replace(/Non-Regular/g, 'Asset');
  check(J(after.dash) === dashRenamed, `Business dashboard identical apart from the label (${J(before.dash).split('Non-Regular').length - 1} label(s) renamed)`);
  check(J(after.typeList[0]?.map((r) => r.stock_type_name)).includes('Asset') && !J(after.typeList).includes('Non-Regular'), 'Stock Type master list returns "Asset"');
});

// ---------- 2. sub category create / validate against the renamed master ----------
await runCase('create a sub category with stock type "Asset"', async ({ q, exec, apply }) => {
  await apply(MIGRATION);
  const cat = (await q(`SELECT TOP 1 cat_sno FROM dbo.category_master WHERE cat_active='Y' ORDER BY cat_sno`))[0].cat_sno;
  const r = await exec('sp_nt_CreateSubCategoryRecords', J({ cat_sno: cat, subcat_name: 'ZZ rename test asset', subcat_stock_type: 'Asset' }));
  const row = (await q(`SELECT subcat_stock_type FROM dbo.subcategory_master WHERE subcat_name='ZZ rename test asset'`))[0];
  check(row?.subcat_stock_type === 'Asset', `created with subcat_stock_type = ${row?.subcat_stock_type}`);
});
await runCase('creating with the old name "Non-Regular" is now rejected', async ({ q, exec, apply }) => {
  await apply(MIGRATION);
  const cat = (await q(`SELECT TOP 1 cat_sno FROM dbo.category_master WHERE cat_active='Y' ORDER BY cat_sno`))[0].cat_sno;
  let err = null;
  try { await exec('sp_nt_CreateSubCategoryRecords', J({ cat_sno: cat, subcat_name: 'ZZ rename test old', subcat_stock_type: 'Non-Regular' })); } catch (e) { err = e; }
  check(err && /50005|active stock type/i.test(err.message), `rejected: ${err?.message}`);
});

// ---------- 3. GRN auto-issue for an Asset item ----------
await runCase('GRN auto-issue still fires for an Asset item', async ({ q, exec, apply }) => {
  await apply(MIGRATION);
  const src = await q(`SELECT TOP 1 sr.request_sno, sr.grn_basic_sno, sri.po_item_sno, sri.item_sno
                       FROM dbo.nt_stock_requests sr JOIN dbo.nt_stock_request_items sri ON sri.request_sno = sr.request_sno
                       WHERE sr.source_type = 'Auto-GRN' AND sri.po_item_sno IS NOT NULL ORDER BY sr.request_sno`);
  const other = src[0] && (await q(`SELECT TOP 1 grn_basic_sno FROM dbo.nt_stock_requests WHERE source_type='Auto-GRN' AND grn_basic_sno <> ${src[0].grn_basic_sno}`))[0];
  if (!src[0] || !other) { console.log('  SKIP  no existing Auto-GRN request with a second GRN to borrow'); return; }
  const type = (await q(`SELECT sc.subcat_stock_type t FROM dbo.po_item_details po JOIN dbo.pr_item_details pr ON pr.pr_item_sno = po.pr_item_sno
                         JOIN dbo.product_master p ON p.prod_sno = pr.prod_sno JOIN dbo.subcategory_master sc ON sc.subcat_sno = p.subcat_sno WHERE po.po_item_sno = ${src[0].po_item_sno}`))[0]?.t;
  console.log(`  borrowing po_item ${src[0].po_item_sno} (stock type ${type}) with another GRN ${other.grn_basic_sno}`);
  const n0 = (await q(`SELECT COUNT(*) n FROM dbo.nt_stock_requests WHERE source_type='Auto-GRN'`))[0].n;
  await exec('sp_nt_AutoCreateStockIssueFromGRN', J({ po_item_sno: src[0].po_item_sno, item_sno: src[0].item_sno, qty: 1, grn_basic_sno: other.grn_basic_sno, grn_no: 'TEST', created_by: 'test' }));
  const n1 = (await q(`SELECT COUNT(*) n FROM dbo.nt_stock_requests WHERE source_type='Auto-GRN'`))[0].n;
  const row = (await q(`SELECT TOP 1 purpose, status FROM dbo.nt_stock_requests WHERE source_type='Auto-GRN' ORDER BY request_sno DESC`))[0];
  check(type === 'Asset' && n1 === n0 + 1, `a new Pending Auto-GRN request was created (${n0} -> ${n1})`);
  check(/for Asset item/.test(row?.purpose || '') && row?.status === 'Pending', `purpose text: "${row?.purpose}"`);
});

// ---------- 4. return / service request on an Asset line ----------
await runCase('Asset return request: asset line accepted, non-asset line refused with the new text', async ({ q, exec, apply }) => {
  await apply(MIGRATION);
  const line = (await q(`SELECT TOP 1 l.sr_item_sno FROM dbo.nt_stock_request_items l JOIN dbo.nt_inventory_items i ON i.item_sno = l.item_sno
                         JOIN dbo.product_master p ON p.prod_sno = i.prod_sno JOIN dbo.subcategory_master sc ON sc.subcat_sno = p.subcat_sno AND sc.subcat_stock_type = 'Asset'
                         WHERE l.issued_qty > 0 ORDER BY l.sr_item_sno`))[0];
  if (line) {
    const before = (await q('SELECT COUNT(*) n FROM dbo.nt_asset_requests'))[0].n;
    await exec('sp_nt_CreateAssetRequest', J({ request_type: 'RETURN', sr_item_sno: line.sr_item_sno, qty: 1, reason: 'rename test', raised_by: 'TEST', raised_by_name: 'Test' }));
    const after = (await q('SELECT COUNT(*) n FROM dbo.nt_asset_requests'))[0].n;
    check(after === before + 1, `return request created for sr_item ${line.sr_item_sno} (${before} -> ${after})`);
  } else console.log('  SKIP  no issued Asset line to raise a request on');
});
await runCase('Asset request on a line that is not an Asset', async ({ q, exec, apply }) => {
  await apply(MIGRATION);
  let err = null;
  try { await exec('sp_nt_CreateAssetRequest', J({ request_type: 'RETURN', sr_item_sno: -1, qty: 1, reason: 'x', raised_by: 'TEST' })); } catch (e) { err = e; }
  check(err && /not an issued asset/.test(err.message) && !/Non-Regular/.test(err.message), `refused: ${err?.message}`);
});

// ---------- 5. rollback script ----------
await runCase('ROLLBACK.sql restores everything', async ({ q, apply }) => {
  const before = { types: J(await q('SELECT * FROM dbo.stock_type_master ORDER BY 1')), subs: J(await q('SELECT subcat_stock_type t, COUNT(*) n FROM dbo.subcategory_master GROUP BY subcat_stock_type ORDER BY 1')) };
  const defs = await defsOf(q);
  await apply(MIGRATION); await apply(ROLLBACK);
  check(J(await q('SELECT * FROM dbo.stock_type_master ORDER BY 1')) === before.types, 'stock_type_master identical to before (incl. description / modified columns)');
  check(J(await q('SELECT subcat_stock_type t, COUNT(*) n FROM dbo.subcategory_master GROUP BY subcat_stock_type ORDER BY 1')) === before.subs, 'sub categories back on "Non-Regular"');
  const norm = (t) => t.replace(/create\s+(or\s+alter\s+)?proc(edure)?\s+/i, 'CREATE PROC ');
  for (const n of NAMES) check(norm(await defOf(q, n)) === norm(defs[n]), `${n}: definition restored (apart from the CREATE / CREATE OR ALTER keyword)`);
});

// ---------- 6. re-run is harmless ----------
await runCase('migration is re-runnable', async ({ q, apply }) => {
  await apply(MIGRATION);
  const once = J(await q('SELECT * FROM dbo.stock_type_master ORDER BY 1'));
  await apply(MIGRATION);
  check(J(await q('SELECT * FROM dbo.stock_type_master ORDER BY 1')) === once, 'second run changes nothing in the master');
});

await pool.close();
console.log(`\n${failures === 0 ? 'ALL CHECKS PASSED' : failures + ' CHECK(S) FAILED'} - every transaction was rolled back`);
process.exit(failures ? 1 : 0);
