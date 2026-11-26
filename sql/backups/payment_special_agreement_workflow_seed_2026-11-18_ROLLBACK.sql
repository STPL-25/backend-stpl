-- ROLLBACK for payment_special_agreement_workflow_seed_2026-11-18_import.mjs (NOT executed).
-- Target: database Non_Trade (production). The copy added, in prod:
--   * approval_workflow_master 31 'WF_PAYMENT_001' (Payment) and 32 'WF_SPECIALAGREEMENT_001' (SpecialAgreement), each with 21 department
--     scopes (workflow_types rows + one workflow_stage row each), created_by 'system'
--   * 2 approval_condition_field rows for entity 'Payment' (amount, gross_amount)
--   * the Special Agreement approval type: 1 entity_master row, 1 approval_route_module row, 2 approval_route_variant rows,
--     2 approval_entity_route rows
--   * the Payment Approval screen (comp PaymentApprovalScreen, permissions [2,7,8]) appended to the NEWEST active permission row of
--     IA001 (user_perm_json_sno 21), ED001 (23) and TC10004 (13); KTM1148 already had it before and is not touched.
-- This switches things OFF (is_active = 'N', rows kept) - no hard deletes. After it, Payments in those departments are auto-approved again
-- and Special Agreements have no workflow (the app then says "no workflow configured").
-- Run only after approving / rejecting anything still waiting under these workflows (guard below refuses otherwise).
-- Verify DB_NAME() = 'Non_Trade' first.
USE Non_Trade;
GO
IF DB_NAME() <> 'Non_Trade' THROW 59901, 'Wrong database - expected Non_Trade', 1;
IF EXISTS (SELECT 1 FROM dbo.approval_instance ai JOIN dbo.workflow_types wt ON wt.workflow_types_id = ai.workflow_types_id
           WHERE wt.workflow_id IN (31, 32) AND ai.status = 'P')
    THROW 59902, N'Something is still waiting for approval under workflow 31 (Payment) or 32 (Special Agreement) - approve, reject or cancel it first.', 1;
GO
BEGIN TRAN;

UPDATE ws SET ws.is_active = 'N'
FROM dbo.workflow_stage ws JOIN dbo.workflow_types wt ON wt.workflow_types_id = ws.workflow_types_id
WHERE wt.workflow_id IN (31, 32);

UPDATE dbo.workflow_types SET is_active = 'N' WHERE workflow_id IN (31, 32);

UPDATE dbo.approval_workflow_master SET is_active = 'N'
WHERE workflow_id IN (31, 32) AND workflow_code IN ('WF_PAYMENT_001', 'WF_SPECIALAGREEMENT_001');

-- the two Payment rule fields and the Special Agreement type / routes (module + variant rows have no is_active flag and are left in place)
UPDATE dbo.approval_condition_field SET is_active = 'N' WHERE entity_type = 'Payment' AND field_key IN ('amount', 'gross_amount');
UPDATE dbo.entity_master SET is_active = 'N' WHERE entity_code = 'SpecialAgreement';
UPDATE dbo.approval_entity_route SET is_active = 'N' WHERE module_code = 'SpecialAgreement';

-- take the Payment Approval screen back off the three rows it was added to (only that entry; everything else stays)
DECLARE @sid INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'PaymentApprovalScreen');
UPDATE u
SET screens_json = ISNULL((SELECT '[' + STRING_AGG(CAST(j.value AS NVARCHAR(MAX)), ',') WITHIN GROUP (ORDER BY CAST(j.[key] AS INT)) + ']'
                           FROM OPENJSON(u.screens_json) j
                           WHERE ISNULL(TRY_CAST(JSON_VALUE(j.value, '$.screen_id') AS INT), -1) <> @sid), '[]'),
    updated_date = GETDATE()
FROM dbo.nt_user_permissions_json u
WHERE u.user_perm_json_sno IN (21, 23, 13)
  AND EXISTS (SELECT 1 FROM OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id') WHERE screen_id = @sid);

SELECT m.workflow_id, m.workflow_code, m.entity_type, m.is_active FROM dbo.approval_workflow_master m WHERE m.workflow_id IN (31, 32);
COMMIT;
