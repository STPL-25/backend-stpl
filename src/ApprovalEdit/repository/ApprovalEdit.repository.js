import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

class ApprovalEditRepository {
  // Every edit an approver made to one record, newest first (sql/185 sp_nt_GetApprovalEditHistory).
  async getHistory(entityType, entityRef) {
    try {
      const request = mssqlPool.request();
      request.input("entity_type", mssql.VarChar(40), entityType);
      request.input("entity_ref", mssql.VarChar(60), entityRef);
      const result = await request.execute("sp_nt_GetApprovalEditHistory");
      return result.recordset;
    } catch (error) {
      console.log(error);
      throw new Error(`Database error: ${error.message}`);
    }
  }
}

export default ApprovalEditRepository;
