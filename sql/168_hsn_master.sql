-- ============================================================================
-- 168_hsn_master.sql   (Non_trade_Dev; re-runnable)
--
-- HSN master (hsn_master) + HSN search on the Product master.
--
--   * hsn_master holds the goods HSN codes with their GST rate. It is loaded from
--     "HSN Code List with GST Rates" (gstextract.com, generated 2026-07-28, CBIC Notification 9/2025-Central Tax (Rate),
--     GST 2.0): 21,696 rows = 98 chapters (2 digits), 1,256 headings (4), 26 five-digit sub-groups, 5,773 sub-headings (6)
--     and 14,543 tariff items (8). The rows are NOT in this file - run   node sql/seed_hsn_master.mjs   after it
--     (data: sql/data/hsn_master_gstextract_2026-07-28.json). The seed only inserts codes that are missing, so it can be
--     re-run and never overwrites an edit.
--   * Cleaning applied to the PDF rows (the PDF's own text is otherwise kept as printed): 5 rows whose code had lost its
--     leading zero (30559, 3074330, 40210, 5119110, 90121) and 2 rows repeated with a "~" hierarchy description (230700,
--     251400) were dropped as duplicates of the proper row; 26 five-digit codes that had lost their zero (e.g. 3022 ->
--     03022) got it back; "~" in a description became " - " and the "_x000D_" line-break artefact was removed.
--     The PDF itself says the rates are inherited ("rate_basis") for most rows and are not validated against the tariff -
--     check a high-value code with your consultant. 79 alcohol rows are "Outside GST" (gst_rate NULL, rate_basis
--     'State excise'); chapters carry no rate.
--   * gst_rate: 0 = exempt / nil. rate_basis is the PDF's "Rate basis" column; a rate edited on the master screen is
--     re-labelled 'Manual'.
--   * Product master: product_master.prod_hsn_code (VARCHAR(50), unchanged) keeps storing the CODE, so GRN, inventory and
--     every other procedure that reads it keep working. What changes is how it is entered:
--       - the Product form searches this master by description or code (sp_nt_SearchHsnOptions, via
--         POST /api/common_master/searchHsnOptions) and the user picks the row;
--       - sp_nt_CreateProductRecord rejects an HSN code that is not an active code of the master (4+ digits; chapters are
--         not selectable); sp_nt_UpdateProductRecord does the same, but only when the code is CHANGED, so a product whose
--         existing free-text HSN is not in the master can still be edited;
--       - sp_nt_GetProductRecords (and the create / update results) now return hsn_code (it used to return only
--         prod_hsn_code, so the product list and edit form never showed the HSN), hsn_description, hsn_gst_rate, hsn_label.
--   * New screen row masters.HsnMaster (group "Individual Masters") + backfill for everyone who already holds "Masters",
--     same as sql/151.
--
-- sp_nt_CreateProductRecord / sp_nt_UpdateProductRecord / sp_nt_GetProductRecords below are the live definitions
-- (OBJECT_DEFINITION, 2026-11-26) with only the marked "CHANGED" parts edited.
-- ============================================================================

IF OBJECT_ID('dbo.hsn_master', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.hsn_master (
        hsn_sno         INT IDENTITY(1,1) NOT NULL,
        hsn_code        VARCHAR(8)    NOT NULL,
        hsn_description NVARCHAR(500) NOT NULL,
        gst_rate        DECIMAL(5,2)  NULL,
        rate_basis      VARCHAR(20)   NULL,
        -- digits in the code: 2 = chapter, 4 = heading, 6 = sub-heading, 8 = tariff item
        hsn_level       AS CONVERT(TINYINT, LEN(hsn_code)) PERSISTED,
        -- "5206 - COTTON YARN  [5%]": what the pickers show
        hsn_label       AS (hsn_code + N' - ' + hsn_description
                            + CASE WHEN gst_rate IS NOT NULL
                                   THEN CASE WHEN gst_rate = 0 THEN N'  [Exempt]'
                                             ELSE N'  [' + CONVERT(NVARCHAR(10), CONVERT(FLOAT, gst_rate)) + N'%]' END
                                   WHEN rate_basis = 'State excise' THEN N'  [Outside GST]'
                                   ELSE N'' END),
        source          VARCHAR(10)   NOT NULL CONSTRAINT DF_hsn_master_source DEFAULT 'MANUAL',
        is_active       CHAR(1)       NOT NULL CONSTRAINT DF_hsn_master_is_active DEFAULT 'Y',
        created_by      VARCHAR(20)   NULL,
        created_at      DATETIME      NOT NULL CONSTRAINT DF_hsn_master_created_at DEFAULT GETDATE(),
        modified_by     VARCHAR(20)   NULL,
        modified_at     DATETIME      NULL,
        CONSTRAINT PK_hsn_master PRIMARY KEY (hsn_sno),
        CONSTRAINT UQ_hsn_master_code UNIQUE (hsn_code),
        CONSTRAINT CK_hsn_master_code CHECK (hsn_code NOT LIKE '%[^0-9]%' AND LEN(hsn_code) BETWEEN 2 AND 8),
        CONSTRAINT CK_hsn_master_rate CHECK (gst_rate IS NULL OR (gst_rate >= 0 AND gst_rate <= 100)),
        CONSTRAINT CK_hsn_master_is_active CHECK (is_active IN ('Y', 'N'))
    );
END;
GO

-- ── Master procedures ───────────────────────────────────────────────────────
-- The list (every active row, ~21.7 thousand after the seed) is what the generic Masters table shows; the Product form
-- never loads it - it searches with sp_nt_SearchHsnOptions.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetHsnRecords
AS
BEGIN
    SET NOCOUNT ON;
    SELECT h.hsn_sno, h.hsn_code, h.hsn_description, h.gst_rate, h.rate_basis, h.hsn_level
    FROM dbo.hsn_master h
    WHERE h.is_active = 'Y'
    ORDER BY h.hsn_code;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateHsnRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 50000, N'Invalid JSON payload provided.', 1;

    -- Single Add posts one object, Excel import posts an array: treat both as rows.
    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    DECLARE @rows TABLE (
        hsn_code        NVARCHAR(50)  NULL,
        hsn_description NVARCHAR(MAX) NULL,
        gst_rate_text   NVARCHAR(50)  NULL,
        gst_rate        DECIMAL(5,2)  NULL,
        created_by      VARCHAR(20)   NULL
    );
    INSERT INTO @rows (hsn_code, hsn_description, gst_rate_text, created_by)
    SELECT NULLIF(LTRIM(RTRIM(hsn_code)), N''), NULLIF(LTRIM(RTRIM(hsn_description)), N''),
           NULLIF(LTRIM(RTRIM(gst_rate)), N''), created_by
    FROM OPENJSON(@json)
    WITH (
        hsn_code        NVARCHAR(50)  '$.hsn_code',
        hsn_description NVARCHAR(MAX) '$.hsn_description',
        gst_rate        NVARCHAR(50)  '$.gst_rate',
        created_by      VARCHAR(20)   '$.created_by'
    );
    UPDATE @rows SET gst_rate = TRY_CAST(gst_rate_text AS DECIMAL(5,2));

    IF NOT EXISTS (SELECT 1 FROM @rows)
        THROW 59201, N'At least one HSN code is required.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE hsn_code IS NULL OR hsn_description IS NULL)
        THROW 59201, N'hsn_code and hsn_description are required for every row.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE hsn_code LIKE '%[^0-9]%' OR LEN(hsn_code) NOT BETWEEN 2 AND 8)
        THROW 59202, N'An HSN code is 2 to 8 digits (numbers only).', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE LEN(hsn_description) > 500)
        THROW 59202, N'An HSN description can be at most 500 characters.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE gst_rate_text IS NOT NULL AND (gst_rate IS NULL OR gst_rate < 0 OR gst_rate > 100))
        THROW 59203, N'GST rate must be a number from 0 to 100 (0 = exempt).', 1;
    IF EXISTS (SELECT 1 FROM @rows GROUP BY hsn_code HAVING COUNT(*) > 1)
        THROW 59204, N'The same HSN code appears more than once in this request.', 1;

    DECLARE @dup NVARCHAR(20) = (
        SELECT TOP (1) r.hsn_code FROM @rows r
        JOIN dbo.hsn_master m ON m.hsn_code = r.hsn_code AND m.is_active = 'Y'
    );
    IF @dup IS NOT NULL
    BEGIN
        DECLARE @dupMsg NVARCHAR(200) = CONCAT(N'HSN code ', @dup, N' already exists.');
        THROW 59205, @dupMsg, 1;
    END

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Touched TABLE (hsn_sno INT);

        -- A code that was deleted earlier is brought back (soft delete keeps the row) with the new text and rate.
        UPDATE m
        SET is_active       = 'Y',
            hsn_description = r.hsn_description,
            gst_rate        = r.gst_rate,
            rate_basis      = 'Manual',
            modified_by     = r.created_by,
            modified_at     = GETDATE()
        OUTPUT INSERTED.hsn_sno INTO @Touched
        FROM dbo.hsn_master m
        JOIN @rows r ON r.hsn_code = m.hsn_code
        WHERE m.is_active = 'N';

        INSERT INTO dbo.hsn_master (hsn_code, hsn_description, gst_rate, rate_basis, source, is_active, created_by)
        OUTPUT INSERTED.hsn_sno INTO @Touched
        SELECT r.hsn_code, r.hsn_description, r.gst_rate, 'Manual', 'MANUAL', 'Y', r.created_by
        FROM @rows r
        WHERE NOT EXISTS (SELECT 1 FROM dbo.hsn_master m WHERE m.hsn_code = r.hsn_code);

        COMMIT TRANSACTION;

        SELECT h.hsn_sno, h.hsn_code, h.hsn_description, h.gst_rate, h.rate_basis, h.hsn_level
        FROM dbo.hsn_master h
        JOIN @Touched t ON t.hsn_sno = h.hsn_sno
        ORDER BY h.hsn_code;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateHsnRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 50000, N'Invalid JSON payload provided.', 1;

    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.hsn_sno') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.hsn_master WHERE hsn_sno = @id AND is_active = 'Y')
        THROW 59206, N'HSN code not found.', 1;

    DECLARE @oldCode VARCHAR(8), @oldRate DECIMAL(5,2);
    SELECT @oldCode = hsn_code, @oldRate = gst_rate FROM dbo.hsn_master WHERE hsn_sno = @id;

    DECLARE @newCode NVARCHAR(50) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.hsn_code'))), N'');
    DECLARE @newDesc NVARCHAR(MAX) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.hsn_description'))), N'');
    -- A key that is present (even blank) sets the rate, so it can be cleared; an absent key leaves it alone.
    DECLARE @setRate BIT = CASE WHEN EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'gst_rate') THEN 1 ELSE 0 END;
    DECLARE @rateText NVARCHAR(50) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.gst_rate'))), N'');
    DECLARE @newRate DECIMAL(5,2) = TRY_CAST(@rateText AS DECIMAL(5,2));

    IF @newDesc IS NOT NULL AND LEN(@newDesc) > 500
        THROW 59202, N'An HSN description can be at most 500 characters.', 1;
    IF @setRate = 1 AND @rateText IS NOT NULL AND (@newRate IS NULL OR @newRate < 0 OR @newRate > 100)
        THROW 59203, N'GST rate must be a number from 0 to 100 (0 = exempt).', 1;

    IF @newCode IS NOT NULL AND @newCode <> @oldCode
    BEGIN
        IF @newCode LIKE '%[^0-9]%' OR LEN(@newCode) NOT BETWEEN 2 AND 8
            THROW 59202, N'An HSN code is 2 to 8 digits (numbers only).', 1;
        IF EXISTS (SELECT 1 FROM dbo.hsn_master WHERE hsn_code = @newCode AND hsn_sno <> @id)
            THROW 59205, N'Another HSN entry already uses this code.', 1;
        -- Products store the code itself, so renaming a code that products use would leave them pointing at nothing.
        DECLARE @inUse INT = (SELECT COUNT(*) FROM dbo.product_master WHERE prod_hsn_code = @oldCode AND prod_active = 'Y');
        IF @inUse > 0
        BEGIN
            DECLARE @inUseMsg NVARCHAR(250) = CONCAT(N'HSN code ', @oldCode, N' is used by ', @inUse,
                CASE WHEN @inUse = 1 THEN N' product' ELSE N' products' END,
                N', so its code cannot be changed. You can edit its description or GST rate.');
            THROW 59207, @inUseMsg, 1;
        END
    END
    ELSE
        SET @newCode = NULL;   -- unchanged

    UPDATE dbo.hsn_master
    SET hsn_code        = ISNULL(@newCode, hsn_code),
        hsn_description = ISNULL(@newDesc, hsn_description),
        gst_rate        = CASE WHEN @setRate = 1 THEN @newRate ELSE gst_rate END,
        -- a rate that no longer matches the PDF is no longer "Notified" / "From heading" ...
        rate_basis      = CASE WHEN @setRate = 1 AND ISNULL(@newRate, -1) <> ISNULL(@oldRate, -1) THEN 'Manual' ELSE rate_basis END,
        modified_by     = JSON_VALUE(@jsonInput, '$.modified_by'),
        modified_at     = GETDATE()
    WHERE hsn_sno = @id;

    SELECT h.hsn_sno, h.hsn_code, h.hsn_description, h.gst_rate, h.rate_basis, h.hsn_level
    FROM dbo.hsn_master h
    WHERE h.hsn_sno = @id;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_DeleteHsnRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.hsn_master WHERE hsn_sno = @id AND is_active = 'Y')
        THROW 59206, N'HSN code not found.', 1;

    DECLARE @code VARCHAR(8) = (SELECT hsn_code FROM dbo.hsn_master WHERE hsn_sno = @id);
    DECLARE @used INT = (SELECT COUNT(*) FROM dbo.product_master WHERE prod_hsn_code = @code AND prod_active = 'Y');
    IF @used > 0
    BEGIN
        DECLARE @usedMsg NVARCHAR(250) = CONCAT(N'HSN code ', @code, N' is still used by ', @used,
            CASE WHEN @used = 1 THEN N' active product' ELSE N' active products' END,
            N'. Change ', CASE WHEN @used = 1 THEN N'its' ELSE N'their' END, N' HSN code first.');
        THROW 59208, @usedMsg, 1;
    END

    UPDATE dbo.hsn_master SET is_active = 'N', modified_at = GETDATE() WHERE hsn_sno = @id;
    SELECT @id AS hsn_sno, 'N' AS is_active, 'SUCCESS' AS status;
