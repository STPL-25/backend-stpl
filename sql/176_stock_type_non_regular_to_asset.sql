-- ============================================================
-- 176_stock_type_non_regular_to_asset.sql  -  rename the built-in stock type "Non-Regular" to "Asset"
-- Database : Non_trade_Dev  (run from backend-stpl:  node sql/run_sql.mjs sql/176_stock_type_non_regular_to_asset.sql)
--
-- Why: the type already drives the Asset Management register (issued Non-Regular lines = assets), so the
--      name now says what it is. Behaviour is unchanged (skip Store Requisition, auto-issue off GRN).
--
-- What it does
--   1. stock_type_master row 2: name 'Non-Regular' -> 'Asset' (+ description). subcategory_master.subcat_stock_type
--      follows by itself through FK_subcategory_stock_type (ON UPDATE CASCADE).
--   2. Re-creates the 7 procedures whose definitions contained the literal (5 compare it in logic, 2 only in
--      comments): the text is the live definition with 'Non-Regular' -> 'Asset' and nothing else changed
--      (plus the error text 'This item is not a Non-Regular issued asset.' -> 'This item is not an issued asset.').
--
-- Re-runnable: step 1 is guarded; step 2 is CREATE OR ALTER of the same text.
-- Rollback  : sql/backups/non_regular_to_asset_2026-12-01/ROLLBACK.sql
-- Not touched on purpose: the JSON input flag 'exclude_non_regular' of sp_nt_GetInventoryItems (an API
--      parameter name, not the stock-type value).
-- ============================================================

-- 1) master row (the system-type rename lock lives in sp_nt_UpdateStockTypeRecords, so this is a direct UPDATE)
IF EXISTS (SELECT 1 FROM dbo.stock_type_master WHERE stock_type_name = 'Non-Regular' AND is_system = 'Y')
BEGIN
    IF EXISTS (SELECT 1 FROM dbo.stock_type_master WHERE stock_type_name = 'Asset')
        RAISERROR('A stock type named Asset already exists - rename or remove it first.', 16, 1);
    ELSE
        UPDATE dbo.stock_type_master
           SET stock_type_name = 'Asset',
               stock_type_desc = N'Assets and one-off items. Skip Store Requisition; issued straight from GRN and tracked in Asset Management.',
               modified_by     = 'system',
               modified_at     = GETDATE()
         WHERE stock_type_name = 'Non-Regular' AND is_system = 'Y';
END
GO

-- ============================================================
-- Perishable stock: auto-issue off GRN like Asset, plus an
-- "Expiry Stock" signal on the Inventory Stock page.
-- Database: Non_trade_Dev (MSSQL)
--
-- Requires backend-stpl/sql/77_subcategory_perishable_type.sql to have run
-- first (adds subcat_stock_type = 'Perishable' and subcategory_master.
-- perishable_days).
--
-- Both procedures below are reproduced from their live OBJECT_DEFINITION()
-- (not from the on-disk 22_nonregular_direct_issue.sql / 29_inventory_
-- stock_level_reference.sql copies, which had already drifted from live).
-- Only the marked lines change.
-- ============================================================

-- ============================================================
-- sp_nt_AutoCreateStockIssueFromGRN
-- Change: the auto-create-Pending-request fast path (previously gated on
-- @stock_type = 'Asset' only) now also fires for 'Perishable'. No
-- change needed anywhere else — sp_nt_IssueStockRequest already supports
-- issuing part of a request now and the remainder later (Pending ->
-- Partially Issued -> Issued), so Perishable inherits that for free.
-- ============================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_AutoCreateStockIssueFromGRN
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_item_sno   INT           = JSON_VALUE(@jsonInput, '$.po_item_sno');
    DECLARE @item_sno      INT           = JSON_VALUE(@jsonInput, '$.item_sno');
    DECLARE @qty           DECIMAL(18,2) = JSON_VALUE(@jsonInput, '$.qty');
    DECLARE @grn_basic_sno INT           = JSON_VALUE(@jsonInput, '$.grn_basic_sno');
    DECLARE @grn_no        VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.grn_no');
    DECLARE @created_by    VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.created_by');

    IF @po_item_sno IS NULL OR @item_sno IS NULL OR @qty IS NULL OR @qty <= 0
        RETURN;

    -- Resolve PR origin + the product's subcategory stock type in one hop.
    DECLARE @pr_item_sno    INT,
            @pr_basic_sno   INT,
            @pr_no          VARCHAR(20),
            @requester_ecno VARCHAR(20),
            @com_sno        INT, @div_sno INT, @brn_sno INT, @dept_sno INT,
            @stock_type     VARCHAR(20);

    SELECT
        @pr_item_sno    = pid.pr_item_sno,
        @pr_basic_sno   = pb.pr_basic_sno,
        @pr_no          = pb.pr_no,
        @requester_ecno = pb.created_by,
        @com_sno        = pb.com_sno,
        @div_sno        = pb.div_sno,
        @brn_sno        = pb.brn_sno,
        @dept_sno       = pb.dept_sno,
        @stock_type     = scm.subcat_stock_type
    FROM dbo.po_item_details poid
    JOIN dbo.pr_item_details pid ON pid.pr_item_sno = poid.pr_item_sno
    JOIN dbo.pr_basic_info pb    ON pb.pr_basic_sno = pid.pr_basic_sno
    LEFT JOIN dbo.product_master pm     ON pm.prod_sno   = pid.prod_sno
    LEFT JOIN dbo.subcategory_master scm ON scm.subcat_sno = pm.subcat_sno
    WHERE poid.po_item_sno = @po_item_sno;

    -- Not PR-traceable (e.g. a direct/Store PO line) -> nothing to create,
    -- nothing to notify.
    IF @pr_item_sno IS NULL
        RETURN;

    -- Idempotency: this exact Asset/Perishable GRN line already
    -- produced a request (a retried GRN post). Nothing new to create or
    -- (re-)notify.
    IF @stock_type IN ('Asset', 'Perishable') AND EXISTS (
        SELECT 1
        FROM dbo.nt_stock_request_items sri
        JOIN dbo.nt_stock_requests sr ON sr.request_sno = sri.request_sno
        WHERE sr.grn_basic_sno = @grn_basic_sno AND sri.po_item_sno = @po_item_sno
    )
        RETURN;

    DECLARE @requester_name VARCHAR(255);
    SELECT @requester_name = ename FROM dbo.vw_verified_employees WHERE ecno = @requester_ecno;

    DECLARE @item_code VARCHAR(50), @item_name VARCHAR(255), @uom VARCHAR(20);
    SELECT @item_code = item_code, @item_name = item_name, @uom = uom
    FROM dbo.nt_inventory_items WHERE item_sno = @item_sno;

    DECLARE @request_sno INT, @request_no VARCHAR(30);

    -- Asset AND Perishable: auto-create the directly-issuable Pending
    -- request so the requester never has to raise a manual Store
    -- Requisition. (Perishable added here; Asset behavior unchanged.)
    IF @stock_type IN ('Asset', 'Perishable')
    BEGIN
        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));

        BEGIN TRANSACTION;
        BEGIN TRY
            DECLARE @seq INT;
            SELECT @seq = ISNULL(MAX(CAST(RIGHT(request_no, 4) AS INT)), 0) + 1
            FROM dbo.nt_stock_requests WITH (UPDLOCK, HOLDLOCK)
            WHERE request_no LIKE 'SR-' + @year + '-%';

            SET @request_no = 'SR-' + @year + '-' + RIGHT('0000' + CAST(@seq AS VARCHAR(4)), 4);

            INSERT INTO dbo.nt_stock_requests (
                request_no, requested_by, requested_name, purpose, status,
                source_type, pr_basic_sno, pr_no, grn_basic_sno,
                com_sno, div_sno, brn_sno, dept_sno, created_at
            )
            VALUES (
                @request_no, @requester_ecno, @requester_name,
                'Auto: GRN receipt for ' + @stock_type + ' item, PR ' + ISNULL(@pr_no, ''), 'Pending',
                'Auto-GRN', @pr_basic_sno, @pr_no, @grn_basic_sno,
                @com_sno, @div_sno, @brn_sno, @dept_sno, GETDATE()
            );

            SET @request_sno = SCOPE_IDENTITY();

            INSERT INTO dbo.nt_stock_request_items (
                request_sno, item_sno, item_code, item_name, uom,
                requested_qty, issued_qty, line_status, pr_item_sno, po_item_sno
            )
            VALUES (
                @request_sno, @item_sno, @item_code, @item_name, @uom,
                @qty, 0, 'Pending', @pr_item_sno, @po_item_sno
            );

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END

    -- Always returned when PR-traceable, so the caller can notify the
    -- requester regardless of stock type. request_sno/request_no are only
    -- non-NULL when the auto-create above just ran.
    SELECT
        @requester_ecno AS requester_ecno,
        @requester_name AS requester_name,
        @pr_no          AS pr_no,
        @pr_basic_sno   AS pr_basic_sno,
        @stock_type     AS stock_type,
        @item_name      AS item_name,
        @uom            AS uom,
        @qty            AS qty,
        @request_sno    AS request_sno,
        @request_no     AS request_no;
END;
GO

