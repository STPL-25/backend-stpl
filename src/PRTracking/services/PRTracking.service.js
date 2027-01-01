import PRTrackingRepository from "../repository/PRTracking.repository.js";

const repository = new PRTrackingRepository();

// Screen this feature is registered under (sql/29_pr_tracking.sql) — the
// "Team / Org View" tab requires permission_id 7 ("Approve") granted on it,
// on top of base view access, matching the user's own framing: whoever
// manages Role Permissions grants that elevated visibility per person.
const SCREEN_COMP = "PRTrackingPage";
const ORG_VIEW_PERMISSION_ID = 7;

class PRTrackingService {
  async getMyPRTracking(ecno) {
    return repository.getMyPRTracking(ecno);
  }

  async canViewOrgTracking(ecno) {
    return repository.hasScreenPermission(ecno, SCREEN_COMP, ORG_VIEW_PERMISSION_ID);
  }

  async getOrgPRTracking(scope) {
    return repository.getOrgPRTracking(scope);
  }

  async getPoSendReport({ ecno, ...filters }) {
    const all_scope = await this.canViewOrgTracking(ecno);
    return repository.getPoSendReport({ ecno, all_scope, ...filters });
  }

  // Who may open one PR's timeline: its requester, anyone whose org access covers it, or anyone in its approval journey.
  async checkPrAccess(args) {
    return repository.checkPrAccess(args);
  }

  async getPRTrackingTimeline(pr_no) {
    const [
      prHeader,
      quotations,
      quotationHistory,
      purchaseOrders,
      poHistory,
      dispatchSlips,
      dispatchDeliveries,
      gateEntries,
      grns,
      grnHistory,
      inventoryMovements,
      approvalStages,
      approvalHistory,
      quotationStages,
      prCore,
    ] = await repository.getPRTrackingTimeline(pr_no);

    // sql/99 — null when the engine has no record of this PR
    const approvalEngine = await repository.getApprovalEngine(pr_no);
    const poSends = await repository.getPoSends(pr_no);

    return {
      prHeader,
      quotations,
      quotationHistory,
      purchaseOrders,
      poHistory,
      dispatchSlips,
      dispatchDeliveries,
      gateEntries,
      grns,
      grnHistory,
      inventoryMovements,
      approvalStages,
      approvalHistory,
      // sql/96: the approval chain(s) the PR's quotations went through (the "PO approval"),
      // and the PR row itself (status + who it is with right now).
      quotationStages,
      prCore,
      // The engine's stage states and action log: conditional stages, forwards, send-backs, edits.
      approvalEngine,
      // sql/218: each attempt to send a PO of this PR to its supplier (channel, recipient, result, PDF).
      poSends,
    };
  }

  async getPrNoByPoBasicSno(po_basic_sno) {
    return repository.getPrNoByPoBasicSno(po_basic_sno);
  }
}

export default new PRTrackingService();