END
GO

-- ── Search (Product form's HSN picker) ──────────────────────────────────────
-- @jsonInput: { "q": "electric motor", "limit": 50 }.  Every word of q must be in the description, or be the START of the code
-- ("8501" finds 8501xxxx). Chapters (2 digits) are not offered - they are not a code anyone can put on an invoice.
-- Order: exact code, code starts with q, description starts with q, every word starts a word of the description, anything else;
-- then by code. One row per match (at most @limit, 1..100, default 50); total_count is the number of matches before the limit.
CREATE OR ALTER PROCEDURE dbo.sp_nt_SearchHsnOptions
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @q NVARCHAR(100) = LTRIM(RTRIM(LEFT(ISNULL(CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_VALUE(@jsonInput, '$.q') END, N''), 100)));
    DECLARE @limit INT = ISNULL(TRY_CAST(CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_VALUE(@jsonInput, '$.limit') END AS INT), 50);
    IF @limit < 1 SET @limit = 50;
    IF @limit > 100 SET @limit = 100;

    -- LIKE-safe copy of the whole text and of each word
    DECLARE @qLike NVARCHAR(200) = REPLACE(REPLACE(REPLACE(@q, N'[', N'[[]'), N'%', N'[%]'), N'_', N'[_]');
    DECLARE @tokens TABLE (t NVARCHAR(100) NOT NULL);
    INSERT INTO @tokens (t)
    SELECT REPLACE(REPLACE(REPLACE(value, N'[', N'[[]'), N'%', N'[%]'), N'_', N'[_]')
    FROM STRING_SPLIT(@q, N' ')
    WHERE value <> N'';

    ;WITH m AS (
        SELECT h.hsn_code, h.hsn_description, h.gst_rate, h.rate_basis, h.hsn_level, h.hsn_label,
               CASE WHEN @q = N'' THEN 4
                    WHEN h.hsn_code = @q THEN 0
                    WHEN h.hsn_code LIKE @qLike + N'%' THEN 1
                    WHEN h.hsn_description LIKE @qLike + N'%' THEN 2
                    WHEN NOT EXISTS (SELECT 1 FROM @tokens k
                                     WHERE h.hsn_description NOT LIKE k.t + N'%' AND h.hsn_description NOT LIKE N'% ' + k.t + N'%') THEN 3
                    ELSE 4 END AS rnk
        FROM dbo.hsn_master h
        WHERE h.is_active = 'Y'
          AND h.hsn_level >= 4
          AND NOT EXISTS (SELECT 1 FROM @tokens k
                          WHERE h.hsn_description NOT LIKE N'%' + k.t + N'%' AND h.hsn_code NOT LIKE k.t + N'%')
    )
    SELECT TOP (@limit) hsn_code, hsn_description, gst_rate, rate_basis, hsn_level, hsn_label,
           COUNT(*) OVER () AS total_count
    FROM m
    ORDER BY rnk, hsn_code;
END
GO

-- ── Product procedures: the HSN comes from the HSN master ───────────────────
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_GetProductRecords]
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- NOTE: must NOT use a bare `SELECT *` here — uom_master is joined
        -- twice (um for the purchase UOM, cuom for the conversion unit), and
        -- node-mssql silently collapses same-named duplicate columns
        -- (uom_name, uom_code, uom_class, ...) into arrays rather than erroring,
        -- which would corrupt every existing consumer expecting a plain string.
        -- pm.*/cm.*/scm.*/um.* reproduces exactly what the old bare `SELECT *`
        -- returned (same 4 tables, no cuom.* mixed in); only the aliased
        -- columns below are new.
        SELECT pm.*, cm.*, scm.*, um.*,
               cuom.uom_name AS con_uom_name,
               cuom.uom_code AS con_uom_code,
               ah.head_name  AS account_head_name,
               ah.head_path  AS account_head_path,
               -- CHANGED: the HSN. The column is prod_hsn_code, but the product form and list use the field hsn_code, which this
               -- procedure never returned (so the HSN was never shown). hsn_label is what the HSN picker shows for the saved code.
               pm.prod_hsn_code AS hsn_code,
               hm.hsn_description,
               hm.gst_rate   AS hsn_gst_rate,
               CASE WHEN hm.hsn_sno IS NOT NULL THEN hm.hsn_label ELSE NULLIF(pm.prod_hsn_code, '') END AS hsn_label
        FROM product_master pm
        INNER JOIN category_master cm ON pm.cat_sno = cm.cat_sno
        INNER JOIN subcategory_master scm ON scm.subcat_sno = pm.subcat_sno
        INNER JOIN uom_master um ON um.uom_sno = pm.uom_sno
        LEFT JOIN uom_master cuom ON cuom.uom_sno = pm.prod_uom_con_uom_sno
        LEFT JOIN acct_account_head ah ON ah.head_sno = pm.account_head_sno
        LEFT JOIN hsn_master hm ON hm.hsn_code = pm.prod_hsn_code AND hm.is_active = 'Y'
        WHERE prod_active = 'Y'
        ORDER BY prod_sno;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO

