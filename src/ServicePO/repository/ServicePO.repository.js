import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

class ServicePoRepository {
  async executeJsonProcedure(procedureName, parameters) {
    try {
      const request = mssqlPool.request();
      if (parameters !== undefined) {
        request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify(parameters));
      }
      const result = await request.execute(procedureName);
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async submitServicePoEntry(payload) {
    return this.executeJsonProcedure("sp_nt_SubmitServicePoEntry", payload);
  }

  async approveServicePoCycle(approvalData) {
    return this.executeJsonProcedure("sp_nt_ApproveServicePoCycle", approvalData);
  }

  async submitFixedInvoice(payload) {
    return this.executeJsonProcedure("sp_nt_SubmitFixedServicePoInvoice", payload);
  }

  async uploadInvoice(payload) {
    return this.executeJsonProcedure("sp_nt_UploadServicePoInvoice", payload);
  }

  async attachEntryInvoice(payload) {
    return this.executeJsonProcedure("sp_nt_AttachServicePoEntryInvoice", payload);
  }

  async getInvoices(filters = {}) {
    return this.executeJsonProcedure("sp_nt_GetServicePoInvoices", filters);
  }

  async getServicePoCycles(filters = {}) {
    return this.executeJsonProcedure("sp_nt_GetServicePoCycles", filters);
  }

  // Pending Service PO cycles for the logged-in approver. { view: 'all', hierarchy } = every cycle they are involved in
  // (Pending / Approved / Rejected, each row with bucket + awaiting_me) - sql/181.
  async getServicePoCyclesForApproval(ecno, { view, hierarchy } = {}) {
    try {
      const request = mssqlPool.request();
      request.input("Ecno", mssql.VarChar(50), ecno);
      if (view === "all") {
        request.input("View", mssql.VarChar(10), "all");
        request.input("Hierarchy", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchy ?? []));
        request.input("Limit", mssql.Int, 300);
      }
      const result = await request.execute("sp_nt_GetServicePoCyclesForApproval");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }
}

export default ServicePoRepository;
