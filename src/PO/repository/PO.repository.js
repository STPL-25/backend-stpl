import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";
import { toUserFacingError } from "../../ApprovalEdit/approvalEditErrors.js";

let mssqlPool = await initializeDatabase();

class PORepository {
  constructor() {
    this.storedProcedureMap = {
      // Pending supplier quotations awaiting the logged-in approver
      getPoRecords: "sp_nt_GetQuotationsForApproval",
      // Approve / reject a supplier quotation (advances the workflow stage)
      approvePo: "sp_nt_ApproveSupplierQuotation",
      // The approver whose stage has "Can Edit Data" changes the quotation in place (sql/186)
      approverEditQuotation: "sp_nt_ApproverEditQuotation",
    };
  }

  

  // Pending quotations for the logged-in approver. The SP returns one row per
  // quotation with header + vendor columns plus JSON columns:
  //   quotation_item_details, stage_order_json, quotation_history,
  //   pr_header, original_pr_item_details
  // view = "all" (sql/182): every requisition the user is involved in, with its quotations and a bucket (P / A / R), newest first and
  // capped; without it: only what is waiting on the user (as before).
  async getPoRecords(ecno, hierarchyJson, { view } = {}) {
    try {
      const request = mssqlPool.request();
      request.input("Ecno", mssql.VarChar(50), ecno);
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchyJson ?? []));
      if (view === "all") {
        request.input("View", mssql.VarChar(10), "all");
        request.input("Limit", mssql.Int, 300);
      }
      const result = await request.execute(this.storedProcedureMap["getPoRecords"]);
      return result.recordset;
    } catch (error) {
      console.log(error);
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // approvalData: { sq_basic_sno, quotation_ref_no, approved_by, comments, approval_stages, action }
  async approvePo(approvalData) {
    try {
      console.log("approvalData", approvalData);
      const request = mssqlPool.request();
      request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify(approvalData));
      const result = await request.execute(this.storedProcedureMap["approvePo"]);
      console.log("approvePo result", result.recordset);
      return result.recordset;
    } catch (error) {
      console.log(error);
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // editData: { sq_basic_sno, edited_by, reason, ...header fields, items } - see sp_nt_ApproverEditQuotation.
  // The procedure THROWs 523xx for things the approver can fix (not your quotation, stage may not edit, nothing changed ...):
  // those come back as userFacing errors so the controller answers 400 with the message.
  async approverEditQuotation(editData) {
    try {
      const request = mssqlPool.request();
      request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify(editData));
      const result = await request.execute(this.storedProcedureMap["approverEditQuotation"]);
      return result.recordset;
    } catch (error) {
      const friendly = toUserFacingError(error);
      if (friendly) throw friendly;
      console.log(error);
      throw new Error(`Database error: ${error.message}`);
    }
  }
}

export default PORepository;