-- ── sp_nt_CreateProductRecord ──
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_CreateProductRecord]
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    -- ───────────────────────────────────────────
    -- 1. Basic Input Validation
    -- ───────────────────────────────────────────
    IF @jsonInput IS NULL OR LTRIM(RTRIM(@jsonInput)) = ''
    BEGIN
        SELECT 'Failed' AS Status, 'JSON input is required' AS ErrorMessage;
        RETURN;
    END

    IF ISJSON(@jsonInput) = 0
    BEGIN
        SELECT 'Failed' AS Status, 'Invalid JSON format' AS ErrorMessage;
        RETURN;
    END

    -- ───────────────────────────────────────────
    -- 2. Normalize: wrap single object into array
    --    Handles both {} and [{}] inputs transparently
    -- ───────────────────────────────────────────
    DECLARE @normalizedJson NVARCHAR(MAX);

    SET @normalizedJson = CASE
        WHEN LEFT(LTRIM(@jsonInput), 1) = '{'
        THEN '[' + @jsonInput + ']'   -- single object → wrap as array
        ELSE @jsonInput               -- already an array
    END;

    -- Re-validate after normalization
    IF ISJSON(@normalizedJson) = 0
    BEGIN
        SELECT 'Failed' AS Status, 'Invalid JSON structure after normalization' AS ErrorMessage;
        RETURN;
    END

    BEGIN TRY

        -- ───────────────────────────────────────────
        -- 3. Parse JSON Array into Temp Table ONCE
        --    WITH clause = single parse pass (faster)
        --    ROW_NUMBER() used instead of [key]
        --    ([key] not available when WITH clause is used)
        -- ───────────────────────────────────────────
        CREATE TABLE #parsed_input (
            row_index            INT,
            company_sno          INT,
            division_sno         INT,
            branch_sno           INT,
            dept_sno             INT,
            cat_sno              INT,
            subcat_sno           INT,
            prod_name            VARCHAR(255),
            prod_description     VARCHAR(MAX),
            prod_notes           VARCHAR(MAX),
            hsn_code             VARCHAR(50),
            uom_sno              INT,
            tax_sno              INT,
            prod_uom_con_factor  DECIMAL(18,6),
            prod_uom_con_uom_sno INT,
            account_head_sno     INT,
            created_by           VARCHAR(50)
        );

        INSERT INTO #parsed_input
        SELECT
            ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1  AS row_index,
            company_sno,
            division_sno,
            branch_sno,
            dept_sno,
            cat_sno,
            subcat_sno,
            LTRIM(RTRIM(prod_name))                         AS prod_name,
            LTRIM(RTRIM(ISNULL(prod_description, '')))      AS prod_description,
            LTRIM(RTRIM(ISNULL(prod_notes, '')))            AS prod_notes,
            LTRIM(RTRIM(ISNULL(hsn_code, '')))              AS hsn_code,
            uom_sno,
            tax_sno,
            prod_uom_con_factor,
            prod_uom_con_uom_sno,
            account_head_sno,
            created_by
        FROM OPENJSON(@normalizedJson)
        WITH (
            company_sno          INT             '$.company_sno',
            division_sno         INT             '$.division_sno',
            branch_sno           INT             '$.branch_sno',
            dept_sno             INT             '$.dept_sno',
            cat_sno              INT             '$.cat_sno',
            subcat_sno           INT             '$.subcat_sno',
            prod_name            VARCHAR(255)    '$.prod_name',
            prod_description     VARCHAR(MAX)    '$.prod_description',
            prod_notes           VARCHAR(MAX)    '$.prod_notes',
            hsn_code             VARCHAR(50)     '$.hsn_code',
            uom_sno              INT             '$.uom_sno',
            tax_sno              INT             '$.tax_sno',
            prod_uom_con_factor  DECIMAL(18,6)   '$.prod_uom_con_factor',
            prod_uom_con_uom_sno INT             '$.prod_uom_con_uom_sno',
            account_head_sno     INT             '$.account_head_sno',
            created_by           VARCHAR(50)     '$.created_by'
        );

        -- ───────────────────────────────────────────
        -- 4. Row-Level Validation
        --    Collects ALL failures across ALL rows before aborting
        -- ───────────────────────────────────────────
        CREATE TABLE #validation_errors (
            row_index    INT,
            ErrorMessage VARCHAR(500)
        );

        INSERT INTO #validation_errors (row_index, ErrorMessage)
        SELECT row_index, 'cat_sno is required'
            FROM #parsed_input WHERE cat_sno IS NULL
        UNION ALL
        SELECT row_index, 'prod_name is required'
            FROM #parsed_input WHERE prod_name IS NULL OR prod_name = ''
        UNION ALL
        SELECT row_index, 'uom_sno is required'
            FROM #parsed_input WHERE uom_sno IS NULL;

        IF EXISTS (SELECT 1 FROM #validation_errors)
        BEGIN
            SELECT
                'Failed'   AS Status,
                row_index  AS RowIndex,
                ErrorMessage
            FROM #validation_errors
            ORDER BY row_index;

            DROP TABLE #parsed_input;
            DROP TABLE #validation_errors;
            RETURN;
        END

        DROP TABLE #validation_errors;

        -- ───────────────────────────────────────────
        -- 5. Validate All Categories Exist (set-based)
        -- ───────────────────────────────────────────
        IF EXISTS (
            SELECT 1
            FROM (SELECT DISTINCT cat_sno FROM #parsed_input) pi
            LEFT JOIN category_master cm ON cm.cat_sno = pi.cat_sno
            WHERE cm.cat_sno IS NULL
        )
        BEGIN
            SELECT
                'Failed'             AS Status,
                pi.cat_sno           AS InvalidCatSno,
                'Category not found' AS ErrorMessage
            FROM (SELECT DISTINCT cat_sno FROM #parsed_input) pi
            LEFT JOIN category_master cm ON cm.cat_sno = pi.cat_sno
            WHERE cm.cat_sno IS NULL;

            DROP TABLE #parsed_input;
            RETURN;
        END

        -- 5a. account head (optional): must be an active LEDGER (not a group) of type ASSET or EXPENSE
        IF EXISTS (
            SELECT 1 FROM #parsed_input pi
            WHERE pi.account_head_sno IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM acct_account_head h WHERE h.head_sno = pi.account_head_sno AND h.is_active = 'Y'
                              AND h.is_group = 'N' AND h.head_type IN ('ASSET', 'EXPENSE'))
        )
        BEGIN
            SELECT 'Failed' AS Status, pi.row_index AS RowIndex,
                   'account_head_sno must be an active Asset/Expense ledger (not a group)' AS ErrorMessage
            FROM #parsed_input pi
            WHERE pi.account_head_sno IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM acct_account_head h WHERE h.head_sno = pi.account_head_sno AND h.is_active = 'Y'
                              AND h.is_group = 'N' AND h.head_type IN ('ASSET', 'EXPENSE'));
            DROP TABLE #parsed_input;
            RETURN;
        END

        -- 5c. CHANGED: HSN code (optional): must be an active code of the HSN master (4+ digits; a chapter is not selectable)
        IF EXISTS (
            SELECT 1 FROM #parsed_input pi
            WHERE pi.hsn_code <> ''
              AND NOT EXISTS (SELECT 1 FROM hsn_master h WHERE h.hsn_code = pi.hsn_code AND h.is_active = 'Y' AND h.hsn_level >= 4)
        )
        BEGIN
            SELECT 'Failed' AS Status, pi.row_index AS RowIndex,
                   'hsn_code ' + pi.hsn_code + ' is not an active code of the HSN master - pick it from the HSN list' AS ErrorMessage
            FROM #parsed_input pi
            WHERE pi.hsn_code <> ''
              AND NOT EXISTS (SELECT 1 FROM hsn_master h WHERE h.hsn_code = pi.hsn_code AND h.is_active = 'Y' AND h.hsn_level >= 4);
            DROP TABLE #parsed_input;
            RETURN;
        END

        -- ───────────────────────────────────────────
        -- 5b. Validate product-specific UOM conversion factor + unit
        --     A non-base UOM with no fixed uom_master.uom_con_factor (e.g.
        --     Box, Tin) varies per product, so prod_uom_con_factor AND
        --     prod_uom_con_uom_sno must both be supplied. The chosen
        --     conversion unit must exist and belong to the SAME uom_class as
        --     the product's own uom_sno (a Tin's contents can only be
        --     expressed in a MASS unit, never a VOLUME/LENGTH one).
        -- ───────────────────────────────────────────
        IF EXISTS (
            SELECT 1
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND (pi.prod_uom_con_factor IS NULL OR pi.prod_uom_con_factor <= 0)
        )
        BEGIN
            SELECT
                'Failed'                                                    AS Status,
                pi.row_index                                                AS RowIndex,
                'prod_uom_con_factor is required for unit ' + um.uom_name +
                    ' (its conversion is not fixed and varies per product)' AS ErrorMessage
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND (pi.prod_uom_con_factor IS NULL OR pi.prod_uom_con_factor <= 0);

            DROP TABLE #parsed_input;
            RETURN;
        END

        IF EXISTS (
            SELECT 1
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND pi.prod_uom_con_uom_sno IS NULL
        )
        BEGIN
            SELECT
                'Failed'                                                    AS Status,
                pi.row_index                                                AS RowIndex,
                'prod_uom_con_uom_sno is required for unit ' + um.uom_name +
                    ' (choose the unit the quantity above is expressed in)' AS ErrorMessage
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND pi.prod_uom_con_uom_sno IS NULL;

            DROP TABLE #parsed_input;
            RETURN;
        END

        IF EXISTS (
            SELECT 1
            FROM #parsed_input pi
            JOIN uom_master um    ON um.uom_sno = pi.uom_sno
            LEFT JOIN uom_master cu ON cu.uom_sno = pi.prod_uom_con_uom_sno
            WHERE pi.prod_uom_con_uom_sno IS NOT NULL
              AND (cu.uom_sno IS NULL OR cu.uom_class <> um.uom_class)
        )
        BEGIN
            SELECT
                'Failed'                                                        AS Status,
                pi.row_index                                                    AS RowIndex,
                'prod_uom_con_uom_sno must be a valid unit of the same class (' +
                    um.uom_class + ') as ' + um.uom_name                        AS ErrorMessage
            FROM #parsed_input pi
            JOIN uom_master um    ON um.uom_sno = pi.uom_sno
            LEFT JOIN uom_master cu ON cu.uom_sno = pi.prod_uom_con_uom_sno
            WHERE pi.prod_uom_con_uom_sno IS NOT NULL
              AND (cu.uom_sno IS NULL OR cu.uom_class <> um.uom_class);

            DROP TABLE #parsed_input;
            RETURN;
        END

        -- ───────────────────────────────────────────
        -- 6. Generate Product Codes — set-based per category
        --    MAX existing seq fetched once per category (with lock)
        --    ROW_NUMBER() per cat assigns each new row its offset
        -- ───────────────────────────────────────────
        CREATE TABLE #products_with_code (
            row_index            INT,
            company_sno          INT,
            division_sno         INT,
            branch_sno           INT,
            dept_sno             INT,
            cat_sno              INT,
            subcat_sno           INT,
            prod_name            VARCHAR(255),
            prod_description     VARCHAR(MAX),
            prod_notes           VARCHAR(MAX),
            prod_code            VARCHAR(50),
            hsn_code             VARCHAR(50),
            uom_sno              INT,
            tax_sno              INT,
            prod_uom_con_factor  DECIMAL(18,6),
            prod_uom_con_uom_sno INT,
            account_head_sno     INT,
            created_by           VARCHAR(50)
        );

        ;WITH CategoryPrefix AS (
            SELECT
                cm.cat_sno,
                cm.cat_notes AS cat_prefix,
                ISNULL(MAX(
                    CASE
                        WHEN ISNUMERIC(
                            SUBSTRING(pm.prod_code, LEN(cm.cat_notes) + 1, LEN(pm.prod_code))
                        ) = 1
                        THEN CAST(
                            SUBSTRING(pm.prod_code, LEN(cm.cat_notes) + 1, LEN(pm.prod_code))
                        AS INT)
                        ELSE 0
                    END
                ), 0) AS max_seq
            FROM (SELECT DISTINCT cat_sno FROM #parsed_input) pi
            JOIN category_master cm ON cm.cat_sno = pi.cat_sno
            LEFT JOIN product_master pm WITH (UPDLOCK, ROWLOCK)
                ON  pm.cat_sno   = cm.cat_sno
                AND pm.prod_code LIKE cm.cat_notes + '%'
            GROUP BY cm.cat_sno, cm.cat_notes
        ),
        RankedRows AS (
            SELECT
                pi.*,
                cp.cat_prefix,
                cp.max_seq,
                ROW_NUMBER() OVER (
                    PARTITION BY pi.cat_sno
                    ORDER BY pi.row_index
                ) AS rn
            FROM #parsed_input pi
            JOIN CategoryPrefix cp ON cp.cat_sno = pi.cat_sno
        )
        INSERT INTO #products_with_code
        SELECT
            row_index,
            company_sno,
            division_sno,
            branch_sno,
            dept_sno,
            cat_sno,
            subcat_sno,
            prod_name,
            prod_description,
            prod_notes,
            cat_prefix + RIGHT('00000' + CAST((max_seq + rn) AS VARCHAR(5)), 5) AS prod_code,
            hsn_code,
            uom_sno,
            tax_sno,
            prod_uom_con_factor,
            prod_uom_con_uom_sno,
            account_head_sno,
            created_by
        FROM RankedRows;

        DROP TABLE #parsed_input;

        -- ───────────────────────────────────────────
        -- 7. Bulk Insert with OUTPUT clause
        --    All prod_sno values captured safely — no SCOPE_IDENTITY() race
        -- ───────────────────────────────────────────
        CREATE TABLE #inserted_results (
            prod_sno  INT,
            prod_code VARCHAR(50)
        );

        BEGIN TRANSACTION;

            INSERT INTO [dbo].[product_master] (
                company_sno,
                division_sno,
                branch_sno,
                dept_sno,
                cat_sno,
                subcat_sno,
                prod_name,
                prod_description,
                prod_notes,
                prod_code,
                uom_sno,
                tax_sno,
                prod_hsn_code,
                prod_uom_con_factor,
                prod_uom_con_uom_sno,
                account_head_sno,
                prod_active,
                prod_created_date,
                prod_created_by
            )
            OUTPUT
                INSERTED.prod_sno,
                INSERTED.prod_code
            INTO #inserted_results (prod_sno, prod_code)
            SELECT
                company_sno,
                division_sno,
                branch_sno,
                dept_sno,
                cat_sno,
                subcat_sno,
                prod_name,
                prod_description,
                prod_notes,
                prod_code,
                uom_sno,
                tax_sno,
                hsn_code             AS prod_hsn_code,
                prod_uom_con_factor,
                prod_uom_con_uom_sno,
                account_head_sno,
                'Y'                  AS prod_active,
                GETDATE()            AS prod_created_date,
                created_by           AS prod_created_by
            FROM #products_with_code
            ORDER BY row_index;

        COMMIT TRANSACTION;

        -- ───────────────────────────────────────────
        -- 8. Return Results — joined via prod_code
        -- ───────────────────────────────────────────
        SELECT
            'Success'                       AS Status,
            'Product inserted successfully' AS Message,
            ir.prod_sno,
            ir.prod_code,
            pwc.prod_name,
            pwc.cat_sno,
            pwc.row_index                   AS InputRowIndex,
            -- CHANGED: the HSN fields the product list shows
            pwc.hsn_code                    AS hsn_code,
            h.hsn_description,
            h.gst_rate                      AS hsn_gst_rate,
            h.hsn_label
        FROM #inserted_results ir
        JOIN #products_with_code pwc ON pwc.prod_code = ir.prod_code
        LEFT JOIN hsn_master h ON h.hsn_code = pwc.hsn_code AND h.is_active = 'Y'
        ORDER BY pwc.row_index;

        DROP TABLE #products_with_code;
        DROP TABLE #inserted_results;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        IF OBJECT_ID('tempdb..#parsed_input')       IS NOT NULL DROP TABLE #parsed_input;
        IF OBJECT_ID('tempdb..#validation_errors')  IS NOT NULL DROP TABLE #validation_errors;
        IF OBJECT_ID('tempdb..#products_with_code') IS NOT NULL DROP TABLE #products_with_code;
        IF OBJECT_ID('tempdb..#inserted_results')   IS NOT NULL DROP TABLE #inserted_results;

        SELECT
            'Failed'        AS Status,
            ERROR_MESSAGE() AS ErrorMessage,
            ERROR_NUMBER()  AS ErrorNumber,
            ERROR_LINE()    AS ErrorLine;
    END CATCH
