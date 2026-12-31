import sql from "mssql"; import { configDotenv } from "dotenv";
configDotenv({path: process.argv[2], quiet:true});
const p = await new sql.ConnectionPool({user:process.env.DB_USER,password:process.env.DB_USER_PASSWORD,server:process.env.SERVER,database:process.env.DATABASE,port:1433,options:{trustServerCertificate:true},connectionTimeout:15000}).connect();
const r = await p.request().query(`
select o.name, o.type, 
 case when m.definition like '%INSERT%INTO%rfq_item%' or m.definition like '%INSERT%INTO%rfq_response_item%' or m.definition like '%INSERT%INTO%supplier_quotation_items%' then 'INS' else '' end ins,
 case when m.definition like '%service_sno%' then 'svc' else '' end svc
from sys.sql_modules m join sys.objects o on o.object_id=m.object_id
where m.definition like '%rfq_item%' or m.definition like '%rfq_response_item%' or m.definition like '%supplier_quotation_items%'
order by o.type,o.name`);
console.log(process.env.DATABASE); console.table(r.recordset);
const c = await p.request().query(`select 'rfq_item' t,count(*) n,sum(case when prod_sno is null then 1 else 0 end) nullprod from rfq_item union all select 'rfq_response_item',count(*),sum(case when prod_sno is null then 1 else 0 end) from rfq_response_item union all select 'supplier_quotation_items',count(*),sum(case when prod_sno is null then 1 else 0 end) from supplier_quotation_items union all select 'pr_item_details svc',count(*),sum(case when service_sno is not null then 1 else 0 end) from pr_item_details`);
console.table(c.recordset); await p.close();
