// Applies sql/204 inside a transaction that is ALWAYS rolled back and runs the new procedure.
import fs from "node:fs/promises"; import mssql from "mssql"; import dotenv from "dotenv"; dotenv.config({quiet:true});
const e=process.env;
const pool=await mssql.connect({server:e.SERVER||e.DB_SERVER,user:e.DB_USER,password:e.DB_USER_PASSWORD||e.DB_PASSWORD||e.PASSWORD,database:"Non_trade_Dev",options:{encrypt:false,trustServerCertificate:true}});
const tx=new mssql.Transaction(pool); await tx.begin();
try {
  const text=await fs.readFile("sql/204_supplier_ledger_page.sql","utf8");
  for (let pass=1;pass<=2;pass++) for (const b of text.split(/^GO\s*$/m).filter(x=>x.trim())) await new mssql.Request(tx).batch(b);
  for (const ecno of ["KTM1148","NOBODY"]) {
    const r=await new mssql.Request(tx).input("Ecno",ecno).execute("sp_nt_GetSupplierLedgers");
    console.log(ecno,"allowed",r.recordsets[0][0].allowed,"rows",r.recordsets[1]?.length??0);
  }
} finally { try { await tx.rollback(); } catch {} await pool.close(); }