END
GO

-- ProductMaster (product_master: prod_sno PK, prod_active). Update only touches the columns the Edit form exposes;
-- category / product-code regeneration on a category change is intentionally out of scope.
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateProductRecord
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.prod_sno') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.product_master WHERE prod_sno = @id)
    BEGIN
        RAISERROR('Product not found.', 16, 1);
        RETURN;
    END

    IF TRY_CAST(JSON_VALUE(@jsonInput, '$.account_head_sno') AS INT) IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.acct_account_head h WHERE h.head_sno = TRY_CAST(JSON_VALUE(@jsonInput, '$.account_head_sno') AS INT)
                       AND h.is_active = 'Y' AND h.is_group = 'N' AND h.head_type IN ('ASSET', 'EXPENSE'))
    BEGIN
        RAISERROR('Account head must be an active Asset/Expense ledger (not a group).', 16, 1);
        RETURN;
    END

    -- CHANGED: a NEW HSN code must be an active code of the HSN master (4+ digits). An unchanged code is not re-checked, so a
    -- product that already carries a free-text HSN from before the master existed can still be edited.
    DECLARE @hsn VARCHAR(50) = LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.hsn_code')));
    IF @hsn IS NOT NULL AND @hsn <> ''
       AND @hsn <> ISNULL((SELECT prod_hsn_code FROM dbo.product_master WHERE prod_sno = @id), '')
       AND NOT EXISTS (SELECT 1 FROM dbo.hsn_master h WHERE h.hsn_code = @hsn AND h.is_active = 'Y' AND h.hsn_level >= 4)
    BEGIN
        RAISERROR('HSN code %s is not an active code of the HSN master. Pick it from the HSN list.', 16, 1, @hsn);
        RETURN;
    END

    UPDATE dbo.product_master
    SET cat_sno              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.cat_sno') AS INT), cat_sno),
        subcat_sno           = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.subcat_sno') AS INT), subcat_sno),
        prod_name            = ISNULL(JSON_VALUE(@jsonInput, '$.prod_name'), prod_name),
        prod_description     = ISNULL(JSON_VALUE(@jsonInput, '$.prod_description'), prod_description),
        prod_hsn_code        = ISNULL(@hsn, prod_hsn_code),
        uom_sno              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.uom_sno') AS INT), uom_sno),
        prod_uom_con_factor  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.prod_uom_con_factor') AS DECIMAL(18,6)), prod_uom_con_factor),
        prod_uom_con_uom_sno = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.prod_uom_con_uom_sno') AS INT), prod_uom_con_uom_sno),
        account_head_sno     = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.account_head_sno') AS INT), account_head_sno),
        prod_modified_date   = GETDATE(),
        prod_modified_by     = JSON_VALUE(@jsonInput, '$.modified_by')
    WHERE prod_sno = @id;

    -- CHANGED: the HSN fields the product list shows are returned too (the table merges this row over its own).
    SELECT pm.*,
           pm.prod_hsn_code AS hsn_code,
           hm.hsn_description,
           hm.gst_rate AS hsn_gst_rate,
           CASE WHEN hm.hsn_sno IS NOT NULL THEN hm.hsn_label ELSE NULLIF(pm.prod_hsn_code, '') END AS hsn_label
    FROM dbo.product_master pm
    LEFT JOIN dbo.hsn_master hm ON hm.hsn_code = pm.prod_hsn_code AND hm.is_active = 'Y'
    WHERE pm.prod_sno = @id;
