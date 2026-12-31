// Applies sql/202 inside a transaction that is ALWAYS rolled back, runs it, prints totals.
import fs from "node:fs/promises"; import mssql from "mssql"; import dotenv from "dotenv"; dotenv.config({quiet:true});
const e=process.env;
if (e.DATABASE!=="Non_trade_Dev") throw new Error("Dev only, got "+e.DATABASE);
const pool=await mssql.connect({server:e.SERVER,user:e.DB_USER,password:e.DB_USER_PASSWORD||e.DB_PASSWORD||e.PASSWORD,database:e.DATABASE,options:{encrypt:false,trustServerCertificate:true}});
const tx=new mssql.Transaction(pool); await tx.begin();
try {
  await new mssql.Request(tx).batch(await fs.readFile("sql/202_next_month_expense_estimate.sql","utf8"));
  const coms=(await new mssql.Request(tx).query("SELECT com_sno FROM company_master")).recordset;
  for (const [name,h] of [["all companies",coms],["no scope",[]],["dept 8 only",[{com_sno:1,dept_sno:8}]]]) {
    const t=Date.now();
    const r=await new mssql.Request(tx).input("jsonInput",JSON.stringify({hierarchy:h})).execute("sp_nt_GetNextMonthExpenseEstimate");
    const sum={}; for (const l of r.recordsets[1]) { sum[l.category]??={n:0,amount:0}; sum[l.category].n++; sum[l.category].amount+=l.amount; }
    console.log(name, Date.now()-t,"ms", JSON.stringify(r.recordsets[0][0]), JSON.stringify(sum));
    if (name==="all companies") for (const l of r.recordsets[1].filter(x=>x.category!=="OWED")) console.log(" ",l.category,l.ref_no,l.due_date?.toISOString().slice(0,10),l.amount,l.basis);
  }
} finally { await tx.rollback(); await pool.close(); }
