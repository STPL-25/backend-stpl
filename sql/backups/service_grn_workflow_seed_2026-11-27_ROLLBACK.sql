-- Rollback for 171_service_grn_entity_and_workflows_seed.sql: switches the seeded 'ServiceGRN' rows OFF (soft, no DELETE).
-- sp_nt_CreateServiceGrn only looks at ACTIVE rows, so afterwards filing a Service GRN throws 58320 again, as before.
-- Service GRNs already filed keep their own workflow_types_id snapshot and are not touched.
UPDATE wt SET wt.is_active = 'N'
FROM dbo.workflow_types wt JOIN dbo.approval_workflow_master m ON m.workflow_id = wt.workflow_id AND m.entity_type = 'ServiceGRN';

UPDATE ws SET ws.is_active = 'N'
FROM dbo.workflow_stage ws
JOIN dbo.workflow_types wt ON wt.workflow_types_id = ws.workflow_types_id
JOIN dbo.approval_workflow_master m ON m.workflow_id = wt.workflow_id AND m.entity_type = 'ServiceGRN';

UPDATE dbo.approval_workflow_master SET is_active = 'N' WHERE entity_type = 'ServiceGRN';
UPDATE dbo.entity_master SET is_active = 'N' WHERE entity_code = 'ServiceGRN';
GO
