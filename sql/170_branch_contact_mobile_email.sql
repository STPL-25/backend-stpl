-- 170: Branch master gets a contact Mobile No. and Email, and the approved Purchase Order carries them.
--
-- Why: the Purchase Order PDF's "Billing and Delivery Address" box (nt-frontend-stpl/src/utils/generatePOApprovalPdf.ts) lists a
-- Mobile No. and Email next to the delivery address so the supplier knows who to call at the delivery location. Nothing in the
-- org masters stored a phone or e-mail (company_master / division_master / branch_master / address_master have none, and
-- staff records only hold name / department / branch), so those two lines always printed "-".
--
-- The delivery location is the BRANCH (its address_master row is what the PDF prints), so the contact belongs on branch_master:
--   * branch_master.brn_mobile VARCHAR(20)  NULL   free text like the KYC mobile field (e.g. "+91 98765 43210"); 10-15 digits is
--                                                   enforced by the API (Masters/validation/branchRules.js), not by the column
--   * branch_master.brn_email  VARCHAR(100) NULL
-- Both are optional and existing branches simply have NULL until someone fills them in on Masters > Branch Master.
--
-- Procedures (all re-runnable; CREATE OR ALTER):
--   * sp_nt_GetBranchesRecords  - also returns brn_mobile / brn_email (joined from branch_master here, NOT by altering the
--                                 ActiveBranches view: that view hard-codes the [Non_trade_Dev] database name in its text).
--   * sp_nt_CreateBranchRecords - stores them on Add / Excel import.
--   * sp_nt_UpdateBranchRecords - changes them on Edit. A key that is ABSENT from the payload is left alone; a key that is
--                                 present (even "") sets the value, so the contact can be cleared.
--   * sp_nt_ApproveSupplierQuotation - po_header gains brn_mobile / brn_email of the PO's own branch (po.brn_sno), which the PDF
--                                 reads. Nothing else in that proc changes. It is patched in place from its CURRENT definition
--                                 (anchor `vadr.branch_address,` must occur exactly once or the batch throws and changes
--                                 nothing) instead of pasting a 27 KB copy, so it cannot revert fixes made to the proc in
--                                 another environment (Dev and Non_Trade differ in places).
--
-- Not changed: the Service PO header (sp_nt_ApproveServicePoCycle / Generate...) - those PDFs keep printing "-".
-- Quoted identifier: sp_nt_CreateBranchRecords / sp_nt_UpdateBranchRecords were created with QUOTED_IDENTIFIER OFF and are
-- re-created with it ON (the runner's default). Neither uses double-quoted literals, and branch_master / address_master have no
-- filtered index, indexed view or indexed computed column that would care.

IF COL_LENGTH('dbo.branch_master', 'brn_mobile') IS NULL
    ALTER TABLE dbo.branch_master ADD brn_mobile VARCHAR(20) NULL;
GO

IF COL_LENGTH('dbo.branch_master', 'brn_email') IS NULL
    ALTER TABLE dbo.branch_master ADD brn_email VARCHAR(100) NULL;
GO

-- ── List: ActiveBranches row + the branch contact ─────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_GetBranchesRecords]
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @HierarchyJson NVARCHAR(MAX) = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
        SET @HierarchyJson = JSON_QUERY(@jsonInput, '$.hierarchy');

    BEGIN TRY
        SELECT v.*, bc.brn_mobile, bc.brn_email
        FROM ActiveBranches v
        LEFT JOIN dbo.branch_master bc ON bc.brn_sno = v.brn_sno
        WHERE (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                WHERE h.com_sno = v.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = v.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = v.brn_sno)
            )
        );
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO

