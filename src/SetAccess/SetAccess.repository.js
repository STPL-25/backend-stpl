import mssql from "mssql";
import { initializeDatabase } from "../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

async function run(procedure, parameters) {
  const request = mssqlPool.request();
  request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify(parameters));
  return (await request.execute(procedure)).recordset ?? [];
}

/** The two portal logins, through the procedures their own screens already use. */
class SetAccessRepository {
  async findAccount(kind, id) {
    if (kind === "supplier") {
      const [row] = await run("sp_nt_SupplierLoginByCode", { supp_code: id });
      return row && { ...row, name: row.company_name, login: row.supp_code };
    }
    const [row] = await run("sp_nt_GetNonStaffLoginById", { login_id: id });
    return row && { ...row, name: row.full_name, login: row.login_id };
  }

  async setPassword(kind, account, password_hash) {
    if (kind === "supplier") {
      await run("sp_nt_SetSupplierPassword", { kyc_basic_info_sno: account.kyc_basic_info_sno, password_hash });
    } else {
      await run("sp_nt_SetNonStaffPassword", { login_id: account.login, password_hash });
    }
  }
}

export default SetAccessRepository;
