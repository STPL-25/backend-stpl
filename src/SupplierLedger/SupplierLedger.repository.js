import mssql from "mssql";
import { initializeDatabase } from "../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

class SupplierLedgerRepository {
  // -> { allowed, rows }. The procedure (sql/204) checks the screen permission itself and returns no rows without it.
  static async list(ecno, kycSno = null) {
    try {
      const request = mssqlPool.request();
      request.input("Ecno", mssql.VarChar(50), ecno);
      if (kycSno) request.input("kyc_basic_info_sno", mssql.Int, kycSno);
      const result = await request.execute("sp_nt_GetSupplierLedgers");
      return { allowed: !!result.recordsets[0]?.[0]?.allowed, rows: result.recordsets[1] ?? [], entries: result.recordsets[2] ?? [] };
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }
}

export default SupplierLedgerRepository;
