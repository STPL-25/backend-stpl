import SupplierOnboardingService from "./SupplierOnboarding.service.js";

const GENERIC_ERROR = "Something went wrong on our side. Please try again in a few minutes.";

/** One place that decides what a caller (the public one is anonymous) may learn about a failure. */
function sendError(res, error, { exposeDetails = false } = {}) {
  if (error?.userFacing) return res.status(error.status ?? 400).json({ success: false, error: error.message });
  console.error("[supplier-onboarding]", error);
  return res.status(500).json({ success: false, error: exposeDetails ? error.message : GENERIC_ERROR });
}

const linkNo = (value) => {
  const n = Number(value);
  return Number.isInteger(n) && n > 0 ? n : null;
};

class SupplierOnboardingController {
  // ── public: the supplier, no login ───────────────────────────────────────────────────────────

  static async open(req, res) {
    try {
      const data = await SupplierOnboardingService.open(String(req.body?.token ?? ""));
      res.json({ success: true, data });
    } catch (error) {
      sendError(res, error);
    }
  }

  // ── staff (verifyJWT + attachHierarchyScope on the router) ───────────────────────────────────

  static async send(req, res) {
    try {
      const b = req.body ?? {};
      const data = await SupplierOnboardingService.createAndSend({
        recipient: b.recipient,
        channel: b.channel,
        companies: b.companies,
        supplierName: b.supplier_name,
        note: b.note,
        validDays: b.valid_days,
        createdBy: req.user_ecno,
        hierarchy: req.hierarchyJson ?? [],
      });
      res.status(201).json({ success: true, data });
    } catch (error) {
      sendError(res, error, { exposeDetails: true });
    }
  }

  static async resend(req, res) {
    try {
      const linkSno = linkNo(req.body?.link_sno);
      if (!linkSno) return res.status(400).json({ success: false, error: "link_sno is required" });
      const data = await SupplierOnboardingService.resend({
        linkSno, validDays: req.body?.valid_days, ecno: req.user_ecno, hierarchy: req.hierarchyJson ?? [],
      });
      res.json({ success: true, data });
    } catch (error) {
      sendError(res, error, { exposeDetails: true });
    }
  }

  static async revoke(req, res) {
    try {
      const linkSno = linkNo(req.body?.link_sno);
      if (!linkSno) return res.status(400).json({ success: false, error: "link_sno is required" });
      const data = await SupplierOnboardingService.revoke({ linkSno, ecno: req.user_ecno, hierarchy: req.hierarchyJson ?? [] });
      res.json({ success: true, data });
    } catch (error) {
      sendError(res, error, { exposeDetails: true });
    }
  }

  static async list(req, res) {
    try {
      const data = await SupplierOnboardingService.list({ ecno: req.user_ecno, hierarchy: req.hierarchyJson ?? [] });
      res.json({ success: true, data, count: data.length });
    } catch (error) {
      sendError(res, error, { exposeDetails: true });
    }
  }
}

export default SupplierOnboardingController;
