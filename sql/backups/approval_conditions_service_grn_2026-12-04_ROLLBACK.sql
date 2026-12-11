-- ROLLBACK for sql/183_approval_conditions_service_grn.sql (Non_trade_Dev). Restores sp_nt_ApproveServiceGrn exactly as it was
-- before, drops the context function and switches the ServiceGRN condition fields off (no row is deleted). Workflow stages that already
-- carry a condition keep it in their JSON, but nothing evaluates it any more.
-- ── 4. approve / reject ─────────────────────────────────────────────────────
-- @jsonInput: { grn_sno, action: 'approve'|'reject', approved_by, comments }
-- result = APPROVED_NEXT | FINAL | REJECTED  (+ next_approver, entered_by, grn_no)
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproveServiceGrn
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @final BIT = 0, @sp BIT = 0, @own BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;   -- own the transaction only when the caller has none
    BEGIN TRY
        DECLARE @grn INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.grn_sno') AS INT),
                @action VARCHAR(10) = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action')))),
                @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.approved_by'),
                @comments NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.comments');

        IF @grn IS NULL OR @by IS NULL THROW 58321, 'grn_sno and approved_by are required.', 1;
        IF @action IS NULL OR @action NOT IN ('approve', 'reject') THROW 58322, 'Invalid action. Must be approve or reject.', 1;
        IF @action = 'reject' AND (@comments IS NULL OR LTRIM(RTRIM(@comments)) = '') THROW 58323, 'Give a reason when rejecting.', 1;

        IF @own = 1 BEGIN TRANSACTION; ELSE BEGIN SAVE TRANSACTION sgrn_approve; SET @sp = 1; END

        DECLARE @status VARCHAR(20), @cur VARCHAR(30), @wf INT, @idx INT, @entered VARCHAR(30), @grn_no VARCHAR(30);
        SELECT @status = status, @cur = current_approver_id, @wf = workflow_types_id, @idx = stage_idx, @entered = entered_by, @grn_no = grn_no
        FROM dbo.service_grn WITH (UPDLOCK, HOLDLOCK) WHERE grn_sno = @grn;
        IF @@ROWCOUNT = 0 THROW 58324, 'Service GRN not found.', 1;
        IF @status <> 'Pending Approval' THROW 58325, 'This Service GRN is not awaiting approval.', 1;
        IF @cur IS NULL OR @cur <> @by THROW 58326, 'This Service GRN is not waiting for your approval.', 1;

        IF @action = 'reject'
        BEGIN
            UPDATE dbo.service_grn SET status = 'Rejected', current_approver_id = NULL WHERE grn_sno = @grn;
            INSERT dbo.service_grn_history (grn_sno, action_type, status_by, comment) VALUES (@grn, 'REJECTED', @by, @comments);
            IF @own = 1 COMMIT TRANSACTION;
            SELECT 'REJECTED' AS result, @grn AS grn_sno, @grn_no AS grn_no, @entered AS entered_by, CAST(NULL AS VARCHAR(30)) AS next_approver;
            RETURN;
        END

        DECLARE @next VARCHAR(30);
        SELECT TOP 1 @next = JSON_VALUE(j.[value], '$.approver_ecno')
        FROM dbo.workflow_stage ws
        CROSS APPLY OPENJSON(ws.stage_order_json) j
        WHERE ws.workflow_types_id = @wf AND ws.is_active = 'Y' AND CAST(j.[key] AS INT) > @idx
        ORDER BY CAST(j.[key] AS INT);

        INSERT dbo.service_grn_history (grn_sno, action_type, status_by, comment) VALUES (@grn, 'APPROVED', @by, @comments);

        IF @next IS NOT NULL
        BEGIN
            UPDATE dbo.service_grn
            SET current_approver_id = @next,
                stage_idx = (SELECT TOP 1 CAST(j.[key] AS INT)
                             FROM dbo.workflow_stage ws CROSS APPLY OPENJSON(ws.stage_order_json) j
                             WHERE ws.workflow_types_id = @wf AND ws.is_active = 'Y' AND CAST(j.[key] AS INT) > @idx
                             ORDER BY CAST(j.[key] AS INT))
            WHERE grn_sno = @grn;
        END
        ELSE
        BEGIN
            UPDATE dbo.service_grn SET status = 'Approved', current_approver_id = NULL, approved_by = @by, approved_at = GETDATE() WHERE grn_sno = @grn;
            SET @final = 1;
        END

        IF @own = 1 COMMIT TRANSACTION;

        -- the GRN is now approved: post this PO's waiting supplier invoices to the Payment list
        IF @final = 1
        BEGIN TRY
            EXEC dbo.sp_nt_SyncServicePoInvoicesToPayables;
        END TRY
        BEGIN CATCH
            -- never undo an approval over a sync problem; the Payment list re-runs the sync every time it loads
        END CATCH

        SELECT CASE WHEN @final = 1 THEN 'FINAL' ELSE 'APPROVED_NEXT' END AS result, @grn AS grn_sno, @grn_no AS grn_no, @entered AS entered_by, @next AS next_approver;
    END TRY
    BEGIN CATCH
        IF @own = 1 AND @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        ELSE IF @sp = 1 AND XACT_STATE() = 1 ROLLBACK TRANSACTION sgrn_approve;
        THROW;
    END CATCH
END
GO

IF OBJECT_ID('dbo.fn_service_grn_approval_context', 'IF') IS NOT NULL DROP FUNCTION dbo.fn_service_grn_approval_context;
GO

UPDATE dbo.approval_condition_field SET is_active = 'N' WHERE entity_type = 'ServiceGRN';
GO
