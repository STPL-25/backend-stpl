import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";
import { randomUUID } from "node:crypto";
import { poWorkflowMissingMessage } from "../poWorkflowMessage.js";

let mssqlPool = await initializeDatabase();

const DRAFT_TTL = 30 * 24 * 60 * 60; // 30 days

class PurchaseTeamRepository {
  async executeStoredProcedure(procedureName, parameters = {}) {
    try {
      const request = mssqlPool.request();
      if (Object.keys(parameters).length > 0) {
        request.input(
          "jsonInput",
          mssql.NVarChar(mssql.MAX),
          JSON.stringify(parameters)
        );
      }
      const result = await request.execute(procedureName);
      return result.recordset;
    } catch (error) {
      console.log(error)
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // ── GET APPROVED PRs FOR PURCHASE TEAM ──────────────────────────────────
  // sp_nt_GetApprovedPRsForPurchase takes @HierarchyJson directly (not the
  // generic @jsonInput blob every other proc here uses) — bind it by name.
  async getApprovedPRs(hierarchyJson) {
    try {
      const request = mssqlPool.request();
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchyJson ?? []));
      const result = await request.execute("sp_nt_GetApprovedPRsForPurchase");
      return result.recordset;
    } catch (error) {
      console.log(error);
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async getVendorDrivenApprovedPRs(filters = {}) {
    return this.executeStoredProcedure("sp_nt_GetVendorDrivenApprovedPRs", filters);
  }

  // ── GET APPROVED VENDORS (from KYC) ─────────────────────────────────────
  // sp_nt_GetApprovedVendors takes @HierarchyJson directly (sql/164) - the caller's company access; '[]' when they have none, never NULL.
  async getApprovedVendors(filters = {}, hierarchyJson) {
    try {
      const request = mssqlPool.request();
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchyJson ?? []));
      const result = await request.execute("sp_nt_GetApprovedVendors");
      return result.recordset;
    } catch (error) {
      console.log(error);
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // ── SUPPLIER QUOTATION ──────────────────────────────────────────────────
  // sp_nt_CreateSupplierQuotation never raises: its CATCH block returns a `success = 0` row (message, error_number)
  // and the quotation is NOT saved. That row used to be passed straight through, so the controller answered
  // success:true and the screen said "Supplier quotation created" for a quotation that did not exist (seen when no
  // PO approval workflow was configured for the branch/department, error 52112). Turn that row into a real error.
  async createSupplierQuotation(quotationData) {
    console.log("Creating supplier quotation with data:", quotationData);
    const rows = await this.executeStoredProcedure("sp_nt_CreateSupplierQuotation", quotationData);
    const row = rows?.[0];
    if (row && (row.success === 1 || row.success === true)) return rows;

    const number = Number(row?.error_number);
    if (number === 52112) throw Object.assign(new Error(poWorkflowMissingMessage()), { status: 400, code: "NO_PO_WORKFLOW" });
    const message = row?.message || "The quotation was not saved.";
    // 50000+ = a message the procedure raised on purpose (validation) -> show it as is; anything else is a database fault.
    if (number >= 50000) throw Object.assign(new Error(message), { status: 400 });
    throw new Error(`Database error: ${message}`);
  }

  // Is a Purchase Order approval workflow configured for the scope a quotation would be raised in? (sql/159)
  async checkPoWorkflow({ com_sno, div_sno, brn_sno, dept_sno }) {
    try {
      const request = mssqlPool.request();
      request.input("com_sno", mssql.Int, com_sno);
      request.input("div_sno", mssql.Int, div_sno);
      request.input("brn_sno", mssql.Int, brn_sno);
      request.input("dept_sno", mssql.Int, dept_sno);
      const result = await request.execute("sp_nt_CheckPoWorkflow");
      return result.recordset[0] ?? { configured: false, workflow_types_id: null, scope_label: null };
    } catch (error) {
      console.log(error);
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async updateSupplierQuotation(quotationData) {
    return this.executeStoredProcedure("sp_nt_UpdateSupplierQuotation", quotationData);
  }

  async getSupplierQuotations(prBasicSno, pr_no) {
    try {
      const request = mssqlPool.request();
      console.log("Fetching supplier quotations for PR Basic Sno:", prBasicSno, "and PR No:", pr_no);
      request.input("pr_basic_sno", mssql.Int, prBasicSno);
      request.input("pr_no", mssql.VarChar(20), pr_no);

      const result = await request.execute("sp_nt_GetSupplierQuotations");
      return result.recordset;
    } catch (error) {
      console.log(error)
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // MSME (from the supplier KYC) + intrastate/interstate (our billing company GSTIN vs supplier GSTIN state prefix).
  async getQuotationSupplyInfo(vendorSno, comSno) {
    try {
      const request = mssqlPool.request();
      request.input("vendor_sno", mssql.Int, vendorSno);
      request.input("com_sno", mssql.Int, comSno ?? null);
      const result = await request.execute("sp_nt_GetQuotationSupplyInfo");
      return result.recordset[0] ?? null;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // While a quotation is still in PO approval (status 'P' with a current approver), only that approver may
  // pick the winner, and only from a stage flagged can_select_quotation = 'Y' in the workflow. Once the
  // approval is over (any other status) the old Purchase-side behaviour is untouched.
  async assertCanSelectQuotation(sqBasicSno, ecno) {
    const request = mssqlPool.request();
    request.input("sq_basic_sno", mssql.Int, sqBasicSno);
    const result = await request.execute("sp_nt_GetQuotationSelectionState");
    const row = result.recordset[0];
    if (!row) throw new Error("Quotation not found");
    if (row.status !== "P" || !row.approver_ecno) return;
    if (row.approver_ecno !== ecno) throw new Error("Only the current approver can select a quotation");
    let stages = [];
    try { stages = JSON.parse(row.stage_order_json || "[]"); } catch { /* treated as no stages */ }
    const stage = stages.find((s) => s.approver_ecno === ecno);
    if (stage?.can_select_quotation !== "Y") {
      throw new Error("Your approval stage is not allowed to select a quotation");
    }
  }

  async selectQuotation(selectedQuotation, selectedBy) {
    try {
      selectedQuotation.selected_by = selectedBy;
      const request = mssqlPool.request();
      console.log("Selecting quotation with data:", selectedQuotation);
      request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify(selectedQuotation));
      const result = await request.execute("sp_nt_SelectSupplierQuotation");
      console.log(result)
      
      return result.recordset;
    } catch (error) {
      console.log(error);
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Clears the approver's pick (sql/196) so a mistaken selection can be undone.
  async deselectQuotation(selectedQuotation, selectedBy) {
    try {
      const request = mssqlPool.request();
      request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify({ ...selectedQuotation, selected_by: selectedBy }));
      const result = await request.execute("sp_nt_DeselectSupplierQuotation");
      const row = result.recordset?.[0];
      if (row?.Status === "Failed") throw new Error(row.ErrorMessage);
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // ── CREATE PO FROM QUOTATION ────────────────────────────────────────────
  async createPOFromQuotation(poData) {
    return this.executeStoredProcedure("sp_nt_CreatePOFromQuotation", poData);
  }

  async createVendorDrivenPO(poData) {
    const rows = await this.executeStoredProcedure("sp_nt_CreateVendorDrivenPOFromPR", poData);
    // The SP's result set doesn't carry terms_conditions; the PO PDF needs the
    // scope-resolved T&C text, so attach what the SP just stored on the PO.
    try {
      const poSno = rows?.[0]?.po_basic_sno;
      if (poSno) {
        const request = mssqlPool.request();
        request.input("po_basic_sno", mssql.Int, poSno);
        const result = await request.execute("sp_nt_GetPoTermsConditions");
        rows[0].terms_conditions = result.recordset?.[0]?.terms_conditions ?? null;
      }
    } catch (err) {
      console.error("Unable to attach terms_conditions to vendor-driven PO:", err.message);
    }
    return rows;
  }

  // Vendor contact for the "PO generated" email — vendor_sno on a PO is the
  // same key as kyc_basic_info_sno (see sp_get_po_details_for_approval).
  async getVendorContact(vendor_sno) {
    try {
      const request = mssqlPool.request();
      // vendor_sno on a PO is the kyc_basic_info_sno (same procedure the KYC repository uses for the supplier contact)
      request.input("kyc_basic_info_sno", mssql.Int, vendor_sno);
      const result = await request.execute("sp_nt_GetKycSupplierContact");
      return result.recordset[0];
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Persists the FTP URL of the emailed PO PDF against its po_request_info row.
  async savePOPdfUrl(po_basic_sno, url) {
    try {
      const request = mssqlPool.request();
      request.input("po_basic_sno", mssql.Int, po_basic_sno);
      request.input("url", mssql.NVarChar(500), url);
      await request.execute("sp_nt_SavePoPdfUrl");
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Primary bank account of a supplier (for the PO PDF's payment block).
  async getVendorBankDetails(vendor_sno) {
    try {
      const request = mssqlPool.request();
      request.input("vendor_sno", mssql.Int, vendor_sno);
      const result = await request.execute("sp_nt_GetVendorPrimaryBank");
      return result.recordset?.[0] ?? null;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // ── UPDATE ITEM QUANTITY ────────────────────────────────────────────────
  async updateItemQuantity(updateData) {
    return this.executeStoredProcedure("sp_nt_UpdatePOItemQuantity", updateData);
  }

  // ── PO CONFIRMATION (Step 1) ─────────────────────────────────────────────

  async savePOConfirmation(confirmationData) {
    return this.executeStoredProcedure("sp_nt_SavePOConfirmation", confirmationData);
  }

  // prNo separates the parts of a split PR ("PR26270026/1"), which share one pr_basic_sno.
  async getPOConfirmation(prBasicSno, prNo = null) {
    try {
      const request = mssqlPool.request();
      request.input("pr_basic_sno", mssql.Int, prBasicSno);
      request.input("pr_no", mssql.VarChar(40), prNo);
      const result = await request.execute("sp_nt_GetPOConfirmation");
      if (!result.recordset || result.recordset.length === 0) return null;

      const row = result.recordset[0];
      let items = [];
      if (row.confirmation_items) {
        try {
          items = typeof row.confirmation_items === "string"
            ? JSON.parse(row.confirmation_items)
            : row.confirmation_items;
        } catch { /* ignore */ }
      }
      return { ...row, items };
    } catch (error) {
      // Before sql/212 is applied nothing can have been saved, so there is simply no confirmation to restore.
      if (error.number === 2812) return null;
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // ── SPLIT GROUPS ────────────────────────────────────────────────────────

  async saveSplitGroup(splitData) {
    console.log("Saving split group with data:", splitData);
    return this.executeStoredProcedure("sp_split_pr", splitData);
  }
//sp_InserPurchaseRecords
  async getSplitGroups(prBasicSno) {
    try {
      const request = mssqlPool.request();
      request.input("pr_basic_sno", mssql.Int, prBasicSno);

      const result = await request.execute("sp_nt_GetSplitGroups");
      return result.recordset;
    } catch (error) {
      if (error.number === 2812) return [];
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async updateSplitGroupOrg(data) {
    return this.executeStoredProcedure("sp_nt_UpdateSplitGroupOrg", data);
  }

  // ── DRAFT OPERATIONS (Redis) ────────────────────────────────────────────
  // Redis integration commented out — will be reintegrated later.

  async saveQuotationDraft(redisClient, ecno, draftData) {
    if (!redisClient) return null;
    const draftId = randomUUID();
    const key = `purchase_team:quotation_draft:${ecno}:${draftId}`;
    const indexKey = `purchase_team:quotation_drafts:${ecno}`;

    const payload = {
      ...draftData,
      draftId,
      ecno,
      status: "Draft",
      savedAt: new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    };

    await redisClient.setEx(key, DRAFT_TTL, JSON.stringify(payload));
    await redisClient.sAdd(indexKey, draftId);
    await redisClient.expire(indexKey, DRAFT_TTL);
    return { draftId, savedAt: payload.savedAt };
  }

  async getQuotationDrafts(redisClient, ecno) {
    if (!redisClient) return [];
    const indexKey = `purchase_team:quotation_drafts:${ecno}`;
    const draftIds = await redisClient.sMembers(indexKey);
    if (!draftIds || draftIds.length === 0) return [];

    const drafts = await Promise.all(
      draftIds.map(async (draftId) => {
        const key = `purchase_team:quotation_draft:${ecno}:${draftId}`;
        const raw = await redisClient.get(key);
        if (!raw) {
          await redisClient.sRem(indexKey, draftId);
          return null;
        }
        return JSON.parse(raw);
      })
    );

    return drafts
      .filter(Boolean)
      .sort((a, b) => new Date(b.updatedAt) - new Date(a.updatedAt));
  }

  async deleteQuotationDraft(redisClient, ecno, draftId) {
    if (!redisClient) return false;
    const key = `purchase_team:quotation_draft:${ecno}:${draftId}`;
    const indexKey = `purchase_team:quotation_drafts:${ecno}`;
    const deleted = await redisClient.del(key);
    await redisClient.sRem(indexKey, draftId);
    return deleted > 0;
  }

  // ── PR TRACKING HOOK ─────────────────────────────────────────────────────
  // Additive-only audit row (sql/29_pr_tracking.sql) — logs the "PO sent to
  // supplier" transition, which nothing recorded before. Never called in a
  // way that can affect the sendPOEmail response itself.
  async logPOSentToSupplier(po_basic_sno, status_by, comment) {
    const request = mssqlPool.request();
    request.input("po_basic_sno", mssql.Int, po_basic_sno);
    request.input("status_by", mssql.VarChar(20), status_by);
    request.input("comment", mssql.VarChar(250), comment ?? null);
    const result = await request.execute("sp_nt_LogPOSentToSupplier");
    return result.recordset[0];
  }

  async logPoSend(row) {
    const request = mssqlPool.request();
    request.input("po_basic_sno", mssql.Int, row.po_basic_sno);
    request.input("po_no", mssql.VarChar(60), row.po_no ?? null);
    request.input("channel", mssql.VarChar(10), row.channel);
    request.input("requested_channel", mssql.VarChar(10), row.requested_channel);
    request.input("sent_to", mssql.NVarChar(200), row.sent_to);
    request.input("send_status", mssql.VarChar(10), row.send_status);
    request.input("reason", mssql.NVarChar(500), row.reason);
    request.input("po_pdf_url", mssql.NVarChar(500), row.po_pdf_url);
    request.input("sent_by", mssql.VarChar(50), row.sent_by);
    await request.execute("sp_nt_LogPoSend");
  }

  async getPrNoByPoBasicSno(po_basic_sno) {
    const request = mssqlPool.request();
    request.input("po_basic_sno", mssql.Int, po_basic_sno);
    const result = await request.execute("sp_nt_GetPrNoByPoBasicSno");
    return result.recordset[0]?.pr_no ?? null;
  }
}

export default PurchaseTeamRepository;
