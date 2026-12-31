// Applies sql/207 inside a transaction that is ALWAYS rolled back and prints the advances and payments of one supplier.
import fs from "node:fs/promises"; import mssql from "mssql"; import dotenv from "dotenv"; dotenv.config({quiet:true});
const e=process.env;
const pool=await mssql.connect({server:e.SERVER||e.DB_SERVER,user:e.DB_USER,password:e.DB_USER_PASSWORD||e.DB_PASSWORD||e.PASSWORD,database:"Non_trade_Dev",options:{encrypt:false,trustServerCertificate:true}});
const tx=new mssql.Transaction(pool); await tx.begin();
try {
  const text=await fs.readFile("sql/207_supplier_ledger_advance_po.sql","utf8");
  for (const b of text.split(/^GO\s*$/m).filter(x=>x.trim())) await new mssql.Request(tx).batch(b);
  for (const id of [122,96]) {
    const r=await new mssql.Request(tx).input("Ecno","KTM1148").input("kyc_basic_info_sno",id).execute("sp_nt_GetSupplierLedgers");
    console.log("entries",r.recordsets[2].length);
    for (const x of r.recordsets[2].filter(v=>v.voucher_type==="Advance"||v.particulars.includes("advance set off"))) console.log(x.voucher_no,"|",x.po_no,"| bill",x.bill_no,"|",x.particulars);
  }
} finally { try { await tx.rollback(); } catch {} await pool.close(); }