-- ── Create (Add New and Excel import): brn_mobile / brn_email stored with the branch ──────────────────────────────────
-- BranchMaster (branch_master: brn_sno PK, is_active + linked address_master
-- row via add_sno). Same bulk pattern as CompanyMaster.
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_CreateBranchRecords]
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 50000, N'Invalid JSON payload provided.', 1;

    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (brn_name VARCHAR(100) '$.brn_name', com_sno INT '$.com_sno', div_sno INT '$.div_sno')
        WHERE brn_name IS NULL OR LTRIM(RTRIM(brn_name)) = '' OR com_sno IS NULL OR div_sno IS NULL
    )
        THROW 50001, N'brn_name, com_sno and div_sno are required for every row.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Rows TABLE (
            rn INT IDENTITY(1,1),
            brn_name VARCHAR(100), brn_prefix VARCHAR(10), com_sno INT, div_sno INT,
            brn_mobile VARCHAR(20), brn_email VARCHAR(100),
            add_door_no VARCHAR(50), add_street VARCHAR(100), add_city VARCHAR(50), add_state VARCHAR(50),
            add_state_code VARCHAR(10), add_pin_code VARCHAR(10),
            add_pan VARCHAR(10), is_gst_applicable VARCHAR(1), add_gst VARCHAR(15), add_tan VARCHAR(10), add_cin VARCHAR(21),
            add_sno INT NULL, brn_sno_out INT NULL
        );

        INSERT INTO @Rows (brn_name, brn_prefix, com_sno, div_sno, brn_mobile, brn_email,
                            add_door_no, add_street, add_city, add_state, add_state_code, add_pin_code,
                            add_pan, is_gst_applicable, add_gst, add_tan, add_cin)
        SELECT brn_name, brn_prefix, com_sno, div_sno, NULLIF(LTRIM(RTRIM(brn_mobile)), ''), NULLIF(LTRIM(RTRIM(brn_email)), ''),
               add_door_no, add_street, add_city, add_state, add_state_code, add_pin_code,
               add_pan, is_gst_applicable, add_gst, add_tan, add_cin
        FROM OPENJSON(@json)
        WITH (
            brn_name          VARCHAR(100) '$.brn_name',
            brn_prefix        VARCHAR(10)  '$.brn_prefix',
            com_sno           INT          '$.com_sno',
            div_sno           INT          '$.div_sno',
            brn_mobile        VARCHAR(20)  '$.brn_mobile',
            brn_email         VARCHAR(100) '$.brn_email',
            add_door_no       VARCHAR(50)  '$.add_door_no',
            add_street        VARCHAR(100) '$.add_street',
            add_city          VARCHAR(50)  '$.add_city',
            add_state         VARCHAR(50)  '$.add_state',
            add_state_code    VARCHAR(10)  '$.add_state_code',
            add_pin_code      VARCHAR(10)  '$.add_pin_code',
            add_pan           VARCHAR(10)  '$.add_pan',
            is_gst_applicable VARCHAR(1)   '$.is_gst_applicable',
            add_gst           VARCHAR(15)  '$.add_gst',
            add_tan           VARCHAR(10)  '$.add_tan',
            add_cin           VARCHAR(21)  '$.add_cin'
        );

        DECLARE @rn INT, @maxRn INT = (SELECT MAX(rn) FROM @Rows);
        SET @rn = 1;
        WHILE @rn <= @maxRn
        BEGIN
            DECLARE @addSno INT, @brnSno INT;

            INSERT INTO dbo.address_master (
                add_door_no, add_street, add_city, add_state, add_state_code, add_pin_code,
                add_pan, is_gst_applicable, add_gst, add_tan, add_cin
            )
            SELECT add_door_no, add_street, add_city, add_state, add_state_code, add_pin_code,
                   add_pan, is_gst_applicable, add_gst, add_tan, add_cin
            FROM @Rows WHERE rn = @rn;
            SET @addSno = SCOPE_IDENTITY();

            INSERT INTO dbo.branch_master (brn_name, brn_prefix, com_sno, div_sno, add_sno, is_active, created_date, brn_mobile, brn_email)
            SELECT brn_name, brn_prefix, com_sno, div_sno, @addSno, 'Y', GETDATE(), brn_mobile, brn_email
            FROM @Rows WHERE rn = @rn;
            SET @brnSno = SCOPE_IDENTITY();

            UPDATE @Rows SET add_sno = @addSno, brn_sno_out = @brnSno WHERE rn = @rn;
            SET @rn += 1;
        END

        COMMIT TRANSACTION;

        SELECT t.* FROM dbo.branch_master t JOIN @Rows r ON r.brn_sno_out = t.brn_sno ORDER BY r.rn;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

