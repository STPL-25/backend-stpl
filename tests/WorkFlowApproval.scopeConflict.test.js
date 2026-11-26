// sql/162: a workflow that would hold a company/division/branch/department another workflow of the same
// approval type already holds is refused by the database (56210-56212). The repository turns those into an
// Error carrying statusCode 409 with the database's own message; this pins that the HTTP layer passes both
// through, and that ordinary failures stay 500.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";
import WorkFlowApprovalController from "../src/WorkFlowApproval/controllers/WorkFlowApproval.controller.js";
import WorkFlowApprovalService from "../src/WorkFlowApproval/services/WorkFlowApproval.service.js";
import { mockRes } from "./setup.js";

const conflict = () => Object.assign(new Error("Vendor Driven Purchase Requisition already has a workflow for STPL / TCS / TCS-Coimbatore / Canteen"), { statusCode: 409 });
const req = (body) => ({ body, redisClient: null });

describe("workflow scope conflicts", () => {
  beforeEach(() => jest.restoreAllMocks());

  it.each([
    ["saveFullWorkflow", "saveFullWorkflow"],
    ["saveWorkflowType", "saveWorkflowType"],
    ["updateWorkflowType", "updateWorkflowType"],
    ["updateWorkflow", "updateWorkflow"],
  ])("%s answers 409 with the database's message", async (action, serviceMethod) => {
    jest.spyOn(WorkFlowApprovalService, serviceMethod).mockRejectedValue(conflict());
    const res = mockRes();
    await WorkFlowApprovalController[action](req({ workflow_id: 1 }), res);
    expect(res.status).toHaveBeenCalledWith(409);
    expect(res.json).toHaveBeenCalledWith({
      success: false,
      error: "Vendor Driven Purchase Requisition already has a workflow for STPL / TCS / TCS-Coimbatore / Canteen",
    });
  });

  it("any other failure is still a 500", async () => {
    jest.spyOn(WorkFlowApprovalService, "saveWorkflowType").mockRejectedValue(new Error("Database error [sp_nt_SaveWorkflowType]: boom"));
    const res = mockRes();
    await WorkFlowApprovalController.saveWorkflowType(req({ workflow_id: 1 }), res);
    expect(res.status).toHaveBeenCalledWith(500);
  });
});
