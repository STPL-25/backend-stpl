import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

class KYCRepo {
  constructor() {
    this.storedProcedures = {
      getAllKYC: 'sp_get_kyc_info',
      getPendingApprovals: 'sp_get_kyc_approval',
      approveKyc: 'sp_approve_kyc_datas',
      fetchVendorDatas: 'sp_fetch_vendor_datas',
      createSupplierLogin: 'sp_nt_CreateSupplierLogin',
      // getKYCById: 'sp_nt_GetKYCRecordById',
      // createKYC: 'sp_nt_CreateKYCRecord',
      createKYC: 'sp_InsertKYCData',
      // updateKYC: 'sp_nt_UpdateKYCRecord',
      // updateKYCStatus: 'sp_nt_UpdateKYCStatus',
      // uploadDocuments: 'sp_nt_UploadKYCDocuments',
      // getDocuments: 'sp_nt_GetKYCDocuments',
      // getExpiryAlerts: 'sp_nt_GetKYCExpiryAlerts',
      // bulkVerify: 'sp_nt_BulkVerifyKYC',
      // deleteKYC: 'sp_nt_DeleteKYCRecord',
      // getStatistics: 'sp_nt_GetKYCStatistics'
    };
  }

  // hierarchyJson = the caller's company access (sql/164). Always sent by user-facing callers: '[]' (never NULL) when they have none,
  // so a KYC registered for one company is not listed to everyone. NULL would mean "no filter" and is for internal callers only.
  async getAllKYCRecords(hierarchyJson) {
    try {
      const request = mssqlPool.request();
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchyJson ?? []));
      const result = await request.execute(this.storedProcedures.getAllKYC);
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Every supplier with its approval status — sql/97_supplier_status_tracking.sql
  async getSupplierStatusList(hierarchyJson) {
    try {
      const request = mssqlPool.request();
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchyJson ?? []));
      const result = await request.execute("sp_nt_GetSupplierStatusList");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Can this caller see this KYC at all? A KYC registered for one company is hidden from users of other companies (sql/164).
  async isKycVisible(kycBasicInfoSno, hierarchyJson) {
    try {
      const request = mssqlPool.request();
      request.input("kyc_basic_info_sno", mssql.Int, kycBasicInfoSno);
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchyJson ?? []));
      const result = await request.execute("sp_nt_KycVisibleCheck");
      return Boolean(result.recordset?.[0]?.visible);
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // One supplier's approval trail: [header, approval chain, history events]
  async getSupplierStatusTimeline(source, recordId) {
    try {
      const request = mssqlPool.request();
      request.input("source", mssql.VarChar(12), source);
      request.input("record_id", mssql.Int, recordId);
      const result = await request.execute("sp_nt_GetSupplierStatusTimeline");
      return result.recordsets;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Everything entered for one supplier: [basic, addresses, banks, contacts, documents, verifications]
  async getSupplierFullDetails(source, recordId) {
    try {
      const request = mssqlPool.request();
      request.input("source", mssql.VarChar(12), source);
      request.input("record_id", mssql.Int, recordId);
      const result = await request.execute("sp_nt_GetSupplierFullDetails");
      return result.recordsets;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // ── Supplier KYC change requests (grn sql/93) ───────────────────────────────────────────────────────
  // Errors 58601-58630 are written for the person who sees them ("This request is not waiting for you."), so they pass through
  // as-is (userFacing -> the controller answers 400) instead of being wrapped as "Database error: ...".
  #changeError(error) {
    if (error?.number >= 58600 && error?.number < 58700) {
      const businessError = new Error(error.message);
      businessError.userFacing = true;
      return businessError;
    }
    return new Error(`Database error: ${error.message}`);
  }

  // [waiting for me, decided / in progress by me]
  async getKycChangeApprovals(ecno) {
    try {
      const request = mssqlPool.request();
      request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify({ ecno }));
      const result = await request.execute("sp_nt_GetKycChangeApprovals");
      return result.recordsets;
    } catch (error) {
      throw this.#changeError(error);
    }
  }

  async actOnKycChange({ kyc_modified_sno, ecno, action, note }) {
    try {
      const request = mssqlPool.request();
      request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify({ kyc_modified_sno, ecno, action, note }));
      const result = await request.execute("sp_nt_KycChangeAct");
      return result.recordset[0];
    } catch (error) {
      throw this.#changeError(error);
    }
  }

  // view = 'all' (sql/182): every KYC the user raised, holds, acted on or sees through their scope (Pending / Approved / Rejected),
  // newest first and capped; without it: only what is waiting on the user (as before).
  async getPendingApprovals(ecno, { view, hierarchy } = {}) {
    try {
      console.log("Fetching pending approvals for ECNO:", ecno);
      const request = mssqlPool.request();
      request.input('Ecno', mssql.VarChar(50), ecno);
      if (view === 'all') {
        request.input('View', mssql.VarChar(10), 'all');
        request.input('Hierarchy', mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchy ?? []));
        request.input('Limit', mssql.Int, 300);
      }

      const result = await request.execute(this.storedProcedures.getPendingApprovals);
      return result.recordset;
    } catch (error) {
      console.log("Error fetching pending approvals:", error);
      throw new Error(`Database error: ${error.message}`);
    }
  }
  // async getKycApproval(ecno) {
  //   try {
  //     const request = mssqlPool.request();
  //     request.input('Ecno', mssql.VarChar(50), ecno);
  //     const result = await request.execute(this.storedProcedures.getKycApproval);
  //     return result.recordset;
  //   }
  //     catch (error) {
  //     throw new Error(`Database error: ${error.message}`);
  //   }
  // }