-- ── sp_nt_CreateAssetRequest ──────────────────────────────────────────────
-- @jsonInput: { request_type, sr_item_sno, qty, reason, raised_by, raised_by_name, supplier_sno?,
--               payment_applicable?, est_amount?, service_mode?, service_vendor?, expected_return_date? }
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateAssetRequest
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @type      VARCHAR(10)   = UPPER(JSON_VALUE(@jsonInput, '$.request_type'));
    DECLARE @sr_item   INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.sr_item_sno') AS INT);
    DECLARE @qty       DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.qty') AS DECIMAL(18,2));
    DECLARE @reason    VARCHAR(500)  = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.reason'))), '');
    DECLARE @by        VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.raised_by');
    DECLARE @by_name   VARCHAR(255)  = JSON_VALUE(@jsonInput, '$.raised_by_name');
    DECLARE @supplier  INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.supplier_sno') AS INT);
    DECLARE @pay       CHAR(1)       = UPPER(LEFT(JSON_VALUE(@jsonInput, '$.payment_applicable'), 1));
    DECLARE @est       DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.est_amount') AS DECIMAL(18,2));
    DECLARE @mode      VARCHAR(10)   = UPPER(JSON_VALUE(@jsonInput, '$.service_mode'));
    DECLARE @svc_vendor VARCHAR(255) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.service_vendor'))), '');
    DECLARE @exp_ret   DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.expected_return_date') AS DATE);

    IF @type NOT IN ('RETURN','SERVICE')  THROW 53001, 'request_type must be RETURN or SERVICE.', 1;
    IF @sr_item IS NULL OR @by IS NULL     THROW 53001, 'sr_item_sno and raised_by are required.', 1;
    IF @qty IS NULL OR @qty <= 0           THROW 53001, 'Quantity must be greater than 0.', 1;
    IF @reason IS NULL                      THROW 53001, 'A reason is required.', 1;
    IF @type = 'SERVICE'
    BEGIN
        IF @mode NOT IN ('OUTPASS','INSTORE') THROW 53001, 'Choose a service location: Outpass (outside) or In-store.', 1;
        IF @pay  NOT IN ('Y','N')              THROW 53001, 'Say whether payment is applicable (Yes / No).', 1;
        IF @pay = 'Y' AND (@est IS NULL OR @est <= 0) THROW 53001, 'Enter the estimated amount when payment is applicable.', 1;
        IF @mode = 'OUTPASS' AND @svc_vendor IS NULL  THROW 53001, 'Enter the repair vendor the item is going to.', 1;
    END
    ELSE SET @mode = NULL;

    DECLARE @is_store BIT = 0;
    IF EXISTS (
        SELECT 1 FROM dbo.nt_user_permissions_json up
        CROSS APPLY OPENJSON(up.screens_json) WITH (screen_id INT '$.screen_id') s
        JOIN dbo.screens sc ON sc.screen_id = s.screen_id
        WHERE up.ecno = @by AND sc.comp IN ('StoreIssuePage', 'StockIssuePage')
    ) SET @is_store = 1;

    DECLARE @asset_req_sno INT;

    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @stock_req INT, @issue_ref VARCHAR(30), @item_sno INT, @item_code VARCHAR(50), @item_name VARCHAR(255), @uom VARCHAR(20),
                @com INT, @div INT, @brn INT, @dept INT, @issued DECIMAL(18,2), @prod INT;

        SELECT @stock_req = r.request_sno, @issue_ref = r.request_no, @item_sno = l.item_sno,
               @item_code = i.item_code, @item_name = i.item_name, @uom = i.uom, @prod = i.prod_sno,
               @com = r.com_sno, @div = r.div_sno, @brn = r.brn_sno, @dept = r.dept_sno, @issued = l.issued_qty
        FROM dbo.nt_stock_request_items l WITH (UPDLOCK, HOLDLOCK)
        JOIN dbo.nt_stock_requests r  ON r.request_sno = l.request_sno
        JOIN dbo.nt_inventory_items i ON i.item_sno = l.item_sno
        JOIN dbo.product_master p     ON p.prod_sno = i.prod_sno
        JOIN dbo.subcategory_master sc ON sc.subcat_sno = p.subcat_sno AND sc.subcat_stock_type = 'Asset'
        WHERE l.sr_item_sno = @sr_item AND l.issued_qty > 0;

        IF @stock_req IS NULL THROW 53002, 'This item is not an issued asset.', 1;

        DECLARE @reserved DECIMAL(18,2);
        SELECT @reserved = ISNULL(SUM(CASE WHEN request_type = 'RETURN'  AND status NOT IN ('Rejected','Cancelled') THEN qty
                                           WHEN request_type = 'SERVICE' AND status NOT IN ('Rejected','Cancelled','Completed') THEN qty END), 0)
        FROM dbo.nt_asset_requests WHERE sr_item_sno = @sr_item;

        IF @qty > @issued - @reserved
            THROW 53003, 'Quantity exceeds what is currently in use for this asset (some is already returned or in service).', 1;

        -- Default supplier for debit notes: given, else the supplier of the most recent GRN of this product.
        IF @supplier IS NULL
            SELECT TOP 1 @supplier = g.vendor_sno
            FROM dbo.grn_item_details gi
            JOIN dbo.grn_basic_info g ON g.grn_basic_sno = gi.grn_basic_sno AND g.is_active = 'Y'
            WHERE gi.prod_sno = @prod AND g.vendor_sno IS NOT NULL
            ORDER BY g.grn_basic_sno DESC;

        IF @type = 'RETURN' AND @supplier IS NULL
            THROW 53004, 'No supplier found for this product — choose the supplier the item is being returned to.', 1;

        -- Approval chain: DEPT stage(s) first when raised by the store, then the type's own chain.
        DECLARE @chain TABLE (seq INT IDENTITY(1,1), phase VARCHAR(5), stage_name VARCHAR(100), approver VARCHAR(50));
        IF @is_store = 1
        BEGIN
            INSERT INTO @chain (phase, stage_name, approver)
            SELECT 'DEPT', stage_name, approver_ecno FROM dbo.nt_asset_approval_config
            WHERE entity = 'DEPT' AND is_active = 'Y'
              AND (dept_sno = @dept OR (dept_sno IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.nt_asset_approval_config c2 WHERE c2.entity = 'DEPT' AND c2.is_active = 'Y' AND c2.dept_sno = @dept)))
            ORDER BY stage_order;
            IF NOT EXISTS (SELECT 1 FROM @chain) THROW 53005, 'No department approver configured (nt_asset_approval_config, entity DEPT).', 1;
        END
        INSERT INTO @chain (phase, stage_name, approver)
        SELECT 'MAIN', stage_name, approver_ecno FROM dbo.nt_asset_approval_config
        WHERE entity = @type AND is_active = 'Y'
          AND (dept_sno = @dept OR (dept_sno IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.nt_asset_approval_config c2 WHERE c2.entity = @type AND c2.is_active = 'Y' AND c2.dept_sno = @dept)))
        ORDER BY stage_order;
        IF NOT EXISTS (SELECT 1 FROM @chain WHERE phase = 'MAIN')
            THROW 53005, 'No approver configured for this request type (nt_asset_approval_config).', 1;

        DECLARE @yr VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
        DECLARE @prefix VARCHAR(12) = CASE WHEN @type = 'RETURN' THEN 'ARR-' ELSE 'ASV-' END + @yr + '-';
        DECLARE @n INT;
        SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(request_no, 4) AS INT)), 0) + 1
        FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE request_no LIKE @prefix + '%';
        DECLARE @request_no VARCHAR(30) = @prefix + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4);

        DECLARE @dc_no VARCHAR(30) = NULL;
        IF @mode = 'OUTPASS'
        BEGIN
            DECLARE @dcp VARCHAR(12) = 'DC-' + @yr + '-';
            SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(dc_no, 4) AS INT)), 0) + 1
            FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE dc_no LIKE @dcp + '%';
            SET @dc_no = @dcp + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4);
        END

        DECLARE @first_phase VARCHAR(5), @first_appr VARCHAR(50);
        SELECT TOP 1 @first_phase = phase, @first_appr = approver FROM @chain ORDER BY seq;

        INSERT INTO dbo.nt_asset_requests (
            request_no, request_type, sr_item_sno, stock_request_sno, issue_ref, item_sno, item_code, item_name, uom,
            qty, reason, raised_by, raised_by_name, raised_role, com_sno, div_sno, brn_sno, dept_sno,
            status, current_approver_ecno, supplier_sno, payment_applicable, est_amount, service_mode, service_vendor,
            expected_return_date, dc_no, dc_date
        )
        VALUES (
            @request_no, @type, @sr_item, @stock_req, @issue_ref, @item_sno, @item_code, @item_name, @uom,
            @qty, @reason, @by, @by_name, CASE WHEN @is_store = 1 THEN 'STORE' ELSE 'DEPT' END, @com, @div, @brn, @dept,
            CASE WHEN @first_phase = 'DEPT' THEN 'Pending Dept Approval' ELSE 'Pending Approval' END,
            @first_appr, @supplier, CASE WHEN @type = 'SERVICE' THEN @pay END, @est, @mode, @svc_vendor,
            @exp_ret, @dc_no, CASE WHEN @dc_no IS NOT NULL THEN GETDATE() END
        );
        SET @asset_req_sno = SCOPE_IDENTITY();

        INSERT INTO dbo.nt_asset_request_approvals (asset_req_sno, seq, phase, stage_name, approver_ecno, status)
        SELECT @asset_req_sno, seq, phase, stage_name, approver, CASE WHEN seq = 1 THEN 'Pending' ELSE 'Waiting' END
        FROM @chain;

        INSERT INTO dbo.nt_asset_request_history (asset_req_sno, event, remarks, by_ecno)
        VALUES (@asset_req_sno,
                CASE WHEN @type = 'RETURN' THEN 'Return requested' ELSE 'Service requested' END
                  + CASE WHEN @is_store = 1 THEN ' by Store In-charge' ELSE ' by Department' END,
                @reason, @by);
        IF @dc_no IS NOT NULL
            INSERT INTO dbo.nt_asset_request_history (asset_req_sno, event, remarks, by_ecno)
            VALUES (@asset_req_sno, 'Delivery Challan created', @dc_no, @by);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT * FROM dbo.vw_nt_asset_requests WHERE asset_req_sno = @asset_req_sno;
END;
GO

