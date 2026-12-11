import express from "express";
import ApprovalEditController from "../controllers/ApprovalEdit.controller.js";

const ApprovalEditRouter = express.Router();

// Who changed what on an approval record, with the before / after of every edit.
ApprovalEditRouter.get("/history", ApprovalEditController.getHistory);

export default ApprovalEditRouter;