END
GO


-- ── Access row: Masters > HSN Master (Role Permissions > Individual Masters) ─
-- A master tile with no screens row is hidden from everyone (see sql/151).
DECLARE @group_id INT = (SELECT TOP 1 group_id FROM dbo.screen_group WHERE group_name = N'Individual Masters');
DECLARE @parent   INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'masters');
IF @group_id IS NULL OR @parent IS NULL
    THROW 51000, 'screen_group "Individual Masters" or the "Masters" screen row is missing - apply sql/151 first.', 1;

-- the Role Permissions matrix is keyed by screen_name, so a name already used by another screen would merge two rows
IF EXISTS (SELECT 1 FROM dbo.screens WHERE screen_name = 'HSN Master' AND ISNULL(comp, '') <> 'masters.HsnMaster')
    THROW 51001, 'The screen name "HSN Master" is already used by another screen.', 1;

IF NOT EXISTS (SELECT 1 FROM dbo.screens WHERE comp = 'masters.HsnMaster')
    INSERT INTO dbo.screens (screen_name, screen_code, parent_screen_id, display_order, is_active, group_id, comp, comp_img, staff_only)
    VALUES ('HSN Master', 'S5', @parent, 33, 'Y', @group_id, 'masters.HsnMaster', 'Table', 'N');
