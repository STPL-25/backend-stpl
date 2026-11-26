-- ============================================================
-- Non-staff login IDs: designation prefix instead of NSU#####
-- Databases : Non_Trade (prod) and Non_trade_Dev  (MSSQL, 10.0.21.8)
--
-- What changes
-- ------------
-- 1. sp_nt_CreateNonStaffLogin now builds login_id from the designation's own
--    prefix: the part of designation_master.designation_code before the first
--    underscore, upper-cased (ED_SIR -> ED, MD -> MD, IA_HSR -> IA), followed
--    by a running 3-digit number per prefix (IA003, IA004 ...). This matches
--    the IDs that were typed by hand before sql/68 (ED001, IA001, IA002).
--    The number is max(existing number for that prefix) + 1, taken under a
--    range lock so two admins creating at once cannot get the same ID, and it
--    skips any ID that already exists as a staff ecno (dbo.nt_sign_up).
--    A designation whose code gives no usable prefix falls back to NSU.
--    seq_nonstaff_login_id is no longer used (left in place, harmless).
--
-- 2. Every existing NSU##### login is re-keyed to the same scheme, numbered
--    after the highest existing number for its prefix (oldest user first), and
--    every reference is updated in the same transaction:
--      * every short text column (char/varchar/nchar/nvarchar, 8-500 chars)
--        that equals the old ID: approver / current_approver_id columns,
--        status_by / acted_by history actors, notification ecno, permission
--        and login rows, created_by / modified_by ...
--      * every long text column (JSON such as workflow_stage.stage_order_json,
--        approval_instance.stages_json, modified_data, notification data):
--        the quoted token "NSU00002" only
--      * approval_workflow_master.description (a label of the current config)
--    NOT rewritten: free-text history comments and notification messages
--    (grn/payment_approval_history.comment, nt_notification_history.message).
--    They are a record of what was written at the time and keep the old ID.
--
-- The temp table is not called #map on purpose: trg_workflow_stage_reassign_approvers
-- (workflow_stage) creates its own #map and the two would clash. Short columns
-- (current_approver_id ...) are re-keyed before the workflow JSON, so when that
-- trigger fires on the stage_order_json edit it finds nothing left to re-point
-- and writes no approver_reassignment_log / approval_notice_log rows.
--
-- Re-runnable: once no NSU[0-9]% login is left, the re-key part does nothing.
--
-- Side effects to know about
--   * Anyone currently signed in under an old NSU ID must sign in again.
--   * Invite e-mails already sent show the old ID. The temporary password is
--     unchanged, only the login ID is new.
-- ============================================================

