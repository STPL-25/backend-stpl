-- ── sp_nt_CreateAssetRequest ──────────────────────────────────────────────
-- @jsonInput: { request_type, sr_item_sno, qty, reason, raised_by, raised_by_name, supplier_sno?,
--               payment_applicable?, est_amount?, service_mode?, service_vendor?, expected_return_date? }
CREATE     PROCEDURE dbo.sp_nt_CreateAssetRequest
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
        JOIN dbo.subcategory_master sc ON sc.subcat_sno = p.subcat_sno AND sc.subcat_stock_type = 'Non-Regular'
        WHERE l.sr_item_sno = @sr_item AND l.issued_qty > 0;

        IF @stock_req IS NULL THROW 53002, 'This item is not a Non-Regular issued asset.', 1;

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