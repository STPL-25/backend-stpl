// Copies tds_section_master + acct_account_head rows Non_trade_Dev -> Non_Trade (prod) in ONE transaction.
// usage: node tds_account_head_seed_2026-11-18_import.mjs dry|commit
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
const T_COLS = 'tds_section_sno, section_code, description, rate_individual, rate_other, rate_no_pan, single_threshold, annual_threshold, excess_only, is_active, modified_by, modified_at, is_goods_default, applies_to';
const H_COLS = 'head_sno, head_code, head_name, head_type, system_key, is_active, created_by, created_at, parent_head_sno, head_path, is_group, gst_rate, is_interstate, is_rcm, source, tb_row, modified_by, modified_at';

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

  const before = (await run(`SELECT (SELECT COUNT(*) FROM dbo.tds_section_master) t, (SELECT COUNT(*) FROM dbo.acct_account_head) h`))[0];
  console.log('prod before:', before);
  if (before.t !== 0 || before.h !== 0) throw new Error('prod tables are not empty - aborting (would collide)');

  const src = (await run(`SELECT (SELECT COUNT(*) FROM ${DEV}.dbo.tds_section_master) t, (SELECT COUNT(*) FROM ${DEV}.dbo.acct_account_head) h`))[0];
  console.log('dev source:', src);

  await run(`
    SET IDENTITY_INSERT dbo.tds_section_master ON;
    INSERT INTO dbo.tds_section_master (${T_COLS})
    SELECT ${T_COLS} FROM ${DEV}.dbo.tds_section_master ORDER BY tds_section_sno;
    SET IDENTITY_INSERT dbo.tds_section_master OFF;

    SET IDENTITY_INSERT dbo.acct_account_head ON;
    INSERT INTO dbo.acct_account_head (${H_COLS})
    SELECT ${H_COLS} FROM ${DEV}.dbo.acct_account_head ORDER BY head_sno;
    SET IDENTITY_INSERT dbo.acct_account_head OFF;`);

  const after = (await run(`SELECT (SELECT COUNT(*) FROM dbo.tds_section_master) t, (SELECT COUNT(*) FROM dbo.acct_account_head) h,
      IDENT_CURRENT('dbo.tds_section_master') idt, IDENT_CURRENT('dbo.acct_account_head') idh`))[0];
  console.log('prod after insert (in tx):', after);

  // row-for-row comparison both directions over every column + integrity
  const diff = (await run(`
    SELECT 'tds dev-not-prod' k, COUNT(*) n FROM (SELECT * FROM ${DEV}.dbo.tds_section_master EXCEPT SELECT * FROM dbo.tds_section_master) a
    UNION ALL SELECT 'tds prod-not-dev', COUNT(*) FROM (SELECT * FROM dbo.tds_section_master EXCEPT SELECT * FROM ${DEV}.dbo.tds_section_master) a
    UNION ALL SELECT 'head dev-not-prod', COUNT(*) FROM (SELECT * FROM ${DEV}.dbo.acct_account_head EXCEPT SELECT * FROM dbo.acct_account_head) a
    UNION ALL SELECT 'head prod-not-dev', COUNT(*) FROM (SELECT * FROM dbo.acct_account_head EXCEPT SELECT * FROM ${DEV}.dbo.acct_account_head) a
    UNION ALL SELECT 'head orphan parents', COUNT(*) FROM dbo.acct_account_head h WHERE h.parent_head_sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.acct_account_head p WHERE p.head_sno=h.parent_head_sno)
    UNION ALL SELECT 'head duplicate codes', COUNT(*) FROM (SELECT head_code FROM dbo.acct_account_head GROUP BY head_code HAVING COUNT(*)>1) d
    UNION ALL SELECT 'system heads (expect 13)', COUNT(*) FROM dbo.acct_account_head WHERE system_key IS NOT NULL`));
  console.table(diff);
  const byKey = Object.fromEntries(diff.map((d) => [d.k, d.n]));
  const clean = after.t === src.t && after.h === src.h &&
    ['tds dev-not-prod', 'tds prod-not-dev', 'head dev-not-prod', 'head prod-not-dev', 'head orphan parents', 'head duplicate codes'].every((k) => byKey[k] === 0);
  console.log('verification clean:', clean);

  // the app's own Get procs must return the rows
  let g1 = [], g2 = [];
  try { g1 = await run(`EXEC dbo.sp_nt_GetTdsSectionRecords`); } catch (e) { console.log('sp_nt_GetTdsSectionRecords error:', e.message); }
  try { g2 = await run(`EXEC dbo.sp_nt_GetAccountHeadRecords`); } catch (e) { console.log('sp_nt_GetAccountHeadRecords error:', e.message); }
  console.log('sp_nt_GetTdsSectionRecords rows:', g1.length, '| sp_nt_GetAccountHeadRecords rows:', g2.length);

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
const fin = await pool.request().query(`SELECT (SELECT COUNT(*) FROM dbo.tds_section_master) t, (SELECT COUNT(*) FROM dbo.acct_account_head) h`);
console.log('prod now:', fin.recordset[0]);
await pool.close();
