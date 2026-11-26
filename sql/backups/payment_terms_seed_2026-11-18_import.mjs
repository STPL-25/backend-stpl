// Adds the payment_terms_master rows that exist in Non_trade_Dev but not in Non_Trade (prod, matched by payment_terms_code)
// in ONE transaction. Existing prod rows (NET30) are not touched. Keeps Dev payment_terms_sno via IDENTITY_INSERT.
// usage: node payment_terms_seed_2026-11-18_import.mjs dry|commit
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
const COLS = 'payment_terms_sno, payment_terms_code, payment_terms_name, is_active, created_by, created_at, modified_by, modified_at';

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

  const prodBefore = await run(`SELECT * FROM dbo.payment_terms_master ORDER BY payment_terms_sno`);
  console.log('prod before:', prodBefore.map((r) => `${r.payment_terms_sno}:${r.payment_terms_code}`).join(', '));
  const toAdd = await run(`SELECT ${COLS} FROM ${DEV}.dbo.payment_terms_master d
    WHERE NOT EXISTS (SELECT 1 FROM dbo.payment_terms_master p WHERE p.payment_terms_code = d.payment_terms_code OR p.payment_terms_name = d.payment_terms_name OR p.payment_terms_sno = d.payment_terms_sno)
    ORDER BY payment_terms_sno`);
  console.log('to add:', toAdd.map((r) => `${r.payment_terms_sno}:${r.payment_terms_code}`).join(', '));
  const devTotal = (await run(`SELECT COUNT(*) n FROM ${DEV}.dbo.payment_terms_master`))[0].n;
  if (toAdd.length + prodBefore.length !== devTotal) throw new Error(`unexpected overlap: ${toAdd.length} to add + ${prodBefore.length} existing != ${devTotal} in Dev - aborting`);

  await run(`
    SET IDENTITY_INSERT dbo.payment_terms_master ON;
    INSERT INTO dbo.payment_terms_master (${COLS})
    SELECT ${COLS} FROM ${DEV}.dbo.payment_terms_master d
    WHERE NOT EXISTS (SELECT 1 FROM dbo.payment_terms_master p WHERE p.payment_terms_code = d.payment_terms_code OR p.payment_terms_name = d.payment_terms_name OR p.payment_terms_sno = d.payment_terms_sno)
    ORDER BY payment_terms_sno;
    SET IDENTITY_INSERT dbo.payment_terms_master OFF;`);

  const after = (await run(`SELECT COUNT(*) n, IDENT_CURRENT('dbo.payment_terms_master') idc FROM dbo.payment_terms_master`))[0];
  console.log('prod after insert (in tx):', after);

  // existing prod rows untouched + prod now has every Dev term with the same sno / code / name / active flag
  const prodAfterOld = await run(`SELECT * FROM dbo.payment_terms_master WHERE payment_terms_sno IN (${prodBefore.map((r) => r.payment_terms_sno).join(',')}) ORDER BY payment_terms_sno`);
  const untouched = JSON.stringify(prodBefore) === JSON.stringify(prodAfterOld);
  const diff = (await run(`
    SELECT 'dev-not-prod (sno,code,name,active)' k, COUNT(*) n FROM (SELECT payment_terms_sno, payment_terms_code, payment_terms_name, is_active FROM ${DEV}.dbo.payment_terms_master EXCEPT SELECT payment_terms_sno, payment_terms_code, payment_terms_name, is_active FROM dbo.payment_terms_master) a
    UNION ALL SELECT 'prod-not-dev (sno,code,name,active)', COUNT(*) FROM (SELECT payment_terms_sno, payment_terms_code, payment_terms_name, is_active FROM dbo.payment_terms_master EXCEPT SELECT payment_terms_sno, payment_terms_code, payment_terms_name, is_active FROM ${DEV}.dbo.payment_terms_master) a`));
  console.table(diff);
  console.log('existing prod rows untouched:', untouched);
  const clean = untouched && after.n === devTotal && diff.every((d) => d.n === 0);
  console.log('verification clean:', clean);

  let g = [];
  try { g = await run(`EXEC dbo.sp_nt_GetPaymentTermsRecords`); } catch (e) { console.log('sp_nt_GetPaymentTermsRecords error:', e.message); }
  console.log('sp_nt_GetPaymentTermsRecords rows:', g.length);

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
const fin = await pool.request().query(`SELECT COUNT(*) n FROM dbo.payment_terms_master`);
console.log('prod now:', fin.recordset[0].n);
await pool.close();
