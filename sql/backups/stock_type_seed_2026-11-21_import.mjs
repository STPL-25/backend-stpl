// Copies the custom stock_type_master rows Non_trade_Dev -> Non_Trade (prod) in ONE transaction.
// Only Dev rows whose stock_type_name is NOT already in prod are copied (the 3 built-in types are already there).
// usage: node stock_type_seed_2026-11-21_import.mjs dry|commit
// dry = everything runs, then ROLLBACK. commit = COMMIT only if every verification is clean.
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
const COLS = 'stock_type_sno, stock_type_name, stock_type_desc, is_system, is_active, created_by, created_at, modified_by, modified_at';
const EXPECT_NEW = ['Component', 'Spare part', 'Consumable', 'Non-durable goods'];

const pool = new sql.ConnectionPool({ ...base, database: PROD });
await pool.connect();
const tx = new sql.Transaction(pool);
let committed = false;
try {
  await tx.begin();
  const run = (s) => new sql.Request(tx).query(s).then((x) => x.recordset);

  const db = (await run('SELECT DB_NAME() db'))[0].db;
  if (db !== PROD) throw new Error('connected to ' + db + ', expected ' + PROD);
  console.log('target database:', db, '| mode:', mode);

  const before = await run('SELECT stock_type_sno, stock_type_name FROM dbo.stock_type_master ORDER BY stock_type_sno');
  console.log('prod before:', before.map((r) => `${r.stock_type_sno}:${r.stock_type_name}`).join(', '));

  const toCopy = await run(`SELECT ${COLS} FROM ${DEV}.dbo.stock_type_master d
    WHERE NOT EXISTS (SELECT 1 FROM dbo.stock_type_master p WHERE p.stock_type_name = d.stock_type_name)
    ORDER BY stock_type_sno`);
  console.log('to copy:', toCopy.map((r) => `${r.stock_type_sno}:${r.stock_type_name}`).join(', '));
  const names = toCopy.map((r) => r.stock_type_name);
  if (JSON.stringify(names) !== JSON.stringify(EXPECT_NEW)) throw new Error('unexpected set to copy: ' + JSON.stringify(names));
  // ids must be free in prod so they line up with Dev
  const clash = await run(`SELECT stock_type_sno FROM dbo.stock_type_master WHERE stock_type_sno IN (${toCopy.map((r) => r.stock_type_sno).join(',')})`);
  if (clash.length) throw new Error('stock_type_sno already used in prod: ' + JSON.stringify(clash));

  await run(`
    SET IDENTITY_INSERT dbo.stock_type_master ON;
    INSERT INTO dbo.stock_type_master (${COLS})
    SELECT ${COLS} FROM ${DEV}.dbo.stock_type_master d
    WHERE NOT EXISTS (SELECT 1 FROM dbo.stock_type_master p WHERE p.stock_type_name = d.stock_type_name)
    ORDER BY stock_type_sno;
    SET IDENTITY_INSERT dbo.stock_type_master OFF;`);

  const after = (await run(`SELECT COUNT(*) n, IDENT_CURRENT('dbo.stock_type_master') idt FROM dbo.stock_type_master`))[0];
  console.log('prod after insert (in tx):', after);

  // the 4 copied rows must be identical to Dev on every column (both directions); no Dev name missing from prod
  const diff = await run(`
    SELECT 'copied dev-not-prod' k, COUNT(*) n FROM (SELECT ${COLS} FROM ${DEV}.dbo.stock_type_master WHERE stock_type_sno >= 4 EXCEPT SELECT ${COLS} FROM dbo.stock_type_master) a
    UNION ALL SELECT 'copied prod-not-dev', COUNT(*) FROM (SELECT ${COLS} FROM dbo.stock_type_master WHERE stock_type_sno >= 4 EXCEPT SELECT ${COLS} FROM ${DEV}.dbo.stock_type_master) a
    UNION ALL SELECT 'dev names missing in prod', COUNT(*) FROM ${DEV}.dbo.stock_type_master d WHERE NOT EXISTS (SELECT 1 FROM dbo.stock_type_master p WHERE p.stock_type_name = d.stock_type_name)
    UNION ALL SELECT 'duplicate names (case-insens.)', COUNT(*) FROM (SELECT stock_type_name FROM dbo.stock_type_master GROUP BY stock_type_name HAVING COUNT(*)>1) x
    UNION ALL SELECT 'builtin rows still system+active (expect 3)', COUNT(*) FROM dbo.stock_type_master WHERE stock_type_sno <= 3 AND is_system='Y' AND is_active='Y'
    UNION ALL SELECT 'builtin rows touched (modified_at not null)', COUNT(*) FROM dbo.stock_type_master WHERE stock_type_sno <= 3 AND modified_at IS NOT NULL`);
  console.table(diff);
  const k = Object.fromEntries(diff.map((d) => [d.k, d.n]));
  const clean = after.n === before.length + EXPECT_NEW.length &&
    k['copied dev-not-prod'] === 0 && k['copied prod-not-dev'] === 0 && k['dev names missing in prod'] === 0 &&
    k['duplicate names (case-insens.)'] === 0 && k['builtin rows still system+active (expect 3)'] === 3 &&
    k['builtin rows touched (modified_at not null)'] === 0;
  console.log('verification clean:', clean);

  // the app's own procs must see the new types
  let g = [], opts = [];
  try { g = await run('EXEC dbo.sp_nt_GetStockTypeRecords'); } catch (e) { console.log('sp_nt_GetStockTypeRecords error:', e.message); }
  console.log('sp_nt_GetStockTypeRecords rows:', g.length, g.map((r) => r.stock_type_name).join(' | '));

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
const fin = await pool.request().query(`SELECT stock_type_sno, stock_type_name FROM dbo.stock_type_master ORDER BY stock_type_sno`);
console.log('prod now:', fin.recordset.map((r) => `${r.stock_type_sno}:${r.stock_type_name}`).join(', '));
await pool.close();
