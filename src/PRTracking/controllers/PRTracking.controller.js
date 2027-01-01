import PRTrackingService from "../services/PRTracking.service.js";

class PRTrackingController {
  static async getMyTracking(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      const data = await PRTrackingService.getMyPRTracking(ecno);
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  // Lets the frontend decide whether to render the "Team / Org View" tab at
  // all, without duplicating the permission rule client-side — the org data
  // endpoint below still enforces this independently either way.
  static async canViewOrgTracking(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      const allowed = await PRTrackingService.canViewOrgTracking(ecno);
      res.json({ success: true, data: { allowed } });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  static async getOrgTracking(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      const allowed = await PRTrackingService.canViewOrgTracking(ecno);
      if (!allowed) {
        return res.status(403).json({ success: false, error: "Not granted access to the org-wide PR tracking view" });
      }

      const { com_sno, div_sno, brn_sno, dept_sno } = req.query;
      if (!com_sno) {
        return res.status(400).json({ success: false, error: "com_sno is required" });
      }

      // The permission above only unlocks the tab. Which PRs it may list is the caller's own org access: the
      // requested company/division/branch/department is a filter INSIDE that access, never a way past it.
      // `?? []` keeps it fail-closed — NULL would mean "no filter" to the procedure.
      const data = await PRTrackingService.getOrgPRTracking({
        com_sno: Number(com_sno),
        div_sno: div_sno ? Number(div_sno) : null,
        brn_sno: brn_sno ? Number(brn_sno) : null,
        dept_sno: dept_sno ? Number(dept_sno) : null,
        hierarchy: req.hierarchyJson ?? [],
      });
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  // Where POs were sent: own PRs, plus everything in the caller's org access with the org view permission.
  static async getPoSendReport(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      const day = (v) => (/^\d{4}-\d{2}-\d{2}$/.test(v ?? "") ? v : null);
      const oneOf = (v, allowed) => (allowed.includes(v) ? v : null);
      const data = await PRTrackingService.getPoSendReport({
        ecno,
        hierarchy: req.hierarchyJson ?? [],
        from_date: day(req.query.from_date),
        to_date: day(req.query.to_date),
        channel: oneOf(req.query.channel, ["EMAIL", "WHATSAPP"]),
        send_status: oneOf(req.query.send_status, ["SENT", "FAILED"]),
      });
      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }

  static async getTimeline(req, res) {
    try {
      const ecno = req.user_ecno;
      if (!ecno) return res.status(401).json({ success: false, error: "Unauthorized" });

      const { pr_no } = req.params;
      if (!pr_no) return res.status(400).json({ success: false, error: "pr_no is required" });

      // Not every logged-in user may read every PR's journey (quotations, suppliers, PO/GRN detail, comments).
      // Checked BEFORE the timeline is built; `?? []` keeps a missing org lookup fail-closed.
      const access = await PRTrackingService.checkPrAccess({ pr_no, ecno, hierarchy: req.hierarchyJson ?? [] });
      if (!access.found) return res.status(404).json({ success: false, error: "PR not found" });
      if (!access.allowed) {
        return res.status(403).json({ success: false, error: "You don't have access to this purchase requisition" });
      }

      const data = await PRTrackingService.getPRTrackingTimeline(pr_no);
      if (!data.prHeader?.length) {
        return res.status(404).json({ success: false, error: "PR not found" });
      }

      res.json({ success: true, data });
    } catch (error) {
      res.status(500).json({ success: false, error: error.message });
    }
  }
}

export default PRTrackingController;
