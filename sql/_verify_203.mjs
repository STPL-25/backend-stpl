// Applies sql/203 inside a transaction that is ALWAYS rolled back and runs the new procedure.
import fs from "node:fs/promises"; import mssql from "mssql"; import dotenv from "dotenv"; dotenv.config({quiet:true});
const e=process.env;
if (e.DB_NAME!=="Non_trade_Dev" && e.DATABASE!=="Non_trade_Dev") throw new Error("Dev only");
const pool=await mssql.connect({server:e.SERVER||e.DB_SERVER,user:e.DB_USER,password:e.DB_USER_PASSWORD||e.DB_PASSWORD||e.PASSWORD,database:"Non_trade_Dev",options:{encrypt:false,trustServerCertificate:true}});
const tx=new mssql.Transaction(pool); await tx.begin();
const q=async s=>(await new mssql.Request(tx).query(s)).recordset;
try {
  const text=await fs.readFile("sql/203_supplier_ledger_on_kyc_approval.sql","utf8");
  for (let pass=1;pass<=2;pass++) for (const b of text.split(/^GO\s*$/m).filter(x=>x.trim())) await new mssql.Request(tx).batch(b);
  console.log("applied twice");
  const ids=await q("SELECT kyc_basic_info_sno id FROM kyc_basic_info WHERE status='A' ORDER BY 1");
  const run=async id=>(await new mssql.Request(tx).input("kyc_basic_info_sno",id).input("created_by","VERIFY").execute("sp_nt_CreateSupplierLedger")).recordset[0];
  for (const {id} of ids) { const r=await run(id); console.log(id,r.head_code,r.created,r.head_path); }
  console.log("again:", (await run(ids[0].id)).created, "| ledgers:", (await q("SELECT COUNT(*) n FROM acct_account_head WHERE kyc_basic_info_sno IS NOT NULL"))[0].n, "of", ids.length);
  const p=(await q("SELECT TOP 1 kyc_basic_info_sno id FROM kyc_basic_info WHERE status='P'"))[0];
  if (p) await run(p.id).then(()=>console.log("PENDING ACCEPTED (wrong)"),err=>console.log("pending refused:",err.message));
} finally { try { await tx.rollback(); } catch {} await pool.close(); }
