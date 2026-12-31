import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

class ServiceAgreementRepository {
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

  async createServiceAgreement(payload) {
    return this.executeJsonProcedure("sp_nt_CreateServiceAgreement", payload);
  }

  async updateServiceAgreement(payload) {
    return this.executeJsonProcedure("sp_nt_UpdateServiceAgreement", payload);
  }

  async uploadSignedDoc(payload) {
    return this.executeJsonProcedure("sp_nt_UploadServiceAgreementSignedDoc", payload);
  }

  async getSignedDocs(filters = {}) {
    return this.executeJsonProcedure("sp_nt_GetServiceAgreementSignedDocs", filters);
  }

  async approveServiceAgreement(approvalData) {
    return this.executeJsonProcedure("sp_approve_service_agreement", approvalData);
  }

  async getServiceAgreements(filters = {}) {
    return this.executeJsonProcedure("sp_nt_GetServiceAgreements", filters);
  }

  // sql/175: Warranty / AMC / Others covers from the quotation, listed once the goods are on an approved GRN.
  // filters = { hierarchy } — the caller's allowed org rows ([] = nothing).
  async getAmcWarrantyCovers(filters = {}) {
    return this.executeJsonProcedure("sp_nt_GetAmcWarrantyCovers", filters);
  }

  // sql/157: the Statutory Payments block of each Statutory agreement (tab, Fixed/Unfixed, payee, reference).
  async getStatutoryDues() {
    const result = await mssqlPool.request().execute("sp_nt_GetServiceAgreementStatutoryDues");
    return result.recordset;
  }

