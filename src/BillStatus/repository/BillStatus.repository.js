import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

class BillStatusRepository {
  // -> { allowed, rows }. The procedure checks the screen permission itself and returns no rows without it.
  static async getReport({ ecno, stage, hierarchy }) {
    try {
      const request = mssqlPool.request();
      request.input("Ecno", mssql.VarChar(50), ecno);
      request.input("Stage", mssql.VarChar(10), stage);
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchy ?? []));
      const result = await request.execute("sp_nt_GetBillStatusReport");
      return { allowed: !!result.recordsets[0]?.[0]?.allowed, rows: result.recordsets[1] ?? [] };
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }
}

export default BillStatusRepository;
