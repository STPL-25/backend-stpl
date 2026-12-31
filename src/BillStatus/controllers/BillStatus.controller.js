import BillStatusRepository from "../repository/BillStatus.repository.js";

export const STAGES = ["PR", "PO", "GRN", "PAY", "REC", "STAT"];

class BillStatusController {
  static async getReport(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      const stage = String(req.params.stage ?? "").toUpperCase();
      if (!STAGES.includes(stage)) return res.status(400).json({ success: false, error: `stage must be one of ${STAGES.join(", ")}` });

      // `?? []` keeps a missing org lookup fail-closed.
      const { allowed, rows } = await BillStatusRepository.getReport({ ecno, stage, hierarchy: req.hierarchyJson ?? [] });
      if (!allowed) return res.status(403).json({ success: false, error: "You don't have access to the Bill Status Report" });

      res.json({ success: true, data: rows });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }
}

export default BillStatusController;