-- ── Edit: brn_mobile / brn_email changed only when the key is in the payload ──────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateBranchRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.branch_master WHERE brn_sno = @id)
    BEGIN
        RAISERROR('Branch not found.', 16, 1);
        RETURN;
    END

    DECLARE @addSno INT = (SELECT add_sno FROM dbo.branch_master WHERE brn_sno = @id);
    -- Present-in-payload flags: a blank value means "clear it", a missing key means "leave it".
    DECLARE @setMobile BIT = CASE WHEN EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'brn_mobile') THEN 1 ELSE 0 END;
    DECLARE @setEmail  BIT = CASE WHEN EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'brn_email')  THEN 1 ELSE 0 END;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.branch_master
        SET com_sno    = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT), com_sno),
            div_sno    = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT), div_sno),
            brn_name   = ISNULL(JSON_VALUE(@jsonInput, '$.brn_name'), brn_name),
            brn_prefix = ISNULL(JSON_VALUE(@jsonInput, '$.brn_prefix'), brn_prefix),
            brn_mobile = CASE WHEN @setMobile = 1 THEN NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.brn_mobile'))), '') ELSE brn_mobile END,
            brn_email  = CASE WHEN @setEmail  = 1 THEN NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.brn_email'))), '')  ELSE brn_email  END
        WHERE brn_sno = @id;

        IF @addSno IS NOT NULL
        BEGIN
            UPDATE dbo.address_master
            SET add_door_no    = ISNULL(JSON_VALUE(@jsonInput, '$.add_door_no'), add_door_no),
                add_street     = ISNULL(JSON_VALUE(@jsonInput, '$.add_street'), add_street),
                add_city       = ISNULL(JSON_VALUE(@jsonInput, '$.add_city'), add_city),
                add_state      = ISNULL(JSON_VALUE(@jsonInput, '$.add_state'), add_state),
                add_state_code = ISNULL(JSON_VALUE(@jsonInput, '$.add_state_code'), add_state_code),
                add_pin_code   = ISNULL(JSON_VALUE(@jsonInput, '$.add_pin_code'), add_pin_code)
            WHERE add_sno = @addSno;
        END

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT b.*, a.add_door_no, a.add_street, a.add_city, a.add_state, a.add_state_code, a.add_pin_code
    FROM dbo.branch_master b
    LEFT JOIN dbo.address_master a ON a.add_sno = b.add_sno
    WHERE b.brn_sno = @id;
END
GO

-- ── PO header of the final quotation approval: add the PO branch's contact ───────────────────────────────────────────
DECLARE @def NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.sp_nt_ApproveSupplierQuotation'));
IF @def IS NULL
    THROW 50170, N'dbo.sp_nt_ApproveSupplierQuotation does not exist - nothing to patch.', 1;

IF @def LIKE N'%AS brn_mobile%'
    PRINT N'sp_nt_ApproveSupplierQuotation already returns brn_mobile / brn_email - left as it is.';
ELSE
BEGIN
    DECLARE @anchor NVARCHAR(40) = N'vadr.branch_address,';
    IF (LEN(@def) - LEN(REPLACE(@def, @anchor, N''))) / LEN(@anchor) <> 1
        THROW 50171, N'sp_nt_ApproveSupplierQuotation: expected exactly one "vadr.branch_address," in po_header - patch not applied.', 1;

    -- The header line "CREATE ... PROCEDURE" is the first code line that starts with CREATE (comment lines start with --).
    DECLARE @hdr INT = CASE WHEN @def LIKE N'CREATE%' THEN 1 ELSE CHARINDEX(CHAR(10) + N'CREATE', @def) + 1 END;
    IF @hdr < 1 OR UPPER(SUBSTRING(@def, @hdr, 6)) <> N'CREATE'
        THROW 50172, N'sp_nt_ApproveSupplierQuotation: could not find its CREATE line - patch not applied.', 1;

    SET @def = STUFF(@def, @hdr, 6, N'CREATE OR ALTER');
    SET @def = REPLACE(@def, @anchor,
        @anchor
        + CHAR(13) + CHAR(10) + N'                (SELECT bm.brn_mobile FROM dbo.branch_master bm WHERE bm.brn_sno = po.brn_sno) AS brn_mobile,'
        + CHAR(13) + CHAR(10) + N'                (SELECT bm.brn_email  FROM dbo.branch_master bm WHERE bm.brn_sno = po.brn_sno) AS brn_email,');

    EXEC sys.sp_executesql @def;
    PRINT N'sp_nt_ApproveSupplierQuotation: po_header now carries brn_mobile / brn_email.';
END
GO
