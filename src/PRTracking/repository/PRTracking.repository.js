import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

class PRTrackingRepository {
  async getMyPRTracking(ecno) {
    try {
      const request = mssqlPool.request();
      request.input("ecno", mssql.VarChar(20), ecno);
      const result = await request.execute("sp_nt_GetMyPRTracking");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // `hierarchy` = the caller's allowed {com_sno, div_sno, brn_sno, dept_sno} rows (sql/188). Always sent as a JSON
  // array — an empty one when the user has no access, never NULL, which the procedure reads as "no filter".
  async getOrgPRTracking({ com_sno, div_sno, brn_sno, dept_sno, hierarchy }) {
    try {
      const request = mssqlPool.request();
      request.input("com_sno", mssql.Int, com_sno);
      request.input("div_sno", mssql.Int, div_sno ?? null);
      request.input("brn_sno", mssql.Int, brn_sno ?? null);
      request.input("dept_sno", mssql.Int, dept_sno ?? null);
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchy ?? []));
      const result = await request.execute("sp_nt_GetOrgPRTracking");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Multiple result sets: PR header, quotation, quotation history, PO,
  // PO history, dispatch, dispatch delivery, gate entry, GRN, GRN history,
  // inventory movements, PR stage chain, PR approval history, quotation stage
  // chains, PR core row — see sql/96_pr_tracking_po_approval_and_names.sql for the
  // exact order (the service destructures by position).
  async getPRTrackingTimeline(pr_no) {
    try {
      const request = mssqlPool.request();
      request.input("pr_no", mssql.VarChar(30), pr_no);
      const result = await request.execute("sp_nt_GetPRTrackingTimeline");
      return result.recordsets;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // The conditional-approval engine's view of the PR (sql/99): which stages it needs, the state of each,
  // and every approve / forward / send-back / edit. Best-effort by design — an older database without the
  // engine (or a PR it does not know) just returns null and the tracker falls back to the plain history.
  async getApprovalEngine(pr_no) {
    try {
      const request = mssqlPool.request();
      request.input("pr_no", mssql.VarChar(30), pr_no);
      request.input("ecno", mssql.VarChar(30), "");
      const result = await request.execute("sp_nt_PrApprovalContext");
      const [summary, stages, , , log] = result.recordsets;
      if (!summary?.[0]?.has_instance) return null;
      return { summary: summary[0], stages: stages ?? [], log: log ?? [] };
    } catch {
      return null;
    }
  }

  // May `ecno` open this PR's timeline? -> { found, allowed, reason: CREATOR | SCOPE | INVOLVED | null } (sql/189).
  // `hierarchy` is the caller's allowed org rows; unlike the list procedures NULL/[] here simply means "no org grant"
  // (this is an access check: it can only ever say no more often, never open a PR up).
  async checkPrAccess({ pr_no, ecno, hierarchy }) {
    try {
      const request = mssqlPool.request();
      request.input("pr_no", mssql.VarChar(30), pr_no);
      request.input("ecno", mssql.VarChar(50), ecno);
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchy ?? []));
      const result = await request.execute("sp_nt_CanViewPRTracking");
      const row = result.recordset[0] ?? {};
      return { found: !!row.found, allowed: !!row.allowed, reason: row.reason ?? null };
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  // Where each PO of this PR was sent (sql/218). Best-effort: a database without the log just shows none.
  async getPoSends(pr_no) {
    try {
      const request = mssqlPool.request();
      request.input("pr_no", mssql.VarChar(30), pr_no);
      const result = await request.execute("sp_nt_GetPoSendLogByPr");
      return result.recordset ?? [];
    } catch (error) {
      console.error("PO send log unavailable:", error.message);
      return [];
    }
  }

  // `all_scope` = holds the org view permission; without it only POs of the caller's own PRs are returned.
  async getPoSendReport({ ecno, all_scope, hierarchy, from_date, to_date, channel, send_status }) {
    try {
      const request = mssqlPool.request();
      request.input("ecno", mssql.VarChar(50), ecno);
      request.input("all_scope", mssql.Bit, all_scope ? 1 : 0);
      request.input("HierarchyJson", mssql.NVarChar(mssql.MAX), JSON.stringify(hierarchy ?? []));
      request.input("from_date", mssql.VarChar(10), from_date ?? null);
      request.input("to_date", mssql.VarChar(10), to_date ?? null);
      request.input("channel", mssql.VarChar(10), channel ?? null);
      request.input("send_status", mssql.VarChar(10), send_status ?? null);
      const result = await request.execute("sp_nt_GetPoSendReport");
      return result.recordset;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async getPrNoByPoBasicSno(po_basic_sno) {
    try {
      const request = mssqlPool.request();
      request.input("po_basic_sno", mssql.Int, po_basic_sno);
      const result = await request.execute("sp_nt_GetPrNoByPoBasicSno");
      return result.recordset[0]?.pr_no ?? null;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }

  async hasScreenPermission(ecno, screen_comp, permission_id) {
    try {
      const request = mssqlPool.request();
      request.input("ecno", mssql.VarChar(20), ecno);
      request.input("screen_comp", mssql.VarChar(100), screen_comp);
      request.input("permission_id", mssql.Int, permission_id);
      const result = await request.execute("sp_nt_HasScreenPermission");
      return !!result.recordset[0]?.has_permission;
    } catch (error) {
      throw new Error(`Database error: ${error.message}`);
    }
  }
}

export default PRTrackingRepository;