-- ── Sub Category procedures: take the stock type from the master ────────────
-- Pulled from the live definitions (OBJECT_DEFINITION) before editing; the only
-- changes are the marked stock-type checks.
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateSubCategoryRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 50000, N'Invalid JSON payload provided.', 1;

    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (cat_sno INT '$.cat_sno', subcat_name NVARCHAR(50) '$.subcat_name')
        WHERE cat_sno IS NULL OR subcat_name IS NULL OR LTRIM(RTRIM(subcat_name)) = ''
    )
        THROW 50002, N'cat_sno and subcat_name are required for every row.', 1;

    -- CHANGED: was a hard-coded Regular / Asset / Perishable list. A blank type still means Regular.
    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (subcat_stock_type NVARCHAR(MAX) '$.subcat_stock_type') j
        WHERE NOT EXISTS (
            SELECT 1 FROM dbo.stock_type_master st
            WHERE st.stock_type_name = ISNULL(NULLIF(LTRIM(RTRIM(j.subcat_stock_type)), N''), N'Regular')
              AND st.is_active = 'Y'
        )
    )
        THROW 50005, N'subcat_stock_type must be an active stock type from the Stock Type master.', 1;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json)
        WITH (subcat_stock_type VARCHAR(20) '$.subcat_stock_type', perishable_days INT '$.perishable_days')
        WHERE ISNULL(NULLIF(subcat_stock_type, ''), 'Regular') = 'Perishable' AND (perishable_days IS NULL OR perishable_days <= 0)
    )
        THROW 50006, N'perishable_days is required and must be greater than zero when subcat_stock_type is Perishable.', 1;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (cat_sno INT '$.cat_sno') j
        LEFT JOIN dbo.category_master cm ON cm.cat_sno = j.cat_sno AND cm.cat_active = 'Y'
        WHERE cm.cat_sno IS NULL
    )
        THROW 50003, N'Category not found.', 1;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (cat_sno INT '$.cat_sno', subcat_name NVARCHAR(50) '$.subcat_name') j
        JOIN dbo.subcategory_master m ON m.cat_sno = j.cat_sno AND m.subcat_name = j.subcat_name AND m.subcat_active = 'Y'
    )
        THROW 50004, N'A sub category with this name already exists under the selected category.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Inserted TABLE (subcat_sno INT);

        -- CHANGED: the joined master row supplies the stored (canonical-spelling) stock type name.
        INSERT INTO dbo.subcategory_master (cat_sno, subcat_name, subcat_description, subcat_notes, subcat_stock_type, perishable_days, subcat_active, subcat_created_date, subcat_created_by)
        OUTPUT INSERTED.subcat_sno INTO @Inserted
        SELECT
            j.cat_sno, j.subcat_name, j.subcat_description, j.subcat_notes,
            st.stock_type_name,
            CASE WHEN st.stock_type_name = 'Perishable' THEN j.perishable_days ELSE NULL END,
            'Y', GETDATE(), j.created_by
        FROM OPENJSON(@json)
        WITH (
            cat_sno            INT           '$.cat_sno',
            subcat_name        NVARCHAR(50)  '$.subcat_name',
            subcat_description NVARCHAR(100) '$.subcat_description',
            subcat_notes       NVARCHAR(500) '$.subcat_notes',
            subcat_stock_type  NVARCHAR(MAX) '$.subcat_stock_type',
            perishable_days    INT           '$.perishable_days',
            created_by         VARCHAR(20)   '$.created_by'
        ) j
        JOIN dbo.stock_type_master st
          ON st.stock_type_name = ISNULL(NULLIF(LTRIM(RTRIM(j.subcat_stock_type)), N''), N'Regular');

        COMMIT TRANSACTION;

        SELECT t.* FROM dbo.subcategory_master t JOIN @Inserted i ON i.subcat_sno = t.subcat_sno;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

-- ── sp_nt_GetAssetRegister ────────────────────────────────────────────────
-- @jsonInput: { hierarchy:[{com_sno,div_sno,brn_sno}], dept_sno?, search?, only_in_use? }
-- One row per issued line (department + product + issue). The UI groups by product.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetAssetRegister
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @HierarchyJson NVARCHAR(MAX) = NULL, @dept_sno INT = NULL, @search VARCHAR(100) = NULL, @only_in_use BIT = 0;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @HierarchyJson = JSON_QUERY(@jsonInput, '$.hierarchy');
        SET @dept_sno      = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        SET @search        = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.search'))), '');
        SET @only_in_use   = CASE WHEN JSON_VALUE(@jsonInput, '$.only_in_use') IN ('1','true') THEN 1 ELSE 0 END;
    END

    SELECT * FROM (
        SELECT
            l.sr_item_sno, r.request_sno AS stock_request_sno, r.request_no AS issue_ref,
            l.item_sno, i.item_code, i.item_name, i.uom, i.prod_sno,
            cm.cat_name AS category, sc.subcat_name AS sub_category,
            r.dept_sno, dp.dept_name, r.com_sno, r.div_sno, r.brn_sno,
            c.com_name, dv.div_name, br.brn_name,
            r.requested_by, r.requested_name, r.received_by_ecno, r.received_by_name,
            l.issued_qty,
            CONVERT(VARCHAR(19), ISNULL(mv.first_issue, r.issued_at), 120) AS issue_date,
            a.returned_qty, a.service_qty,
            l.issued_qty - a.returned_qty - a.service_qty AS in_use_qty,
            ds.vendor_sno AS default_supplier_sno, k.company_name AS default_supplier_name
        FROM dbo.nt_stock_request_items l
        JOIN dbo.nt_stock_requests r      ON r.request_sno = l.request_sno
        JOIN dbo.nt_inventory_items i     ON i.item_sno = l.item_sno
        JOIN dbo.product_master p         ON p.prod_sno = i.prod_sno
        JOIN dbo.subcategory_master sc    ON sc.subcat_sno = p.subcat_sno AND sc.subcat_stock_type = 'Asset'
        LEFT JOIN dbo.category_master cm  ON cm.cat_sno = p.cat_sno
        LEFT JOIN dbo.dept_master dp      ON dp.dept_sno = r.dept_sno
        LEFT JOIN dbo.company_master c    ON c.com_sno = r.com_sno
        LEFT JOIN dbo.division_master dv  ON dv.div_sno = r.div_sno
        LEFT JOIN dbo.branch_master br    ON br.brn_sno = r.brn_sno
        OUTER APPLY (
            SELECT ISNULL(SUM(CASE WHEN q.request_type = 'RETURN'  AND q.status NOT IN ('Rejected','Cancelled') THEN q.qty END), 0) AS returned_qty,
                   ISNULL(SUM(CASE WHEN q.request_type = 'SERVICE' AND q.status NOT IN ('Rejected','Cancelled','Completed') THEN q.qty END), 0) AS service_qty
            FROM dbo.nt_asset_requests q WHERE q.sr_item_sno = l.sr_item_sno
        ) a
        OUTER APPLY (
            SELECT MIN(m.created_at) AS first_issue
            FROM dbo.nt_stock_movements m
            WHERE m.reference_no = r.request_no AND m.item_sno = l.item_sno AND m.movement_type = 'OUT'
        ) mv
        OUTER APPLY (
            SELECT TOP 1 g.vendor_sno
            FROM dbo.grn_item_details gi
            JOIN dbo.grn_basic_info g ON g.grn_basic_sno = gi.grn_basic_sno AND g.is_active = 'Y'
            WHERE gi.prod_sno = i.prod_sno AND g.vendor_sno IS NOT NULL
            ORDER BY g.grn_basic_sno DESC
        ) ds
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = ds.vendor_sno
        WHERE l.issued_qty > 0
          AND (@dept_sno IS NULL OR r.dept_sno = @dept_sno)
          AND (@search IS NULL OR i.item_name LIKE '%' + @search + '%' OR i.item_code LIKE '%' + @search + '%'
                               OR r.request_no LIKE '%' + @search + '%' OR dp.dept_name LIKE '%' + @search + '%')
          AND (
                @HierarchyJson IS NULL
                OR EXISTS (
                    SELECT 1 FROM OPENJSON(@HierarchyJson)
                    WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                    WHERE h.com_sno = r.com_sno
                      AND (h.div_sno IS NULL OR h.div_sno = r.div_sno)
                      AND (h.brn_sno IS NULL OR h.brn_sno = r.brn_sno)
                )
          )
    ) x
    WHERE @only_in_use = 0 OR x.in_use_qty > 0
    ORDER BY x.dept_name, x.item_name, x.issue_date DESC;
END;
GO

