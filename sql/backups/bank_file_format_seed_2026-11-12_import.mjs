// Copies bank_file_format + bank_file_format_column rows Non_trade_Dev -> Non_Trade (prod) in ONE transaction.
// usage: node import_bank_formats.mjs dry|commit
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

  const before = (await run(`SELECT (SELECT COUNT(*) FROM dbo.bank_file_format) f, (SELECT COUNT(*) FROM dbo.bank_file_format_column) c`))[0];
  console.log('prod before:', before);
  if (before.f !== 0 || before.c !== 0) throw new Error('prod tables are not empty - aborting (would collide)');

  const src = (await run(`SELECT (SELECT COUNT(*) FROM ${DEV}.dbo.bank_file_format) f, (SELECT COUNT(*) FROM ${DEV}.dbo.bank_file_format_column) c`))[0];
  console.log('dev source:', src);

  await run(`
    SET IDENTITY_INSERT dbo.bank_file_format ON;
    INSERT INTO dbo.bank_file_format (format_sno, format_name, delimiter, has_header, line_ending, quote_text, remarks, is_active, created_by, created_at, modified_by, modified_at)
    SELECT format_sno, format_name, delimiter, has_header, line_ending, quote_text, remarks, is_active, created_by, created_at, modified_by, modified_at
    FROM ${DEV}.dbo.bank_file_format ORDER BY format_sno;
    SET IDENTITY_INSERT dbo.bank_file_format OFF;

    SET IDENTITY_INSERT dbo.bank_file_format_column ON;
    INSERT INTO dbo.bank_file_format_column (column_sno, format_sno, position, header_text, source_field, fixed_value, max_len, pad_side, pad_char, date_format, is_active, created_by, created_at, modified_by, modified_at)
    SELECT column_sno, format_sno, position, header_text, source_field, fixed_value, max_len, pad_side, pad_char, date_format, is_active, created_by, created_at, modified_by, modified_at
    FROM ${DEV}.dbo.bank_file_format_column ORDER BY column_sno;
    SET IDENTITY_INSERT dbo.bank_file_format_column OFF;`);

  const after = (await run(`SELECT (SELECT COUNT(*) FROM dbo.bank_file_format) f, (SELECT COUNT(*) FROM dbo.bank_file_format_column) c,
      IDENT_CURRENT('dbo.bank_file_format') idf, IDENT_CURRENT('dbo.bank_file_format_column') idc`))[0];
  console.log('prod after insert (in tx):', after);

  // row-for-row comparison both directions over every column
  const diff = (await run(`
    SELECT 'format dev-not-prod' k, COUNT(*) n FROM (SELECT * FROM ${DEV}.dbo.bank_file_format EXCEPT SELECT * FROM dbo.bank_file_format) a
    UNION ALL SELECT 'format prod-not-dev', COUNT(*) FROM (SELECT * FROM dbo.bank_file_format EXCEPT SELECT * FROM ${DEV}.dbo.bank_file_format) a
    UNION ALL SELECT 'column dev-not-prod', COUNT(*) FROM (SELECT * FROM ${DEV}.dbo.bank_file_format_column EXCEPT SELECT * FROM dbo.bank_file_format_column) a
    UNION ALL SELECT 'column prod-not-dev', COUNT(*) FROM (SELECT * FROM dbo.bank_file_format_column EXCEPT SELECT * FROM ${DEV}.dbo.bank_file_format_column) a
    UNION ALL SELECT 'orphan column rows', COUNT(*) FROM dbo.bank_file_format_column c WHERE NOT EXISTS (SELECT 1 FROM dbo.bank_file_format f WHERE f.format_sno=c.format_sno)
    UNION ALL SELECT 'duplicate positions', COUNT(*) FROM (SELECT format_sno, position FROM dbo.bank_file_format_column GROUP BY format_sno, position HAVING COUNT(*)>1) d`));
  console.table(diff);
  const clean = after.f === src.f && after.c === src.c && diff.every((d) => d.n === 0);
  console.log('verification clean:', clean);

  // the app's own Get procs must return the rows
  const g1 = await run(`EXEC dbo.sp_nt_GetBankFileFormatRecords`);
  const g2 = await run(`EXEC dbo.sp_nt_GetBankFileFormatColumnRecords`);
  console.log('sp_nt_GetBankFileFormatRecords rows:', g1.length, '| sp_nt_GetBankFileFormatColumnRecords rows:', g2.length);

  if (mode === 'commit' && clean && g1.length === src.f && g2.length === src.c) {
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
const fin = await pool.request().query(`SELECT (SELECT COUNT(*) FROM dbo.bank_file_format) f, (SELECT COUNT(*) FROM dbo.bank_file_format_column) c`);
console.log('prod now:', fin.recordset[0]);
await pool.close();