  // One agreement's whole life (versions, approval trail, cycles + POs) —
  // a single row of three JSON columns, parsed by the service layer.
  async getServiceAgreementHistory(agreement_sno) {
    try {
      const request = mssqlPool.request();
      request.input("agreement_sno", mssql.Int, agreement_sno);
      const result = await request.execute("sp_nt_GetServiceAgreementHistory");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Pending Service Agreements for the logged-in approver. { view: 'all', hierarchy } = every agreement they are involved in
  // (Pending / Approved / Rejected, each row with bucket + awaiting_me) - sql/181.
  async getServiceAgreementsForApproval(ecno, { view, hierarchy } = {}) {
    try {
      const request = mssqlPool.request();
      request.input("Ecno", mssql.VarChar(50), ecno);
      if (view === "all") {
        request.input("View", mssql.VarChar(10), "all");
        request.input("Hierarchy", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchy ?? []));
        request.input("Limit", mssql.Int, 300);
      }
      const result = await request.execute("sp_nt_GetServiceAgreementsForApproval");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // ── Recurring service PO sweep (sql/72_service_agreement_rebuild.sql) ──────
  // The whole PR-auto-create+auto-approve, PO-auto-issue cycle happens
  // server-side in one procedure call — this repo method (and the job that
  // polls it) doesn't orchestrate any of it from Node.
  // Two result sets since sql/81_service_agreement_dispatch_grn.sql: the
  // aggregate summary (unchanged) plus one row per PO actually issued this
  // run, so the caller can dispatch (email/in-app) each individually.
  async processDueRecurringServiceAgreements() {
    try {
      const request = mssqlPool.request();
      const result = await request.execute("sp_nt_ProcessDueRecurringServiceAgreements");
      return {
        summary: result.recordsets?.[0]?.[0] ?? null,
        issued: result.recordsets?.[1] ?? [],
      };
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Flips Approved agreements past period_end_date to Expired.
  async expireServiceAgreements() {
    try {
      const request = mssqlPool.request();
      const result = await request.execute("sp_nt_ExpireServiceAgreements");
      return result.recordset[0]?.expired_count ?? 0;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // ── Notify-before-generation sweep ──────────────────────────────────────
  // Claims due reminders as PENDING and returns them; the job then creates an
  // in-app notification per row and reports back via markAgreementNotificationSent.
  async getAgreementsDueForNotification() {
    try {
      const request = mssqlPool.request();
      const result = await request.execute("sp_nt_GetAgreementsDueForNotification");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // sql/103: claims today's notification-date / PO-date / overdue alerts and returns one row
  // per (alert, recipient) — the approver and the PO-raising department.
  async claimServicePoAlerts() {
    try {
      const result = await mssqlPool.request().execute("sp_nt_ClaimServicePoAlerts");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async markServicePoAlertSent(payload) {
    return this.executeJsonProcedure("sp_nt_MarkServicePoAlertSent", payload);
  }

  // sql/104: pending approvals the approver hasn't been told about yet (all approval types).
  async claimApprovalNotices() {
    try {
      const result = await mssqlPool.request().execute("sp_nt_ClaimApprovalNotices");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // sql/115: approver replaced in a workflow -> notices for the old and the new approver.
  async claimApproverChangeNotices() {
    try {
      const result = await mssqlPool.request().execute("sp_nt_ClaimApproverChangeNotices");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async markApproverChangeNoticeSent(payload) {
    return this.executeJsonProcedure("sp_nt_MarkApproverChangeNoticeSent", payload);
  }

  async markApprovalNoticeSent(payload) {
    return this.executeJsonProcedure("sp_nt_MarkApprovalNoticeSent", payload);
  }

  // sql/148: alternates whose stage cut-off has passed and who haven't been told yet (PR + Payment).
  async claimAlternateApproverNotices() {
    try {
      const result = await mssqlPool.request().execute("sp_nt_ClaimAlternateApproverNotices");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async markAlternateApproverNoticeSent(payload) {
    return this.executeJsonProcedure("sp_nt_MarkAlternateApproverNoticeSent", payload);
  }

  async markAgreementNotificationSent(payload) {
    return this.executeJsonProcedure("sp_nt_MarkAgreementNotificationSent", payload);
  }

  // ── Supplier/Incharge dispatch (sql/81_service_agreement_dispatch_grn.sql) ─
  async getServicePoDispatchInfo(po_basic_sno) {
    try {
      const request = mssqlPool.request();
      request.input("po_basic_sno", mssql.Int, po_basic_sno);
      const result = await request.execute("sp_nt_GetServicePoDispatchInfo");
      return result.recordset?.[0] ?? null;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Header + lines for the Service PO's PDF (sql/214_service_po_pdf_data.sql).
  async getServicePoPdfData(po_basic_sno) {
    try {
      const request = mssqlPool.request();
      request.input("po_basic_sno", mssql.Int, po_basic_sno);
      const result = await request.execute("sp_nt_GetServicePoPdfData");
      return { header: result.recordsets?.[0]?.[0] ?? null, items: result.recordsets?.[1] ?? [] };
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // The PO's supplier (kyc_basic_info_sno) - sp_nt_GetServicePoDispatchInfo does not return it, and the
  // supplier-portal bell is addressed by it. A plain lookup keeps that live procedure untouched.
  async getPoVendorSno(po_basic_sno) {
    try {
      const request = mssqlPool.request();
      request.input("po_basic_sno", mssql.Int, po_basic_sno);
      const result = await request.execute("sp_nt_GetPoVendorSno");
      return result.recordset?.[0]?.vendor_sno ?? null;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // The supplier's contact + how it wants POs (sp_nt_GetKycSupplierContact, sql/194) - same lookup the regular PO flow uses.
  async getVendorContact(vendor_sno) {
    try {
      const request = mssqlPool.request();
      request.input("kyc_basic_info_sno", mssql.Int, vendor_sno);
      const result = await request.execute("sp_nt_GetKycSupplierContact");
      return result.recordset?.[0] ?? null;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Same shared po_history_data audit row the regular PO-email flow already
  // logs via sp_nt_LogPOSentToSupplier (sql/29_pr_tracking.sql,
  // PurchaseTeamRepository.logPOSentToSupplier) — reused as-is for the
  // Supplier dispatch path so both PO flows show up in the same history.
  async logPOSentToSupplier(po_basic_sno, status_by, comment) {
    try {
      const request = mssqlPool.request();
      request.input("po_basic_sno", mssql.Int, po_basic_sno);
      request.input("status_by", mssql.VarChar(20), status_by);
      request.input("comment", mssql.VarChar(250), comment ?? null);
      const result = await request.execute("sp_nt_LogPOSentToSupplier");
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async logServiceDispatchToIncharge(po_basic_sno, status_by, comment) {
    try {
      const request = mssqlPool.request();
      request.input("po_basic_sno", mssql.Int, po_basic_sno);
      request.input("status_by", mssql.VarChar(20), status_by);
      request.input("comment", mssql.VarChar(250), comment ?? null);
      const result = await request.execute("sp_nt_LogServicePoDispatchedToIncharge");
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }
}

export default ServiceAgreementRepository;
