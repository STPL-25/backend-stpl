-- 212_po_confirmation_and_split_groups.sql  (re-runnable)
-- The Purchase page's Step 1 (billing org, required date, lines) was kept only in the browser and its two read procedures
-- never existed. One row per PR, or per part of a split PR ("PR26270026/1").
-- Rollback: sql/backups/212_po_confirmation_and_split_groups_ROLLBACK.sql
-- Apply: cd backend-stpl && node sql/run_sql.mjs sql/212_po_confirmation_and_split_groups.sql
IF OBJECT_ID('dbo.nt_po_confirmation', 'U') IS NULL
    CREATE TABLE dbo.nt_po_confirmation (
        po_confirmation_sno INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_nt_po_confirmation PRIMARY KEY,
        pr_basic_sno     INT           NOT NULL,
        pr_no            VARCHAR(40)   NOT NULL,
        required_date    DATE          NULL,
        billing_com_sno  INT           NULL,
        billing_div_sno  INT           NULL,
        billing_brn_sno  INT           NULL,
        billing_dept_sno INT           NULL,
        items_json       NVARCHAR(MAX) NOT NULL,
        confirmed_by     VARCHAR(50)   NULL,
        confirmed_date   DATETIME      NOT NULL CONSTRAINT DF_nt_po_confirmation_date DEFAULT GETDATE(),
        CONSTRAINT UQ_nt_po_confirmation UNIQUE (pr_basic_sno, pr_no)
    );
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_SavePOConfirmation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @pr INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.pr_basic_sno') AS INT), @pr_no VARCHAR(40);
    SELECT @pr_no = ISNULL(NULLIF(JSON_VALUE(@jsonInput, '$.pr_no'), ''), pr_no) FROM dbo.pr_basic_info WHERE pr_basic_sno = @pr;
    IF @pr_no IS NULL THROW 59421, N'That PR does not exist.', 1;
    IF ISNULL(ISJSON(JSON_QUERY(@jsonInput, '$.items')), 0) = 0 THROW 59422, N'The PR lines are missing.', 1;

    BEGIN TRANSACTION;
    UPDATE dbo.nt_po_confirmation WITH (UPDLOCK, HOLDLOCK)
    SET required_date    = TRY_CAST(LEFT(JSON_VALUE(@jsonInput, '$.required_date'), 10) AS DATE),
        billing_com_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.billing_com_sno') AS INT),
        billing_div_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.billing_div_sno') AS INT),
        billing_brn_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.billing_brn_sno') AS INT),
        billing_dept_sno = TRY_CAST(JSON_VALUE(@jsonInput, '$.billing_dept_sno') AS INT),
        items_json       = JSON_QUERY(@jsonInput, '$.items'),
        confirmed_by     = JSON_VALUE(@jsonInput, '$.confirmed_by'),
        confirmed_date   = GETDATE()
    WHERE pr_basic_sno = @pr AND pr_no = @pr_no;
    IF @@ROWCOUNT = 0
        INSERT INTO dbo.nt_po_confirmation (pr_basic_sno, pr_no, required_date, billing_com_sno, billing_div_sno,
                                            billing_brn_sno, billing_dept_sno, items_json, confirmed_by)
        VALUES (@pr, @pr_no, TRY_CAST(LEFT(JSON_VALUE(@jsonInput, '$.required_date'), 10) AS DATE),
                TRY_CAST(JSON_VALUE(@jsonInput, '$.billing_com_sno') AS INT), TRY_CAST(JSON_VALUE(@jsonInput, '$.billing_div_sno') AS INT),
                TRY_CAST(JSON_VALUE(@jsonInput, '$.billing_brn_sno') AS INT), TRY_CAST(JSON_VALUE(@jsonInput, '$.billing_dept_sno') AS INT),
                JSON_QUERY(@jsonInput, '$.items'), JSON_VALUE(@jsonInput, '$.confirmed_by'));
    COMMIT TRANSACTION;
    SELECT @pr AS pr_basic_sno, @pr_no AS pr_no;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPOConfirmation
    @pr_basic_sno INT,
    @pr_no        VARCHAR(40) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT c.pr_basic_sno, c.pr_no, CONVERT(VARCHAR(10), c.required_date, 23) AS required_date,
           c.billing_com_sno, c.billing_div_sno, c.billing_brn_sno, c.billing_dept_sno,
           c.items_json AS confirmation_items, c.confirmed_by, c.confirmed_date
    FROM dbo.nt_po_confirmation c
    JOIN dbo.pr_basic_info p ON p.pr_basic_sno = c.pr_basic_sno
    WHERE c.pr_basic_sno = @pr_basic_sno AND c.pr_no = ISNULL(NULLIF(@pr_no, ''), p.pr_no);
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSplitGroups
    @pr_basic_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT d.[group] AS group_no, COUNT(*) AS item_count
    FROM dbo.pr_item_details d
    WHERE d.pr_basic_sno = @pr_basic_sno AND d.is_active = 'Y' AND d.[group] IS NOT NULL
    GROUP BY d.[group]
    ORDER BY d.[group];
END;
GO
