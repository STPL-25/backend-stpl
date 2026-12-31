import fs from "node:fs"; import sql from "mssql"; import { configDotenv } from "dotenv"; configDotenv({quiet:true});
console.log("DATABASE =", process.env.DATABASE);
const pool = await new sql.ConnectionPool({user:process.env.DB_USER,password:process.env.DB_USER_PASSWORD,server:process.env.SERVER,database:process.env.DATABASE,port:1433,options:{trustServerCertificate:true},connectionTimeout:30000,requestTimeout:60000}).connect();
const batches = fs.readFileSync("sql/200_vehicle_master.sql","utf8").split(/^\s*GO\s*$/mi).map(b=>b.trim()).filter(Boolean);
let pass=0, fail=0; const ok=(n,c,x="")=>{ if(c){pass++;console.log("  ok  ",n)} else {fail++;console.log("  FAIL",n,x)} };
const tx = new sql.Transaction(pool); await tx.begin();
const run = async (s)=> (await tx.request().batch(s)).recordset;
const call = async (proc, obj)=> { const r = tx.request(); r.input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(obj)); return (await r.execute(proc)).recordset; };
const err = async (proc,obj)=>{ try{ await call(proc,obj); return null }catch(e){ return e.message } };
const before = (await run("select count(*) n from nt_user_permissions_json where screens_json like '%\"permissions\"%'"))[0].n;
const ktmBefore = JSON.parse((await run("select screens_json s from nt_user_permissions_json where ecno='KTM1148'"))[0].s);
const othersBefore = await run("select ecno, screens_json from nt_user_permissions_json where ecno<>'KTM1148' or ecno is null");
try {
  for (const b of batches) await tx.request().batch(b);
  ok("migration applies", true);
  const vs = (await run("select screen_id from screens where comp='masters.VehicleMaster'"));
  ok("one screen row", vs.length===1); const sid = vs[0].screen_id;
  const k = JSON.parse((await run("select screens_json s from nt_user_permissions_json where ecno='KTM1148'"))[0].s);
  const row = k.find(x=>x.screen_id===sid);
  ok("KTM1148 has the row", !!row, JSON.stringify(row));
  ok("same perms as Masters", JSON.stringify(row?.permissions)===JSON.stringify(k.find(x=>x.screen_id===8).permissions), JSON.stringify(row));
  ok("KTM1148 row count +1, others intact", k.length===ktmBefore.length+1 && ktmBefore.every(o=>k.some(n=>n.screen_id===o.screen_id && JSON.stringify(n.permissions)===JSON.stringify(o.permissions))));
  const othersAfter = await run("select ecno, screens_json from nt_user_permissions_json where ecno<>'KTM1148' or ecno is null");
  ok("no other user touched", JSON.stringify(othersBefore)===JSON.stringify(othersAfter));
  // idempotent re-run
  for (const b of batches) await tx.request().batch(b);
  const k2 = JSON.parse((await run("select screens_json s from nt_user_permissions_json where ecno='KTM1148'"))[0].s);
  ok("re-run adds nothing", k2.length===k.length && (await run("select count(*) n from vehicle_master"))[0].n===1 && (await run("select count(*) n from screens where comp='masters.VehicleMaster'"))[0].n===1);
  const list = await call("sp_nt_GetVehicleRecords", undefined).catch(async()=> (await tx.request().execute("sp_nt_GetVehicleRecords")).recordset);
  console.log(list);
  ok("seed listed", list.length===1 && list[0].registration_number==="TN66AV3299" && list[0].registration_date==="2025-08-28" && list[0].mfg_month_year==="2025-07-01" && list[0].vehicle_tracker==="Y");
  // create
  const c = await call("sp_nt_CreateVehicleRecords",{registration_number:" tn 01 ab 1234 ",owner_name:"X",vehicle_type:"Bus",fuel_type:"Diesel",registration_date:"2024-01-10T00:00:00.000Z",registration_validity:"2039-01-09",vehicle_amount:"1250000.5",brn_sno:"5",vehicle_tracker:"Yes",created_by:"KTM1148",chassis_number:"CH1",engine_number:"EN1"});
  ok("create normalises reg no", c[0].registration_number==="TN01AB1234" && c[0].vehicle_tracker==="Y" && Number(c[0].vehicle_amount)===1250000.5 && c[0].brn_sno===5, JSON.stringify(c));
  ok("dup reg rejected", /already exists/.test(await err("sp_nt_CreateVehicleRecords",{registration_number:"tn01ab1234"})||""));
  ok("dup chassis rejected", /chassis/.test(await err("sp_nt_CreateVehicleRecords",{registration_number:"TN02",chassis_number:"CH1"})||""));
  ok("blank reg rejected", /required/.test(await err("sp_nt_CreateVehicleRecords",{registration_number:"  "})||""));
  ok("bad type rejected", /Vehicle type/.test(await err("sp_nt_CreateVehicleRecords",{registration_number:"TN03",vehicle_type:"Boat"})||""));
  ok("bad fuel rejected", /Fuel type/.test(await err("sp_nt_CreateVehicleRecords",{registration_number:"TN03",fuel_type:"Water"})||""));
  ok("bad date rejected", /date is not valid/.test(await err("sp_nt_CreateVehicleRecords",{registration_number:"TN03",registration_date:"31-31-2024"})||""));
  ok("validity<date rejected", /before the registration/.test(await err("sp_nt_CreateVehicleRecords",{registration_number:"TN03",registration_date:"2024-05-01",registration_validity:"2024-01-01"})||""));
  ok("negative amount rejected", /numbers/.test(await err("sp_nt_CreateVehicleRecords",{registration_number:"TN03",vehicle_amount:"-5"})||""));
  ok("bad branch rejected", /branch chosen/.test(await err("sp_nt_CreateVehicleRecords",{registration_number:"TN03",brn_sno:"9999"})||""));
  ok("dup within batch rejected", /more than once/.test(await err("sp_nt_CreateVehicleRecords",[{registration_number:"TN05"},{registration_number:"tn 05"}])||""));
  const bulk = await call("sp_nt_CreateVehicleRecords",[{registration_number:"TN10A"},{registration_number:"TN11B",vehicle_type:"Truck"}]);
  ok("bulk create", bulk.length===2);
  ok("nothing half-created after errors", (await run("select count(*) n from vehicle_master"))[0].n===4);
  // update
  const id = c[0].vehicle_sno;
  const u = await call("sp_nt_UpdateVehicleRecords",{id,owner_name:"New Owner",colour:"",fuel_type:"EV",registration_date:"2024-02-02",modified_by:"KTM1148"});
  ok("update changes sent keys only", u[0].owner_name==="New Owner" && u[0].fuel_type==="EV" && u[0].vehicle_type==="Bus" && u[0].chassis_number==="CH1" && u[0].brn_sno===5 && Number(u[0].vehicle_amount)===1250000.5, JSON.stringify(u));
  const u2 = await call("sp_nt_UpdateVehicleRecords",{id,brn_sno:"",fast_tag:"FT-1",vehicle_tracker:"No"});
  ok("blank clears, tracker No", u2[0].brn_sno===null && u2[0].fast_tag==="FT-1" && u2[0].vehicle_tracker==="N");
  ok("update dup reg rejected", /already exists/.test(await err("sp_nt_UpdateVehicleRecords",{id,registration_number:"tn66av3299"})||""));
  ok("update unknown id rejected", /not found/.test(await err("sp_nt_UpdateVehicleRecords",{id:99999})||""));
  const u3 = await call("sp_nt_UpdateVehicleRecords",{id,registration_number:"tn 77 zz 1"});
  ok("update reg normalised", u3[0].registration_number==="TN77ZZ1");
  // delete + revive
  const d = await call("sp_nt_DeleteVehicleRecords",{id});
  ok("delete is soft", d[0].status==="SUCCESS" && (await run(`select is_active a from vehicle_master where vehicle_sno=${id}`))[0].a==="N");
  ok("deleted not listed", !(await tx.request().execute("sp_nt_GetVehicleRecords")).recordset.some(r=>r.vehicle_sno===id));
  const rev = await call("sp_nt_CreateVehicleRecords",{registration_number:"TN77ZZ1",owner_name:"Back again"});
  ok("re-adding revives same row", rev.length===1 && rev[0].vehicle_sno===id && rev[0].is_active==="Y" && rev[0].owner_name==="Back again" && rev[0].chassis_number===null);
  ok("delete unknown rejected", /not found/.test(await err("sp_nt_DeleteVehicleRecords",{id:99999})||""));
  ok("transaction still open", (await run("select @@TRANCOUNT t"))[0].t>=1);
} catch(e){ fail++; console.log("ERROR", e.message); }
try { await tx.rollback(); } catch(e){ console.log("rollback:",e.message) }
const after = await pool.request().query("select OBJECT_ID('dbo.vehicle_master') t, OBJECT_ID('dbo.sp_nt_GetVehicleRecords') p, (select count(*) from screens where comp='masters.VehicleMaster') s");
console.log("after rollback:", after.recordset[0]); ok("rolled back clean", after.recordset[0].t===null && after.recordset[0].p===null && after.recordset[0].s===0);
console.log(`${pass} passed, ${fail} failed`); await pool.close();
