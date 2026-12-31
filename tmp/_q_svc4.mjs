import sql from "mssql"; import { configDotenv } from "dotenv";
configDotenv({path: process.argv[2], quiet:true});
const p = await new sql.ConnectionPool({user:process.env.DB_USER,password:process.env.DB_USER_PASSWORD,server:process.env.SERVER,database:process.env.DATABASE,port:1433,options:{trustServerCertificate:true},connectionTimeout:15000}).connect();
const r = await p.request().query(`select t.name tbl, c.name col, c.is_identity ident from sys.indexes i join sys.index_columns ic on ic.object_id=i.object_id and ic.index_id=i.index_id join sys.columns c on c.object_id=ic.object_id and c.column_id=ic.column_id join sys.tables t on t.object_id=i.object_id where i.is_primary_key=1 and t.name in ('rfq_item','rfq_response_item','supplier_quotation_items')`);
console.table(r.recordset);
const s = await p.request().query(`select c.name, ty.name ty from sys.columns c join sys.types ty on ty.user_type_id=c.user_type_id where c.object_id=object_id('pr_item_details') and c.name='service_sno'`); console.table(s.recordset);
const fk = await p.request().query(`select name from sys.foreign_keys where parent_object_id=object_id('pr_item_details') and name like '%service%'`); console.table(fk.recordset);
await p.close();
