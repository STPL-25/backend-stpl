import express from "express";
import BillStatusController from "../controllers/BillStatus.controller.js";
import { attachHierarchyScope } from "../../Middleware/hierarchyScope.js";

const BillStatusRouter = express.Router();

// stage = PR | PO | GRN | PAY | REC | STAT. Limited to the caller's own company/division/branch/department access (sql/201).
BillStatusRouter.get("/:stage", attachHierarchyScope, BillStatusController.getReport);

export default BillStatusRouter;
