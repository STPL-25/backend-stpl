-- ============================================================
-- 185: Approver "Can Edit Data" - edit all details, stored in a history table  (Stage 0 + PR).
-- Database: Non_trade_Dev. Re-runnable (CREATE OR ALTER / IF NOT EXISTS).
-- Rollback: sql/backups/185_approval_edit_history_2026-12-07_ROLLBACK.sql
--
-- On the Approval Workflow screen a stage can have "Can Edit Data" = Yes. That approver may now change every detail of the
-- record under approval (for a PR: purpose, dates, priority, category, vendor-driven payment cycle, and the lines - add /
-- remove / change). The approval CONTINUES at the same stage; the edit is recorded in dbo.approval_edit_history.
--   1. dbo.approval_edit_history        one table for every approval page (entity_type + entity_ref)
--   2. sp_nt_LogApprovalEdit            written by each page's edit procedure, in the same transaction
--   3. sp_nt_GetApprovalEditHistory     read by the screens
--   4. fn_pr_edit_snapshot              before / after picture of a requisition
--   5. sp_nt_PrApprovalAct              'edit' by an approver = edit in place (the requester's edit after a send back is unchanged)
-- Error codes: PR 52050-52069; later pages use 523xx.
-- ============================================================
IF OBJECT_ID('dbo.approval_edit_history', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.approval_edit_history (
        edit_sno    BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_approval_edit_history PRIMARY KEY,
        entity_type VARCHAR(40)    NOT NULL,   -- PR | PO_QUOTATION | KYC | SERVICE_VENDOR_KYC | SERVICE_AGREEMENT | SERVICE_PO | SPECIAL_AGREEMENT | SERVICE_GRN | GRN | PAYMENT
        entity_ref  VARCHAR(60)    NOT NULL,   -- the record's number / key as text (PR number, KYC id, ...)
        stage_seq   INT            NULL,
        stage_name  NVARCHAR(200)  NULL,
        acted_as    VARCHAR(10)    NULL,       -- PRIMARY | ALTERNATE | STAGE
        edited_by   VARCHAR(30)    NOT NULL,
        edited_at   DATETIME       NOT NULL CONSTRAINT DF_approval_edit_history_at DEFAULT (GETDATE()),
        reason      NVARCHAR(1000) NULL,
        before_json NVARCHAR(MAX)  NULL,
        after_json  NVARCHAR(MAX)  NULL
    );
END
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_approval_edit_history_entity' AND object_id = OBJECT_ID('dbo.approval_edit_history'))
    CREATE INDEX IX_approval_edit_history_entity ON dbo.approval_edit_history (entity_type, entity_ref, edit_sno);
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_LogApprovalEdit
    @entity_type VARCHAR(40),
    @entity_ref  VARCHAR(60),
    @stage_seq   INT = NULL,
    @stage_name  NVARCHAR(200) = NULL,
    @acted_as    VARCHAR(10) = NULL,
    @edited_by   VARCHAR(30),
    @reason      NVARCHAR(1000) = NULL,
    @before_json NVARCHAR(MAX) = NULL,
    @after_json  NVARCHAR(MAX) = NULL,
    @edit_sno    BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO dbo.approval_edit_history (entity_type, entity_ref, stage_seq, stage_name, acted_as, edited_by, reason, before_json, after_json)
    VALUES (@entity_type, @entity_ref, @stage_seq, @stage_name, @acted_as, @edited_by, @reason, @before_json, @after_json);
    SET @edit_sno = SCOPE_IDENTITY();
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovalEditHistory
    @entity_type VARCHAR(40),
    @entity_ref  VARCHAR(60)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT h.edit_sno, h.entity_type, h.entity_ref, h.stage_seq, h.stage_name, h.acted_as,
           h.edited_by, COALESCE(vve.ename, nsl.full_name, h.edited_by) AS edited_by_name,
           h.edited_at, h.reason, h.before_json, h.after_json
    FROM dbo.approval_edit_history h
    LEFT JOIN dbo.vw_verified_employees vve ON vve.ecno = h.edited_by
    LEFT JOIN dbo.nt_nonstaff_login nsl ON nsl.login_id = h.edited_by
    WHERE h.entity_type = @entity_type AND h.entity_ref = @entity_ref
    ORDER BY h.edit_sno DESC;
END
GO

CREATE OR ALTER FUNCTION dbo.fn_pr_edit_snapshot (@pr_basic_sno INT)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    RETURN (
        SELECT
            JSON_QUERY((SELECT b.purpose, b.required_date, b.priority_sno, b.category, b.payment_cycle_days, vd.attachment
             FROM dbo.pr_basic_info b
             OUTER APPLY (SELECT TOP 1 v.attachment FROM dbo.pr_vendor_driven_info v WHERE v.pr_basic_sno = b.pr_basic_sno ORDER BY v.pr_vd_info_sno DESC) vd
             WHERE b.pr_basic_sno = @pr_basic_sno
             FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS header,
            (SELECT i.pr_item_sno, i.item_type, i.prod_sno, i.service_sno,
                    COALESCE(NULLIF(i.item_description, N''), pm.prod_name, sm.service_name) AS name,
                    i.unit, um.uom_name AS uom, i.qty, i.est_cost, i.total_cost,
                    ISNULL(i.remarks, '') AS remarks, ISNULL(i.specification, '') AS specification,
                    i.gst_pct, i.discount_pct, i.taxable_amount, i.gst_amount
             FROM dbo.pr_item_details i
             LEFT JOIN dbo.product_master pm ON pm.prod_sno = i.prod_sno
             LEFT JOIN dbo.service_master sm ON sm.service_sno = i.service_sno
             LEFT JOIN dbo.uom_master um ON um.uom_sno = i.unit
             WHERE i.pr_basic_sno = @pr_basic_sno AND i.is_active = 'Y'
             ORDER BY i.pr_item_sno
             FOR JSON PATH) AS items,
            (SELECT amount FROM dbo.fn_pr_approval_context(@pr_basic_sno)) AS amount
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
END
GO

-- ============================================================
-- 147: Auto-approve a later stage whose approver already approved this PR in the same cycle.
-- Database: Non_trade_Dev. Re-runnable. Rollback: sql/backups/approval_auto_skip_2026-11-02/sp_nt_PrApprovalAct.ROLLBACK.sql
--
-- Bug: stage 1's alternate is also stage 2's approver (e.g. workflow 19: NSU00002 / alt KTM1004 -> KTM1004).
--   KTM1004 approves stage 1 as alternate, the PR moves to stage 2 and KTM1004 has to approve it again.
-- Fix: after an approve, while the next required stage's approver already has an APPROVE row in this
--   cycle, that stage is approved automatically (logged as action APPROVE, acted_as 'AUTO', acted_by =
--   that stage's approver, plus a pr_history_data 'A' row) and the engine moves on. A send back or an
--   edit starts a new cycle, so everyone approves again after that.
-- ============================================================
-- ── 5. The engine ───────────────────────────────────────────────────────────
-- @jsonInput: {"pr_no":"PR2627..","action":"approve|reject|forward|send_back|edit|resubmit",
--              "approved_by":"<session ecno>","comments":"..",
--              "target_seq":2,            -- forward (later stage) / send_back (earlier stage that acted)
--              "target":"REQUESTER",      -- send_back to the person who raised it
--              "edits":{"purpose":"..","required_date":"2026-10-01","priority_sno":1,
--                       "items":[{"pr_item_sno":12,"qty":5,"est_cost":100}]}}
-- Real errors are THROWN (the old procedure returned an 'ERROR' row that the screen
-- read as success).
CREATE OR ALTER PROCEDURE dbo.sp_nt_PrApprovalAct
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    -- No XACT_ABORT: a validation THROW must leave the caller's transaction (if any)
    -- rollback-able to our savepoint instead of dooming it.

    IF ISJSON(@jsonInput) = 0
        THROW 52001, N'Invalid JSON payload.', 1;

    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @pr_in       VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.pr_no'))), ''),
            @action      VARCHAR(20)    = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action')))),
            @by          VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.approved_by'))), ''),
            @comments    NVARCHAR(1000) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.comments'))), ''),
            @target_seq  INT            = TRY_CAST(JSON_VALUE(@jsonInput, '$.target_seq') AS INT),
            @target      VARCHAR(30)    = UPPER(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.target'))), '')),
            @edits       NVARCHAR(MAX)  = JSON_QUERY(@jsonInput, '$.edits');

    IF @pr_in IS NULL THROW 52002, N'pr_no is required.', 1;
    IF @by IS NULL    THROW 52003, N'Approver EC number is required.', 1;
    IF @action IS NULL OR @action NOT IN ('approve','reject','forward','send_back','edit','resubmit')
        THROW 52004, N'Invalid action. Use approve | reject | forward | send_back | edit | resubmit.', 1;
    IF @action IN ('reject','send_back','edit') AND @comments IS NULL
        THROW 52008, N'A comment is required for this action.', 1;

    -- The approval screen lists a split PR as "PRxxxx/2"; the row itself is the base number.
    DECLARE @pr_no VARCHAR(30) = LEFT(@pr_in, CASE WHEN CHARINDEX('/', @pr_in) > 0 THEN CHARINDEX('/', @pr_in) - 1 ELSE LEN(@pr_in) END);

    DECLARE @pr_sno INT, @pr_status CHAR(1), @created_by VARCHAR(20), @mode VARCHAR(30), @wf INT, @cur_appr VARCHAR(20);
    DECLARE @inst INT, @stages NVARCHAR(MAX), @cycle INT, @cur INT, @ret INT, @await BIT, @since DATETIME, @istatus CHAR(1);
    DECLARE @stage NVARCHAR(MAX), @stage_name NVARCHAR(100), @primary VARCHAR(30), @esc_h INT, @role VARCHAR(10);
    DECLARE @ctx NVARCHAR(MAX);
    DECLARE @next INT, @next_appr VARCHAR(30), @result VARCHAR(20), @msg NVARCHAR(2048), @now DATETIME = GETDATE();
    DECLARE @before NVARCHAR(MAX), @after NVARCHAR(MAX), @hist_floor INT;

    BEGIN TRY
        IF @own_tran = 1
        BEGIN
            BEGIN TRAN;
        END
        ELSE
        BEGIN
            SAVE TRAN pr_approval_act;
        END

        SELECT @pr_sno = pr_basic_sno, @pr_status = status, @created_by = created_by,
               @mode = request_mode, @wf = workflow_types_id, @cur_appr = current_approver_id
        FROM dbo.pr_basic_info WITH (UPDLOCK)
        WHERE pr_no = @pr_no AND is_active = 'Y';

        IF @pr_sno IS NULL THROW 52005, N'Purchase Request not found or inactive.', 1;
        IF @pr_status <> 'P' THROW 52009, N'This Purchase Request is no longer pending approval.', 1;

        -- ── the approval instance (created by the trigger; rebuilt here for PRs raised before it existed)
        SELECT @inst = instance_id, @stages = stages_json, @cycle = cycle_no, @cur = current_seq, @ret = return_to_seq,
               @await = awaiting_requester, @since = current_since, @istatus = status
        FROM dbo.approval_instance WITH (UPDLOCK, HOLDLOCK)
        WHERE entity_type = 'PurchaseRequisition' AND entity_ref_id = @pr_sno;

        IF @inst IS NULL
        BEGIN
            -- Prefer the active chain; a workflow retired after this PR was raised still keeps its configured chain
            -- for the PR already in flight. Never invent a one-stage chain: that silently skipped later approvers.
            SELECT TOP 1 @stages = stage_order_json FROM dbo.workflow_stage
            WHERE workflow_types_id = @wf AND ISJSON(stage_order_json) = 1
            ORDER BY CASE WHEN is_active = 'Y' THEN 0 ELSE 1 END, stage_id;
            IF @stages IS NULL
                THROW 52006, N'No approval stages are configured for this requisition. Ask an administrator to check its workflow.', 1;

            SELECT TOP 1 @cur = CAST(s.[key] AS INT) FROM OPENJSON(@stages) s
            WHERE JSON_VALUE(s.value, '$.approver_ecno') = @cur_appr ORDER BY CAST(s.[key] AS INT);
            IF @cur IS NULL THROW 52007, N'Could not work out the current approval stage for this requisition.', 1;

            INSERT INTO dbo.approval_instance (entity_type, entity_ref_id, workflow_types_id, stages_json, cycle_no, current_seq, status, current_since)
            VALUES ('PurchaseRequisition', @pr_sno, @wf, @stages, 1, @cur, 'P', @now);
            SELECT @inst = SCOPE_IDENTITY(), @cycle = 1, @ret = NULL, @await = 0, @since = @now, @istatus = 'P';
        END

        IF @istatus <> 'P' THROW 52009, N'This Purchase Request is no longer pending approval.', 1;

        SET @stage = (SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@cur AS NVARCHAR(10)));
        SELECT @stage_name = JSON_VALUE(@stage, '$.stage'),
               @primary    = JSON_VALUE(@stage, '$.approver_ecno'),
               @esc_h      = ISNULL(TRY_CAST(JSON_VALUE(@stage, '$.escalation_hours') AS INT), 24);

        -- Self-heal: the PR was re-assigned outside the engine (manual SQL, an older screen).
        IF @await = 0 AND ISNULL(@primary, '') <> ISNULL(@cur_appr, '')
        BEGIN
            DECLARE @healed INT;
            SELECT TOP 1 @healed = CAST(s.[key] AS INT) FROM OPENJSON(@stages) s
            WHERE JSON_VALUE(s.value, '$.approver_ecno') = @cur_appr ORDER BY CAST(s.[key] AS INT);
            IF @healed IS NULL THROW 52007, N'The approval chain and the current approver are out of step; ask an administrator to check the workflow.', 1;
            SET @cur = @healed;
            SET @stage = (SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@cur AS NVARCHAR(10)));
            SELECT @stage_name = JSON_VALUE(@stage, '$.stage'), @primary = JSON_VALUE(@stage, '$.approver_ecno'),
                   @esc_h = ISNULL(TRY_CAST(JSON_VALUE(@stage, '$.escalation_hours') AS INT), 24);
            UPDATE dbo.approval_instance SET current_seq = @cur, current_since = @now, updated_at = @now WHERE instance_id = @inst;
            SET @since = @now;
        END

        -- ── who may act now
        IF @await = 1
        BEGIN
            IF @by <> @created_by
                THROW 52020, N'This requisition was sent back to the requester and is waiting for their correction.', 1;
            IF @action NOT IN ('edit','resubmit')
                THROW 52021, N'The requester can only edit or resubmit a requisition that was sent back.', 1;
            SET @role = 'REQUESTER';
        END
        ELSE
        BEGIN
            IF @action = 'resubmit'
                THROW 52022, N'Resubmit applies only to a requisition that was sent back to the requester.', 1;

            IF @by = @primary
                SET @role = 'PRIMARY';
            ELSE IF EXISTS (SELECT 1 FROM OPENJSON(@stage, '$.alternates') a WHERE a.value COLLATE DATABASE_DEFAULT = @by)
            BEGIN
                IF DATEDIFF(MINUTE, @since, @now) >= @esc_h * 60
                    SET @role = 'ALTERNATE';
                ELSE
                BEGIN
                    SET @msg = CONCAT(N'You are the alternate approver for this stage. You can act once it has been pending for ',
                                      @esc_h, N' hours (from ', CONVERT(VARCHAR(16), DATEADD(HOUR, @esc_h, @since), 120), N').');
                    THROW 52023, @msg, 1;
                END
            END
            ELSE
            BEGIN
                SET @msg = CONCAT(N'User ', @by, N' is not the current approver (expected ', ISNULL(@primary, N'-'), N').');
                THROW 52024, @msg, 1;
            END
        END

        SELECT @ctx = context_json FROM dbo.fn_pr_approval_context(@pr_sno);

        -- ════════ APPROVE ════════
        IF @action = 'approve'
        BEGIN
            SET @next = CASE WHEN @ret IS NOT NULL THEN @ret
                             ELSE dbo.fn_approval_next_seq(@stages, @cur, @ctx) END;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'APPROVE', @cur, @next, @stage_name, @by, @role, @comments);

            IF @ret IS NULL
                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
                SELECT @inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SKIP', CAST(s.[key] AS INT), JSON_VALUE(s.value, '$.stage'), @by, 'SYSTEM',
                       N'Not required - approval condition not met'
                FROM OPENJSON(@stages) s
                WHERE CAST(s.[key] AS INT) > @cur AND (@next IS NULL OR CAST(s.[key] AS INT) < @next);

            INSERT INTO dbo.pr_history_data (pr_basic_sno, pr_edit_data, workflow_types_id, approver_ecno, status, status_by, status_date, commends, is_active, pr_no)
            VALUES (@pr_sno, NULL, NULL, @primary, 'A', @by, @now, LEFT(@comments, 250), 'Y', @pr_no);

            -- Auto-approve: the next stage's approver already approved in this cycle (typically as the
            -- alternate of an earlier stage), so they are not asked a second time.
            DECLARE @auto_appr VARCHAR(30), @auto_from INT, @auto_prev_seq INT, @auto_prev_as VARCHAR(10), @auto_note NVARCHAR(500);
            WHILE @next IS NOT NULL
            BEGIN
                SELECT @auto_appr = NULL, @auto_prev_seq = NULL, @auto_prev_as = NULL;
                SET @auto_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@next AS NVARCHAR(10)));
                IF @auto_appr IS NULL BREAK;
                SELECT TOP 1 @auto_prev_seq = l.from_seq, @auto_prev_as = l.acted_as
                FROM dbo.approval_action_log l
                WHERE l.instance_id = @inst AND l.cycle_no = @cycle AND l.action = 'APPROVE'
                  AND l.acted_by = @auto_appr AND ISNULL(l.acted_as, '') <> 'AUTO'
                ORDER BY l.log_id DESC;
                IF @auto_prev_seq IS NULL BREAK;

                SET @auto_from = @next;
                SET @next = dbo.fn_approval_next_seq(@stages, @auto_from, @ctx);
                SET @auto_note = CONCAT(N'Auto-approved - already approved at stage ', @auto_prev_seq + 1,
                                        CASE WHEN @auto_prev_as = 'ALTERNATE' THEN N' as alternate' ELSE N'' END);

                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, comments)
                VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'APPROVE', @auto_from, @next,
                        JSON_VALUE((SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@auto_from AS NVARCHAR(10))), '$.stage'),
                        @auto_appr, 'AUTO', @auto_note);

                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
                SELECT @inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SKIP', CAST(s.[key] AS INT), JSON_VALUE(s.value, '$.stage'), @auto_appr, 'SYSTEM',
                       N'Not required - approval condition not met'
                FROM OPENJSON(@stages) s
                WHERE CAST(s.[key] AS INT) > @auto_from AND (@next IS NULL OR CAST(s.[key] AS INT) < @next);

                INSERT INTO dbo.pr_history_data (pr_basic_sno, pr_edit_data, workflow_types_id, approver_ecno, status, status_by, status_date, commends, is_active, pr_no)
                VALUES (@pr_sno, NULL, NULL, @auto_appr, 'A', @auto_appr, @now, LEFT(@auto_note, 250), 'Y', @pr_no);
            END

            IF @next IS NULL
            BEGIN
                UPDATE dbo.approval_instance SET status = 'A', current_seq = NULL, return_to_seq = NULL, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = NULL, status = 'A' WHERE pr_basic_sno = @pr_sno;
                SET @next_appr = NULL;
            END
            ELSE
            BEGIN
                SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@next AS NVARCHAR(10)));
                IF @next_appr IS NULL THROW 52011, N'The next approval stage has no approver configured.', 1;
                UPDATE dbo.approval_instance SET current_seq = @next, return_to_seq = NULL, current_since = @now, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
            END
            SET @result = 'SUCCESS';
        END

        -- ════════ REJECT ════════
        ELSE IF @action = 'reject'
        BEGIN
            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'REJECT', @cur, @stage_name, @by, @role, @comments);

            INSERT INTO dbo.pr_history_data (pr_basic_sno, pr_edit_data, workflow_types_id, approver_ecno, status, status_by, status_date, commends, is_active, pr_no)
            VALUES (@pr_sno, NULL, NULL, @primary, 'R', @by, @now, LEFT(@comments, 250), 'Y', @pr_no);

            UPDATE dbo.approval_instance SET status = 'R', current_seq = NULL, return_to_seq = NULL, updated_at = @now WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET status = 'R', current_approver_id = NULL WHERE pr_basic_sno = @pr_sno;
            SET @result = 'REJECTED';
        END

        -- ════════ FORWARD (jump to a later stage, even one the rules did not require) ════════
        ELSE IF @action = 'forward'
        BEGIN
            IF ISNULL(JSON_VALUE(@stage, '$.can_forward'), 'N') <> 'Y'
                THROW 52030, N'This stage is not allowed to forward.', 1;
            IF @target_seq IS NULL OR @target_seq <= @cur
                THROW 52031, N'Choose a later stage to forward to.', 1;

            SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@target_seq AS NVARCHAR(10)));
            IF @next_appr IS NULL THROW 52032, N'That stage does not exist or has no approver.', 1;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'FORWARD', @cur, @target_seq, @stage_name, @by, @role, @next_appr, @comments);

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
            SELECT @inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SKIP', CAST(s.[key] AS INT), JSON_VALUE(s.value, '$.stage'), @by, 'SYSTEM',
                   N'Bypassed - forwarded past this stage'
            FROM OPENJSON(@stages) s
            WHERE CAST(s.[key] AS INT) > @cur AND CAST(s.[key] AS INT) < @target_seq;

            UPDATE dbo.approval_instance SET current_seq = @target_seq, return_to_seq = NULL, current_since = @now, updated_at = @now WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
            SET @next = @target_seq;
            SET @result = 'FORWARDED';
        END

        -- ════════ SEND BACK (requester, or a stage that already acted in this cycle) ════════
        ELSE IF @action = 'send_back'
        BEGIN
            IF ISNULL(JSON_VALUE(@stage, '$.can_backward'), 'N') <> 'Y'
                THROW 52040, N'This stage is not allowed to send back.', 1;

            IF @target = 'REQUESTER'
            BEGIN
                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
                VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SEND_BACK', @cur, NULL, @stage_name, @by, @role, @created_by, @comments);

                UPDATE dbo.approval_instance SET awaiting_requester = 1, return_to_seq = @cur, current_since = @now, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = @created_by WHERE pr_basic_sno = @pr_sno;
                SET @next_appr = @created_by;
            END
            ELSE
            BEGIN
                IF @target_seq IS NULL OR @target_seq >= @cur
                    THROW 52041, N'Choose the requester or an earlier approver to send this back to.', 1;
                IF NOT EXISTS (SELECT 1 FROM dbo.approval_action_log
                               WHERE instance_id = @inst AND cycle_no = @cycle AND from_seq = @target_seq AND action IN ('APPROVE','FORWARD'))
                    THROW 52042, N'You can send back only to the requester or to an approver who has already acted on this requisition.', 1;

                SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@target_seq AS NVARCHAR(10)));

                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
                VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SEND_BACK', @cur, @target_seq, @stage_name, @by, @role, @next_appr, @comments);

                UPDATE dbo.approval_instance SET current_seq = @target_seq, return_to_seq = @cur, current_since = @now, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
                SET @next = @target_seq;
            END
            SET @result = 'SENT_BACK';
        END

        -- ════════ RESUBMIT (requester, no changes) ════════
        ELSE IF @action = 'resubmit'
        BEGIN
            SET @next = ISNULL(@ret, @cur);
            SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@next AS NVARCHAR(10)));

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'RESUBMIT', NULL, @next, @stage_name, @by, @role, @next_appr, @comments);

            UPDATE dbo.approval_instance SET awaiting_requester = 0, current_seq = @next, return_to_seq = NULL, current_since = @now, updated_at = @now WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
            SET @result = 'RESUBMITTED';
        END

        -- ════════ EDIT ALL DETAILS (sql/185) ════════
        -- An approver whose stage has "Can Edit Data" may change everything on the requisition: the header fields and the
        -- lines (add / remove / change). The approval CONTINUES at this same stage - nothing restarts. The change is stored
        -- in approval_edit_history (before / after, who, as whom, why) and as an EDIT row in approval_action_log.
        -- edits: {"purpose":"..","required_date":"2026-10-01","priority_sno":1,"category":"CIVIL","payment_cycle_days":15,
        --         "items":[{"pr_item_sno":12,"item_type":"product","prod_sno":4,"unit_sno":3,"qty":5,"est_cost":100,
        --                   "remarks":"..","specification":"..",
        --                   "rate":100,"gst_pct":18,"discount_pct":0,"item_description":".."}]}   (last line: vendor-driven)
        --   items is the FULL list of lines to keep: no pr_item_sno = a new line, an existing line left out = removed.
        --   Locked (they decide the workflow / the supplier): company, division, branch, department, request mode, supplier.
        ELSE IF @action = 'edit' AND @role <> 'REQUESTER'
        BEGIN
            IF ISNULL(JSON_VALUE(@stage, '$.can_edit_data'), 'N') <> 'Y'
                THROW 52050, N'This stage is not allowed to edit values.', 1;
            IF @edits IS NULL OR ISJSON(@edits) = 0
                THROW 52052, N'No edits were supplied.', 1;

            DECLARE @ae_purpose VARCHAR(200)  = NULLIF(LTRIM(RTRIM(JSON_VALUE(@edits, '$.purpose'))), ''),
                    @ae_req     DATE          = TRY_CAST(JSON_VALUE(@edits, '$.required_date') AS DATE),
                    @ae_prio    INT           = TRY_CAST(JSON_VALUE(@edits, '$.priority_sno') AS INT),
                    @ae_cycle   INT           = TRY_CAST(JSON_VALUE(@edits, '$.payment_cycle_days') AS INT),
                    @ae_has_cat BIT           = CASE WHEN EXISTS (SELECT 1 FROM OPENJSON(@edits) WHERE [key] = 'category') THEN 1 ELSE 0 END,
                    @ae_cat     VARCHAR(20)   = UPPER(NULLIF(LTRIM(RTRIM(JSON_VALUE(@edits, '$.category'))), '')),
                    @ae_att     NVARCHAR(1000) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@edits, '$.attachment'))), ''),
                    @ae_items   NVARCHAR(MAX) = JSON_QUERY(@edits, '$.items'),
                    @ae_vd      BIT           = CASE WHEN @mode = 'VENDOR_DRIVEN' THEN 1 ELSE 0 END,
                    @ae_edit_sno BIGINT;

            IF JSON_VALUE(@edits, '$.required_date') IS NOT NULL AND @ae_req IS NULL
                THROW 52060, N'The required-by date is not valid.', 1;
            IF LEN(ISNULL(JSON_VALUE(@edits, '$.purpose'), N'')) > 200
                THROW 52061, N'Purpose can be at most 200 characters.', 1;
            IF @ae_prio IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.priority_master WHERE priority_sno = @ae_prio)
                THROW 52056, N'Unknown priority.', 1;
            IF @ae_has_cat = 1 AND @ae_cat IS NOT NULL AND @ae_cat NOT IN ('CIVIL', 'ELECTRICAL', 'TRANSPORTATION', 'ROUTINE')
                THROW 52062, N'Unknown requisition category.', 1;
            IF @ae_cycle IS NOT NULL AND (@ae_vd = 0 OR @ae_cycle < 1 OR @ae_cycle > 365)
                THROW 52063, N'The payment cycle applies to vendor-driven requisitions only and must be 1 to 365 days.', 1;

            IF @ae_items IS NOT NULL
            BEGIN
                IF ISJSON(@ae_items) = 0 OR NOT EXISTS (SELECT 1 FROM OPENJSON(@ae_items))
                    THROW 52058, N'A requisition needs at least one line.', 1;

                CREATE TABLE #ae_items (pr_item_sno INT NULL, item_type VARCHAR(100) NULL, prod_sno INT NULL, service_sno INT NULL, unit INT NULL,
                                        qty DECIMAL(18,4) NULL, est_cost DECIMAL(18,4) NULL, gst_pct DECIMAL(9,4) NULL, disc_pct DECIMAL(9,4) NULL,
                                        remarks NVARCHAR(400) NULL, specification NVARCHAR(400) NULL, item_description NVARCHAR(2000) NULL,
                                        attachment NVARCHAR(1000) NULL, taxable DECIMAL(18,2) NULL, gst_amt DECIMAL(18,2) NULL, total DECIMAL(18,4) NULL);
                INSERT INTO #ae_items (pr_item_sno, item_type, prod_sno, service_sno, unit, qty, est_cost, gst_pct, disc_pct, remarks, specification, item_description, attachment)
                SELECT e.pr_item_sno, LOWER(NULLIF(LTRIM(RTRIM(e.item_type)), '')), e.prod_sno, e.service_sno, e.unit_sno, e.qty,
                       CASE WHEN @ae_vd = 1 THEN e.rate ELSE e.est_cost END, e.gst_pct, e.discount_pct,
                       NULLIF(LTRIM(RTRIM(e.remarks)), ''), NULLIF(LTRIM(RTRIM(e.specification)), ''),
                       NULLIF(LTRIM(RTRIM(e.item_description)), ''), NULLIF(LTRIM(RTRIM(e.item_attachment)), '')
                FROM OPENJSON(@ae_items) WITH (
                         pr_item_sno INT '$.pr_item_sno', item_type VARCHAR(100) '$.item_type', prod_sno INT '$.prod_sno', service_sno INT '$.service_sno',
                         unit_sno INT '$.unit_sno', qty DECIMAL(18,4) '$.qty', est_cost DECIMAL(18,4) '$.est_cost', rate DECIMAL(18,4) '$.rate',
                         gst_pct DECIMAL(9,4) '$.gst_pct', discount_pct DECIMAL(9,4) '$.discount_pct',
                         remarks NVARCHAR(400) '$.remarks', specification NVARCHAR(400) '$.specification',
                         item_description NVARCHAR(2000) '$.item_description', item_attachment NVARCHAR(1000) '$.item_attachment') e;

                IF EXISTS (SELECT 1 FROM #ae_items e WHERE e.pr_item_sno IS NOT NULL
                           AND NOT EXISTS (SELECT 1 FROM dbo.pr_item_details i WHERE i.pr_item_sno = e.pr_item_sno AND i.pr_basic_sno = @pr_sno AND i.is_active = 'Y'))
                    THROW 52053, N'One of the edited lines does not belong to this requisition.', 1;
                IF EXISTS (SELECT 1 FROM #ae_items WHERE pr_item_sno IS NOT NULL GROUP BY pr_item_sno HAVING COUNT(*) > 1)
                    THROW 52064, N'A line is listed twice.', 1;

                -- what kind of line: a vendor-driven requisition has only vendor-driven lines; otherwise a product or a service
                UPDATE #ae_items SET service_sno = NULL, item_type = 'vendor_driven' WHERE @ae_vd = 1;
                UPDATE #ae_items SET item_type = CASE WHEN service_sno IS NOT NULL AND prod_sno IS NULL THEN 'service' ELSE 'product' END
                WHERE @ae_vd = 0 AND item_type IS NULL;
                IF EXISTS (SELECT 1 FROM #ae_items WHERE @ae_vd = 0 AND item_type NOT IN ('product', 'service'))
                    THROW 52065, N'A line must be a product or a service.', 1;
                UPDATE #ae_items SET prod_sno = NULL WHERE item_type = 'service';
                UPDATE #ae_items SET service_sno = NULL WHERE item_type IN ('product', 'vendor_driven');
                IF EXISTS (SELECT 1 FROM #ae_items e WHERE e.item_type IN ('product', 'vendor_driven')
                           AND (e.prod_sno IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.product_master p WHERE p.prod_sno = e.prod_sno)))
                    OR EXISTS (SELECT 1 FROM #ae_items e WHERE e.item_type = 'service'
                           AND (e.service_sno IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.service_master s WHERE s.service_sno = e.service_sno)))
                    THROW 52066, N'Choose a valid product or service for every line.', 1;
                IF EXISTS (SELECT 1 FROM #ae_items e WHERE e.unit IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.uom_master u WHERE u.uom_sno = e.unit))
                    THROW 52067, N'Choose a valid unit for every line.', 1;
                IF EXISTS (SELECT 1 FROM #ae_items WHERE qty IS NULL OR qty <= 0 OR qty > 9999999.999 OR est_cost IS NULL OR est_cost < 0 OR est_cost > 9999999.999)
                    THROW 52054, N'Quantity must be greater than zero and cost cannot be negative or too large.', 1;
                IF EXISTS (SELECT 1 FROM #ae_items WHERE @ae_vd = 1 AND (ISNULL(gst_pct, 0) < 0 OR ISNULL(gst_pct, 0) > 100 OR ISNULL(disc_pct, 0) < 0 OR ISNULL(disc_pct, 0) > 100))
                    THROW 52068, N'GST and discount must be between 0 and 100 per cent.', 1;
                IF EXISTS (SELECT 1 FROM #ae_items WHERE LEN(ISNULL(remarks, N'')) > 200 OR LEN(ISNULL(specification, N'')) > 200)
                    THROW 52069, N'Remarks and specification can be at most 200 characters.', 1;

                -- derived values are worked out here, never taken from the screen
                UPDATE #ae_items SET gst_pct = ISNULL(gst_pct, 0), disc_pct = ISNULL(disc_pct, 0) WHERE @ae_vd = 1;
                UPDATE #ae_items SET taxable = ROUND(qty * est_cost * (1 - disc_pct / 100), 2) WHERE @ae_vd = 1;
                UPDATE #ae_items SET gst_amt = ROUND(taxable * gst_pct / 100, 2) WHERE @ae_vd = 1;
                UPDATE #ae_items SET total = CASE WHEN @ae_vd = 1 THEN taxable + gst_amt ELSE ROUND(qty * est_cost, 3) END;
                IF EXISTS (SELECT 1 FROM #ae_items WHERE total > 9999999)
                    THROW 52055, N'A line total exceeds the allowed limit.', 1;
            END

            SET @before = dbo.fn_pr_edit_snapshot(@pr_sno);

            UPDATE dbo.pr_basic_info
            SET purpose = ISNULL(@ae_purpose, purpose), required_date = ISNULL(@ae_req, required_date),
                priority_sno = ISNULL(@ae_prio, priority_sno),
                category = CASE WHEN @ae_has_cat = 1 THEN @ae_cat ELSE category END,
                payment_cycle_days = CASE WHEN @ae_vd = 1 AND @ae_cycle IS NOT NULL THEN @ae_cycle ELSE payment_cycle_days END,
                modified_by = @by, modified_date = CAST(@now AS DATE)
            WHERE pr_basic_sno = @pr_sno;

            IF @ae_vd = 1 AND (@ae_cycle IS NOT NULL OR @ae_att IS NOT NULL)
                UPDATE dbo.pr_vendor_driven_info
                SET payment_cycle_days = ISNULL(@ae_cycle, payment_cycle_days), attachment = ISNULL(@ae_att, attachment)
                WHERE pr_basic_sno = @pr_sno;

            IF @ae_items IS NOT NULL
            BEGIN
                UPDATE dbo.pr_item_details SET is_active = 'N', modified_by = @by, modified_date = CAST(@now AS DATE)
                WHERE pr_basic_sno = @pr_sno AND is_active = 'Y'
                  AND pr_item_sno NOT IN (SELECT pr_item_sno FROM #ae_items WHERE pr_item_sno IS NOT NULL);

                UPDATE i
                SET prod_sno = e.prod_sno, service_sno = e.service_sno, item_type = e.item_type, unit = e.unit,
                    qty = e.qty, est_cost = e.est_cost, total_cost = e.total,
                    remarks = e.remarks, specification = e.specification, pr_prod_file = ISNULL(e.attachment, i.pr_prod_file),
                    item_description = CASE WHEN @ae_vd = 1 THEN ISNULL(e.item_description, i.item_description) ELSE i.item_description END,
                    item_rate = CASE WHEN @ae_vd = 1 THEN e.est_cost ELSE i.item_rate END,
                    gst_pct = CASE WHEN @ae_vd = 1 THEN e.gst_pct ELSE i.gst_pct END,
                    discount_pct = CASE WHEN @ae_vd = 1 THEN e.disc_pct ELSE i.discount_pct END,
                    taxable_amount = CASE WHEN @ae_vd = 1 THEN e.taxable ELSE i.taxable_amount END,
                    gst_amount = CASE WHEN @ae_vd = 1 THEN e.gst_amt ELSE i.gst_amount END,
                    modified_by = @by, modified_date = CAST(@now AS DATE)
                FROM dbo.pr_item_details i JOIN #ae_items e ON e.pr_item_sno = i.pr_item_sno
                WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y';

                INSERT INTO dbo.pr_item_details
                    (pr_no, pr_basic_sno, prod_sno, service_sno, qty, unit, est_cost, total_cost, remarks, specification, pr_prod_file,
                     item_type, is_active, created_by, created_date, item_description, item_rate, gst_pct, discount_pct, taxable_amount, gst_amount)
                SELECT @pr_no, @pr_sno, e.prod_sno, e.service_sno, e.qty, e.unit, e.est_cost, e.total,
                       CASE WHEN @ae_vd = 1 THEN e.remarks ELSE ISNULL(e.remarks, '') END,
                       CASE WHEN @ae_vd = 1 THEN e.specification ELSE ISNULL(e.specification, '') END,
                       e.attachment, e.item_type, 'Y', @by, CAST(@now AS DATE),
                       CASE WHEN @ae_vd = 1 THEN ISNULL(e.item_description, (SELECT p.prod_name FROM dbo.product_master p WHERE p.prod_sno = e.prod_sno)) END,
                       CASE WHEN @ae_vd = 1 THEN e.est_cost END, CASE WHEN @ae_vd = 1 THEN e.gst_pct END, CASE WHEN @ae_vd = 1 THEN e.disc_pct END,
                       CASE WHEN @ae_vd = 1 THEN e.taxable END, CASE WHEN @ae_vd = 1 THEN e.gst_amt END
                FROM #ae_items e WHERE e.pr_item_sno IS NULL;

                -- the vendor-driven mirror table feeds the approval screen and the PO: rebuild it from the lines that are kept
                IF @ae_vd = 1
                BEGIN
                    DELETE v FROM dbo.pr_vendor_driven_item_details v
                    JOIN dbo.pr_item_details i ON i.pr_item_sno = v.pr_item_sno
                    WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y';
                    INSERT INTO dbo.pr_vendor_driven_item_details (pr_item_sno, item_rate, gst_pct, discount_pct, taxable_amount, gst_amount)
                    SELECT i.pr_item_sno, i.item_rate, ISNULL(i.gst_pct, 0), ISNULL(i.discount_pct, 0), ISNULL(i.taxable_amount, 0), ISNULL(i.gst_amount, 0)
                    FROM dbo.pr_item_details i WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y';
                END

                DROP TABLE #ae_items;
            END

            SET @after = dbo.fn_pr_edit_snapshot(@pr_sno);
            IF @before = @after
                THROW 52057, N'Nothing was changed.', 1;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments, before_json, after_json)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'EDIT', @cur, @stage_name, @by, @role, @comments, @before, @after);
            EXEC dbo.sp_nt_LogApprovalEdit @entity_type = 'PR', @entity_ref = @pr_no, @stage_seq = @cur, @stage_name = @stage_name,
                 @acted_as = @role, @edited_by = @by, @reason = @comments, @before_json = @before, @after_json = @after, @edit_sno = @ae_edit_sno OUTPUT;

            -- nothing moves: the same approver keeps the requisition at the same stage
            SET @next = @cur;
            SET @next_appr = @primary;
            SET @result = 'EDIT_SAVED';
        END

        -- ════════ EDIT VALUES (the requester after a send back; always restarts the approval) ════════
        ELSE IF @action = 'edit'
        BEGIN
            IF @role <> 'REQUESTER' AND ISNULL(JSON_VALUE(@stage, '$.can_edit_data'), 'N') <> 'Y'
                THROW 52050, N'This stage is not allowed to edit values.', 1;
            IF @mode = 'VENDOR_DRIVEN'
                THROW 52051, N'Editing values is not supported for vendor-driven requisitions yet.', 1;
            IF @edits IS NULL OR ISJSON(@edits) = 0
                THROW 52052, N'No edits were supplied.', 1;

            DECLARE @new_purpose VARCHAR(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@edits, '$.purpose'))), ''),
                    @new_req     DATE         = TRY_CAST(JSON_VALUE(@edits, '$.required_date') AS DATE),
                    @new_prio    INT          = TRY_CAST(JSON_VALUE(@edits, '$.priority_sno') AS INT);

            CREATE TABLE #edit_items (pr_item_sno INT PRIMARY KEY, qty DECIMAL(10,3) NULL, est_cost DECIMAL(10,3) NULL);
            INSERT INTO #edit_items (pr_item_sno, qty, est_cost)
            SELECT e.pr_item_sno, e.qty, e.est_cost
            FROM OPENJSON(@edits, '$.items') WITH (pr_item_sno INT '$.pr_item_sno', qty DECIMAL(10,3) '$.qty', est_cost DECIMAL(10,3) '$.est_cost') e
            WHERE e.pr_item_sno IS NOT NULL;

            IF EXISTS (SELECT 1 FROM #edit_items e
                       WHERE NOT EXISTS (SELECT 1 FROM dbo.pr_item_details i
                                         WHERE i.pr_item_sno = e.pr_item_sno AND i.pr_basic_sno = @pr_sno AND i.is_active = 'Y'))
                THROW 52053, N'One of the edited lines does not belong to this requisition.', 1;
            IF EXISTS (SELECT 1 FROM #edit_items WHERE qty <= 0 OR est_cost < 0)
                THROW 52054, N'Quantity must be greater than zero and cost cannot be negative.', 1;
            IF EXISTS (SELECT 1 FROM #edit_items e JOIN dbo.pr_item_details i ON i.pr_item_sno = e.pr_item_sno
                       WHERE ISNULL(e.qty, i.qty) * ISNULL(e.est_cost, i.est_cost) > 9999999)
                THROW 52055, N'A line total exceeds the allowed limit.', 1;
            IF @new_prio IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.priority_master WHERE priority_sno = @new_prio)
                THROW 52056, N'Unknown priority.', 1;

            SET @before = (SELECT
                              (SELECT purpose, required_date, priority_sno FROM dbo.pr_basic_info WHERE pr_basic_sno = @pr_sno FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS header,
                              (SELECT i.pr_item_sno, i.qty, i.est_cost, i.total_cost FROM dbo.pr_item_details i
                               WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y' FOR JSON PATH) AS items,
                              (SELECT amount FROM dbo.fn_pr_approval_context(@pr_sno)) AS amount
                           FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);

            UPDATE dbo.pr_basic_info
            SET purpose = ISNULL(@new_purpose, purpose), required_date = ISNULL(@new_req, required_date),
                priority_sno = ISNULL(@new_prio, priority_sno), modified_by = @by, modified_date = CAST(@now AS DATE)
            WHERE pr_basic_sno = @pr_sno;

            UPDATE i
            SET qty = ISNULL(e.qty, i.qty), est_cost = ISNULL(e.est_cost, i.est_cost),
                total_cost = ROUND(ISNULL(e.qty, i.qty) * ISNULL(e.est_cost, i.est_cost), 3),
                modified_by = @by, modified_date = CAST(@now AS DATE)
            FROM dbo.pr_item_details i JOIN #edit_items e ON e.pr_item_sno = i.pr_item_sno
            WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y';

            SET @after = (SELECT
                              (SELECT purpose, required_date, priority_sno FROM dbo.pr_basic_info WHERE pr_basic_sno = @pr_sno FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS header,
                              (SELECT i.pr_item_sno, i.qty, i.est_cost, i.total_cost FROM dbo.pr_item_details i
                               WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y' FOR JSON PATH) AS items,
                              (SELECT amount FROM dbo.fn_pr_approval_context(@pr_sno)) AS amount
                           FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            DROP TABLE #edit_items;

            IF @before = @after
                THROW 52057, N'Nothing was changed, so the approval was not restarted.', 1;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments, before_json, after_json)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'EDIT', @cur, @stage_name, @by, @role, @comments, @before, @after);

            -- restart: fresh cycle from stage 1 on the current workflow definition
            DECLARE @fresh NVARCHAR(MAX) = (SELECT TOP 1 stage_order_json FROM dbo.workflow_stage
                                            WHERE workflow_types_id = @wf AND is_active = 'Y' AND ISJSON(stage_order_json) = 1 ORDER BY stage_id);
            IF @fresh IS NOT NULL SET @stages = @fresh;
            SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = '0');
            IF @next_appr IS NULL THROW 52011, N'The first approval stage has no approver configured.', 1;
            SET @hist_floor = ISNULL((SELECT MAX(pr_history_sno) FROM dbo.pr_history_data WHERE pr_basic_sno = @pr_sno), 0);

            UPDATE dbo.approval_instance
            SET stages_json = @stages, cycle_no = @cycle + 1, current_seq = 0, return_to_seq = NULL, awaiting_requester = 0,
                status = 'P', current_since = @now, history_floor = @hist_floor, updated_at = @now
            WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle + 1, 'RESTART', 0, JSON_VALUE((SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = '0'), '$.stage'),
                    @by, 'SYSTEM', @next_appr, N'Approval restarted from the first stage after values were edited');
            SET @next = 0;
            SET @result = 'EDITED';
        END

        IF @own_tran = 1 COMMIT TRAN;

        SELECT @result                                AS result,
               @pr_no                                 AS pr_no,
               @by                                    AS approved_by,
               @now                                   AS approved_on,
               1                                      AS stages_processed,
               CASE WHEN @result = 'REJECTED' THEN NULL
                    ELSE ISNULL(@next_appr, 'FINAL_STAGE') END AS next_approver,
               CAST(NULL AS VARCHAR(200))             AS next_condition,
               CAST(NULL AS CHAR(1))                  AS next_can_forward,
               @pr_sno                                AS pr_basic_sno,
               @mode                                  AS request_mode,
               @next                                  AS next_seq,
               @role                                  AS acted_as;
    END TRY
    BEGIN CATCH
        IF OBJECT_ID('tempdb..#edit_items') IS NOT NULL DROP TABLE #edit_items;
        IF OBJECT_ID('tempdb..#ae_items') IS NOT NULL DROP TABLE #ae_items;
        IF @own_tran = 1
        BEGIN
            IF XACT_STATE() <> 0 ROLLBACK TRAN;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRAN pr_approval_act;      -- undo only our own writes; the caller decides the rest
        END;
        THROW;
    END CATCH
END
GO
