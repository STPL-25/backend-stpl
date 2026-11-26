-- ============================================================
-- Approval workflows — one workflow per approval type for a company / division / branch / department
-- Database : Non_trade_Dev (apply to Non_Trade only after checking it for existing duplicates, see bottom)
-- Used by  : Approval Workflows screen (ApprovalWorkflowManager) -> /api/workflow_approval/*
--
-- Why
-- ---
-- PR / vendor-driven PR / PO creation finds its approval chain by matching the request's
-- company + division + branch + department (and the approval type) against the ACTIVE
-- workflow_types rows of ACTIVE workflows. Two workflows holding the same
-- company/division/branch/department for the same approval type is therefore ambiguous: the
-- request is routed through whichever row the lookup happens to hit first.
--
-- Nothing stopped that. The save procedures inserted/updated workflow_types rows without looking
-- at the other workflows, and the only guard was the Department picker on the screen (it hides
-- departments another workflow holds, but it fails open when a sibling workflow cannot be read,
-- and it is bypassed by the API, by a second browser tab, or by two admins saving at once).
--
-- What changed (all additive — no table or column changes)
-- --------------------------------------------------------
--   * sp_nt_AssertWorkflowScopeFree (new)  the one check. Throws 56210 when an ACTIVE row of an
--     ACTIVE workflow with the same entity_type already holds that company/division/branch/
--     department, and names the workflow that holds it. It first takes an application lock per
--     approval type (when inside a transaction) so two simultaneous saves cannot both pass.
--   * sp_nt_SaveFullWorkflow     checks every row of a new workflow, and a department listed twice
--                                in the same payload (56212) before anything is written.
--   * sp_nt_SaveWorkflowType     checks the row it adds, and the row it re-activates (the
--                                "reactivate instead of duplicate" branch).
--   * sp_nt_UpdateWorkflowType   checks only when the update moves the row to another scope or
--                                activates it - a rename / description edit of an existing row is
--                                never blocked, so a workflow that already has an old duplicate can
--                                still be edited and the duplicate removed.
--   * sp_nt_UpdateWorkflowMaster checks when entity_type is changed (every active row of the
--                                workflow would move to the new approval type).
-- Retiring (sp_nt_DeleteWorkflow / sp_nt_DeleteWorkflowType) is never blocked. Inactive rows and
-- rows of inactive workflows hold nothing, matching the routing procedures.
--
-- Error numbers (the API turns them into HTTP 409 with the message as-is)
--   56210  scope already held by another workflow (or by another row of this one)
--   56211  could not get the per-approval-type lock in 15s - try again
--   56212  the same scope twice in one new workflow
--
-- Rollback: sql/backups/pre_workflow_scope_unique_2026-11-11_ROLLBACK.sql
--
-- Before applying to Non_Trade list its existing duplicates (this migration does not delete or
-- change data, but those workflows will refuse new activations until the duplicate is retired):
--   SELECT m.entity_type, t.com_sno, t.div_sno, t.brn_sno, t.dept_sno, COUNT(*) AS n,
--          STRING_AGG(CONCAT('wf', t.workflow_id, '/wt', t.workflow_types_id), ', ') AS ids
--   FROM dbo.workflow_types t JOIN dbo.approval_workflow_master m ON m.workflow_id = t.workflow_id
--   WHERE t.is_active = 'Y' AND m.is_active = 'Y'
--   GROUP BY m.entity_type, t.com_sno, t.div_sno, t.brn_sno, t.dept_sno HAVING COUNT(*) > 1;
-- ============================================================

-- ------------------------------------------------------------
-- 1. The check
-- ------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.sp_nt_AssertWorkflowScopeFree
    @entity_type      NVARCHAR(100),
    @com_sno          INT,
    @div_sno          INT,
    @brn_sno          INT,
    @dept_sno         INT,
    @exclude_types_id INT = NULL      -- the row being re-saved / re-activated (never conflicts with itself)
AS
BEGIN
    SET NOCOUNT ON;

    IF @entity_type IS NULL RETURN;

    -- Two admins saving the same approval type at once: the second waits here until the first
    -- commits, then sees the first one's rows. Only possible inside a transaction.
    IF @@TRANCOUNT > 0
    BEGIN
        DECLARE @lock_name NVARCHAR(255) = N'wf_scope:' + UPPER(@entity_type),
                @lock_rc   INT;
        EXEC @lock_rc = sys.sp_getapplock
             @Resource    = @lock_name,
             @LockMode    = 'Exclusive',
             @LockOwner   = 'Transaction',
             @LockTimeout = 15000;
        IF @lock_rc < 0
            THROW 56211, N'Another change to this approval type''s workflows is being saved. Please try again in a moment.', 1;
    END;

    DECLARE @wf_id   INT,
            @wf_name NVARCHAR(400),
            @wf_code NVARCHAR(200),
            @com     NVARCHAR(200),
            @div     NVARCHAR(200),
            @brn     NVARCHAR(200),
            @dept    NVARCHAR(200);

    SELECT TOP 1
           @wf_id   = awm.workflow_id,
           @wf_name = awm.workflow_name,
           @wf_code = awm.workflow_code,
           @com     = c.com_name,
           @div     = d.div_name,
           @brn     = b.brn_name,
           @dept    = dp.dept_name
    FROM dbo.workflow_types AS wt
    JOIN dbo.approval_workflow_master AS awm ON awm.workflow_id = wt.workflow_id
    LEFT JOIN dbo.company_master  AS c  ON c.com_sno   = wt.com_sno
    LEFT JOIN dbo.division_master AS d  ON d.div_sno   = wt.div_sno
    LEFT JOIN dbo.branch_master   AS b  ON b.brn_sno   = wt.brn_sno
    LEFT JOIN dbo.dept_master     AS dp ON dp.dept_sno = wt.dept_sno
    WHERE awm.entity_type = @entity_type
      AND awm.is_active   = 'Y'
      AND wt.is_active    = 'Y'
      AND ISNULL(wt.com_sno,  -1) = ISNULL(@com_sno,  -1)
      AND ISNULL(wt.div_sno,  -1) = ISNULL(@div_sno,  -1)
      AND ISNULL(wt.brn_sno,  -1) = ISNULL(@brn_sno,  -1)
      AND ISNULL(wt.dept_sno, -1) = ISNULL(@dept_sno, -1)
      AND wt.workflow_types_id <> ISNULL(@exclude_types_id, -1)
    ORDER BY wt.workflow_types_id;

    IF @wf_id IS NOT NULL
    BEGIN
        DECLARE @entity_name NVARCHAR(200) =
                    ISNULL((SELECT TOP 1 em.entity_name FROM dbo.entity_master AS em WHERE em.entity_code = @entity_type), @entity_type);
        DECLARE @msg NVARCHAR(1500) = CONCAT(
            @entity_name, N' already has a workflow for ',
            ISNULL(@com, N'-'), N' / ', ISNULL(@div, N'-'), N' / ', ISNULL(@brn, N'-'), N' / ', ISNULL(@dept, N'-'),
            N': "', @wf_name, N'" (', @wf_code, N', workflow #', @wf_id, N'). ',
            N'The same company, division, branch and department can only be in one workflow per approval type - ',
            N'change that workflow instead, or remove the department from it first.');
        THROW 56210, @msg, 1;
    END;
END;
GO

-- ------------------------------------------------------------
-- 2. sp_nt_SaveFullWorkflow — check every incoming row
--    (body identical to the live one except steps 6a and the check inside 7.2)
-- ------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.sp_nt_SaveFullWorkflow
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    ----------------------------------------------------------------
    -- 1. Validate JSON
    ----------------------------------------------------------------
    IF ISJSON(@jsonInput) = 0
    BEGIN
        THROW 50001, N'Invalid JSON payload provided.', 1;
        RETURN;
    END;

    ----------------------------------------------------------------
    -- 2. Extract header fields
    ----------------------------------------------------------------
    DECLARE
        @workflow_name  NVARCHAR(200) = JSON_VALUE(@jsonInput, '$.workflow_name'),
        @entity_type    NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.entity_type'),
        @description    NVARCHAR(MAX) = JSON_VALUE(@jsonInput, '$.description'),
        @is_active      CHAR(1)       = ISNULL(JSON_VALUE(@jsonInput, '$.is_active'), 'Y'),
        @created_by     NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.created_by');

    ----------------------------------------------------------------
    -- 3. Required-field guard
    ----------------------------------------------------------------
    IF @workflow_name IS NULL OR @entity_type IS NULL
    BEGIN
        THROW 50002, N'workflow_name and entity_type are required fields.', 1;
        RETURN;
    END;

    ----------------------------------------------------------------
    -- 4. Auto-generate workflow_code (concurrency-safe)
    ----------------------------------------------------------------
    DECLARE
        @workflow_code  NVARCHAR(100),
        @code_prefix    NVARCHAR(50),
        @next_seq       INT;

    SET @code_prefix = N'WF_' + UPPER(@entity_type) + N'_';

    MERGE dbo.workflow_code_sequence WITH (HOLDLOCK) AS target
    USING (SELECT UPPER(@entity_type) AS entity_type) AS source
        ON target.entity_type = source.entity_type
    WHEN MATCHED THEN
        UPDATE SET last_seq = last_seq + 1
    WHEN NOT MATCHED THEN
        INSERT (entity_type, last_seq) VALUES (source.entity_type, 1);

    SELECT @next_seq = last_seq
    FROM   dbo.workflow_code_sequence
    WHERE  entity_type = UPPER(@entity_type);

    SET @workflow_code = @code_prefix + RIGHT('000' + CAST(@next_seq AS NVARCHAR(10)), 3);

    ----------------------------------------------------------------
    -- 5. Parse workflow_types array
    ----------------------------------------------------------------
    DECLARE @types NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.workflow_types');

    IF @types IS NULL OR (SELECT COUNT(*) FROM OPENJSON(@types)) = 0
    BEGIN
        THROW 50004, N'workflow_types array is empty or missing.', 1;
        RETURN;
    END;

    ----------------------------------------------------------------
    -- 6. Stage workflow_types rows into temp table
    ----------------------------------------------------------------
    IF OBJECT_ID('tempdb..#WFTypes') IS NOT NULL
        DROP TABLE #WFTypes;

    CREATE TABLE #WFTypes (
        row_num                    INT IDENTITY(1,1) PRIMARY KEY,
        arr_key                    INT,
        workflow_types_name        NVARCHAR(200),
        workflow_types_description NVARCHAR(500),
        brn_sno                    INT,
        dept_sno                   INT,
        com_sno                    INT,
        div_sno                    INT,
        is_active                  CHAR(1),
        stage_order_json           NVARCHAR(MAX),
        wt_id                      INT NULL
    );

    INSERT INTO #WFTypes (
        arr_key,
        workflow_types_name,
        workflow_types_description,
        brn_sno,
        dept_sno,
        com_sno,
        div_sno,
        is_active,
        stage_order_json
    )
    SELECT
        CAST(wt.[key] AS INT)                                  AS arr_key,
        JSON_VALUE(wt.value, '$.workflow_types_name')          AS workflow_types_name,
        JSON_VALUE(wt.value, '$.workflow_types_description')   AS workflow_types_description,
        CAST(JSON_VALUE(wt.value, '$.brn_sno')  AS INT)        AS brn_sno,
        CAST(JSON_VALUE(wt.value, '$.dept_sno') AS INT)        AS dept_sno,
        CAST(JSON_VALUE(wt.value, '$.com_sno')  AS INT)        AS com_sno,
        CAST(JSON_VALUE(wt.value, '$.div_sno')  AS INT)        AS div_sno,
        ISNULL(JSON_VALUE(wt.value, '$.is_active'), 'Y')       AS is_active,
        JSON_VALUE(wt.value, '$.stage_order_json')             AS stage_order_json
    FROM OPENJSON(@types) AS wt;

    ----------------------------------------------------------------
    -- 6a. The same company/division/branch/department twice in this one workflow
    ----------------------------------------------------------------
    IF @is_active = 'Y'
    BEGIN
        DECLARE @dup_msg NVARCHAR(1000);

        SELECT TOP 1
               @dup_msg = CONCAT(
                   N'The department "', ISNULL(dp.dept_name, CAST(g.dept_sno AS NVARCHAR(20))),
                   N'" is listed more than once in this workflow. ',
                   N'A company, division, branch and department can only appear once per workflow.')
        FROM (SELECT com_sno, div_sno, brn_sno, dept_sno
              FROM #WFTypes
              WHERE is_active = 'Y'
              GROUP BY com_sno, div_sno, brn_sno, dept_sno
              HAVING COUNT(*) > 1) AS g
        LEFT JOIN dbo.dept_master AS dp ON dp.dept_sno = g.dept_sno;

        IF @dup_msg IS NOT NULL
            THROW 56212, @dup_msg, 1;
    END;

    ----------------------------------------------------------------
    -- 7. Main transaction
    ----------------------------------------------------------------
    DECLARE @workflow_id INT;

    BEGIN TRY
        BEGIN TRANSACTION;

        ------------------------------------------------------------
        -- 7.1 Insert workflow master
        ------------------------------------------------------------
        INSERT INTO dbo.approval_workflow_master (
            workflow_name, workflow_code, entity_type,
            description,   is_active,     created_by
        )
        VALUES (
            @workflow_name, @workflow_code, @entity_type,
            @description,   @is_active,     @created_by
        );

        SET @workflow_id = SCOPE_IDENTITY();

        ------------------------------------------------------------
        -- 7.2 Insert workflow_types rows, one at a time
        ------------------------------------------------------------
        DECLARE
            @cur_row         INT = 1,
            @total_rows      INT = (SELECT COUNT(*) FROM #WFTypes),
            @wt_id           INT,
            @wt_name         NVARCHAR(200),
            @wt_description  NVARCHAR(500),
            @wt_brn          INT,
            @wt_dept         INT,
            @wt_com          INT,
            @wt_div          INT,
            @wt_active       CHAR(1),
            @wt_stage_json   NVARCHAR(MAX);

        WHILE @cur_row <= @total_rows
        BEGIN
            SELECT
                @wt_name        = workflow_types_name,
                @wt_description = workflow_types_description,
                @wt_brn         = brn_sno,
                @wt_dept        = dept_sno,
                @wt_com         = com_sno,
                @wt_div         = div_sno,
                @wt_active      = is_active,
                @wt_stage_json  = stage_order_json
            FROM #WFTypes
            WHERE row_num = @cur_row;

            -- an active row of an active workflow claims its company/division/branch/department
            IF @is_active = 'Y' AND @wt_active = 'Y'
                EXEC dbo.sp_nt_AssertWorkflowScopeFree @entity_type, @wt_com, @wt_div, @wt_brn, @wt_dept, NULL;

            -- Insert into workflow_types
            INSERT INTO dbo.workflow_types (
                workflow_types_name, workflow_types_description, workflow_id, workflow_name,
                is_active,           brn_sno,                    dept_sno,    com_sno,
                div_sno,             created_by
            )
            VALUES (
                @wt_name,   @wt_description, @workflow_id, @workflow_name,
                @wt_active, @wt_brn,         @wt_dept,     @wt_com,
                @wt_div,    @created_by
            );

            SET @wt_id = SCOPE_IDENTITY();

            UPDATE #WFTypes
            SET    wt_id = @wt_id
            WHERE  row_num = @cur_row;

            -- Insert into workflow_stage
            INSERT INTO dbo.workflow_stage (
                workflow_types_id, stage_order_json, is_active, created_by
            )
            VALUES (
                @wt_id, @wt_stage_json, 'Y', @created_by
            );

            SET @cur_row = @cur_row + 1;
        END;

        DROP TABLE #WFTypes;

        COMMIT TRANSACTION;

        ----------------------------------------------------------------
        -- 8. Success response
        ----------------------------------------------------------------
        SELECT
            @workflow_id    AS workflow_id,
            @workflow_code  AS workflow_code,
            @workflow_name  AS workflow_name,
            N'SUCCESS'      AS status,
            N'Workflow saved successfully.' AS message;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        IF OBJECT_ID('tempdb..#WFTypes') IS NOT NULL
            DROP TABLE #WFTypes;

        DECLARE
            @ErrMsg   NVARCHAR(4000) = ERROR_MESSAGE(),
            @ErrSev   INT            = ERROR_SEVERITY(),
            @ErrState INT            = ERROR_STATE(),
            @ErrLine  INT            = ERROR_LINE();

        SELECT
            NULL     AS workflow_id,
            NULL     AS workflow_code,
            N'ERROR' AS status,
            @ErrMsg  AS message,
            @ErrLine AS error_line;

        THROW;
    END CATCH;
END;
GO

-- ------------------------------------------------------------
-- 3. sp_nt_SaveWorkflowType — check the row it adds / re-activates
-- ------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.sp_nt_SaveWorkflowType
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF ISJSON(@jsonInput) = 0
    BEGIN
        THROW 50001, N'Invalid JSON payload provided.', 1;
        RETURN;
    END;

    DECLARE @workflow_id                INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.workflow_id') AS INT),
            @workflow_types_name        NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.workflow_types_name'),
            @workflow_types_description NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.workflow_types_description'),
            @com_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno')  AS INT),
            @div_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno')  AS INT),
            @brn_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno')  AS INT),
            @dept_sno                   INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT),
            @is_active                  CHAR(1)       = ISNULL(JSON_VALUE(@jsonInput, '$.is_active'), 'Y'),
            @created_by                 VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.created_by');

    IF @workflow_id IS NULL OR @workflow_types_name IS NULL
    BEGIN
        THROW 50002, N'workflow_id and workflow_types_name are required.', 1;
        RETURN;
    END;

    DECLARE @workflow_name NVARCHAR(50),
            @entity_type   NVARCHAR(100),
            @wf_active     CHAR(1);
    SELECT @workflow_name = LEFT(workflow_name, 50),
           @entity_type   = entity_type,
           @wf_active     = is_active
    FROM dbo.approval_workflow_master
    WHERE workflow_id = @workflow_id;

    IF @workflow_name IS NULL
    BEGIN
        THROW 50003, N'Workflow not found.', 1;
        RETURN;
    END;

    DECLARE @workflow_types_id INT;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Reactivate rather than duplicate when this exact branch × department
        -- combination was deleted earlier.
        SELECT TOP 1 @workflow_types_id = workflow_types_id
        FROM dbo.workflow_types
        WHERE workflow_id = @workflow_id
          AND is_active = 'N'
          AND ISNULL(brn_sno, -1)  = ISNULL(@brn_sno, -1)
          AND ISNULL(dept_sno, -1) = ISNULL(@dept_sno, -1);

        -- An active row of an active workflow claims its company/division/branch/department for the
        -- approval type: no other workflow (nor another row of this one) may hold it.
        IF @is_active = 'Y' AND @wf_active = 'Y'
            EXEC dbo.sp_nt_AssertWorkflowScopeFree @entity_type, @com_sno, @div_sno, @brn_sno, @dept_sno, @workflow_types_id;

        IF @workflow_types_id IS NOT NULL
        BEGIN
            UPDATE dbo.workflow_types
            SET workflow_types_name        = @workflow_types_name,
                workflow_types_description = @workflow_types_description,
                workflow_name               = @workflow_name,
                com_sno                     = @com_sno,
                div_sno                     = @div_sno,
                is_active                   = @is_active,
                modified_by                 = @created_by,
                modified_at                 = GETDATE()
            WHERE workflow_types_id = @workflow_types_id;
        END
        ELSE
        BEGIN
            INSERT INTO dbo.workflow_types (
                workflow_types_name, workflow_types_description, workflow_id, workflow_name,
                is_active,           brn_sno,                     dept_sno,
                com_sno,             div_sno,                     created_by
            )
            VALUES (
                @workflow_types_name, @workflow_types_description, @workflow_id, @workflow_name,
                @is_active,           @brn_sno,                     @dept_sno,
                @com_sno,             @div_sno,                     @created_by
            );

            SET @workflow_types_id = SCOPE_IDENTITY();
        END;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT @workflow_types_id AS workflow_types_id,
           @workflow_id       AS workflow_id,
           N'SUCCESS'         AS status,
           N'Workflow type saved successfully.' AS message;
END;
GO

-- ------------------------------------------------------------
-- 4. sp_nt_UpdateWorkflowType — check only when the scope moves or the row is activated
-- ------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateWorkflowType
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF ISJSON(@jsonInput) = 0
    BEGIN
        THROW 50001, N'Invalid JSON payload provided.', 1;
        RETURN;
    END;

    DECLARE @workflow_types_id          INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.workflow_types_id') AS INT),
            @workflow_types_name        NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.workflow_types_name'),
            @workflow_types_description NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.workflow_types_description'),
            @com_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno')  AS INT),
            @div_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno')  AS INT),
            @brn_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno')  AS INT),
            @dept_sno                   INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT),
            @is_active                  CHAR(1)       = JSON_VALUE(@jsonInput, '$.is_active'),
            @modified_by                VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.modified_by');

    IF @workflow_types_id IS NULL
    BEGIN
        THROW 50002, N'workflow_types_id is required.', 1;
        RETURN;
    END;

    IF NOT EXISTS (SELECT 1 FROM dbo.workflow_types WHERE workflow_types_id = @workflow_types_id)
    BEGIN
        THROW 50003, N'Workflow type not found.', 1;
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- What the row will look like after this update.
        DECLARE @old_com INT, @old_div INT, @old_brn INT, @old_dept INT, @old_active CHAR(1),
                @entity_type NVARCHAR(100), @wf_active CHAR(1);
        SELECT @old_com = wt.com_sno, @old_div = wt.div_sno, @old_brn = wt.brn_sno, @old_dept = wt.dept_sno,
               @old_active = wt.is_active, @entity_type = awm.entity_type, @wf_active = awm.is_active
        FROM dbo.workflow_types AS wt
        LEFT JOIN dbo.approval_workflow_master AS awm ON awm.workflow_id = wt.workflow_id
        WHERE wt.workflow_types_id = @workflow_types_id;

        DECLARE @new_com INT = ISNULL(@com_sno, @old_com),   @new_div INT = ISNULL(@div_sno, @old_div),
                @new_brn INT = ISNULL(@brn_sno, @old_brn),   @new_dept INT = ISNULL(@dept_sno, @old_dept),
                @new_active CHAR(1) = ISNULL(@is_active, @old_active);

        IF @new_active = 'Y' AND @wf_active = 'Y'
           AND (   @old_active <> 'Y'
                OR ISNULL(@new_com,  -1) <> ISNULL(@old_com,  -1)
                OR ISNULL(@new_div,  -1) <> ISNULL(@old_div,  -1)
                OR ISNULL(@new_brn,  -1) <> ISNULL(@old_brn,  -1)
                OR ISNULL(@new_dept, -1) <> ISNULL(@old_dept, -1))
            EXEC dbo.sp_nt_AssertWorkflowScopeFree @entity_type, @new_com, @new_div, @new_brn, @new_dept, @workflow_types_id;

        DECLARE @before NVARCHAR(MAX) = (
            SELECT workflow_types_name, workflow_types_description, com_sno, div_sno, brn_sno, dept_sno, is_active
            FROM dbo.workflow_types
            WHERE workflow_types_id = @workflow_types_id
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );

        UPDATE dbo.workflow_types
        SET workflow_types_name        = ISNULL(@workflow_types_name, workflow_types_name),
            workflow_types_description = ISNULL(@workflow_types_description, workflow_types_description),
            com_sno                    = ISNULL(@com_sno,   com_sno),
            div_sno                    = ISNULL(@div_sno,   div_sno),
            brn_sno                    = ISNULL(@brn_sno,   brn_sno),
            dept_sno                   = ISNULL(@dept_sno,  dept_sno),
            is_active                  = ISNULL(@is_active, is_active),
            modified_data              = @before,
            modified_by                = @modified_by,
            modified_at                = GETDATE()
        WHERE workflow_types_id = @workflow_types_id;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT workflow_types_id,
           workflow_id,
           workflow_types_name,
           workflow_types_description,
           com_sno, div_sno, brn_sno, dept_sno,
           is_active,
           N'SUCCESS' AS status,
           N'Workflow type updated successfully.' AS message
    FROM dbo.workflow_types
    WHERE workflow_types_id = @workflow_types_id;
END;
GO

-- ------------------------------------------------------------
-- 5. sp_nt_UpdateWorkflowMaster — changing entity_type moves every active row to the new approval type
-- ------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateWorkflowMaster
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.workflow_id') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.approval_workflow_master WHERE workflow_id = @id)
    BEGIN
        RAISERROR('Workflow not found.', 16, 1);
        RETURN;
    END

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @new_entity NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.entity_type'),
                @old_entity NVARCHAR(100),
                @wf_active  CHAR(1);
        SELECT @old_entity = entity_type, @wf_active = is_active
        FROM dbo.approval_workflow_master
        WHERE workflow_id = @id;

        IF @new_entity IS NOT NULL AND @new_entity <> ISNULL(@old_entity, N'') AND @wf_active = 'Y'
        BEGIN
            -- every active row of this workflow would now be held under @new_entity: none may collide there
            DECLARE @c_com INT, @c_div INT, @c_brn INT, @c_dept INT;
            DECLARE scope_cur CURSOR LOCAL FAST_FORWARD FOR
                SELECT com_sno, div_sno, brn_sno, dept_sno
                FROM dbo.workflow_types
                WHERE workflow_id = @id AND is_active = 'Y';
            OPEN scope_cur;
            FETCH NEXT FROM scope_cur INTO @c_com, @c_div, @c_brn, @c_dept;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                EXEC dbo.sp_nt_AssertWorkflowScopeFree @new_entity, @c_com, @c_div, @c_brn, @c_dept, NULL;
                FETCH NEXT FROM scope_cur INTO @c_com, @c_div, @c_brn, @c_dept;
            END;
            CLOSE scope_cur;
            DEALLOCATE scope_cur;
        END;

        UPDATE dbo.approval_workflow_master
        SET workflow_name = ISNULL(JSON_VALUE(@jsonInput, '$.workflow_name'), workflow_name),
            workflow_code = ISNULL(JSON_VALUE(@jsonInput, '$.workflow_code'), workflow_code),
            entity_type   = ISNULL(JSON_VALUE(@jsonInput, '$.entity_type'), entity_type),
            [description] = ISNULL(JSON_VALUE(@jsonInput, '$.description'), [description]),
            modified_by   = JSON_VALUE(@jsonInput, '$.modified_by'),
            modified_at   = GETDATE()
        WHERE workflow_id = @id;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT * FROM dbo.approval_workflow_master WHERE workflow_id = @id;
END;
GO
