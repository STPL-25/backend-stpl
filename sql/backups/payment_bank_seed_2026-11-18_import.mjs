// Copies payment_bank_master rows Non_trade_Dev -> Non_Trade (prod) in ONE transaction.
// usage: node payment_bank_seed_2026-11-18_import.mjs dry|commit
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
const COLS = 'payment_bank_sno, com_sno, profile_name, bank_name, branch_name, ac_holder_name, ac_number, ifsc, file_type, file_prefix, client_code, alert_email, is_default, is_active, created_by, created_at, modified_by, modified_at, div_sno, brn_sno, file_code, file_format_sno';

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

  const before = (await run(`SELECT COUNT(*) n FROM dbo.payment_bank_master`))[0].n;
  console.log('prod before:', before);
  if (before !== 0) throw new Error('prod payment_bank_master is not empty - aborting (would collide)');
  const src = (await run(`SELECT COUNT(*) n FROM ${DEV}.dbo.payment_bank_master`))[0].n;
  console.log('dev source:', src);

  const isIdentity = (await run(`SELECT COUNT(*) n FROM sys.identity_columns WHERE object_id=OBJECT_ID('dbo.payment_bank_master') AND name='payment_bank_sno'`))[0].n === 1;
  console.log('payment_bank_sno is identity:', isIdentity);
  await run(`
    ${isIdentity ? 'SET IDENTITY_INSERT dbo.payment_bank_master ON;' : ''}
    INSERT INTO dbo.payment_bank_master (${COLS})
    SELECT ${COLS} FROM ${DEV}.dbo.payment_bank_master ORDER BY payment_bank_sno;
    ${isIdentity ? 'SET IDENTITY_INSERT dbo.payment_bank_master OFF;' : ''}`);

  const after = (await run(`SELECT COUNT(*) n, IDENT_CURRENT('dbo.payment_bank_master') idc FROM dbo.payment_bank_master`))[0];
  console.log('prod after insert (in tx):', after);

  const diff = (await run(`
    SELECT 'dev-not-prod' k, COUNT(*) n FROM (SELECT * FROM ${DEV}.dbo.payment_bank_master EXCEPT SELECT * FROM dbo.payment_bank_master) a
    UNION ALL SELECT 'prod-not-dev', COUNT(*) FROM (SELECT * FROM dbo.payment_bank_master EXCEPT SELECT * FROM ${DEV}.dbo.payment_bank_master) a
    UNION ALL SELECT 'company missing in prod', COUNT(*) FROM dbo.payment_bank_master b WHERE NOT EXISTS (SELECT 1 FROM dbo.company_master c WHERE c.com_sno=b.com_sno)
    UNION ALL SELECT 'division not in company', COUNT(*) FROM dbo.payment_bank_master b WHERE b.div_sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.division_master d WHERE d.div_sno=b.div_sno AND d.com_sno=b.com_sno)
    UNION ALL SELECT 'branch not in division/company', COUNT(*) FROM dbo.payment_bank_master b WHERE b.brn_sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.branch_master r WHERE r.brn_sno=b.brn_sno AND r.com_sno=b.com_sno AND (b.div_sno IS NULL OR r.div_sno=b.div_sno))
    UNION ALL SELECT 'file format missing', COUNT(*) FROM dbo.payment_bank_master b WHERE b.file_format_sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.bank_file_format f WHERE f.format_sno=b.file_format_sno)`));
  console.table(diff);
  const clean = after.n === src && diff.every((d) => d.n === 0);
  console.log('verification clean:', clean);

  let g = [];
  try { g = await run(`EXEC dbo.sp_nt_GetPaymentBankRecords`); } catch (e) { console.log('sp_nt_GetPaymentBankRecords error:', e.message); }
  console.log('sp_nt_GetPaymentBankRecords rows:', g.length);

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
const fin = await pool.request().query(`SELECT COUNT(*) n FROM dbo.payment_bank_master`);
console.log('prod now:', fin.recordset[0].n);
await pool.close();