  async getKYCRecordById(id) {
    try {
      const request = mssqlPool.request();
      request.input('kycId', mssql.Int, id);
      
      const result = await request.execute(this.storedProcedures.getKYCById);
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async createKYCRecord(data) {
    try {
      const request = mssqlPool.request();
      console.log(data)
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify(data));
      
      const result = await request.execute(this.storedProcedures.createKYC);
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async updateKYCRecord(id, data) {
    try {
      const request = mssqlPool.request();
      request.input('kycId', mssql.Int, id);
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify(data));
      
      const result = await request.execute(this.storedProcedures.updateKYC);
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async updateKYCStatus(id, statusData) {
    try {
      const request = mssqlPool.request();
      request.input('kycId', mssql.Int, id);
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify(statusData));
      
      const result = await request.execute(this.storedProcedures.updateKYCStatus);
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async uploadDocuments(documentData) {
    try {
      const request = mssqlPool.request();
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify(documentData));
      
      const result = await request.execute(this.storedProcedures.uploadDocuments);
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async getKYCDocuments(kycId) {
    try {
      const request = mssqlPool.request();
      request.input('kycId', mssql.Int, kycId);
      
      const result = await request.execute(this.storedProcedures.getDocuments);
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async getExpiryAlerts(daysBeforeExpiry) {
    try {
      const request = mssqlPool.request();
      request.input('daysBeforeExpiry', mssql.Int, daysBeforeExpiry);
      
      const result = await request.execute(this.storedProcedures.getExpiryAlerts);
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async bulkVerifyKYC(data) {
    try {
      const request = mssqlPool.request();
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify(data));
      
      const result = await request.execute(this.storedProcedures.bulkVerify);
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async deleteKYCRecord(id, hardDelete) {
    try {
      const request = mssqlPool.request();
      request.input('kycId', mssql.Int, id);
      request.input('hardDelete', mssql.Bit, hardDelete);
      
      const result = await request.execute(this.storedProcedures.deleteKYC);
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async getKYCStatistics(filters) {
    try {
      const request = mssqlPool.request();
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify(filters));

      const result = await request.execute(this.storedProcedures.getStatistics);
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async approveKyc(approvalData) {
    try {
      const request = mssqlPool.request();
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify(approvalData));
      const result = await request.execute(this.storedProcedures.approveKyc);
      // The SP emits debug SELECTs before its outcome row, so the meaningful
      // recordset is the last one — return them all and let the service pick.
      return result.recordsets;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  /** Saves how the supplier wants to receive POs (sql/194). */
  async savePoDelivery({ kyc_basic_info_sno, po_channel, po_email, po_mobile }) {
    try {
      const request = mssqlPool.request();
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify({ kyc_basic_info_sno, po_channel, po_email, po_mobile }));
      const result = await request.execute("sp_nt_SaveKycPoDelivery");
      return result.recordset?.[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async getSupplierContact(kyc_basic_info_sno) {
    try {
      const request = mssqlPool.request();
      request.input('kyc_basic_info_sno', mssql.Int, kyc_basic_info_sno);
      const result = await request.execute("sp_nt_GetKycSupplierContact");
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // The approved supplier's accounting ledger under Sundry Creditors (sql/203). Idempotent.
  async createSupplierLedger(kyc_basic_info_sno, created_by) {
    try {
      const request = mssqlPool.request();
      request.input('kyc_basic_info_sno', mssql.Int, kyc_basic_info_sno);
      request.input('created_by', mssql.VarChar(30), created_by);
      const result = await request.execute("sp_nt_CreateSupplierLedger");
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async createSupplierLogin({ kyc_basic_info_sno, login_email, password_hash, created_by }) {
    try {
      const request = mssqlPool.request();
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify({
        kyc_basic_info_sno,
        login_email,
        password_hash,
        created_by,
      }));
      const result = await request.execute(this.storedProcedures.createSupplierLogin);
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async fetchVendorDatas(filters = {}) {
    try {
      const request = mssqlPool.request();
      request.input('jsonInput', mssql.NVarChar(mssql.MAX), JSON.stringify(filters));
      const result = await request.execute(this.storedProcedures.fetchVendorDatas);
      // SP returns a single row with the FOR JSON result
      const raw = result.recordset?.[0];
      const jsonStr = raw ? Object.values(raw)[0] : null;
      return jsonStr ? JSON.parse(jsonStr) : { vendors: [] };
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Returns the subset of `mappings` whose {com_sno, div_sno, brn_sno, dept_sno} does NOT
  // form a real chain in the masters (i.e. the department doesn't actually belong to that
  // branch/division/company). An empty array means every mapping is valid. This is what
  // stops a client from saving a nonsensical combination — e.g. a branch from one company
  // paired with a department from another.
  async validateOrgMappings(mappings) {
    if (!Array.isArray(mappings) || mappings.length === 0) return [];
    const invalid = [];
    for (const m of mappings) {
      try {
        const request = mssqlPool.request();
        request.input('com_sno', mssql.Int, m.com_sno);
        request.input('div_sno', mssql.Int, m.div_sno);
        request.input('brn_sno', mssql.Int, m.brn_sno);
        request.input('dept_sno', mssql.Int, m.dept_sno);
        const result = await request.execute("sp_nt_ValidateKycOrgMapping");
        if (result.recordset.length === 0) invalid.push(m);
      } catch (error) {
        invalid.push(m);
      }
    }
    return invalid;
  }

  // One row per {com_sno, div_sno, brn_sno, dept_sno} mapping — never a cross-join of
  // independently selected companies/divisions/branches/departments.
  async createKYCOrgMappings(kycBasicInfoSno, mappings, createdBy) {
    if (!Array.isArray(mappings) || mappings.length === 0) return [];
    const inserted = [];
    for (const m of mappings) {
      const request = mssqlPool.request();
      request.input('kyc_basic_info_sno', mssql.Int, kycBasicInfoSno);
      request.input('com_sno', mssql.Int, m.com_sno);
      request.input('div_sno', mssql.Int, m.div_sno);
      request.input('brn_sno', mssql.Int, m.brn_sno);
      request.input('dept_sno', mssql.Int, m.dept_sno);
      request.input('is_primary', mssql.Char(1), m.is_primary ? 'Y' : 'N');
      request.input('created_by', mssql.NVarChar(50), createdBy || '');
      const result = await request.execute("sp_nt_InsertKycOrgMapping");
      inserted.push(result.recordset[0]);
    }
    return inserted;
  }

  async getKYCOrgMappings(kycBasicInfoSno) {
    const request = mssqlPool.request();
    request.input('kyc_basic_info_sno', mssql.Int, kycBasicInfoSno);
    const result = await request.execute("sp_nt_GetKycOrgMappings");
    return result.recordset;
  }
}

export default KYCRepo;