-- ── sp_nt_CreateNonStaffLogin — designation-prefix login_id ─────────────────
-- @jsonInput: {"full_name":"...", "designation_sno":n, "email":"...",
--              "phone":"...", "password_hash":"...", "created_by":"..."}
-- login_id is not accepted from the caller; any login_id in @jsonInput is ignored.
IF OBJECT_ID('dbo.sp_nt_CreateNonStaffLogin', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_nt_CreateNonStaffLogin;
GO
CREATE PROCEDURE dbo.sp_nt_CreateNonStaffLogin
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF ISJSON(@jsonInput) = 0
    BEGIN
        THROW 51001, N'Invalid JSON payload provided.', 1;
        RETURN;
    END;

    DECLARE @full_name       NVARCHAR(150) = JSON_VALUE(@jsonInput, '$.full_name'),
            @designation_sno INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.designation_sno') AS INT),
            @email           VARCHAR(255)  = JSON_VALUE(@jsonInput, '$.email'),
            @phone           VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.phone'),
            @password_hash   VARCHAR(255)  = JSON_VALUE(@jsonInput, '$.password_hash'),
            @created_by      VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.created_by');

    IF @full_name IS NULL OR @designation_sno IS NULL
       OR @email IS NULL OR @password_hash IS NULL
    BEGIN
        THROW 51002, N'full_name, designation_sno, email and password_hash are required.', 1;
        RETURN;
    END;

    DECLARE @desig_code VARCHAR(30);
    SELECT @desig_code = designation_code
    FROM dbo.designation_master
    WHERE designation_sno = @designation_sno AND is_active = 'Y';

    IF @desig_code IS NULL
    BEGIN
        THROW 51003, N'Unknown or inactive designation_sno.', 1;
        RETURN;
    END;

    IF EXISTS (SELECT 1 FROM dbo.nt_nonstaff_login WHERE email = @email AND is_active = 'Y')
    BEGIN
        THROW 51005, N'A user with this email already exists.', 1;
        RETURN;
    END;

    -- ED_SIR -> ED, MD -> MD, IA_HSR -> IA. Letters/digits only, else fall back to NSU.
    DECLARE @prefix VARCHAR(30) = UPPER(LEFT(@desig_code, CHARINDEX('_', @desig_code + '_') - 1));
    IF @prefix = '' OR @prefix LIKE '%[^A-Z0-9]%'
        SET @prefix = 'NSU';

    DECLARE @n INT, @login_id VARCHAR(30);

    BEGIN TRANSACTION;

    -- Range lock: two concurrent creates for the same prefix queue up here.
    SELECT @n = ISNULL(MAX(TRY_CAST(SUBSTRING(login_id, LEN(@prefix) + 1, 30) AS INT)), 0)
    FROM dbo.nt_nonstaff_login WITH (UPDLOCK, HOLDLOCK)
    WHERE login_id LIKE @prefix + '[0-9]%'
      AND SUBSTRING(login_id, LEN(@prefix) + 1, 30) NOT LIKE '%[^0-9]%';

    WHILE 1 = 1
    BEGIN
        SET @n += 1;
        SET @login_id = @prefix
            + CASE WHEN @n < 1000 THEN RIGHT('000' + CAST(@n AS VARCHAR(10)), 3)
                   ELSE CAST(@n AS VARCHAR(10)) END;

        IF NOT EXISTS (SELECT 1 FROM dbo.nt_nonstaff_login WHERE login_id = @login_id)
           AND (OBJECT_ID('dbo.nt_sign_up', 'U') IS NULL
                OR NOT EXISTS (SELECT 1 FROM dbo.nt_sign_up WHERE ecno = @login_id))
            BREAK;
    END;

    INSERT INTO dbo.nt_nonstaff_login (
        login_id, full_name, designation_sno, email, phone,
        password_hash, must_reset_password, is_active, created_by
    )
    VALUES (
        @login_id, @full_name, @designation_sno, @email, @phone,
        @password_hash, 'Y', 'Y', @created_by
    );

    COMMIT TRANSACTION;

    SELECT nonstaff_login_sno, login_id, full_name, must_reset_password
    FROM dbo.nt_nonstaff_login WHERE login_id = @login_id;
END;
GO

-- ── Re-key the existing NSU##### logins ─────────────────────────────────────
SET XACT_ABORT ON;
BEGIN TRANSACTION;

CREATE TABLE #nsu_rekey_map (
    old_id VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY,
    new_id VARCHAR(30) COLLATE DATABASE_DEFAULT NOT NULL
);

;WITH src AS (
    SELECT n.login_id AS old_id,
           n.nonstaff_login_sno,
           UPPER(LEFT(d.designation_code, CHARINDEX('_', d.designation_code + '_') - 1)) AS prefix
    FROM dbo.nt_nonstaff_login n
    JOIN dbo.designation_master d ON d.designation_sno = n.designation_sno
    WHERE n.login_id LIKE 'NSU[0-9]%'
), numbered AS (
    SELECT old_id, prefix,
           ROW_NUMBER() OVER (PARTITION BY prefix ORDER BY nonstaff_login_sno) AS rn
    FROM src
    WHERE prefix <> '' AND prefix NOT LIKE '%[^A-Z0-9]%' AND prefix <> 'NSU'
), bases AS (
    -- highest number already used per prefix (0 if none)
    SELECT p.prefix,
           ISNULL(MAX(TRY_CAST(SUBSTRING(x.login_id, LEN(p.prefix) + 1, 30) AS INT)), 0) AS base
    FROM (SELECT DISTINCT prefix FROM numbered) p
    LEFT JOIN dbo.nt_nonstaff_login x
           ON x.login_id LIKE p.prefix + '[0-9]%'
          AND SUBSTRING(x.login_id, LEN(p.prefix) + 1, 30) NOT LIKE '%[^0-9]%'
    GROUP BY p.prefix
)
INSERT INTO #nsu_rekey_map (old_id, new_id)
SELECT s.old_id,
       s.prefix + CASE WHEN b.base + s.rn < 1000
                       THEN RIGHT('000' + CAST(b.base + s.rn AS VARCHAR(10)), 3)
                       ELSE CAST(b.base + s.rn AS VARCHAR(10)) END
FROM numbered s
JOIN bases b ON b.prefix = s.prefix;

