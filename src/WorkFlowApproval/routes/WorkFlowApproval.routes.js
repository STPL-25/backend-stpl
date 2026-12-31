import express from "express";
import WorkFlowApprovalController from "../controllers/WorkFlowApproval.controller.js";
import { PERMISSION, requireAnyScreen, requireScreen } from "../../Middleware/requireScreen.js";
import { cacheMiddleware } from "../../Middleware/redisCache.js";

const WorkFlowApprovalrouter = express.Router();

// Same rule as the screen's own Save button: Create or Edit on the page.
const canSave = requireAnyScreen([["ApprovalWorkflowPage", PERMISSION.CREATE], ["ApprovalWorkflowPage", PERMISSION.EDIT]]);
const canRoute = requireAnyScreen([
  ["ApprovalRoutingPage", PERMISSION.CREATE], ["ApprovalRoutingPage", PERMISSION.EDIT],
  ["ApprovalWorkflowPage", PERMISSION.CREATE], ["ApprovalWorkflowPage", PERMISSION.EDIT],
]);
const canDelete = requireScreen("ApprovalWorkflowPage", PERMISSION.DELETE);

// approval_workflow_master
WorkFlowApprovalrouter.post("/saveFullWorkflow",               canSave, WorkFlowApprovalController.saveFullWorkflow);
WorkFlowApprovalrouter.get("/getWorkflows",                     WorkFlowApprovalController.getWorkflows);//cacheMiddleware("wf:workflows", 600),
WorkFlowApprovalrouter.get("/getEntityTypes",                   WorkFlowApprovalController.getEntityTypes);
WorkFlowApprovalrouter.get("/getConditionFields",               WorkFlowApprovalController.getConditionFields);
WorkFlowApprovalrouter.get("/getApprovalRoutes",                WorkFlowApprovalController.getApprovalRoutes);
WorkFlowApprovalrouter.post("/saveApprovalRoute",               canRoute, WorkFlowApprovalController.saveApprovalRoute);
WorkFlowApprovalrouter.post("/saveApprovalModule",              canRoute, WorkFlowApprovalController.saveApprovalModule);
WorkFlowApprovalrouter.post("/saveApprovalVariant",             canRoute, WorkFlowApprovalController.saveApprovalVariant);
WorkFlowApprovalrouter.post("/createApprovalVariantEntity",     canRoute, WorkFlowApprovalController.createApprovalVariantEntity);
WorkFlowApprovalrouter.get("/getWorkflowByEntity/:entityType",  WorkFlowApprovalController.getWorkflowByEntity);
WorkFlowApprovalrouter.put("/updateWorkflow",                  canSave, WorkFlowApprovalController.updateWorkflow);
WorkFlowApprovalrouter.delete("/deleteWorkflow",               canDelete, WorkFlowApprovalController.deleteWorkflow);

// workflow_types
WorkFlowApprovalrouter.post("/saveWorkflowType",               canSave, WorkFlowApprovalController.saveWorkflowType);
WorkFlowApprovalrouter.get("/getWorkflowTypes/:workflowId",   WorkFlowApprovalController.getWorkflowTypes);
WorkFlowApprovalrouter.put("/updateWorkflowType",              canSave, WorkFlowApprovalController.updateWorkflowType);
WorkFlowApprovalrouter.delete("/deleteWorkflowType",           canDelete, WorkFlowApprovalController.deleteWorkflowType);

// workflow_stage
WorkFlowApprovalrouter.post("/saveWorkflowStage",              canSave, WorkFlowApprovalController.saveWorkflowStage);
WorkFlowApprovalrouter.get("/getWorkflowStages/:workflowTypesId", WorkFlowApprovalController.getWorkflowStages);
WorkFlowApprovalrouter.put("/updateWorkflowStage",             canSave, WorkFlowApprovalController.updateWorkflowStage);
WorkFlowApprovalrouter.delete("/deleteWorkflowStage",          canDelete, WorkFlowApprovalController.deleteWorkflowStage);

export default WorkFlowApprovalrouter;