ELSE
    UPDATE dbo.screens SET is_active = 'Y' WHERE comp = 'masters.HsnMaster' AND is_active <> 'Y';
GO

-- ---- backfill: every active user who holds "Masters" gets the new row with the same permissions (rows already held are left alone) ----
DECLARE @masters_screen INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'masters');
DECLARE @hsn_screen     INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'masters.HsnMaster');

UPDATE u
SET u.screens_json = (
        SELECT a.screen_id, JSON_QUERY(a.permissions) AS permissions
        FROM (
            SELECT e.screen_id, e.permissions
            FROM OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id', permissions NVARCHAR(MAX) '$.permissions' AS JSON) e
            UNION ALL
            SELECT @hsn_screen, m.permissions
        ) a
        FOR JSON PATH
    ),
    u.updated_date = GETDATE()
FROM dbo.nt_user_permissions_json u
CROSS APPLY (
    SELECT TOP 1 x.permissions
    FROM OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id', permissions NVARCHAR(MAX) '$.permissions' AS JSON) x
    WHERE x.screen_id = @masters_screen
) m
WHERE u.is_active = 'Y'
  AND ISJSON(u.screens_json) = 1
  AND ISNULL(m.permissions, '[]') <> '[]'
  AND NOT EXISTS (SELECT 1 FROM OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id') h WHERE h.screen_id = @hsn_screen);
GO