IF EXISTS (SELECT 1 FROM #nsu_rekey_map m JOIN dbo.nt_nonstaff_login x ON x.login_id = m.new_id)
   OR (OBJECT_ID('dbo.nt_sign_up', 'U') IS NOT NULL
       AND EXISTS (SELECT 1 FROM #nsu_rekey_map m JOIN dbo.nt_sign_up su ON su.ecno = m.new_id))
BEGIN
    THROW 51008, N'A new login ID would collide with an existing login or staff ecno - nothing was changed.', 1;
END;

IF EXISTS (SELECT 1 FROM #nsu_rekey_map)
BEGIN
    DECLARE @short NVARCHAR(MAX) = N'', @long NVARCHAR(MAX) = N'';

    -- short text columns: whole value equals the old ID
    SELECT @short += N'UPDATE ' + QUOTENAME(s.name) + N'.' + QUOTENAME(t.name)
         + N' SET ' + QUOTENAME(c.name) + N' = '
         + CASE WHEN ty.name IN ('nvarchar', 'nchar') THEN N'@nn' ELSE N'@nv' END
         + N' WHERE ' + QUOTENAME(c.name) + N' COLLATE DATABASE_DEFAULT = '
         + CASE WHEN ty.name IN ('nvarchar', 'nchar') THEN N'@on' ELSE N'@ov' END
         + N';' + NCHAR(10)
    FROM sys.columns c
    JOIN sys.tables t  ON t.object_id = c.object_id
    JOIN sys.schemas s ON s.schema_id = t.schema_id
    JOIN sys.types ty  ON ty.user_type_id = c.user_type_id
    WHERE c.is_computed = 0
      AND ((ty.name IN ('varchar', 'char')   AND c.max_length BETWEEN 8 AND 500)
        OR (ty.name IN ('nvarchar', 'nchar') AND c.max_length BETWEEN 16 AND 1000));

    -- long text / JSON columns: the quoted token "OLD" only
    SELECT @long += N'UPDATE ' + QUOTENAME(s.name) + N'.' + QUOTENAME(t.name)
         + N' SET ' + QUOTENAME(c.name) + N' = REPLACE(' + QUOTENAME(c.name) + N', '
         + CASE WHEN ty.name = 'nvarchar' THEN N'@qon, @qnn' ELSE N'@qov, @qnv' END
         + N') WHERE ' + QUOTENAME(c.name) + N' LIKE '
         + CASE WHEN ty.name = 'nvarchar' THEN N'@lon' ELSE N'@lov' END
         + N';' + NCHAR(10)
    FROM sys.columns c
    JOIN sys.tables t  ON t.object_id = c.object_id
    JOIN sys.schemas s ON s.schema_id = t.schema_id
    JOIN sys.types ty  ON ty.user_type_id = c.user_type_id
    WHERE c.is_computed = 0
      AND ((ty.name = 'varchar'  AND (c.max_length = -1 OR c.max_length > 500))
        OR (ty.name = 'nvarchar' AND (c.max_length = -1 OR c.max_length > 1000)));

    DECLARE @o VARCHAR(30), @n VARCHAR(30);
    DECLARE @qov VARCHAR(40), @qnv VARCHAR(40), @lov VARCHAR(50),
            @qon NVARCHAR(40), @qnn NVARCHAR(40), @lon NVARCHAR(50);
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT old_id, new_id FROM #nsu_rekey_map ORDER BY old_id;
    OPEN cur;
    FETCH NEXT FROM cur INTO @o, @n;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC sp_executesql @short,
             N'@ov VARCHAR(30), @nv VARCHAR(30), @on NVARCHAR(30), @nn NVARCHAR(30)',
             @ov = @o, @nv = @n, @on = @o, @nn = @n;

        SELECT @qov = '"' + @o + '"',  @qnv = '"' + @n + '"',  @lov = '%"' + @o + '"%',
               @qon = N'"' + @o + N'"', @qnn = N'"' + @n + N'"', @lon = N'%"' + @o + N'"%';

        EXEC sp_executesql @long,
             N'@qov VARCHAR(40), @qnv VARCHAR(40), @lov VARCHAR(50), @qon NVARCHAR(40), @qnn NVARCHAR(40), @lon NVARCHAR(50)',
             @qov = @qov, @qnv = @qnv, @lov = @lov, @qon = @qon, @qnn = @qnn, @lon = @lon;

        -- the workflow label ("IA (NSU00002), then Admin ...") is current config, keep it correct
        IF OBJECT_ID('dbo.approval_workflow_master', 'U') IS NOT NULL
            EXEC sp_executesql
                 N'UPDATE dbo.approval_workflow_master SET description = REPLACE(description, @o, @n) WHERE description LIKE ''%'' + @o + ''%''',
                 N'@o NVARCHAR(30), @n NVARCHAR(30)', @o = @o, @n = @n;

        FETCH NEXT FROM cur INTO @o, @n;
    END;
    CLOSE cur;
    DEALLOCATE cur;
END;

SELECT old_id, new_id FROM #nsu_rekey_map ORDER BY new_id;   -- what was renamed

COMMIT TRANSACTION;
DROP TABLE #nsu_rekey_map;
GO

-- ============================================================
-- After running, confirm:
--   SELECT login_id, full_name, designation_sno FROM dbo.nt_nonstaff_login ORDER BY nonstaff_login_sno;
--   SELECT login_id FROM dbo.nt_user_permissions_json WHERE login_id IS NOT NULL;
-- Then create a test user from Non-Staff User Management and check the new ID.
-- ============================================================