-- ============================================================================
-- 153_business_dashboard.sql   (Non_trade_Dev)
--
-- Business overview for the Dashboard screen (comp OrgDashboard). One call, everything the "Business overview" tab shows:
--
--   Stock & assets   inventory value / qty, asset value / qty (Asset items issued to departments)
--   Procurement      PR raised, PO raised (Product vs Service), gate entries, GRN done
--   Payments         waiting (pending approval) / approved (awaiting the payment run) / sent (in a bank file) + bank status
--   Budget           budget, committed (POs tagged to the budget), remaining
--   Expenses         billed amount (invoices) split Recurring vs Non-recurring, with every invoice and every recurring agreement
--
-- WHO SEES WHAT  (decided here - the client cannot widen it)
--   @jsonInput = { "hierarchy": [ {com_sno, div_sno, brn_sno, dept_sno}, ... ] }  - the caller's own grants, as returned by
--   sp_nt_GetUserHierarchy. A NULL level means "the whole parent". An empty / missing list sees NOTHING (fail closed, the same
--   rule every other scoped list uses). Budgets only carry company + department, so they are matched on those two levels.
--
-- DEFINITIONS (all amounts INR; "incl. GST" unless stated)
--   Inventory value  current_stock x unit cost, EXCL. GST. Unit cost = item cost_price, else the FIFO batches' cost (GRN qty x PO
--                    price / batch qty), else the latest PO price of the same product in the SAME unit. Items with stock but no
--                    cost are counted as "unpriced" and add nothing to the value (never guessed).
--   Assets           issued lines of Asset sub-categories = issued - returned (still with the department; of which some
--                    are out for service). Same derivation as sp_nt_GetAssetRegister. Value = qty x unit cost (as above).
--   PR / PO          active rows. Service = PR with a service line / PO with a service type; everything else is Product.
--   Gate entries     nt_gate_entry, scoped through its PO. 'In' = at the gate waiting for GRN, 'GRN Done' = GRN created.
--   GRN done         status Received or Approved (Pending Approval is still in progress). Value = received qty x PO price + tax.
--   Payments         payment_info: 'Pending Approval' = WAITING, 'Approved' = APPROVED, 'Processed' = SENT (in a bank file).
--                    Cash amount = net_paid (what actually leaves the bank), else amount. Bank status comes from the bank reverse
--                    file (payment_batch_item.bank_status: PAID / PENDING / RETURNED, NULL = no bank answer yet).
--   Expense          billed amount = invoice_info.invoice_amount (active). RECURRING when the invoice's PO is a RECURRING PO or was
--                    generated by a recurring service agreement cycle (service_po_cycle); every other invoice is NON-RECURRING.
--                    Paid = settled (Processed) payment allocations; In payment = Pending Approval / Approved allocations.
--   Budget           budget_master (active). Used = approved/pending POs tagged to the budget; remaining = stored remaining value
--                    if the budget screen keeps one, else budget - used. A budget past its end date is flagged expired.
--
-- Read-only. Safe to re-run. Rollback: DROP PROCEDURE dbo.sp_nt_GetBusinessDashboard;
-- Verify without applying: node sql/_verify_153.mjs   (applies inside a transaction that is always rolled back)
-- ============================================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBusinessDashboard
    @jsonInput NVARCHAR(MAX)    -- { "hierarchy": [ {com_sno, div_sno, brn_sno, dept_sno} ] }
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Today DATE = CAST(GETDATE() AS DATE);
    DECLARE @MonthStart DATE = DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1);
    DECLARE @TrendFrom DATE = DATEADD(MONTH, -11, @MonthStart);

    -- ── the caller's scope ───────────────────────────────────────────────────────────────────────
    CREATE TABLE #H (com_sno INT NOT NULL, div_sno INT NULL, brn_sno INT NULL, dept_sno INT NULL);
    INSERT INTO #H (com_sno, div_sno, brn_sno, dept_sno)
    SELECT DISTINCT com_sno, div_sno, brn_sno, dept_sno
    FROM OPENJSON(ISNULL(JSON_QUERY(@jsonInput, '$.hierarchy'), '[]'))
         WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno')
    WHERE com_sno IS NOT NULL;

    -- ── PR ───────────────────────────────────────────────────────────────────────────────────────
    CREATE TABLE #PR (pr_basic_sno INT PRIMARY KEY, status VARCHAR(5) NULL, reg_date DATE NULL, is_service BIT NOT NULL, value DECIMAL(18,2) NOT NULL);
    INSERT INTO #PR (pr_basic_sno, status, reg_date, is_service, value)
    SELECT pr.pr_basic_sno, pr.status, pr.reg_date, CASE WHEN ISNULL(v.svc, 0) > 0 THEN 1 ELSE 0 END, ISNULL(v.total, 0)
    FROM dbo.pr_basic_info pr
    OUTER APPLY (SELECT SUM(ISNULL(i.total_cost, 0)) AS total, SUM(CASE WHEN i.service_sno IS NOT NULL THEN 1 ELSE 0 END) AS svc
                 FROM dbo.pr_item_details i WHERE i.pr_basic_sno = pr.pr_basic_sno AND ISNULL(i.is_active, 'Y') <> 'N') v
    WHERE ISNULL(pr.is_active, 'Y') = 'Y'
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = pr.com_sno AND (h.div_sno IS NULL OR h.div_sno = pr.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = pr.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = pr.dept_sno));

    -- ── PO ───────────────────────────────────────────────────────────────────────────────────────
    CREATE TABLE #PO (po_basic_sno INT PRIMARY KEY, po_no VARCHAR(50) NULL, status VARCHAR(5) NULL, po_date DATE NULL, po_type VARCHAR(20) NULL,
                      is_service BIT NOT NULL, is_recurring BIT NOT NULL, budget_sno INT NULL, value DECIMAL(18,2) NOT NULL);
    INSERT INTO #PO (po_basic_sno, po_no, status, po_date, po_type, is_service, is_recurring, budget_sno, value)
    SELECT p.po_basic_sno, p.po_df_no, p.status, p.po_date, ISNULL(p.po_type, 'ONE_TIME'),
           CASE WHEN p.service_type_sno IS NOT NULL THEN 1 ELSE 0 END,
           CASE WHEN p.po_type = 'RECURRING' OR EXISTS (SELECT 1 FROM dbo.service_po_cycle c WHERE c.po_basic_sno = p.po_basic_sno) THEN 1 ELSE 0 END,
           p.budget_sno, ISNULL(v.total, 0)
    FROM dbo.po_request_info p
    OUTER APPLY (SELECT SUM(ISNULL(i.total_cost, 0)) AS total FROM dbo.po_item_details i
                 WHERE i.po_basic_sno = p.po_basic_sno AND ISNULL(i.is_active, '1') NOT IN ('N', '0')) v
    WHERE ISNULL(p.is_active, 'Y') = 'Y'
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = p.com_sno AND (h.div_sno IS NULL OR h.div_sno = p.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = p.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = p.dept_sno));

    -- ── gate entries (scoped through the PO) ─────────────────────────────────────────────────────
    CREATE TABLE #GE (gate_entry_sno INT PRIMARY KEY, status VARCHAR(20) NULL, received_date DATE NULL);
    INSERT INTO #GE (gate_entry_sno, status, received_date)
    SELECT g.gate_entry_sno, g.status, ISNULL(g.received_date, CAST(g.created_at AS DATE))
    FROM dbo.nt_gate_entry g JOIN #PO p ON p.po_basic_sno = g.po_basic_sno;

    -- ── GRN ──────────────────────────────────────────────────────────────────────────────────────
    CREATE TABLE #GRN (grn_basic_sno INT PRIMARY KEY, status VARCHAR(20) NULL, received_date DATE NULL, value DECIMAL(18,2) NOT NULL);
    INSERT INTO #GRN (grn_basic_sno, status, received_date, value)
    SELECT g.grn_basic_sno, g.status, g.received_date, ISNULL(v.total, 0)
    FROM dbo.grn_basic_info g
    OUTER APPLY (SELECT SUM(ISNULL(gi.received_qty, 0) * ISNULL(pi.agreed_unit_price, 0) * (1 + ISNULL(pi.tax_pct, 0) / 100.0)) AS total
                 FROM dbo.grn_item_details gi LEFT JOIN dbo.po_item_details pi ON pi.po_item_sno = gi.po_item_sno
                 WHERE gi.grn_basic_sno = g.grn_basic_sno AND ISNULL(gi.is_active, 'Y') <> 'N') v
    WHERE ISNULL(g.is_active, 'Y') = 'Y'
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = g.com_sno AND (h.div_sno IS NULL OR h.div_sno = g.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = g.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = g.dept_sno));

    -- ── inventory (+ unit cost) ──────────────────────────────────────────────────────────────────
    CREATE TABLE #Cost (item_sno INT PRIMARY KEY, unit_cost DECIMAL(18,4) NULL);
    INSERT INTO #Cost (item_sno, unit_cost)
    SELECT i.item_sno, COALESCE(NULLIF(i.cost_price, 0), bc.unit_cost, lp.unit_cost)
    FROM dbo.nt_inventory_items i
    OUTER APPLY (
        SELECT SUM(b.remaining_qty * x.uc) / NULLIF(SUM(b.remaining_qty), 0) AS unit_cost
        FROM dbo.nt_stock_batches b
        OUTER APPLY (SELECT COALESCE(NULLIF(b.unit_cost, 0), CASE WHEN b.received_qty > 0 THEN gi.received_qty * pi.agreed_unit_price / b.received_qty END) AS uc
                     FROM dbo.grn_item_details gi LEFT JOIN dbo.po_item_details pi ON pi.po_item_sno = gi.po_item_sno
                     WHERE gi.grn_item_sno = b.grn_item_sno) x
        WHERE b.item_sno = i.item_sno AND b.status = 'Active' AND b.remaining_qty > 0 AND x.uc IS NOT NULL
    ) bc
    OUTER APPLY (
        SELECT TOP 1 pi.agreed_unit_price AS unit_cost FROM dbo.po_item_details pi
        WHERE pi.prod_sno = i.prod_sno AND pi.agreed_unit_price > 0 AND LOWER(LTRIM(RTRIM(pi.unit_name))) = LOWER(LTRIM(RTRIM(i.uom)))
        ORDER BY pi.po_item_sno DESC
    ) lp;

    CREATE TABLE #Inv (item_sno INT PRIMARY KEY, item_code VARCHAR(50) NULL, item_name VARCHAR(255) NULL, uom VARCHAR(20) NULL, stock_type VARCHAR(30) NOT NULL,
                       category VARCHAR(100) NULL, dept_name VARCHAR(50) NULL, current_stock DECIMAL(18,3) NOT NULL, unit_cost DECIMAL(18,4) NULL, value DECIMAL(18,2) NOT NULL);
    INSERT INTO #Inv (item_sno, item_code, item_name, uom, stock_type, category, dept_name, current_stock, unit_cost, value)
    SELECT i.item_sno, i.item_code, i.item_name, i.uom, ISNULL(sc.subcat_stock_type, 'Unclassified'), ISNULL(cm.cat_name, i.category), dp.dept_name,
           ISNULL(i.current_stock, 0), c.unit_cost, ROUND(ISNULL(i.current_stock, 0) * ISNULL(c.unit_cost, 0), 2)
    FROM dbo.nt_inventory_items i
    LEFT JOIN #Cost c ON c.item_sno = i.item_sno
    LEFT JOIN dbo.product_master p ON p.prod_sno = i.prod_sno
    LEFT JOIN dbo.subcategory_master sc ON sc.subcat_sno = p.subcat_sno
    LEFT JOIN dbo.category_master cm ON cm.cat_sno = p.cat_sno
    LEFT JOIN dbo.dept_master dp ON dp.dept_sno = i.dept_sno
    WHERE EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = i.com_sno AND (h.div_sno IS NULL OR h.div_sno = i.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = i.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = i.dept_sno));

    -- ── assets (issued Asset lines still with a department) ────────────────────────────────
    CREATE TABLE #Asset (sr_item_sno INT PRIMARY KEY, item_sno INT NOT NULL, item_name VARCHAR(255) NULL, dept_sno INT NULL, dept_name VARCHAR(50) NULL,
                         held_qty DECIMAL(18,3) NOT NULL, service_qty DECIMAL(18,3) NOT NULL, unit_cost DECIMAL(18,4) NULL, value DECIMAL(18,2) NOT NULL);
    INSERT INTO #Asset (sr_item_sno, item_sno, item_name, dept_sno, dept_name, held_qty, service_qty, unit_cost, value)
    SELECT l.sr_item_sno, l.item_sno, i.item_name, r.dept_sno, dp.dept_name,
           l.issued_qty - ISNULL(a.returned_qty, 0), ISNULL(a.service_qty, 0), c.unit_cost,
           ROUND((l.issued_qty - ISNULL(a.returned_qty, 0)) * ISNULL(c.unit_cost, 0), 2)
    FROM dbo.nt_stock_request_items l
    JOIN dbo.nt_stock_requests r ON r.request_sno = l.request_sno
    JOIN dbo.nt_inventory_items i ON i.item_sno = l.item_sno
    JOIN dbo.product_master p ON p.prod_sno = i.prod_sno
    JOIN dbo.subcategory_master sc ON sc.subcat_sno = p.subcat_sno AND sc.subcat_stock_type = 'Asset'
    LEFT JOIN #Cost c ON c.item_sno = l.item_sno
    LEFT JOIN dbo.dept_master dp ON dp.dept_sno = r.dept_sno
    OUTER APPLY (
        SELECT ISNULL(SUM(CASE WHEN q.request_type = 'RETURN'  AND q.status NOT IN ('Rejected', 'Cancelled') THEN q.qty END), 0) AS returned_qty,
               ISNULL(SUM(CASE WHEN q.request_type = 'SERVICE' AND q.status NOT IN ('Rejected', 'Cancelled', 'Completed') THEN q.qty END), 0) AS service_qty
        FROM dbo.nt_asset_requests q WHERE q.sr_item_sno = l.sr_item_sno
    ) a
    WHERE l.issued_qty > 0
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = r.com_sno AND (h.div_sno IS NULL OR h.div_sno = r.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = r.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = r.dept_sno));

    -- ── invoices = expenses ──────────────────────────────────────────────────────────────────────
    CREATE TABLE #Exp (invoice_sno INT PRIMARY KEY, invoice_no VARCHAR(30) NULL, vendor_invoice_no VARCHAR(50) NULL, vendor_sno INT NULL, vendor_name NVARCHAR(100) NULL,
                       po_basic_sno INT NULL, po_no VARCHAR(50) NULL, invoice_date DATE NULL, due_date DATE NULL, expense_class VARCHAR(10) NOT NULL,
                       kind VARCHAR(14) NOT NULL, what NVARCHAR(300) NULL, dept_name VARCHAR(50) NULL, amount DECIMAL(18,2) NOT NULL,
                       paid DECIMAL(18,2) NOT NULL, in_payment DECIMAL(18,2) NOT NULL);
    INSERT INTO #Exp (invoice_sno, invoice_no, vendor_invoice_no, vendor_sno, vendor_name, po_basic_sno, po_no, invoice_date, due_date, expense_class, kind, what, dept_name,
                      amount, paid, in_payment)
    SELECT iv.invoice_sno, iv.invoice_no, iv.vendor_invoice_no, iv.vendor_sno, k.company_name, iv.po_basic_sno, po.po_no, iv.invoice_date, iv.due_date,
           CASE WHEN iv.invoice_type = 'SERVICE' OR (iv.invoice_type = 'COMPOSITE' AND po.is_service = 1) THEN 'Service' ELSE 'Product' END,
           CASE WHEN po.is_recurring = 1 THEN 'RECURRING' ELSE 'NON_RECURRING' END,
           w.what, dp.dept_name, ISNULL(iv.invoice_amount, 0),
           ISNULL(pa.paid, 0), ISNULL(pa.in_payment, 0)
    FROM dbo.invoice_info iv
    LEFT JOIN #PO po ON po.po_basic_sno = iv.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = iv.vendor_sno
    LEFT JOIN dbo.dept_master dp ON dp.dept_sno = iv.dept_sno
    OUTER APPLY (
        SELECT SUM(CASE WHEN pi.status = 'Processed' THEN pad.amount ELSE 0 END) AS paid,
               SUM(CASE WHEN pi.status IN ('Pending Approval', 'Approved') THEN pad.amount ELSE 0 END) AS in_payment
        FROM dbo.invoice_allocation_details ia
        JOIN dbo.payment_allocation_details pad ON pad.invoice_alloc_sno = ia.invoice_alloc_sno
        JOIN dbo.payment_info pi ON pi.payment_sno = pad.payment_sno AND ISNULL(pi.is_active, 'Y') = 'Y'
        WHERE ia.invoice_sno = iv.invoice_sno
    ) pa
    OUTER APPLY (
        SELECT TOP 1 CAST(CASE WHEN n.cnt > 1 THEN CONCAT(n.first_name, ' + ', n.cnt - 1, ' more') ELSE n.first_name END AS NVARCHAR(300)) AS what
        FROM (SELECT MIN(COALESCE(sm.service_name, pd.prod_name, pd.specification)) AS first_name, COUNT(*) AS cnt
              FROM dbo.po_item_details pd LEFT JOIN dbo.service_master sm ON sm.service_sno = pd.service_sno
              WHERE pd.po_basic_sno = iv.po_basic_sno AND ISNULL(pd.is_active, '1') NOT IN ('N', '0')) n
    ) w
    WHERE ISNULL(iv.is_active, 'Y') = 'Y'
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = iv.com_sno AND (h.div_sno IS NULL OR h.div_sno = iv.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = iv.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = iv.dept_sno));

    -- ── payments ─────────────────────────────────────────────────────────────────────────────────
    CREATE TABLE #Pay (payment_sno INT PRIMARY KEY, payment_no VARCHAR(30) NULL, vendor_name NVARCHAR(100) NULL, payment_date DATE NULL, stage VARCHAR(10) NOT NULL,
                       payment_type VARCHAR(10) NULL, mode VARCHAR(10) NULL, status VARCHAR(20) NULL, bank_status VARCHAR(10) NULL, utr_no VARCHAR(40) NULL,
                       batch_no VARCHAR(30) NULL, dept_name VARCHAR(50) NULL, amount DECIMAL(18,2) NOT NULL, event_at DATETIME NULL);
    INSERT INTO #Pay (payment_sno, payment_no, vendor_name, payment_date, stage, payment_type, mode, status, bank_status, utr_no, batch_no, dept_name, amount, event_at)
    SELECT p.payment_sno, p.payment_no, k.company_name, p.payment_date,
           CASE p.status WHEN 'Pending Approval' THEN 'WAITING' WHEN 'Approved' THEN 'APPROVED' ELSE 'SENT' END,
           ISNULL(p.payment_type, 'BILL'), p.mode, p.status, bi.bank_status, bi.utr_no, pb.batch_no, dp.dept_name,
           CAST(ISNULL(p.net_paid, p.amount) AS DECIMAL(18,2)), COALESCE(p.processed_at, p.approved_at, p.created_date)
    FROM dbo.payment_info p
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = p.vendor_sno
    LEFT JOIN dbo.dept_master dp ON dp.dept_sno = p.dept_sno
    LEFT JOIN dbo.payment_batch pb ON pb.batch_sno = p.batch_sno
    OUTER APPLY (SELECT TOP 1 x.bank_status, x.utr_no FROM dbo.payment_batch_item x WHERE x.payment_sno = p.payment_sno ORDER BY x.batch_item_sno DESC) bi
    WHERE ISNULL(p.is_active, 'Y') = 'Y' AND p.status IN ('Pending Approval', 'Approved', 'Processed')
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = p.com_sno AND (h.div_sno IS NULL OR h.div_sno = p.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = p.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = p.dept_sno));

    -- ── budgets (company + department only) ──────────────────────────────────────────────────────
    CREATE TABLE #Bud (bud_sno INT PRIMARY KEY, bud_code VARCHAR(100) NULL, dept_name VARCHAR(50) NULL, bud_from DATE NULL, bud_to DATE NULL, is_expired BIT NOT NULL,
                       budget DECIMAL(18,2) NOT NULL, used DECIMAL(18,2) NOT NULL, remaining DECIMAL(18,2) NOT NULL, po_count INT NOT NULL);
    INSERT INTO #Bud (bud_sno, bud_code, dept_name, bud_from, bud_to, is_expired, budget, used, remaining, po_count)
    SELECT b.bud_sno, b.bud_code, dp.dept_name, b.bud_from, b.bud_to, CASE WHEN b.bud_to < @Today THEN 1 ELSE 0 END,
           ISNULL(b.bud_value_request, 0), ISNULL(u.used, 0),
           COALESCE(b.bud_remaining_value, ISNULL(b.bud_value_request, 0) - ISNULL(u.used, 0)), ISNULL(u.cnt, 0)
    FROM dbo.budget_master b
    LEFT JOIN dbo.dept_master dp ON dp.dept_sno = b.dept_sno
    OUTER APPLY (SELECT SUM(p.value) AS used, COUNT(*) AS cnt FROM #PO p WHERE p.budget_sno = b.bud_sno AND p.status IN ('A', 'P')) u
    WHERE ISNULL(b.is_active, 'Y') = 'Y'
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = b.com_sno AND (h.dept_sno IS NULL OR h.dept_sno = b.dept_sno));

    -- ── recurring service agreements ─────────────────────────────────────────────────────────────
    CREATE TABLE #Agr (agreement_sno INT PRIMARY KEY, agreement_no VARCHAR(30) NULL, vendor_name NVARCHAR(100) NULL, service_name NVARCHAR(150) NULL, cadence_name NVARCHAR(100) NULL,
                       dept_name VARCHAR(50) NULL, cycle_amount DECIMAL(18,2) NOT NULL, period_start DATE NULL, period_end DATE NULL, status CHAR(1) NULL,
                       cycles INT NOT NULL, billed DECIMAL(18,2) NOT NULL);
    INSERT INTO #Agr (agreement_sno, agreement_no, vendor_name, service_name, cadence_name, dept_name, cycle_amount, period_start, period_end, status, cycles, billed)
    SELECT a.agreement_sno, a.agreement_no, k.company_name, sm.service_name, rc.cadence_name, dp.dept_name,
           CAST(ISNULL(a.rate_amount, 0) * ISNULL(NULLIF(a.qty, 0), 1) AS DECIMAL(18,2)), a.period_start_date, a.period_end_date, a.status,
           ISNULL(cy.cycles, 0), ISNULL(cy.billed, 0)
    FROM dbo.service_agreement a
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = a.vendor_sno
    LEFT JOIN dbo.service_master sm ON sm.service_sno = a.service_sno
    LEFT JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = a.recurrence_cadence_sno
    LEFT JOIN dbo.dept_master dp ON dp.dept_sno = a.dept_sno
    OUTER APPLY (
        SELECT COUNT(DISTINCT c.cycle_sno) AS cycles,
               (SELECT SUM(e.amount) FROM #Exp e WHERE e.po_basic_sno IN (SELECT c2.po_basic_sno FROM dbo.service_po_cycle c2 WHERE c2.agreement_sno = a.agreement_sno AND c2.po_basic_sno IS NOT NULL)) AS billed
        FROM dbo.service_po_cycle c WHERE c.agreement_sno = a.agreement_sno
    ) cy
    WHERE ISNULL(a.is_active, 'Y') = 'Y' AND a.status = 'A'
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = a.com_sno AND (h.div_sno IS NULL OR h.div_sno = a.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = a.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = a.dept_sno));

    -- ═════════════════════════ result sets ═════════════════════════

    -- 1. meta
    SELECT @Today AS as_of, @MonthStart AS month_start, CASE WHEN EXISTS (SELECT 1 FROM #H) THEN 0 ELSE 1 END AS no_scope, (SELECT COUNT(*) FROM #H) AS scope_rows;

    -- 2. kpi (one row)
    SELECT
        -- inventory
        (SELECT COUNT(*) FROM #Inv)                                                     AS inv_items,
        (SELECT ISNULL(SUM(current_stock), 0) FROM #Inv)                                AS inv_qty,
        (SELECT ISNULL(SUM(value), 0) FROM #Inv)                                        AS inv_value,
        (SELECT COUNT(*) FROM #Inv WHERE current_stock > 0 AND unit_cost IS NULL)       AS inv_unpriced_items,
        (SELECT COUNT(*) FROM #Inv WHERE current_stock > 0)                             AS inv_in_stock_items,
        -- assets
        (SELECT ISNULL(SUM(held_qty), 0) FROM #Asset)                                   AS asset_qty,
        (SELECT ISNULL(SUM(held_qty - service_qty), 0) FROM #Asset)                     AS asset_in_use_qty,
        (SELECT ISNULL(SUM(service_qty), 0) FROM #Asset)                                AS asset_service_qty,
        (SELECT ISNULL(SUM(value), 0) FROM #Asset)                                      AS asset_value,
        (SELECT COUNT(DISTINCT item_sno) FROM #Asset WHERE held_qty > 0)                AS asset_kinds,
        (SELECT COUNT(DISTINCT item_sno) FROM #Asset WHERE held_qty > 0 AND unit_cost IS NULL) AS asset_unpriced_kinds,
        -- PR
        (SELECT COUNT(*) FROM #PR)                                                      AS pr_total,
        (SELECT COUNT(*) FROM #PR WHERE reg_date >= @MonthStart)                        AS pr_month,
        (SELECT COUNT(*) FROM #PR WHERE status = 'P')                                   AS pr_pending,
        (SELECT COUNT(*) FROM #PR WHERE status = 'A')                                   AS pr_approved,
        (SELECT COUNT(*) FROM #PR WHERE is_service = 0)                                 AS pr_product,
        (SELECT COUNT(*) FROM #PR WHERE is_service = 1)                                 AS pr_service,
        (SELECT ISNULL(SUM(value), 0) FROM #PR)                                         AS pr_value,
        -- PO
        (SELECT COUNT(*) FROM #PO)                                                      AS po_total,
        (SELECT COUNT(*) FROM #PO WHERE po_date >= @MonthStart)                         AS po_month,
        (SELECT COUNT(*) FROM #PO WHERE status = 'P')                                   AS po_pending,
        (SELECT ISNULL(SUM(value), 0) FROM #PO)                                         AS po_value,
        (SELECT COUNT(*) FROM #PO WHERE is_service = 0)                                 AS po_product,
        (SELECT ISNULL(SUM(value), 0) FROM #PO WHERE is_service = 0)                    AS po_product_value,
        (SELECT COUNT(*) FROM #PO WHERE is_service = 1)                                 AS po_service,
        (SELECT ISNULL(SUM(value), 0) FROM #PO WHERE is_service = 1)                    AS po_service_value,
        -- gate entries
        (SELECT COUNT(*) FROM #GE)                                                      AS gate_total,
        (SELECT COUNT(*) FROM #GE WHERE received_date = @Today)                         AS gate_today,
        (SELECT COUNT(*) FROM #GE WHERE received_date >= @MonthStart)                   AS gate_month,
        (SELECT COUNT(*) FROM #GE WHERE status = 'In')                                  AS gate_waiting_grn,
        (SELECT COUNT(*) FROM #GE WHERE status = 'GRN Done')                            AS gate_grn_done,
        -- GRN
        (SELECT COUNT(*) FROM #GRN WHERE status IN ('Received', 'Approved'))            AS grn_done,
        (SELECT COUNT(*) FROM #GRN WHERE status IN ('Received', 'Approved') AND received_date >= @MonthStart) AS grn_month,
        (SELECT COUNT(*) FROM #GRN WHERE status = 'Pending Approval')                   AS grn_pending,
        (SELECT COUNT(*) FROM #GRN WHERE status = 'Approved')                           AS grn_approved,
        (SELECT ISNULL(SUM(value), 0) FROM #GRN WHERE status IN ('Received', 'Approved')) AS grn_value,
        -- payments
        (SELECT COUNT(*) FROM #Pay WHERE stage = 'WAITING')                             AS pay_waiting_count,
        (SELECT ISNULL(SUM(amount), 0) FROM #Pay WHERE stage = 'WAITING')               AS pay_waiting_amount,
        (SELECT COUNT(*) FROM #Pay WHERE stage = 'APPROVED')                            AS pay_approved_count,
        (SELECT ISNULL(SUM(amount), 0) FROM #Pay WHERE stage = 'APPROVED')              AS pay_approved_amount,
        (SELECT COUNT(*) FROM #Pay WHERE stage = 'SENT')                                AS pay_sent_count,
        (SELECT ISNULL(SUM(amount), 0) FROM #Pay WHERE stage = 'SENT')                  AS pay_sent_amount,
        (SELECT COUNT(*) FROM #Pay WHERE stage = 'SENT' AND bank_status = 'PAID')       AS pay_bank_paid_count,
        (SELECT ISNULL(SUM(amount), 0) FROM #Pay WHERE stage = 'SENT' AND bank_status = 'PAID') AS pay_bank_paid_amount,
        (SELECT COUNT(*) FROM #Pay WHERE stage = 'SENT' AND bank_status = 'RETURNED')   AS pay_bank_returned_count,
        (SELECT COUNT(*) FROM #Pay WHERE stage = 'SENT' AND ISNULL(bank_status, 'PENDING') = 'PENDING') AS pay_bank_pending_count,
        (SELECT COUNT(*) FROM #Exp WHERE amount - paid - in_payment > 0.5)              AS bills_unpaid_count,
        (SELECT ISNULL(SUM(amount - paid - in_payment), 0) FROM #Exp WHERE amount - paid - in_payment > 0.5) AS bills_unpaid_amount,
        -- budget
        (SELECT COUNT(*) FROM #Bud)                                                     AS bud_count,
        (SELECT COUNT(*) FROM #Bud WHERE is_expired = 0)                                AS bud_running_count,
        (SELECT ISNULL(SUM(budget), 0) FROM #Bud WHERE is_expired = 0)                  AS bud_running_budget,
        (SELECT ISNULL(SUM(used), 0) FROM #Bud WHERE is_expired = 0)                    AS bud_running_used,
        (SELECT ISNULL(SUM(remaining), 0) FROM #Bud WHERE is_expired = 0)               AS bud_running_remaining,
        (SELECT ISNULL(SUM(budget), 0) FROM #Bud)                                       AS bud_all_budget,
        (SELECT ISNULL(SUM(used), 0) FROM #Bud)                                         AS bud_all_used,
        (SELECT ISNULL(SUM(remaining), 0) FROM #Bud)                                    AS bud_all_remaining,
        (SELECT COUNT(*) FROM #PO WHERE budget_sno IS NULL)                             AS po_without_budget,
        -- expenses
        (SELECT COUNT(*) FROM #Exp WHERE kind = 'RECURRING')                            AS exp_rec_count,
        (SELECT ISNULL(SUM(amount), 0) FROM #Exp WHERE kind = 'RECURRING')              AS exp_rec_amount,
        (SELECT ISNULL(SUM(paid), 0) FROM #Exp WHERE kind = 'RECURRING')                AS exp_rec_paid,
        (SELECT ISNULL(SUM(amount), 0) FROM #Exp WHERE kind = 'RECURRING' AND invoice_date >= @MonthStart) AS exp_rec_month,
        (SELECT COUNT(*) FROM #Exp WHERE kind = 'NON_RECURRING')                        AS exp_non_count,
        (SELECT ISNULL(SUM(amount), 0) FROM #Exp WHERE kind = 'NON_RECURRING')          AS exp_non_amount,
        (SELECT ISNULL(SUM(paid), 0) FROM #Exp WHERE kind = 'NON_RECURRING')            AS exp_non_paid,
        (SELECT ISNULL(SUM(amount), 0) FROM #Exp WHERE kind = 'NON_RECURRING' AND invoice_date >= @MonthStart) AS exp_non_month,
        (SELECT COUNT(*) FROM #Agr)                                                     AS agreements_active,
        (SELECT ISNULL(SUM(cycle_amount), 0) FROM #Agr)                                 AS agreements_cycle_amount;

    -- 3. monthly trend (last 12 months, oldest first)
    SELECT m.month_start,
           (SELECT COUNT(*) FROM #PR  x WHERE x.reg_date      >= m.month_start AND x.reg_date      < DATEADD(MONTH, 1, m.month_start))                         AS pr_count,
           (SELECT COUNT(*) FROM #PO  x WHERE x.po_date       >= m.month_start AND x.po_date       < DATEADD(MONTH, 1, m.month_start))                         AS po_count,
           (SELECT ISNULL(SUM(x.value), 0) FROM #PO x WHERE x.po_date >= m.month_start AND x.po_date < DATEADD(MONTH, 1, m.month_start))                         AS po_value,
           (SELECT COUNT(*) FROM #GE  x WHERE x.received_date >= m.month_start AND x.received_date < DATEADD(MONTH, 1, m.month_start))                         AS gate_count,
           (SELECT COUNT(*) FROM #GRN x WHERE x.status IN ('Received', 'Approved') AND x.received_date >= m.month_start AND x.received_date < DATEADD(MONTH, 1, m.month_start)) AS grn_count,
           (SELECT ISNULL(SUM(x.amount), 0) FROM #Exp x WHERE x.kind = 'RECURRING'     AND x.invoice_date >= m.month_start AND x.invoice_date < DATEADD(MONTH, 1, m.month_start)) AS exp_recurring,
           (SELECT ISNULL(SUM(x.amount), 0) FROM #Exp x WHERE x.kind = 'NON_RECURRING' AND x.invoice_date >= m.month_start AND x.invoice_date < DATEADD(MONTH, 1, m.month_start)) AS exp_non_recurring,
           (SELECT ISNULL(SUM(x.amount), 0) FROM #Pay x WHERE x.stage = 'SENT' AND CAST(x.event_at AS DATE) >= m.month_start AND CAST(x.event_at AS DATE) < DATEADD(MONTH, 1, m.month_start)) AS pay_sent
    FROM (SELECT DATEADD(MONTH, n.n, @TrendFrom) AS month_start FROM (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9),(10),(11)) n(n)) m
    ORDER BY m.month_start;

    -- 4. breakdowns (section, label, count, amount) - the UI picks what it needs by section
    SELECT section, label, cnt, amount, sort_order FROM (
        SELECT 'pr_status' AS section, CASE status WHEN 'A' THEN 'Approved' WHEN 'P' THEN 'Pending approval' WHEN 'R' THEN 'Rejected' ELSE ISNULL(status, 'Unknown') END AS label,
               COUNT(*) AS cnt, SUM(value) AS amount, MIN(CASE status WHEN 'P' THEN 1 WHEN 'A' THEN 2 ELSE 3 END) AS sort_order
        FROM #PR GROUP BY status
        UNION ALL
        SELECT 'po_status', CASE status WHEN 'A' THEN 'Approved' WHEN 'P' THEN 'Pending approval' WHEN 'R' THEN 'Rejected' ELSE ISNULL(status, 'Unknown') END,
               COUNT(*), SUM(value), MIN(CASE status WHEN 'P' THEN 1 WHEN 'A' THEN 2 ELSE 3 END)
        FROM #PO GROUP BY status
        UNION ALL
        SELECT 'po_type', CASE po_type WHEN 'ONE_TIME' THEN 'One-time' WHEN 'RECURRING' THEN 'Recurring' WHEN 'STANDING' THEN 'Standing (blanket)' ELSE po_type END,
               COUNT(*), SUM(value), MIN(CASE po_type WHEN 'ONE_TIME' THEN 1 WHEN 'RECURRING' THEN 2 ELSE 3 END)
        FROM #PO GROUP BY po_type
        UNION ALL
        SELECT 'gate_status', ISNULL(status, 'Unknown'), COUNT(*), NULL, MIN(CASE status WHEN 'In' THEN 1 WHEN 'GRN Done' THEN 2 ELSE 3 END)
        FROM #GE GROUP BY status
        UNION ALL
        SELECT 'grn_status', CASE status WHEN 'Received' THEN 'Received' WHEN 'Approved' THEN 'Approved' WHEN 'Pending Approval' THEN 'Pending approval' ELSE ISNULL(status, 'Unknown') END,
               COUNT(*), SUM(value), MIN(CASE status WHEN 'Pending Approval' THEN 1 WHEN 'Received' THEN 2 ELSE 3 END)
        FROM #GRN GROUP BY status
        UNION ALL
        SELECT 'pay_type', CASE payment_type WHEN 'ADVANCE' THEN 'Advance' ELSE 'Bill payment' END + ' - ' +
               CASE stage WHEN 'WAITING' THEN 'waiting' WHEN 'APPROVED' THEN 'approved' ELSE 'sent' END,
               COUNT(*), SUM(amount), MIN(CASE stage WHEN 'WAITING' THEN 1 WHEN 'APPROVED' THEN 2 ELSE 3 END)
        FROM #Pay GROUP BY payment_type, stage
        UNION ALL
        SELECT 'stock_type', stock_type, COUNT(*), SUM(value), MIN(CASE stock_type WHEN 'Regular' THEN 1 WHEN 'Perishable' THEN 2 WHEN 'Asset' THEN 3 ELSE 4 END)
        FROM #Inv GROUP BY stock_type
        UNION ALL
        SELECT 'exp_split', CASE kind WHEN 'RECURRING' THEN 'Recurring' ELSE 'Non-recurring' END + ' - ' + expense_class, COUNT(*), SUM(amount),
               MIN(CASE kind WHEN 'RECURRING' THEN 1 ELSE 3 END + CASE expense_class WHEN 'Service' THEN 0 ELSE 1 END)
        FROM #Exp GROUP BY kind, expense_class
    ) b ORDER BY section, sort_order, label;

    -- 5. top stock lines by value
    SELECT TOP (10) item_sno, item_code, item_name, uom, stock_type, category, dept_name, current_stock, unit_cost, value
    FROM #Inv WHERE current_stock > 0 ORDER BY value DESC, current_stock DESC, item_name;

    -- 6. assets by department
    SELECT ISNULL(dept_name, 'No department') AS dept_name, SUM(held_qty) AS qty, SUM(held_qty - service_qty) AS in_use_qty, SUM(service_qty) AS service_qty,
           SUM(value) AS value, COUNT(DISTINCT item_sno) AS kinds
    FROM #Asset WHERE held_qty > 0 GROUP BY ISNULL(dept_name, 'No department') ORDER BY SUM(value) DESC, SUM(held_qty) DESC;

    -- 7. budgets
    SELECT bud_sno, bud_code, dept_name, bud_from, bud_to, is_expired, budget, used, remaining, po_count FROM #Bud ORDER BY is_expired, bud_to DESC, bud_sno DESC;

    -- 8. payments (every non-final stage + the latest sent ones, newest first)
    SELECT TOP (300) payment_sno, payment_no, vendor_name, payment_date, stage, payment_type, mode, status, bank_status, utr_no, batch_no, dept_name, amount, event_at
    FROM #Pay ORDER BY CASE stage WHEN 'WAITING' THEN 1 WHEN 'APPROVED' THEN 2 ELSE 3 END, event_at DESC, payment_sno DESC;

    -- 9. expenses (invoices), newest first
    SELECT TOP (500) invoice_sno, invoice_no, vendor_invoice_no, vendor_name, po_no, invoice_date, due_date, expense_class, kind, what, dept_name, amount, paid, in_payment,
           CAST(amount - paid - in_payment AS DECIMAL(18,2)) AS unpaid
    FROM #Exp ORDER BY invoice_date DESC, invoice_sno DESC;

    -- 10. expenses by vendor (top 8 per kind)
    SELECT kind, vendor_name, cnt, amount, paid FROM (
        SELECT kind, ISNULL(vendor_name, 'Unknown vendor') AS vendor_name, COUNT(*) AS cnt, SUM(amount) AS amount, SUM(paid) AS paid,
               ROW_NUMBER() OVER (PARTITION BY kind ORDER BY SUM(amount) DESC) AS rn
        FROM #Exp GROUP BY kind, ISNULL(vendor_name, 'Unknown vendor')
    ) v WHERE rn <= 8 ORDER BY kind, amount DESC;

    -- 11. recurring service agreements
    SELECT agreement_sno, agreement_no, vendor_name, service_name, cadence_name, dept_name, cycle_amount, period_start, period_end, cycles, billed
    FROM #Agr ORDER BY billed DESC, agreement_no;
END;
GO

-- ============================================================
-- 59_asset_tags_exclude_perishable.sql   (Non_trade_Dev)
-- GRN Asset Tags: only product lines (prod_sno set) whose subcategory stock type is
-- Regular or Asset get tags. Perishable lines are skipped everywhere
-- (unit count on the GRN list, tag generation, tag listing).
-- Re-runnable.
-- ============================================================

-- approved GRNs with how many taggable units / tags each has
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNsForAssetTags
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.grn_basic_sno,
           'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
           b.po_basic_sno, p.po_df_no AS po_no, k.company_name AS vendor_name,
           CONVERT(VARCHAR(10), b.received_date, 120) AS received_date,
           CONVERT(VARCHAR(30), b.approved_at, 120) AS approved_at,
           b.com_sno, b.div_sno, b.brn_sno, b.dept_sno,
           (SELECT COUNT(*) FROM dbo.grn_item_details gi
             WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y'
               AND gi.prod_sno IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM dbo.product_master pm
                                 JOIN dbo.subcategory_master sc ON sc.subcat_sno = pm.subcat_sno
                                WHERE pm.prod_sno = gi.prod_sno AND sc.subcat_stock_type = 'Perishable')) AS item_count,
           (SELECT ISNULL(SUM(CASE WHEN gi.received_qty - ISNULL(gi.rejected_qty, 0) >= 1
                                   THEN CAST(FLOOR(gi.received_qty - ISNULL(gi.rejected_qty, 0)) AS INT) ELSE 0 END), 0)
              FROM dbo.grn_item_details gi
             WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y'
               AND gi.prod_sno IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM dbo.product_master pm
                                 JOIN dbo.subcategory_master sc ON sc.subcat_sno = pm.subcat_sno
                                WHERE pm.prod_sno = gi.prod_sno AND sc.subcat_stock_type = 'Perishable')) AS unit_count,
           (SELECT COUNT(*) FROM dbo.grn_asset_tags t WHERE t.grn_basic_sno = b.grn_basic_sno) AS tag_count
    FROM dbo.grn_basic_info b
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = b.vendor_sno
    WHERE b.is_active = 'Y' AND b.status IN ('Approved', 'Received')
    ORDER BY b.grn_basic_sno DESC;
END
GO

-- =============================================================================
-- 98_inventory_stock_level_product_match.sql
-- Database: Non_trade_Dev (MSSQL)
--
-- Problem
-- -------
-- A Product Stock Level Master row (backend-stpl/sql/65_product_stock_level_master.sql)
-- is entered for one product at one Company/Division/Branch (or one warehouse
-- location). sp_nt_GetInventoryItems only attached that row to an inventory
-- line whose own com/div/brn (or location) fell inside that scope. Inventory is
-- bucketed per com/div/brn/dept (item_code "AUTO-<prod>-B<brn>-D<dept>", see
-- 34_inventory_dept_scope_fix.sql), so the same product usually has several
-- inventory lines — and a master row set for one scope never reached the lines
-- of the same product held under another branch/department. Live example
-- (Dev): Pressure Cooker (CG00001) has a master row for 1/3/4 (min 10, max 100,
-- ROL 30) but its three stock lines sit at 1/1/1, 14/14/13 and 1/1/1/D1 — none
-- of them showed the policy, so the Status badge / Min / Max / ROL ignored it.
--
-- Fix
-- ---
-- The item_code's branch/department suffix is only an inventory bucket, not
-- part of the product's identity. The product (prod_sno <-> product code) is
-- what the master is about, so when no master row matches the line's own scope
-- the lookup now falls back to the same product's active master row anyway.
--
-- Precedence is unchanged where a scope DOES match — a policy set for the
-- line's own scope always wins over a policy borrowed from another scope:
--     LOCATION match (100) > branch (3) > division (2) > company (1)
--   > same product, other scope (0, new) — ties broken by the closest org:
--     same company, then same division, then the most recently created row.
--
-- Additive result columns (nothing removed or renamed):
--   master_match  'SCOPE' (row matched the line's own scope, the previous
--                 behaviour) | 'PRODUCT' (borrowed on product code alone) |
--                 NULL (the product has no master row at all)
--   master_sno    which master row decided it — the Inventory screen merges the
--                 several lines of one product into a single record and uses it
--                 to apply each master policy once, not once per line
--   prod_code     the product code (CG00001), shown instead of the per-bucket
--                 "AUTO-1-B1-D1" item code once lines are merged
-- Everything else in the result set and every filter is exactly as in the live
-- procedure (pulled with OBJECT_DEFINITION() before editing; the
-- 29/30/31/34 copies on disk are older).
-- =============================================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetInventoryItems
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @category  VARCHAR(50)  = NULL;
    DECLARE @warehouse VARCHAR(100) = NULL;
    DECLARE @status    VARCHAR(20)  = NULL;
    DECLARE @com_sno   INT          = NULL;
    DECLARE @div_sno   INT          = NULL;
    DECLARE @brn_sno   INT          = NULL;
    DECLARE @dept_sno  INT          = NULL;
    DECLARE @exclude_non_regular BIT = 0;
    DECLARE @HierarchyJson NVARCHAR(MAX) = NULL;

    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @category  = JSON_VALUE(@jsonInput, '$.category');
        SET @warehouse = JSON_VALUE(@jsonInput, '$.warehouse');
        SET @status    = JSON_VALUE(@jsonInput, '$.status');
        SET @com_sno   = JSON_VALUE(@jsonInput, '$.com_sno');
        SET @div_sno   = JSON_VALUE(@jsonInput, '$.div_sno');
        SET @brn_sno   = JSON_VALUE(@jsonInput, '$.brn_sno');
        SET @dept_sno  = JSON_VALUE(@jsonInput, '$.dept_sno');
        SET @exclude_non_regular = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.exclude_non_regular') AS BIT), 0);
        SET @HierarchyJson = JSON_QUERY(@jsonInput, '$.hierarchy');
    END

    SELECT
        i.item_sno, i.item_code, i.item_name, i.category, i.sub_category, i.uom,
        i.current_stock, i.min_stock, i.max_stock, i.reorder_qty, i.warehouse,
        i.location AS location_code,
        wl.location_name,
        i.cost_price, i.selling_price, i.status, i.hsn_code, i.description, i.prod_sno,
        pm.prod_code,
        i.com_sno, c.com_name,
        i.div_sno, dv.div_name,
        i.brn_sno, br.brn_name,
        i.dept_sno, dp.dept_name,
        sl.stock_level_sno AS master_sno,
        sl.min_qty       AS master_min_qty,
        sl.max_qty       AS master_max_qty,
        sl.reorder_level AS master_reorder_level,
        sl.scope_type    AS master_scope_type,
        CASE WHEN sl.match_rank IS NULL THEN NULL
             WHEN sl.match_rank > 0     THEN 'SCOPE'
             ELSE 'PRODUCT' END AS master_match,
        scm.subcat_stock_type,
        scm.perishable_days,
        CONVERT(VARCHAR(10), lr.last_received_date, 120) AS last_received_date,
        CASE WHEN lr.last_received_date IS NOT NULL
             THEN DATEDIFF(DAY, lr.last_received_date, GETDATE())
             ELSE NULL END AS days_since_last_received,
        CASE WHEN scm.subcat_stock_type = 'Perishable'
                  AND scm.perishable_days IS NOT NULL
                  AND i.current_stock > 0
                  AND lr.last_received_date IS NOT NULL
                  AND DATEDIFF(DAY, lr.last_received_date, GETDATE()) > scm.perishable_days
             THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS is_expiry_stock,
        CONVERT(VARCHAR(30), i.created_at, 120) AS created_at,
        CONVERT(VARCHAR(30), i.updated_at, 120) AS updated_at
    FROM dbo.nt_inventory_items i
    LEFT JOIN dbo.company_master c   ON c.com_sno  = i.com_sno
    LEFT JOIN dbo.division_master dv ON dv.div_sno = i.div_sno
    LEFT JOIN dbo.branch_master br   ON br.brn_sno = i.brn_sno
    LEFT JOIN dbo.dept_master dp     ON dp.dept_sno = i.dept_sno
    LEFT JOIN dbo.product_master pm      ON pm.prod_sno   = i.prod_sno
    LEFT JOIN dbo.subcategory_master scm ON scm.subcat_sno = pm.subcat_sno
    LEFT JOIN dbo.warehouse_location_master wl ON wl.location_code = i.location
    OUTER APPLY (
        -- Every active master row for THIS product is a candidate; rows that
        -- fit the line's own scope rank above rows borrowed from another scope.
        SELECT TOP 1
            p.stock_level_sno, p.min_qty, p.max_qty, p.reorder_level, p.scope_type,
            CASE
                WHEN p.scope_type = 'LOCATION'
                     AND wl.location_sno IS NOT NULL AND p.location_sno = wl.location_sno THEN 100
                WHEN p.scope_type = 'ORG' AND p.com_sno = i.com_sno
                     AND (p.div_sno IS NULL OR p.div_sno = i.div_sno)
                     AND (p.brn_sno IS NULL OR p.brn_sno = i.brn_sno) THEN
                    CASE WHEN p.brn_sno IS NOT NULL THEN 3
                         WHEN p.div_sno IS NOT NULL THEN 2
                         ELSE 1 END
                ELSE 0
            END AS match_rank
        FROM dbo.product_stock_level_master p
        WHERE i.prod_sno IS NOT NULL
          AND p.prod_sno = i.prod_sno
          AND p.is_active = 'Y'
        ORDER BY
            match_rank DESC,
            CASE WHEN p.com_sno = i.com_sno THEN 1 ELSE 0 END DESC,
            CASE WHEN p.div_sno = i.div_sno THEN 1 ELSE 0 END DESC,
            p.stock_level_sno DESC
    ) sl
    OUTER APPLY (
        SELECT MAX(gb.received_date) AS last_received_date
        FROM dbo.grn_item_details gi
        JOIN dbo.grn_basic_info gb ON gb.grn_basic_sno = gi.grn_basic_sno
        WHERE i.prod_sno IS NOT NULL
          AND gi.prod_sno = i.prod_sno
          AND gi.is_active = 'Y'
          AND gb.is_active = 'Y'
    ) lr
    WHERE (@category  IS NULL OR i.category  = @category)
      AND (@warehouse IS NULL OR i.warehouse = @warehouse)
      AND (@status    IS NULL OR i.status    = @status)
      AND (@com_sno   IS NULL OR i.com_sno   = @com_sno)
      AND (@div_sno   IS NULL OR i.div_sno   = @div_sno)
      AND (@brn_sno   IS NULL OR i.brn_sno   = @brn_sno)
      AND (@dept_sno  IS NULL OR i.dept_sno  = @dept_sno)
      AND (@exclude_non_regular = 0 OR ISNULL(scm.subcat_stock_type, 'Regular') NOT IN ('Asset', 'Perishable'))
      AND (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno') h
                WHERE h.com_sno = i.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = i.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = i.brn_sno)
                  AND (h.dept_sno IS NULL OR h.dept_sno = i.dept_sno)
          )
      )
    ORDER BY i.item_sno DESC;
END;
GO
