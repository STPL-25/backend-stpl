import sql from "mssql"; import { configDotenv } from "dotenv";
configDotenv({path: process.argv[2]});
const p = await new sql.ConnectionPool({user:process.env.DB_USER,password:process.env.DB_USER_PASSWORD,server:process.env.SERVER,database:process.env.DATABASE,port:1433,options:{trustServerCertificate:true},connectionTimeout:15000}).connect();
const r = await p.request().query(`
select t.name tbl,
 max(case when c.name='prod_sno' then cast(c.is_nullable as int) end) prod_null,
 max(case when c.name='service_sno' then 1 else 0 end) has_service,
 max(case when c.name='item_type' then 1 else 0 end) has_item_type,
 max(case when c.name='pr_item_sno' then 1 else 0 end) has_pr_item
from sys.tables t join sys.columns c on c.object_id=t.object_id
group by t.name having max(case when c.name='prod_sno' then 1 else 0 end)=1 order by 1`);
console.log(process.env.DATABASE); console.table(r.recordset); await p.close();
