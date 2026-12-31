// Applies sql/206 inside a transaction that is ALWAYS rolled back and reconciles the ledger with the source tables.
import fs from "node:fs/promises"; import mssql from "mssql"; import dotenv from "dotenv"; dotenv.config({quiet:true});
const e=process.env;
const pool=await mssql.connect({server:e.SERVER||e.DB_SERVER,user:e.DB_USER,password:e.DB_USER_PASSWORD||e.DB_PASSWORD||e.PASSWORD,database:"Non_trade_Dev",options:{encrypt:false,trustServerCertificate:true}});
const tx=new mssql.Transaction(pool); await tx.begin();
const q=async s=>(await new mssql.Request(tx).query(s)).recordset;
try {
  const before=await q("SELECT vendor_sno, SUM(debit) dr, SUM(credit) cr FROM vw_nt_SupplierLedgerEntries GROUP BY vendor_sno");
  const text=await fs.readFile("sql/206_supplier_ledger_bill_wise.sql","utf8");
  for (let pass=1;pass<=2;pass++) for (const b of text.split(/^GO\s*$/m).filter(x=>x.trim())) await new mssql.Request(tx).batch(b);
  console.table(await q("SELECT vendor_sno, voucher_type, COUNT(*) n, SUM(debit) dr, SUM(credit) cr FROM vw_nt_SupplierLedgerEntries WHERE vendor_sno IN (96,122) GROUP BY vendor_sno,voucher_type ORDER BY 1,2"));
  const after=await q("SELECT vendor_sno, SUM(debit) dr, SUM(credit) cr FROM vw_nt_SupplierLedgerEntries GROUP BY vendor_sno");
  console.log("suppliers whose totals changed:", before.filter(b=>{const a=after.find(x=>x.vendor_sno===b.vendor_sno); return !a||Math.abs(a.dr-b.dr)>0.001||Math.abs(a.cr-b.cr)>0.001;}).length);
  console.table(await q("SELECT ISNULL(i.vendor_invoice_no,'(no bill)') bill, e.entry_date, e.voucher_type, e.voucher_no, e.debit, e.credit FROM vw_nt_SupplierLedgerEntries e LEFT JOIN invoice_info i ON i.invoice_sno=e.bill_sno WHERE e.vendor_sno=122 ORDER BY i.invoice_sno, e.entry_date, e.sort_no"));
  // every processed payment: money + TDS + set-offs must equal its gross
  console.table(await q("SELECT payment_sno, gross_amount, net_paid, tds_amount, advance_adjusted, note_adjusted FROM payment_info WHERE status='Processed' AND is_active='Y' AND ABS(gross_amount-ISNULL(net_paid,0)-ISNULL(tds_amount,0)-ISNULL(advance_adjusted,0)-ISNULL(note_adjusted,0))>0.01"));
  const r=await new mssql.Request(tx).input("Ecno","KTM1148").input("kyc_basic_info_sno",122).execute("sp_nt_GetSupplierLedgers");
  console.log(r.recordsets[1][0].head_name, r.recordsets[1][0].total_debit, r.recordsets[1][0].total_credit);
} finally { try { await tx.rollback(); } catch {} await pool.close(); }
