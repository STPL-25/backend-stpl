-- =============================================================================
-- 171_service_grn_entity_and_workflows_seed.sql
-- Database: Non_Trade (production). Also safe on Non_trade_Dev (re-runnable, adds nothing that already exists).
--
-- Problem
-- -------
-- Service GRN > file a GRN answered (via the gateway)
--   "No Service GRN approval workflow is configured for this company/division/branch/department.
--    Add a 'ServiceGRN' workflow on the Approval Workflows screen first."   (sp_nt_CreateServiceGrn, THROW 58320)
-- Production has the Service GRN tables/procedures/screen (they came across in the Dev -> Non_Trade structure
-- syncs) but NOT the seed data of backend-stpl/sql/140: no entity_master row 'ServiceGRN' and therefore no
-- 'ServiceGRN' workflow for any department. With no such entity the Approval Workflows screen's Entity Type
-- list cannot offer "Service GRN" either, so the screen cannot be used to add one. (An approval type
-- 'GRN_ServiceGrn' made from the screen on 2026-11-27 is a different entity_type; the procedure looks up
-- the exact code 'ServiceGRN', so it is left alone.)
--
-- Fix (same as the seed half of 140_service_grn_department_approval.sql)
-- ---
-- 1. entity_master 'ServiceGRN' ("Service GRN") - makes it selectable on the Approval Workflows screen.
-- 2. One starter single-stage 'ServiceGRN' workflow for every company/division/branch/department that already
--    has a Service PO workflow, approver = that department's Service PO first-stage approver. PROVISIONAL: change
--    the approver / add stages on the Approval Workflows screen afterwards. Departments that already have a
--    ServiceGRN workflow are skipped. Created through sp_nt_SaveFullWorkflow (the screen's own path).
-- No table is altered and no existing row is changed.
--
-- Rollback: backups/service_grn_workflow_seed_2026-11-27_ROLLBACK.sql (switches the seeded rows off).
-- =============================================================================

IF NOT EXISTS (SELECT 1 FROM dbo.entity_master WHERE entity_code = 'ServiceGRN')
    INSERT dbo.entity_master (entity_name, entity_code, entity_desc, is_active, created_by)
    VALUES (N'Service GRN', 'ServiceGRN', N'Department approval that a Service PO''s service was received; releases the supplier invoice to Payment', 'Y', 'system');
GO

DECLARE @stages_tpl NVARCHAR(MAX) = N'[{"approver_ecno":"%A%","stage":"Service GRN Approval","required_approvals":"1","is_mandatory":"Y","escalation_hours":"24","approver_condition":"","next_approver_ecno":"0","can_forward":"N","can_backward":"N","can_edit_data":"N"}]';

DECLARE @scopes TABLE (workflow_types_name NVARCHAR(200), workflow_types_description NVARCHAR(500), brn_sno INT, dept_sno INT, com_sno INT, div_sno INT, is_active CHAR(1), stage_order_json NVARCHAR(MAX));

;WITH src AS (
    SELECT wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno, wt.workflow_types_id,
           (SELECT TOP 1 JSON_VALUE(j.[value], '$.approver_ecno')
            FROM dbo.workflow_stage ws CROSS APPLY OPENJSON(ws.stage_order_json) j
            WHERE ws.workflow_types_id = wt.workflow_types_id AND ws.is_active = 'Y' AND ISJSON(ws.stage_order_json) = 1
            ORDER BY CAST(j.[key] AS INT)) AS approver,
           ROW_NUMBER() OVER (PARTITION BY wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno ORDER BY wt.workflow_types_id DESC) AS rn
    FROM dbo.workflow_types wt
    JOIN dbo.approval_workflow_master m ON m.workflow_id = wt.workflow_id AND m.is_active = 'Y'
    WHERE wt.is_active = 'Y' AND m.entity_type IN ('ServicePO', 'ServicePO_FIXED_RECURRING', 'ServicePO_VARIABLE_RECURRING')
)
INSERT @scopes
SELECT N'Service GRN Approval', N'Department approval of a received service (starter: same approver as the Service PO workflow)',
       s.brn_sno, s.dept_sno, s.com_sno, s.div_sno, 'Y', REPLACE(@stages_tpl, '%A%', s.approver)
FROM src s
WHERE s.rn = 1 AND s.approver IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.workflow_types p
                  JOIN dbo.approval_workflow_master pm ON pm.workflow_id = p.workflow_id AND pm.entity_type = 'ServiceGRN' AND pm.is_active = 'Y'
                  WHERE p.is_active = 'Y' AND p.com_sno = s.com_sno AND p.div_sno = s.div_sno AND p.brn_sno = s.brn_sno AND p.dept_sno = s.dept_sno);

IF EXISTS (SELECT 1 FROM @scopes)
BEGIN
    DECLARE @json NVARCHAR(MAX) = (
        SELECT N'Service GRN Approval Workflow' AS workflow_name, 'ServiceGRN' AS entity_type,
               N'Department approval that a Service PO''s service was received. Starter: the Service PO approver of each department.' AS description,
               'Y' AS is_active, 'system' AS created_by,
               (SELECT workflow_types_name, workflow_types_description, brn_sno, dept_sno, com_sno, div_sno, is_active, stage_order_json FROM @scopes FOR JSON PATH) AS workflow_types
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    EXEC dbo.sp_nt_SaveFullWorkflow @jsonInput = @json;
END
ELSE
    PRINT 'No department needed a ServiceGRN workflow.';
GO
