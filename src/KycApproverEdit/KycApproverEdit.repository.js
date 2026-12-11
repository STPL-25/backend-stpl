import mssql from "mssql";
import { initializeDatabase } from "../Dbconnections/Dbconnections.js";
import { toUserFacingError } from "../ApprovalEdit/approvalEditErrors.js";

let mssqlPool = await initializeDatabase();

/**
 * Errors 52320-52339 (backend sql/187) are written for the person who sees them ("This KYC is not waiting for your approval"),
 * so they come back as `userFacing` errors (the controller answers 400); anything else is a real failure.
 */
function translate(error) {
  return toUserFacingError(error) ?? error;
}

class KycApproverEditRepo {
  /** The 8 result sets of sp_nt_ApproverEditKycOpen. Throws when the caller may not edit this KYC. */
  async open(kycId, ecno) {
    try {
      const request = mssqlPool.request();
      request.input("kyc_basic_info_sno", mssql.Int, kycId);
      request.input("ecno", mssql.VarChar(30), String(ecno ?? ""));
      return (await request.execute("sp_nt_ApproverEditKycOpen")).recordsets;
    } catch (error) {
      throw translate(error);
    }
  }

  /** @returns the EDIT_SAVED row of sp_nt_ApproverEditKyc */
  async save(edit) {
    try {
      const request = mssqlPool.request();
      request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify(edit));
      return (await request.execute("sp_nt_ApproverEditKyc")).recordset?.[0];
    } catch (error) {
      throw translate(error);
    }
  }
}

export default KycApproverEditRepo;
