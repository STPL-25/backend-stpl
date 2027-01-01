import express from "express";
import PRTrackingController from "../controllers/PRTracking.controller.js";
import { attachHierarchyScope } from "../../Middleware/hierarchyScope.js";

const PRTrackingRouter = express.Router();

PRTrackingRouter.get("/getMyTracking", PRTrackingController.getMyTracking);
PRTrackingRouter.get("/canViewOrgTracking", PRTrackingController.canViewOrgTracking);
// The org-wide list is limited to the caller's own company/division/branch/department access (sql/188):
// attachHierarchyScope resolves it onto req.hierarchyJson, fail-closed ([] when there is none).
PRTrackingRouter.get("/getOrgTracking", attachHierarchyScope, PRTrackingController.getOrgTracking);
// One PR's full journey: only for its requester, someone whose org access covers it, or someone in its approval
// chain (sql/189) — attachHierarchyScope supplies the org access the controller checks against.
PRTrackingRouter.get("/getPoSendReport", attachHierarchyScope, PRTrackingController.getPoSendReport);
PRTrackingRouter.get("/getTimeline/:pr_no", attachHierarchyScope, PRTrackingController.getTimeline);

export default PRTrackingRouter;
