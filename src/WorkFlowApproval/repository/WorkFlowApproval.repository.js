import mssql from "mssql";
import { initializeDatabase } from "../../Dbconnections/Dbconnections.js";

let mssqlPool = await initializeDatabase();

// sql/162: a workflow would hold a company/division/branch/department that another workflow of the same
// approval type already holds (56210), the per-approval-type lock timed out (56211), or the same scope is
// listed twice in one new workflow (56212). The message is written for the person using the screen, so it
// goes back as-is (HTTP 409) instead of being wrapped in "Database error [procedure]: ...".
const WORKFLOW_SCOPE_CONFLICT_NUMBERS = new Set([56210, 56211, 56212]);

class WorkFlowApprovalRepository {
  async #executeIntQuery(procedureName, paramName, value) {
    try {
      const request = mssqlPool.request();
      request.input(paramName, mssql.Int, value);
      const result = await request.execute(procedureName);
      return result.recordset;
    } catch (error) {
      console.error(`Error executing stored procedure ${procedureName}:`, error);
      const detail =
        error?.originalError?.message ||
        error?.message ||
        error?.toString() ||
        "Unknown DB error";
      throw new Error(`Database error [${procedureName}]: ${detail}`);
    }
  }

  async #executeQuery(procedureName, parameters = {}) {
    try {
      const request = mssqlPool.request();
      if (Object.keys(parameters).length > 0) {
        request.input("jsonInput", mssql.NVarChar(mssql.MAX), JSON.stringify(parameters));
      }
      const result = await request.execute(procedureName);
      return result.recordset;
    } catch (error) {
      console.error(`Error executing stored procedure ${procedureName}:`, error);
      // Capture full SQL error details (mssql wraps the original error)
      const detail =
        error?.originalError?.message ||
        error?.message ||
        error?.toString() ||
        "Unknown DB error";
      const sqlNumber = error?.number ?? error?.originalError?.info?.number;
      if (WORKFLOW_SCOPE_CONFLICT_NUMBERS.has(sqlNumber)) {
        const conflict = new Error(detail);
        conflict.statusCode = 409;
        throw conflict;
      }
      throw new Error(`Database error [${procedureName}]: ${detail}`);
    }
  }

  // approval_workflow_master
  async saveFullWorkflow(data) {
    console.log(data);
    return this.#executeQuery("sp_nt_SaveFullWorkflow", data);
  }

  async getWorkflows() {
    try {
      return await this.#executeQuery("sp_nt_GetWorkflowMasters");
    } catch {
      return [];
    }
  }

  // entity_master — every registerable entity_type, including ones with no
  // workflow configured yet. getWorkflows() alone can't offer those in the
  // "Entity Type" dropdown since it only derives options from EXISTING
  // workflow rows — a brand-new type would be unselectable otherwise.
  async getEntityTypes() {
    try {
      return await this.#executeQuery("sp_nt_GetEntityRecords");
    } catch {
      return [];
    }
  }

  // The condition fields a workflow type offers (approval_condition_field, sql/99): key, label,
  // number|list, option source, unit. Errors are deliberately NOT swallowed like the list getters
  // above: an empty list means "this entity has no conditions", and the Approval Workflows screen
  // must be able to tell that apart from "could not load" (and so never drop saved conditions).
  async getConditionFields(entityType) {
    return this.#executeQuery("sp_nt_GetApprovalConditionFields", { entity_type: entityType });
  }

  // Approval routing (sql/124): which entity_type each request variant (PR regular / vendor-driven,
  // service agreement Fixed / Unfixed ...) takes its workflow from. Errors are NOT swallowed: an
  // empty matrix and "could not load" must look different on screen.
  async getApprovalRoutes() {
    return this.#executeQuery("sp_nt_GetApprovalRoutes");
  }

  async saveApprovalRoute(data) {
    return this.#executeQuery("sp_nt_SaveApprovalRoute", data);
  }

  async saveApprovalModule(data) {
    return this.#executeQuery("sp_nt_SaveApprovalModule", data);
  }

  async saveApprovalVariant(data) {
    return this.#executeQuery("sp_nt_SaveApprovalVariant", data);
  }

  async createApprovalVariantEntity(data) {
    return this.#executeQuery("sp_nt_CreateApprovalVariantEntity", data);
  }

  async getWorkflowByEntity(entityType) {
    try {
      return await this.#executeQuery("sp_nt_GetWorkflowByEntity", { entity_type: entityType });
    } catch {
      return [];
    }
  }

  async updateWorkflow(data) {
    return this.#executeQuery("sp_nt_UpdateWorkflowMaster", data);
  }

  // Soft delete — is_active flips to 'N', the row stays so approvals already
  // routed through the workflow keep their history.
  async deleteWorkflow(data) {
    return this.#executeQuery("sp_nt_DeleteWorkflow", data);
  }

  // workflow_types
  async saveWorkflowType(data) {
    return this.#executeQuery("sp_nt_SaveWorkflowType", data);
  }

  async getWorkflowTypes(workflowId) {
    try {
      return await this.#executeIntQuery("sp_nt_GetWorkflowTypes", "workflow_id", workflowId);
    } catch {
      return [];
    }
  }

  async updateWorkflowType(data) {
    return this.#executeQuery("sp_nt_UpdateWorkflowType", data);
  }

  // Soft delete — also retires the type's stages.
  async deleteWorkflowType(data) {
    return this.#executeQuery("sp_nt_DeleteWorkflowType", data);
  }

  // workflow_stage
  async saveWorkflowStage(data) {
    return this.#executeQuery("sp_nt_SaveWorkflowStage", data);
  }

  async getWorkflowStages(workflowTypesId) {
    try {
      return await this.#executeQuery("sp_nt_GetWorkflowStages", { workflow_types_id: workflowTypesId });
    } catch {
      return [];
    }
  }

  async updateWorkflowStage(data) {
    return this.#executeQuery("sp_nt_UpdateWorkflowStage", data);
  }

  // Soft delete by stage_id, or every stage row of a type.
  async deleteWorkflowStage(data) {
    return this.#executeQuery("sp_nt_DeleteWorkflowStage", data);
  }
}

export default WorkFlowApprovalRepository;
