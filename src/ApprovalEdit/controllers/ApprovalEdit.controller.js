import ApprovalEditService from "../services/ApprovalEdit.service.js";

// The approval pages an approver can edit (sql/185 approval_edit_history.entity_type).
export const ENTITY_TYPES = [
  "PR", "PO_QUOTATION", "KYC", "SERVICE_VENDOR_KYC", "SERVICE_AGREEMENT", "SERVICE_PO",
  "SPECIAL_AGREEMENT", "SERVICE_GRN", "GRN", "PAYMENT",
];

class ApprovalEditController {
  // GET /api/approval_edit/history?entity_type=PR&entity_ref=PR26270107
  static async getHistory(req, res) {
    try {
      if (!req.user_ecno) return res.status(401).json({ success: false, error: "Unauthorized" });
      const entityType = String(req.query?.entity_type ?? "").trim().toUpperCase();
      const entityRef = String(req.query?.entity_ref ?? "").trim();
      if (!ENTITY_TYPES.includes(entityType)) {
        return res.status(400).json({ success: false, error: "entity_type is not a known approval page" });
      }
      if (!entityRef || entityRef.length > 60) {
        return res.status(400).json({ success: false, error: "entity_ref is required" });
      }
      const data = await ApprovalEditService.getHistory(entityType, entityRef);
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }
}

export default ApprovalEditController;
