import sql from "mssql"; import { configDotenv } from "dotenv";
configDotenv({path: process.argv[2], quiet:true});
const p = await new sql.ConnectionPool({user:process.env.DB_USER,password:process.env.DB_USER_PASSWORD,server:process.env.SERVER,database:process.env.DATABASE,port:1433,options:{trustServerCertificate:true},connectionTimeout:15000}).connect();
for (const t of ['rfq_item','rfq_response_item','supplier_quotation_items']) {
 const r = await p.request().query(`select top 5 x.*, p.service_sno pr_service_sno, p.item_type from ${t} x left join pr_item_details p on p.pr_item_sno=x.pr_item_sno where x.prod_sno is null`);
 console.log(process.env.DATABASE,t); console.table(r.recordset.map(o=>({pr_item_sno:o.pr_item_sno,prod:o.prod_sno,pr_svc:o.pr_service_sno,type:o.item_type})));
}
const q = await p.request().query(`select count(*) n, sum(case when x.pr_item_sno is null then 1 else 0 end) no_pr from supplier_quotation_items x`);
console.table(q.recordset);
const tr = await p.request().query(`select t.name tbl, tr.name from sys.triggers tr join sys.tables t on t.object_id=tr.parent_id where t.name in ('rfq_item','rfq_response_item','supplier_quotation_items')`);
console.table(tr.recordset); await p.close();
