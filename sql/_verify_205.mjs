// Applies sql/205 inside a transaction that is ALWAYS rolled back and reconciles the ledger with the source tables.
import fs from "node:fs/promises"; import mssql from "mssql"; import dotenv from "dotenv"; dotenv.config({quiet:true});
const e=process.env;
const pool=await mssql.connect({server:e.SERVER||e.DB_SERVER,user:e.DB_USER,password:e.DB_USER_PASSWORD||e.DB_PASSWORD||e.PASSWORD,database:"Non_trade_Dev",options:{encrypt:false,trustServerCertificate:true}});
const tx=new mssql.Transaction(pool); await tx.begin();
const q=async s=>(await new mssql.Request(tx).query(s)).recordset;
try {
  const text=await fs.readFile("sql/205_supplier_ledger_statement.sql","utf8");
  for (let pass=1;pass<=2;pass++) for (const b of text.split(/^GO\s*$/m).filter(x=>x.trim())) await new mssql.Request(tx).batch(b);
  console.table(await q("SELECT vendor_sno, voucher_type, COUNT(*) n, SUM(debit) dr, SUM(credit) cr FROM vw_nt_SupplierLedgerEntries WHERE vendor_sno IN (96,122) GROUP BY vendor_sno,voucher_type ORDER BY 1,2"));
  // every processed payment: money + TDS + set-offs must equal its gross
  console.table(await q("SELECT payment_sno, gross_amount, net_paid, tds_amount, advance_adjusted, note_adjusted FROM payment_info WHERE status='Processed' AND is_active='Y' AND ABS(gross_amount-ISNULL(net_paid,0)-ISNULL(tds_amount,0)-ISNULL(advance_adjusted,0)-ISNULL(note_adjusted,0))>0.01"));
  const r=await new mssql.Request(tx).input("Ecno","KTM1148").input("kyc_basic_info_sno",122).execute("sp_nt_GetSupplierLedgers");
  console.log(r.recordsets[1][0].head_name, r.recordsets[1][0].total_debit, r.recordsets[1][0].total_credit);
  console.table(r.recordsets[2].slice(0,12).map(x=>({d:x.entry_date.toISOString().slice(0,10),t:x.voucher_type,no:x.voucher_no,p:x.particulars.slice(0,60),dr:x.debit,cr:x.credit,c:x.com_name?.slice(0,12)})));
} finally { try { await tx.rollback(); } catch {} await pool.close(); }
