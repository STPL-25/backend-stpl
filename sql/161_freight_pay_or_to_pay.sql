-- 161: Freight "Pay" / "To Pay" on Supplier Quotations and RFQ responses.
--
-- Pay    = the freight is billed: it is part of the bill (freight amount + GST % on it, as before).
-- To Pay = the receiver pays the transporter directly, so NOTHING is billed for freight: the freight amount and its
--          GST % are forced to 0 server-side and the screens hide those two fields.
--
-- * New column freight_type VARCHAR(10) NOT NULL DEFAULT 'PAY' (CHECK 'PAY' / 'TO_PAY') on supplier_quotation_info and
--   rfq_response. Every existing row becomes 'PAY', i.e. behaves exactly as before.
-- * sp_nt_CreateSupplierQuotation / sp_nt_UpdateSupplierQuotation store it (Update keeps the stored value when the client
--   sends none).  sp_nt_SubmitRfqResponse stores it on the supplier's version; sp_nt_TakeRfqResponse carries it to the quotation.
-- * Read side: sp_nt_GetQuotationsForApproval (PO approval screen/PDF), sp_nt_GetRfqDetailForSupplier (supplier form pre-fill),
--   sp_nt_GetRfqResponseVersions (buyer's RFQ response dialog). sp_nt_GetSupplierQuotations already returns sq.*.
-- * ALSO FIXED while in sp_nt_CreateSupplierQuotation: the live version (sql/143/144) never stored freight_gst_pct /
--   other_charges_gst_pct on CREATE (only Update did), so GST % typed on a NEW quotation was lost. It now stores both and
--   validates 0-100 like Update does.
-- Built from the live Dev definitions (backups: sql/backups/freight_type_2026-11-11/). Re-runnable.
IF COL_LENGTH('dbo.supplier_quotation_info', 'freight_type') IS NULL
    ALTER TABLE dbo.supplier_quotation_info ADD freight_type VARCHAR(10) NOT NULL CONSTRAINT DF_sqi_freight_type DEFAULT 'PAY';
IF COL_LENGTH('dbo.rfq_response', 'freight_type') IS NULL
    ALTER TABLE dbo.rfq_response ADD freight_type VARCHAR(10) NOT NULL CONSTRAINT DF_rfq_response_freight_type DEFAULT 'PAY';
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_sqi_freight_type')
    ALTER TABLE dbo.supplier_quotation_info ADD CONSTRAINT CK_sqi_freight_type CHECK (freight_type IN ('PAY', 'TO_PAY'));
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_rfq_response_freight_type')
    ALTER TABLE dbo.rfq_response ADD CONSTRAINT CK_rfq_response_freight_type CHECK (freight_type IN ('PAY', 'TO_PAY'));
GO
-- sp_nt_CreateSupplierQuotation: PO routed through the mapping
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateSupplierQuotation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF ISJSON(@jsonInput) <> 1
        BEGIN
            RAISERROR('Invalid JSON input.', 16, 1);
            RETURN;
        END;

        DECLARE @sq_basic_sno INT;
        DECLARE @sq_adv_sno   INT = NULL;

        DECLARE
            @pr_basic_sno             INT,
            @pr_no                    VARCHAR(50),
            @vendor_sno               INT,
            @quotation_ref_no         NVARCHAR(100),
            @quotation_date           DATE,
            @valid_upto               DATE,
            @currency_code            NVARCHAR(20),
            @payment_terms            NVARCHAR(500),
            @delivery_days            INT,
            @remarks                  NVARCHAR(1000),
            @created_by               NVARCHAR(50),
            @workflow_types_id        INT,
            @status                   NVARCHAR(50),
            @is_selected              BIT,
            @is_active                BIT,
            @com_sno                  INT,
            @div_sno                  INT,
            @brn_sno                  INT,
            @dept_sno                 INT,
            @first_approver           VARCHAR(20),
            @workflow_id              INT,
            @sq_quotation_file        NVARCHAR(500),
            @freight_charges          DECIMAL(18,2),
            @other_charges            DECIMAL(18,2),
            @freight_gst_pct          DECIMAL(5,2),
            @other_charges_gst_pct    DECIMAL(5,2),
            @freight_type             VARCHAR(10),
            @is_msme                  CHAR(1),
            @msme_type                VARCHAR(20),
            @is_intrastate            BIT,

            -- New quotation info fields
            @buyback_available         BIT,
            @buyback_value            DECIMAL(18,3),
            @advance_payment_required  BIT,
            @advance_payment_pct      DECIMAL(10,3),

            -- Advance table fields
            @adv_gst_applicable       CHAR(1),
            @adv_gst_pct              DECIMAL(10,3),
            @adv_reason               VARCHAR(200),
            @adv_note                 VARCHAR(200),
            @adv_issue_stages         NVARCHAR(MAX);

        SELECT
            @pr_basic_sno             = TRY_CAST(JSON_VALUE(@jsonInput, '$.pr_basic_sno') AS INT),
            @pr_no                    = JSON_VALUE(@jsonInput, '$.pr_no'),
            @vendor_sno               = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @quotation_ref_no         = JSON_VALUE(@jsonInput, '$.quotation_ref_no'),
            @quotation_date           = TRY_CAST(JSON_VALUE(@jsonInput, '$.quotation_date') AS DATE),
            @valid_upto               = TRY_CAST(JSON_VALUE(@jsonInput, '$.valid_upto') AS DATE),
            @currency_code            = JSON_VALUE(@jsonInput, '$.currency_code'),
            @payment_terms            = JSON_VALUE(@jsonInput, '$.payment_terms'),
            @delivery_days            = TRY_CAST(JSON_VALUE(@jsonInput, '$.delivery_days') AS INT),
            @remarks                  = JSON_VALUE(@jsonInput, '$.remarks'),
            @created_by               = JSON_VALUE(@jsonInput, '$.created_by'),
            @status                   = ISNULL(JSON_VALUE(@jsonInput, '$.status'), 'P'),
            @is_selected              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.is_selected') AS BIT), 0),
            @is_active                = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.is_active') AS BIT), 1),
            @com_sno                  = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT),
            @div_sno                  = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT),
            @brn_sno                  = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT),
            @dept_sno                 = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT),
            @sq_quotation_file        = JSON_VALUE(@jsonInput, '$.sq_quotation_file'),
            @freight_charges          = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.freight_charges') AS DECIMAL(18,2)), 0),
            @other_charges            = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.other_charges') AS DECIMAL(18,2)), 0),
            @freight_gst_pct          = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.freight_gst_pct') AS DECIMAL(5,2)), 0),
            @other_charges_gst_pct    = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.other_charges_gst_pct') AS DECIMAL(5,2)), 0),
            @freight_type             = CASE WHEN UPPER(REPLACE(REPLACE(ISNULL(JSON_VALUE(@jsonInput, '$.freight_type'), ''), ' ', '_'), '-', '_')) = 'TO_PAY' THEN 'TO_PAY' ELSE 'PAY' END,
            @is_msme                  = CASE WHEN JSON_VALUE(@jsonInput, '$.is_msme') IN ('Y','true','1') THEN 'Y' WHEN JSON_VALUE(@jsonInput, '$.is_msme') IS NULL THEN NULL ELSE 'N' END,
            @msme_type                = NULLIF(JSON_VALUE(@jsonInput, '$.msme_type'), ''),
            @is_intrastate            = TRY_CAST(CASE JSON_VALUE(@jsonInput, '$.is_intrastate') WHEN 'Y' THEN '1' WHEN 'N' THEN '0' ELSE JSON_VALUE(@jsonInput, '$.is_intrastate') END AS BIT),

            @buyback_available        = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.buyback_available') AS BIT), 0),
            @buyback_value            = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.buyback_value') AS DECIMAL(18,3)), 0),
            @advance_payment_required = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_required') AS BIT), 0),
            @advance_payment_pct      = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_pct') AS DECIMAL(10,3)), 0),

            @adv_gst_pct              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_data.gst_pct') AS DECIMAL(10,3)), 0),
            @adv_reason               = JSON_VALUE(@jsonInput, '$.advance_payment_data.reason'),
            @adv_note                 = JSON_VALUE(@jsonInput, '$.advance_payment_data.note'),
            @adv_issue_stages         = JSON_QUERY(@jsonInput, '$.advance_payment_data.stages');

        SET @adv_gst_applicable =
            CASE
                WHEN ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_data.gst_applicable') AS BIT), 0) = 1 THEN 'Y'
                ELSE 'N'
            END;

        -- MSME flag/type and intrastate-vs-interstate are NOT entered: taken from the supplier KYC and the
        -- billing company's GST (see sp_nt_GetQuotationSupplyInfo), overriding anything the client sent.
        SELECT @is_msme = si.is_msme, @msme_type = si.msme_type, @is_intrastate = si.is_intrastate
        FROM dbo.fn_nt_QuotationSupplyInfo(@vendor_sno, @com_sno) si;
        IF @freight_charges < 0 OR @other_charges < 0
            RAISERROR('Freight / other charges cannot be negative.', 16, 1);

        IF @freight_gst_pct < 0 OR @freight_gst_pct > 100 OR @other_charges_gst_pct < 0 OR @other_charges_gst_pct > 100
            RAISERROR('Charges GST %% must be between 0 and 100.', 16, 1);   -- %% : RAISERROR treats a bare % as a format code

        -- To Pay: the receiver pays the transporter directly, so nothing is billed for freight (no amount, no GST).
        IF @freight_type = 'TO_PAY'
            SELECT @freight_charges = 0, @freight_gst_pct = 0;

        IF @pr_basic_sno IS NULL
            RAISERROR('pr_basic_sno is required.', 16, 1);

        IF @vendor_sno IS NULL
            RAISERROR('vendor_sno is required.', 16, 1);

        IF @quotation_date IS NULL
            RAISERROR('quotation_date is required.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM OPENJSON(@jsonInput, '$.items'))
            RAISERROR('At least one item is required.', 16, 1);

        SELECT
            @workflow_id       = wt.workflow_id,
            @workflow_types_id = wt.workflow_types_id
        FROM workflow_types wt
        INNER JOIN approval_workflow_master awm
            ON awm.workflow_id = wt.workflow_id
        WHERE wt.brn_sno      = @brn_sno
          AND wt.dept_sno     = @dept_sno
          AND wt.com_sno      = @com_sno
          AND wt.div_sno      = @div_sno
          AND awm.entity_type = dbo.fn_resolve_approval_entity('PurchaseOrder', 'STANDARD')
          AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y');

        IF @workflow_types_id IS NULL
            THROW 52112, N'No active approval workflow is configured for this branch and department.', 1;

        SELECT @first_approver = JSON_VALUE(s2.value, '$.approver_ecno')
        FROM vw_workflow_stages AS ws
        CROSS APPLY OPENJSON(ws.stages_json) AS s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) AS s2
        WHERE ws.workflow_types_id = @workflow_types_id
          AND s.[key]  = '0'
          AND s2.[key] = '0';

        INSERT INTO dbo.supplier_quotation_info
        (
            pr_basic_sno,
            vendor_sno,
            quotation_ref_no,
            quotation_date,
            valid_upto,
            currency_code,
            payment_terms,
            delivery_days,
            remarks,
            buyback_available,
            buyback_value,
            advance_payment_required,
            advance_payment_pct,
            sq_adv_sno,
            is_selected,
            is_active,
            workflow_types_id,
            status,
            created_by,
            created_date,
            modifed_by,
            modifed_date,
            sq_quotation_file,
            pr_no,
            com_sno,
            div_sno,
            brn_sno,
            dept_sno,
            approver_ecno,
            freight_charges,
            other_charges,
            freight_gst_pct,
            other_charges_gst_pct,
            freight_type,
            is_msme,
            msme_type,
            is_intrastate
        )
        VALUES
        (
            @pr_basic_sno,
            @vendor_sno,
            @quotation_ref_no,
            @quotation_date,
            @valid_upto,
            @currency_code,
            @payment_terms,
            @delivery_days,
            @remarks,
            @buyback_available,
            @buyback_value,
            @advance_payment_required,
            @advance_payment_pct,
            NULL,
            @is_selected,
            @is_active,
            @workflow_types_id,
            @status,
            @created_by,
            GETDATE(),
            NULL,
            NULL,
            @sq_quotation_file,
            @pr_no,
            @com_sno,
            @div_sno,
            @brn_sno,
            @dept_sno,
            @first_approver,
            @freight_charges,
            @other_charges,
            @freight_gst_pct,
            @other_charges_gst_pct,
            @freight_type,
            @is_msme,
            @msme_type,
            @is_intrastate
        );

        SET @sq_basic_sno = SCOPE_IDENTITY();

        INSERT INTO dbo.supplier_quotation_items
        (
            sq_basic_sno,
            pr_item_sno,
            prod_sno,
            specification,
            qty,
            unit,
            unit_price,
            discount_pct,
            tax_pct,
            total_amount,
            delivery_days,
            remarks,
            is_active,
            additional_json
        )
        SELECT
            @sq_basic_sno,
            pr_item_sno,
            prod_sno,
            specification,
            qty,
            unit,
            unit_price,
            discount_pct,
            tax_pct,
            total_amount,
            delivery_days,
            remarks,
            ISNULL(is_active, 1),
            additional_json
        FROM OPENJSON(@jsonInput, '$.items')
        WITH
        (
            pr_item_sno   INT             '$.pr_item_sno',
            prod_sno      INT             '$.prod_sno',
            specification NVARCHAR(1000)  '$.specification',
            qty           DECIMAL(18,4)   '$.qty',
            unit          INT             '$.unit',
            unit_price    DECIMAL(18,4)   '$.unit_price',
            discount_pct  DECIMAL(18,4)   '$.discount_pct',
            tax_pct       DECIMAL(18,4)   '$.tax_pct',
            total_amount  DECIMAL(18,4)   '$.total_amount',
            delivery_days INT             '$.delivery_days',
            remarks       NVARCHAR(1000)  '$.remarks',
            is_active     BIT             '$.is_active',
            additional_json NVARCHAR(MAX) '$.additional' AS JSON
        );

        -- Additional covers (Warranty / AMC / Others): keep NULL when the list is empty.
        UPDATE dbo.supplier_quotation_items SET additional_json = NULL
        WHERE sq_basic_sno = @sq_basic_sno AND (additional_json IS NULL OR ISJSON(additional_json) = 0 OR additional_json = N'[]');


        IF @advance_payment_required = 1
           AND JSON_QUERY(@jsonInput, '$.advance_payment_data') IS NOT NULL
        BEGIN
            INSERT INTO dbo.supplier_advance
            (
                sq_basic_sno,
                quotation_ref_no,
                payment_terms,
                advance_payment_pct,
                gst_applicable,
                gst_pct,
                reason,
                note,
                adv_issue_stages,
                is_active,
                created_by,
                created_date
            )
            VALUES
            (
                @sq_basic_sno,
                @quotation_ref_no,
                @payment_terms,
                @advance_payment_pct,
                @adv_gst_applicable,
                @adv_gst_pct,
                @adv_reason,
                @adv_note,
                @adv_issue_stages,
                'Y',
                @created_by,
                CAST(GETDATE() AS DATE)
            );

            SET @sq_adv_sno = SCOPE_IDENTITY();

            UPDATE dbo.supplier_quotation_info
            SET sq_adv_sno = @sq_adv_sno
            WHERE sq_basic_sno = @sq_basic_sno;
        END;

        COMMIT TRAN;

        SELECT
            1 AS success,
            'Supplier quotation created successfully' AS message,
            @sq_basic_sno AS sq_basic_sno,
            @sq_adv_sno AS sq_adv_sno;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;

        SELECT
            0 AS success,
            ERROR_MESSAGE() AS message,
            ERROR_NUMBER() AS error_number,
            ERROR_LINE() AS error_line;
    END CATCH
END;
GO
-- 142: Purchase screen — edit a supplier quotation that is still pending approval.
--  * new sp_nt_UpdateSupplierQuotation: updates the header, the items (matched on pr_item_sno; items the user
--    drops are soft-deactivated, new ones inserted) and the advance row (updated / created / deactivated).
--    Allowed only while the quotation is status 'P', not selected and no PO/history row exists.
--  * sp_nt_GetSupplierQuotations now (a) skips inactive items / advance rows (needed because edits soft-delete),
--    (b) returns the unit sno + UOM name per item so the edit dialog can show the UOM.
-- Previous definition of sp_nt_GetSupplierQuotations: sql/112_quotation_payment_terms_charges_msme_gst.sql.
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateSupplierQuotation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF ISJSON(@jsonInput) <> 1
            THROW 52120, N'Invalid JSON input.', 1;

        DECLARE
            @sq_basic_sno             INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.sq_basic_sno') AS INT),
            @modified_by              NVARCHAR(50)  = JSON_VALUE(@jsonInput, '$.modified_by'),
            @quotation_ref_no         NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.quotation_ref_no'),
            @quotation_date           DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.quotation_date') AS DATE),
            @valid_upto               DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.valid_upto') AS DATE),
            @currency_code            NVARCHAR(20)  = JSON_VALUE(@jsonInput, '$.currency_code'),
            @payment_terms            NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.payment_terms'),
            @delivery_days            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.delivery_days') AS INT),
            @remarks                  NVARCHAR(1000)= JSON_VALUE(@jsonInput, '$.remarks'),
            @sq_quotation_file        NVARCHAR(500) = NULLIF(JSON_VALUE(@jsonInput, '$.sq_quotation_file'), ''),
            @freight_charges          DECIMAL(18,2) = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.freight_charges') AS DECIMAL(18,2)), 0),
            @other_charges            DECIMAL(18,2) = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.other_charges') AS DECIMAL(18,2)), 0),
            @freight_gst_pct          DECIMAL(5,2)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.freight_gst_pct') AS DECIMAL(5,2)), 0),
            @other_charges_gst_pct    DECIMAL(5,2)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.other_charges_gst_pct') AS DECIMAL(5,2)), 0),
            -- NULL = the caller did not send it (older client): keep what is stored
            @freight_type             VARCHAR(10)   = CASE WHEN JSON_VALUE(@jsonInput, '$.freight_type') IS NULL THEN NULL ELSE CASE WHEN UPPER(REPLACE(REPLACE(ISNULL(JSON_VALUE(@jsonInput, '$.freight_type'), ''), ' ', '_'), '-', '_')) = 'TO_PAY' THEN 'TO_PAY' ELSE 'PAY' END END,
            @buyback_available        BIT           = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.buyback_available') AS BIT), 0),
            @buyback_value            DECIMAL(18,3) = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.buyback_value') AS DECIMAL(18,3)), 0),
            @advance_payment_required BIT           = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_required') AS BIT), 0),
            @advance_payment_pct      DECIMAL(10,3) = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_pct') AS DECIMAL(10,3)), 0),
            @adv_gst_pct              DECIMAL(10,3) = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_data.gst_pct') AS DECIMAL(10,3)), 0),
            @adv_reason               VARCHAR(200)  = JSON_VALUE(@jsonInput, '$.advance_payment_data.reason'),
            @adv_note                 VARCHAR(200)  = JSON_VALUE(@jsonInput, '$.advance_payment_data.note'),
            @adv_issue_stages         NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.advance_payment_data.stages'),
            @adv_gst_applicable       CHAR(1)       = CASE WHEN ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_data.gst_applicable') AS BIT), 0) = 1 THEN 'Y' ELSE 'N' END,
            @vendor_sno               INT,
            @com_sno                  INT,
            @status                   NVARCHAR(50),
            @is_selected              BIT,
            @pr_no                    VARCHAR(50),
            @sq_adv_sno               INT,
            @is_msme                  CHAR(1),
            @msme_type                VARCHAR(20),
            @is_intrastate            BIT;

        SELECT @vendor_sno = vendor_sno, @com_sno = com_sno, @status = status,
               @is_selected = is_selected, @pr_no = pr_no, @sq_adv_sno = sq_adv_sno
        FROM dbo.supplier_quotation_info WITH (UPDLOCK, HOLDLOCK)
        WHERE sq_basic_sno = @sq_basic_sno AND is_active = 1;

        IF @vendor_sno IS NULL
            THROW 52121, N'Quotation not found.', 1;
        IF ISNULL(@status, 'P') <> 'P' OR ISNULL(@is_selected, 0) = 1
            THROW 52122, N'Only a quotation that is still pending approval can be edited.', 1;
        IF EXISTS (SELECT 1 FROM dbo.supplier_quotation_history WHERE pr_no = @pr_no AND is_active = 1)
            THROW 52123, N'A PO has already been created for this PR; its quotations can no longer be edited.', 1;
        IF @quotation_date IS NULL
            THROW 52124, N'quotation_date is required.', 1;
        IF NOT EXISTS (SELECT 1 FROM OPENJSON(@jsonInput, '$.items'))
            THROW 52125, N'At least one item is required.', 1;
        IF @freight_gst_pct < 0 OR @freight_gst_pct > 100 OR @other_charges_gst_pct < 0 OR @other_charges_gst_pct > 100
            THROW 52126, N'Charges GST % must be between 0 and 100.', 1;
        IF @freight_charges < 0 OR @other_charges < 0
            THROW 52127, N'Freight / other charges cannot be negative.', 1;

        -- To Pay: the receiver pays the transporter directly, so nothing is billed for freight (no amount, no GST).
        IF @freight_type = 'TO_PAY'
            SELECT @freight_charges = 0, @freight_gst_pct = 0;

        -- MSME + intrastate come from the supplier KYC / billing GST, never from the client.
        SELECT @is_msme = si.is_msme, @msme_type = si.msme_type, @is_intrastate = si.is_intrastate
        FROM dbo.fn_nt_QuotationSupplyInfo(@vendor_sno, @com_sno) si;

        UPDATE dbo.supplier_quotation_info
        SET quotation_ref_no         = @quotation_ref_no,
            quotation_date           = @quotation_date,
            valid_upto               = @valid_upto,
            currency_code            = @currency_code,
            payment_terms            = @payment_terms,
            delivery_days            = @delivery_days,
            remarks                  = @remarks,
            buyback_available        = @buyback_available,
            buyback_value            = @buyback_value,
            advance_payment_required = @advance_payment_required,
            advance_payment_pct      = @advance_payment_pct,
            freight_charges          = @freight_charges,
            other_charges            = @other_charges,
            freight_gst_pct          = @freight_gst_pct,
            freight_type             = ISNULL(@freight_type, freight_type),
            other_charges_gst_pct    = @other_charges_gst_pct,
            is_msme                  = @is_msme,
            msme_type                = @msme_type,
            is_intrastate            = @is_intrastate,
            sq_quotation_file        = ISNULL(@sq_quotation_file, sq_quotation_file),
            modifed_by               = @modified_by,
            modifed_date             = GETDATE()
        WHERE sq_basic_sno = @sq_basic_sno;

        -- Items: parse once, update the ones that exist, deactivate the ones dropped, insert the new ones.
        SELECT pr_item_sno, prod_sno, specification, qty, unit, unit_price, discount_pct, tax_pct,
               total_amount, delivery_days, remarks, additional_json
        INTO #new_items
        FROM OPENJSON(@jsonInput, '$.items')
        WITH
        (
            pr_item_sno   INT            '$.pr_item_sno',
            prod_sno      INT            '$.prod_sno',
            specification NVARCHAR(1000) '$.specification',
            qty           DECIMAL(18,4)  '$.qty',
            unit          INT            '$.unit',
            unit_price    DECIMAL(18,4)  '$.unit_price',
            discount_pct  DECIMAL(18,4)  '$.discount_pct',
            tax_pct       DECIMAL(18,4)  '$.tax_pct',
            total_amount  DECIMAL(18,4)  '$.total_amount',
            delivery_days INT            '$.delivery_days',
            remarks       NVARCHAR(1000) '$.remarks',
            additional_json NVARCHAR(MAX) '$.additional' AS JSON
        );

        UPDATE qi
        SET qi.is_active = 0
        FROM dbo.supplier_quotation_items qi
        WHERE qi.sq_basic_sno = @sq_basic_sno AND qi.is_active = 1
          AND NOT EXISTS (SELECT 1 FROM #new_items n WHERE n.pr_item_sno = qi.pr_item_sno);

        UPDATE qi
        SET qi.specification = n.specification, qi.qty = n.qty,
            qi.unit_price = n.unit_price, qi.discount_pct = n.discount_pct, qi.tax_pct = n.tax_pct,
            qi.total_amount = n.total_amount, qi.delivery_days = n.delivery_days, qi.remarks = n.remarks, qi.additional_json = n.additional_json,
            qi.is_active = 1
        FROM dbo.supplier_quotation_items qi
        JOIN #new_items n ON n.pr_item_sno = qi.pr_item_sno
        WHERE qi.sq_basic_sno = @sq_basic_sno;

        INSERT INTO dbo.supplier_quotation_items
            (sq_basic_sno, pr_item_sno, prod_sno, specification, qty, unit, unit_price, discount_pct, tax_pct,
             total_amount, delivery_days, remarks, is_active, additional_json)
        SELECT @sq_basic_sno, n.pr_item_sno, n.prod_sno, n.specification, n.qty, n.unit, n.unit_price, n.discount_pct,
               n.tax_pct, n.total_amount, n.delivery_days, n.remarks, 1, n.additional_json
        FROM #new_items n
        WHERE NOT EXISTS (SELECT 1 FROM dbo.supplier_quotation_items qi
                          WHERE qi.sq_basic_sno = @sq_basic_sno AND qi.pr_item_sno = n.pr_item_sno);

        -- Additional covers (Warranty / AMC / Others): keep NULL when the list is empty.
        UPDATE dbo.supplier_quotation_items SET additional_json = NULL
        WHERE sq_basic_sno = @sq_basic_sno AND (additional_json IS NULL OR ISJSON(additional_json) = 0 OR additional_json = N'[]');

        -- Advance: switched off -> deactivate; on -> update the existing row or create one.
        IF @advance_payment_required = 1 AND JSON_QUERY(@jsonInput, '$.advance_payment_data') IS NOT NULL
        BEGIN
            IF @sq_adv_sno IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.supplier_advance WHERE sq_adv_sno = @sq_adv_sno)
                UPDATE dbo.supplier_advance
                SET quotation_ref_no = @quotation_ref_no, payment_terms = @payment_terms,
                    advance_payment_pct = @advance_payment_pct, gst_applicable = @adv_gst_applicable,
                    gst_pct = @adv_gst_pct, reason = @adv_reason, note = @adv_note,
                    adv_issue_stages = @adv_issue_stages, is_active = 'Y'
                WHERE sq_adv_sno = @sq_adv_sno;
            ELSE
            BEGIN
                INSERT INTO dbo.supplier_advance
                    (sq_basic_sno, quotation_ref_no, payment_terms, advance_payment_pct, gst_applicable, gst_pct,
                     reason, note, adv_issue_stages, is_active, created_by, created_date)
                VALUES
                    (@sq_basic_sno, @quotation_ref_no, @payment_terms, @advance_payment_pct, @adv_gst_applicable,
                     @adv_gst_pct, @adv_reason, @adv_note, @adv_issue_stages, 'Y', @modified_by, CAST(GETDATE() AS DATE));
                SET @sq_adv_sno = SCOPE_IDENTITY();
                UPDATE dbo.supplier_quotation_info SET sq_adv_sno = @sq_adv_sno WHERE sq_basic_sno = @sq_basic_sno;
            END;
        END
        ELSE
            UPDATE dbo.supplier_advance SET is_active = 'N' WHERE sq_basic_sno = @sq_basic_sno AND is_active = 'Y';

        COMMIT TRAN;

        SELECT 1 AS success, 'Supplier quotation updated successfully' AS message, @sq_basic_sno AS sq_basic_sno;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRAN;
        THROW;
    END CATCH
END;
GO
-- 145: PO approval screen needs the quotation's freight / other charges (and their GST %) to show them and
-- include them in the total. sp_nt_GetQuotationsForApproval never returned them, so the screen's total
-- silently left them out. Only change vs sql/144: four extra columns in the per-quotation JSON. Re-runnable.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetQuotationsForApproval
    @Ecno VARCHAR(20),
    @HierarchyJson NVARCHAR(MAX) = NULL
AS
BEGIN TRY
    SET NOCOUNT ON;

    ;WITH pr_groups AS
    (
        SELECT
            pbf.pr_basic_sno,
            pbf.brn_sno,
            vadr.brn_name,
            vadr.brn_prefix,
            vadr.dept_name,
            vadr.div_prefix,
            vadr.div_name,
            vadr.div_sno,
            vadr.com_name,
            vadr.com_sno,
            vadr.company_address,
            vadr.branch_address,
            vve.ename AS pr_created_by_name,
            pbf.dept_sno,
            pbf.reg_date,
            pbf.required_date,
            pbf.priority_sno,
            pbf.purpose,
            pbf.is_active,
            pbf.created_by,
            pbf.created_date,
            pbf.modified_by,
            pbf.modified_date,
            pbf.workflow_types_id AS pr_workflow_types_id,
            pbf.current_approver_id AS pr_current_approver_id,
            pbf.status AS pr_status,
            pbf.pr_no AS base_pr_no,
            g.grp,
            gc.group_count,
            -- ✅ DISPLAY value: suffix /group only when there is more than one bucket
            CASE
                WHEN g.grp IS NOT NULL AND gc.group_count > 1
                    THEN pbf.pr_no + '/' + CAST(g.grp AS VARCHAR(10))
                ELSE pbf.pr_no
            END AS split_pr_no
        FROM pr_basic_info pbf
        INNER JOIN vw_ActiveDeptRecords vadr
            ON pbf.brn_sno = vadr.brn_sno
           AND pbf.dept_sno = vadr.dept_sno
        INNER JOIN vw_verified_employees vve
            ON pbf.created_by = vve.ecno
        OUTER APPLY
        (
            SELECT DISTINCT pid.[group] AS grp
            FROM pr_item_details pid
            WHERE pid.pr_basic_sno = pbf.pr_basic_sno
              AND pid.is_active = 'Y'
        ) g

        OUTER APPLY
        (
            -- ✅ FIX: COUNT(DISTINCT [group]) ignores NULLs, so a PR with
            --        ungrouped items (group = NULL) + one numbered group (group = 1)
            --        was counted as 1 instead of 2, which made the CASE above
            --        skip the "/group" suffix. We add 1 if any NULL-group item exists.
            SELECT
                COUNT(DISTINCT pid2.[group])
                + MAX(CASE WHEN pid2.[group] IS NULL THEN 1 ELSE 0 END) AS group_count
            FROM pr_item_details pid2
            WHERE pid2.pr_basic_sno = pbf.pr_basic_sno
              AND pid2.is_active = 'Y'
        ) gc
        WHERE pbf.is_active = 'Y'
          AND pbf.status = 'A'
    ),

    -- ✅ Pre-filter only PRs that have quotations pending for this approver.
    --    Quotations are stored against the BASE pr_no, so we match on base_pr_no.
    --    (If your quotations are stored as 'PR.../group', change to pg.split_pr_no.)
    eligible_prs AS
    (
        SELECT DISTINCT pg.pr_basic_sno, pg.grp
        FROM pr_groups pg
        INNER JOIN supplier_quotation_info sq
            ON sq.pr_no = pg.split_pr_no
           AND sq.pr_no = pg.split_pr_no          -- ⬅ join key (was split_pr_no)
        WHERE sq.is_active = 1
          AND sq.status IN ('P')
        AND sq.approver_ecno = @Ecno
    )

    SELECT
        -- ── PR Header ────────────────────────────────────────────
        pg.pr_basic_sno,
        pg.split_pr_no          AS pr_no,          -- ✅ now returns PR26270001/1 for grouped rows
        pg.base_pr_no,
        pg.grp                  AS [group],

        pg.brn_sno,
        pg.brn_name,
        pg.brn_prefix,
        pg.dept_name,
        pg.div_prefix,
        pg.div_name,
        pg.div_sno,
        pg.com_name,
        pg.com_sno,
        pg.company_address,
        pg.branch_address,
        pg.dept_sno,

        pg.reg_date,
        pg.required_date,
        pg.priority_sno,
        pg.purpose,

        pg.pr_created_by_name,
        pg.created_by           AS pr_created_by,
        pg.created_date         AS pr_created_date,

        -- ── PR Items (original) ───────────────────────────────────
        JSON_QUERY(
        (
            SELECT
                pid.pr_item_sno,
                pid.pr_basic_sno,
                pid.prod_sno,
                pm.prod_name,
                pm.prod_code,
                pm.prod_notes,
                pid.specification,
                pid.qty,
                pid.unit,
                uom.uom_name,
                uom.uom_code,
                pid.est_cost,
                pid.total_cost,
                pid.remarks,
                pid.[group],
                CASE
                    WHEN pid.[group] IS NOT NULL AND pg.group_count > 1
                        THEN pg.base_pr_no + '/' + CAST(pid.[group] AS VARCHAR(10))
                    ELSE pg.base_pr_no
                END AS pr_no
            FROM pr_item_details pid
            INNER JOIN product_master pm   ON pm.prod_sno  = pid.prod_sno
            INNER JOIN uom_master uom      ON uom.uom_sno  = pid.unit
            WHERE pid.pr_basic_sno = pg.pr_basic_sno
              AND pid.is_active = 'Y'
              AND (
                    (pid.[group] = pg.grp)
                    OR (pid.[group] IS NULL AND pg.grp IS NULL)
                  )
            FOR JSON PATH
        )) AS original_pr_item_details,

        -- ── ✅ All Quotations for this PR as a JSON array ─────────
        JSON_QUERY(
        (
            SELECT
                sq.sq_basic_sno,
                sq.vendor_sno,
                vgaki.company_name,
                vgaki.contact_person,
                vgaki.email,
                vgaki.mobile_number,
                vgaki.business_type,
                vgaki.gst_no,
                vgaki.pan_no,
                vgaki.supp_code,
                vgaki.kyc_address,
                sq.quotation_ref_no,
                sq.quotation_date,
                sq.valid_upto,
                sq.currency_code,
                sq.payment_terms,
                sq.delivery_days,
                sq.remarks,

                CAST(CASE WHEN ISNULL(sq.is_selected, 0) = 1 THEN 1 ELSE 0 END AS BIT) AS is_selected,

                sq.is_active,
                sq.workflow_types_id,
                sq.status,
                sq.created_by,
                sq.created_date,
                sq.modifed_by,
                sq.modifed_date,
                sq.sq_quotation_file,
                sq.transferred_from,
                sq.transferred_to,
                sq.approver_ecno,
                sq.buyback_available,
                sq.buyback_value,
                sq.advance_payment_required,
                sq.advance_payment_pct,
                sq.freight_charges,
                sq.freight_gst_pct,
                sq.freight_type,
                sq.other_charges,
                sq.other_charges_gst_pct,
                sq.sq_adv_sno,

                COALESCE(appr.ename, apprns.full_name)  AS approver_name,
                sqcr.ename  AS quotation_created_by_name,

                -- Quotation Items
                JSON_QUERY(
                (
                    SELECT
                        sid.sq_item_sno,
                        sid.sq_basic_sno,
                        sid.pr_item_sno,
                        sid.prod_sno,
                        pm2.prod_name,
                        pm2.prod_code,
                       sid.specification,
                        sid.qty,
                        sid.unit,
                        uom2.uom_name,
                        uom2.uom_code,
                        sid.unit_price,
                        sid.discount_pct,
                        sid.tax_pct,
                        sid.total_amount,
                        sid.delivery_days,                            sid.remarks,
                        JSON_QUERY(sid.additional_json) AS additional,
                        pid2.est_cost   AS pr_est_cost,
                        pid2.total_cost AS pr_total_cost,
                        pid2.qty        AS pr_qty
                    FROM supplier_quotation_items sid
                    INNER JOIN product_master pm2  ON pm2.prod_sno  = sid.prod_sno
                    INNER JOIN uom_master uom2     ON uom2.uom_sno  = sid.unit
              INNER  JOIN pr_item_details pid2 ON pid2.pr_item_sno = sid.pr_item_sno
                    WHERE
                    sid.sq_basic_sno = sq.sq_basic_sno
                      AND sid.is_active = 1
                    FOR JSON PATH
                )) AS quotation_item_details,

                -- Advance Details
                JSON_QUERY(
                (
                    SELECT
                        sad.sq_adv_sno,
                        sad.sq_basic_sno,
                        sad.quotation_ref_no,
                        sad.payment_terms,
                        sad.advance_payment_pct,
                        sad.gst_applicable,
                        sad.gst_pct,
                        sad.reason,
                        sad.note,
                        sad.adv_issue_stages,
                        sad.is_active,
                        sad.created_by,
                        sad.created_date
                    FROM supplier_advance sad
                    WHERE sad.sq_basic_sno = sq.sq_basic_sno
                      AND sad.is_active = 'Y'
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                )) AS advance_details,

                -- Quotation History
                JSON_QUERY(
                (
                    SELECT
                        sh.sq_history_sno,
     sh.sq_basic_sno,
                        sh.status,
                        sh.status_by,
                        COALESCE(ve.ename, vens.full_name)  AS status_by_name,
                        sh.comment,
                        sh.action_type,
                        sh.pr_basic_sno,
                        sh.selected_by,
                        sh.pr_no,
                        sh.transferred_from,
                        sh.transferred_to,
                        sh.sq_edit_data
                    FROM supplier_quotation_history sh
                    LEFT JOIN vw_verified_employees ve ON ve.ecno = sh.status_by
                    LEFT JOIN dbo.nt_nonstaff_login vens ON vens.login_id = sh.status_by
                    WHERE sh.sq_basic_sno = sq.sq_basic_sno
                      AND sh.is_active = 1
                    FOR JSON PATH
                )) AS quotation_history,

                -- Workflow Stage
                (
                    SELECT  ws.stage_order_json
                    FROM workflow_stage ws
                    WHERE ws.workflow_types_id = sq.workflow_types_id
                      AND ws.is_active = 'Y'
                ) AS stage_order_json

            FROM supplier_quotation_info sq
            INNER  JOIN kyc_basic_info vm          ON vm.kyc_basic_info_sno = sq.vendor_sno
            LEFT   JOIN vw_verified_employees appr ON appr.ecno = sq.approver_ecno
            LEFT   JOIN dbo.nt_nonstaff_login apprns ON apprns.login_id = sq.approver_ecno
            INNER  JOIN vw_verified_employees sqcr ON sqcr.ecno = sq.created_by
            INNER JOIN vw_get_all_kyc_info vgaki  ON vgaki.kyc_basic_info_sno = sq.vendor_sno

            WHERE sq.pr_basic_sno = pg.pr_basic_sno
              AND sq.pr_no        = pg.split_pr_no   --
              AND sq.is_active    = 1
              AND sq.status      IN ('P')
              AND sq.approver_ecno = @Ecno
            ORDER BY
                CAST(CASE WHEN ISNULL(sq.is_selected, 0) = 1 THEN 1 ELSE 0 END AS BIT) DESC,
                sq.sq_basic_sno
            FOR JSON PATH   -- ✅ produces: [{ quotation1 }, { quotation2 }, ...]
        )) AS quotations

    FROM pr_groups pg
    INNER JOIN eligible_prs ep
        ON ep.pr_basic_sno = pg.pr_basic_sno
       AND (ep.grp = pg.grp OR (ep.grp IS NULL AND pg.grp IS NULL))
    WHERE (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                WHERE h.com_sno = pg.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = pg.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = pg.brn_sno)
          )
      )
    ORDER BY
        pg.pr_basic_sno,
        pg.grp;

END TRY
BEGIN CATCH
    DECLARE @ErrorMessage  NVARCHAR(4000) = ERROR_MESSAGE(),
            @ErrorSeverity INT            = ERROR_SEVERITY(),
            @ErrorState    INT            = ERROR_STATE();

    RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
END CATCH;
GO
-- Stores a submission as the next version.
-- {kyc_basic_info_sno, rfq_supplier_sno, quotation_ref_no?, quotation_date?, valid_upto, currency_code?, payment_terms?,
--  delivery_days?, remarks?, change_note (required from v2), freight_charges?, freight_gst_pct?, other_charges?,
--  other_charges_gst_pct?, quotation_file?, submitted_by, items:[{rfq_item_sno, is_quoted, unit_price, discount_pct,
--  tax_pct, delivery_days, remarks, additional:[...]}]}
CREATE OR ALTER PROCEDURE dbo.sp_nt_SubmitRfqResponse
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF ISJSON(@jsonInput) <> 1 THROW 53170, N'Invalid JSON input.', 1;

    DECLARE @k INT   = TRY_CAST(JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno') AS INT),
            @rs INT  = TRY_CAST(JSON_VALUE(@jsonInput, '$.rfq_supplier_sno') AS INT),
            @ref VARCHAR(50) = NULLIF(LTRIM(RTRIM(LEFT(JSON_VALUE(@jsonInput, '$.quotation_ref_no'), 50))), ''),
            @qdate DATE = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.quotation_date') AS DATE), CAST(GETDATE() AS DATE)),
            @valid DATE = TRY_CAST(JSON_VALUE(@jsonInput, '$.valid_upto') AS DATE),
            @cur VARCHAR(10) = ISNULL(NULLIF(LEFT(JSON_VALUE(@jsonInput, '$.currency_code'), 10), ''), 'INR'),
            @terms NVARCHAR(200) = NULLIF(LTRIM(RTRIM(LEFT(JSON_VALUE(@jsonInput, '$.payment_terms'), 200))), ''),
            @days INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.delivery_days') AS INT),
            @remarks NVARCHAR(200) = NULLIF(LTRIM(RTRIM(LEFT(JSON_VALUE(@jsonInput, '$.remarks'), 200))), ''),
            @change NVARCHAR(500) = NULLIF(LTRIM(RTRIM(LEFT(JSON_VALUE(@jsonInput, '$.change_note'), 500))), ''),
            @fr DECIMAL(18,2)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.freight_charges') AS DECIMAL(18,2)), 0),
            @frg DECIMAL(9,3)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.freight_gst_pct') AS DECIMAL(9,3)), 0),
            @oc DECIMAL(18,2)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.other_charges') AS DECIMAL(18,2)), 0),
            @ocg DECIMAL(9,3)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.other_charges_gst_pct') AS DECIMAL(9,3)), 0),
            @frt VARCHAR(10)   = CASE WHEN UPPER(REPLACE(REPLACE(ISNULL(JSON_VALUE(@jsonInput, '$.freight_type'), ''), ' ', '_'), '-', '_')) = 'TO_PAY' THEN 'TO_PAY' ELSE 'PAY' END,
            @file NVARCHAR(500) = NULLIF(JSON_VALUE(@jsonInput, '$.quotation_file'), ''),
            @by VARCHAR(255) = NULLIF(JSON_VALUE(@jsonInput, '$.submitted_by'), ''),
            @rfq_sno INT, @rfq_status CHAR(1), @status VARCHAR(20), @eff_due DATE, @rfq_no VARCHAR(30), @created_by VARCHAR(20),
            @company NVARCHAR(100), @pr_no VARCHAR(50), @prev_file NVARCHAR(500), @resp INT, @ver INT;

    IF @k IS NULL OR @rs IS NULL THROW 53171, N'Missing supplier or request.', 1;

    SELECT @rfq_sno = r.rfq_sno, @rfq_status = r.status, @status = rs.status, @eff_due = ISNULL(rs.response_due_date, r.response_due_date),
           @rfq_no = r.rfq_no, @created_by = r.created_by, @company = k.company_name, @pr_no = r.pr_no
    FROM dbo.rfq_supplier rs
    JOIN dbo.rfq_info r ON r.rfq_sno = rs.rfq_sno AND r.is_active = 'Y'
    JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = rs.vendor_sno
    WHERE rs.rfq_supplier_sno = @rs AND rs.vendor_sno = @k;

    IF @rfq_sno IS NULL THROW 53172, N'Quotation request not found.', 1;
    IF @rfq_status <> 'O' OR @status = 'CLOSED' THROW 53173, N'This request has been closed by the purchase team.', 1;
    IF @status = 'TAKEN' THROW 53174, N'Your quotation has already been accepted, so it can no longer be changed. Please contact the purchase team.', 1;
    IF CAST(GETDATE() AS DATE) > @eff_due THROW 53175, N'The response due date for this request has passed. Please contact the purchase team to reopen it.', 1;

    IF @valid IS NULL THROW 53176, N'Enter how long your quotation is valid (Valid until).', 1;
    IF @valid < @qdate THROW 53177, N'Valid until cannot be before the quotation date.', 1;
    IF @fr < 0 OR @oc < 0 THROW 53178, N'Freight / other charges cannot be negative.', 1;
    IF @frg < 0 OR @frg > 100 OR @ocg < 0 OR @ocg > 100 THROW 53179, N'GST % on charges must be between 0 and 100.', 1;
    -- To Pay: the receiver pays the transporter directly, so nothing is billed for freight (no amount, no GST).
    IF @frt = 'TO_PAY' SELECT @fr = 0, @frg = 0;
    IF @days IS NOT NULL AND @days < 0 THROW 53180, N'Delivery days cannot be negative.', 1;

    DECLARE @in TABLE (rfq_item_sno INT PRIMARY KEY, is_quoted BIT, unit_price DECIMAL(18,4), discount_pct DECIMAL(9,3), tax_pct DECIMAL(9,3),
                       delivery_days INT, remarks NVARCHAR(200), additional NVARCHAR(MAX));
    INSERT INTO @in (rfq_item_sno, is_quoted, unit_price, discount_pct, tax_pct, delivery_days, remarks, additional)
    SELECT rfq_item_sno, ISNULL(is_quoted, 1), ISNULL(unit_price, 0), ISNULL(discount_pct, 0), ISNULL(tax_pct, 0), delivery_days,
           LEFT(remarks, 200), additional
    FROM OPENJSON(@jsonInput, '$.items')
    WITH (rfq_item_sno INT '$.rfq_item_sno', is_quoted BIT '$.is_quoted', unit_price DECIMAL(18,4) '$.unit_price',
          discount_pct DECIMAL(9,3) '$.discount_pct', tax_pct DECIMAL(9,3) '$.tax_pct', delivery_days INT '$.delivery_days',
          remarks NVARCHAR(1000) '$.remarks', additional NVARCHAR(MAX) '$.additional' AS JSON);

    IF EXISTS (SELECT 1 FROM @in i WHERE NOT EXISTS (SELECT 1 FROM dbo.rfq_item ri WHERE ri.rfq_item_sno = i.rfq_item_sno AND ri.rfq_sno = @rfq_sno AND ri.is_active = 'Y'))
        THROW 53181, N'The quotation contains an item that is not part of this request.', 1;
    IF NOT EXISTS (SELECT 1 FROM @in WHERE is_quoted = 1 AND unit_price > 0)
        THROW 53182, N'Quote a price for at least one item.', 1;
    IF EXISTS (SELECT 1 FROM @in WHERE is_quoted = 1 AND unit_price <= 0)
        THROW 53183, N'Enter a unit price for every item you quote - or untick the items you are not quoting.', 1;
    IF EXISTS (SELECT 1 FROM @in WHERE discount_pct < 0 OR discount_pct > 100 OR tax_pct < 0 OR tax_pct > 100)
        THROW 53184, N'Discount % and GST % must be between 0 and 100.', 1;
    IF EXISTS (SELECT 1 FROM @in WHERE delivery_days < 0) THROW 53185, N'Delivery days cannot be negative.', 1;

    SELECT @ver = ISNULL(MAX(version_no), 0) + 1 FROM dbo.rfq_response WHERE rfq_supplier_sno = @rs;
    IF @ver > 1 AND @change IS NULL THROW 53186, N'Tell us what changed since your previous submission.', 1;
    IF @ref IS NULL SET @ref = LEFT(@rfq_no + '-V' + CAST(@ver AS VARCHAR(5)), 50);

    -- a re-submission without a new document keeps the document of the previous version
    IF @file IS NULL
        SELECT TOP 1 @file = quotation_file FROM dbo.rfq_response WHERE rfq_supplier_sno = @rs AND quotation_file IS NOT NULL ORDER BY version_no DESC;

    BEGIN TRAN;

    UPDATE dbo.rfq_response SET is_current = 'N' WHERE rfq_supplier_sno = @rs AND is_current = 'Y';

    INSERT INTO dbo.rfq_response (rfq_supplier_sno, rfq_sno, version_no, quotation_ref_no, quotation_date, valid_upto, currency_code, payment_terms,
                                  delivery_days, remarks, change_note, freight_charges, freight_gst_pct, other_charges, other_charges_gst_pct, freight_type,
                                  quotation_file, is_current, submitted_by)
    VALUES (@rs, @rfq_sno, @ver, @ref, @qdate, @valid, @cur, @terms, @days, @remarks, @change, @fr, @frg, @oc, @ocg, @frt, @file, 'Y', @by);
    SET @resp = SCOPE_IDENTITY();

    INSERT INTO dbo.rfq_response_item (rfq_response_sno, rfq_item_sno, pr_item_sno, prod_sno, specification, qty, unit, is_quoted, unit_price,
                                       discount_pct, tax_pct, total_amount, delivery_days, remarks, additional_json)
    SELECT @resp, ri.rfq_item_sno, ri.pr_item_sno, ri.prod_sno, ri.specification, ri.qty, ri.unit,
           CASE WHEN i.is_quoted = 1 AND i.unit_price > 0 THEN 1 ELSE 0 END,
           CASE WHEN i.is_quoted = 1 AND i.unit_price > 0 THEN i.unit_price ELSE 0 END,
           CASE WHEN i.is_quoted = 1 AND i.unit_price > 0 THEN i.discount_pct ELSE 0 END,
           CASE WHEN i.is_quoted = 1 AND i.unit_price > 0 THEN i.tax_pct ELSE 0 END,
           CASE WHEN i.is_quoted = 1 AND i.unit_price > 0
                THEN ROUND(ri.qty * i.unit_price * (1 - i.discount_pct / 100.0) * (1 + i.tax_pct / 100.0), 2) ELSE 0 END,
           i.delivery_days, i.remarks,
           CASE WHEN i.is_quoted = 1 AND ISJSON(i.additional) = 1 AND i.additional <> N'[]' THEN i.additional END
    FROM dbo.rfq_item ri
    LEFT JOIN @in i ON i.rfq_item_sno = ri.rfq_item_sno
    WHERE ri.rfq_sno = @rfq_sno AND ri.is_active = 'Y';

    UPDATE dbo.rfq_response
    SET items_total = (SELECT ISNULL(SUM(total_amount), 0) FROM dbo.rfq_response_item WHERE rfq_response_sno = @resp AND is_quoted = 1)
    WHERE rfq_response_sno = @resp;
    UPDATE dbo.rfq_response
    SET grand_total = items_total + ROUND(freight_charges * (1 + freight_gst_pct / 100.0), 2) + ROUND(other_charges * (1 + other_charges_gst_pct / 100.0), 2)
    WHERE rfq_response_sno = @resp;

    UPDATE dbo.rfq_supplier
    SET status = 'SUBMITTED', response_count = @ver, current_response_sno = @resp, revision_note = NULL, decline_reason = NULL,
        first_viewed_at = ISNULL(first_viewed_at, GETDATE())
    WHERE rfq_supplier_sno = @rs;

    INSERT INTO dbo.rfq_supplier_log (rfq_sno, rfq_supplier_sno, event_type, event_by, event_note)
    VALUES (@rfq_sno, @rs, 'SUBMITTED', @by, LEFT(CASE WHEN @ver = 1 THEN N'Quotation submitted (v1)' ELSE CONCAT(N'Revised quotation submitted (v', @ver, N'): ', @change) END, 500));

    COMMIT;

    SELECT @resp AS rfq_response_sno, @ver AS version_no, grand_total, @rfq_no AS rfq_no, @created_by AS created_by,
           @company AS company_name, @pr_no AS pr_no, @rs AS rfq_supplier_sno
    FROM dbo.rfq_response WHERE rfq_response_sno = @resp;
END
GO
-- One RFQ for the Quotation Entry screen (opening it marks it Viewed). {kyc_basic_info_sno, rfq_supplier_sno}
-- Result sets: 1 header, 2 items (with the supplier's latest prices), 3 latest response header, 4 version history,
--              5 payment-terms choices.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetRfqDetailForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @k INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno') AS INT),
            @rs INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.rfq_supplier_sno') AS INT),
            @rfq_sno INT, @cur_resp INT, @first_view DATETIME;

    SELECT @rfq_sno = r.rfq_sno, @cur_resp = rs.current_response_sno, @first_view = rs.first_viewed_at
    FROM dbo.rfq_supplier rs JOIN dbo.rfq_info r ON r.rfq_sno = rs.rfq_sno AND r.is_active = 'Y'
    WHERE rs.rfq_supplier_sno = @rs AND rs.vendor_sno = @k;
    IF @rfq_sno IS NULL THROW 53160, N'Quotation request not found.', 1;

    IF @first_view IS NULL
    BEGIN
        BEGIN TRAN;
        UPDATE dbo.rfq_supplier
        SET first_viewed_at = GETDATE(), status = CASE WHEN status = 'PENDING' THEN 'VIEWED' ELSE status END
        WHERE rfq_supplier_sno = @rs;
        INSERT INTO dbo.rfq_supplier_log (rfq_sno, rfq_supplier_sno, event_type, event_by, event_note)
        VALUES (@rfq_sno, @rs, 'VIEWED', CONCAT(N'supplier #', @k), N'Supplier opened the request');
        COMMIT;
    END

    -- 1. header
    SELECT rs.rfq_supplier_sno, r.rfq_no, com.com_name, r.notes, rs.status, r.status AS rfq_status,
           CONVERT(VARCHAR(10), ISNULL(rs.response_due_date, r.response_due_date), 23) AS due_date,
           rs.revision_note, rs.decline_reason, rs.response_count, cur.version_no AS current_version,
           CONVERT(VARCHAR(19), r.created_at, 120) AS requested_at,
           CAST(CASE WHEN r.status = 'O'
                      AND rs.status IN ('PENDING', 'VIEWED', 'SUBMITTED', 'REVISION_REQUESTED', 'DECLINED')
                      AND CAST(GETDATE() AS DATE) <= ISNULL(rs.response_due_date, r.response_due_date)
                     THEN 1 ELSE 0 END AS BIT) AS can_respond
    FROM dbo.rfq_supplier rs
    JOIN dbo.rfq_info r ON r.rfq_sno = rs.rfq_sno
    LEFT JOIN dbo.company_master com ON com.com_sno = r.com_sno
    LEFT JOIN dbo.rfq_response cur ON cur.rfq_response_sno = rs.current_response_sno
    WHERE rs.rfq_supplier_sno = @rs;

    -- 2. items + the prices of the latest submitted version (blank when nothing was submitted yet)
    SELECT ri.rfq_item_sno, ri.prod_sno, pm.prod_name, ri.specification, ri.qty, ri.unit, um.uom_name AS unit_name,
           ISNULL(cri.is_quoted, 1) AS is_quoted, ISNULL(cri.unit_price, 0) AS unit_price, ISNULL(cri.discount_pct, 0) AS discount_pct,
           ISNULL(cri.tax_pct, 0) AS tax_pct, ISNULL(cri.total_amount, 0) AS total_amount, cri.delivery_days, cri.remarks,
           cri.additional_json
    FROM dbo.rfq_item ri
    LEFT JOIN dbo.product_master pm ON pm.prod_sno = ri.prod_sno
    LEFT JOIN dbo.uom_master um ON um.uom_sno = ri.unit
    LEFT JOIN dbo.rfq_response_item cri ON cri.rfq_response_sno = @cur_resp AND cri.rfq_item_sno = ri.rfq_item_sno
    WHERE ri.rfq_sno = @rfq_sno AND ri.is_active = 'Y'
    ORDER BY ri.rfq_item_sno;

    -- 3. latest response header (0 or 1 row) - pre-fills the form for a re-submission
    SELECT resp.rfq_response_sno, resp.version_no, resp.quotation_ref_no,
           CONVERT(VARCHAR(10), resp.quotation_date, 23) AS quotation_date, CONVERT(VARCHAR(10), resp.valid_upto, 23) AS valid_upto,
           resp.currency_code, resp.payment_terms, resp.delivery_days, resp.remarks,
           resp.freight_charges, resp.freight_gst_pct, resp.freight_type, resp.other_charges, resp.other_charges_gst_pct,
           resp.items_total, resp.grand_total, resp.quotation_file, CONVERT(VARCHAR(19), resp.submitted_at, 120) AS submitted_at
    FROM dbo.rfq_response resp WHERE resp.rfq_response_sno = @cur_resp;

    -- 4. version history
    SELECT resp.version_no, CONVERT(VARCHAR(19), resp.submitted_at, 120) AS submitted_at, resp.grand_total,
           CONVERT(VARCHAR(10), resp.valid_upto, 23) AS valid_upto, resp.change_note, resp.quotation_file
    FROM dbo.rfq_response resp WHERE resp.rfq_supplier_sno = @rs ORDER BY resp.version_no DESC;

    -- 5. payment-terms master
    SELECT payment_terms_name FROM dbo.payment_terms_master WHERE is_active = 'Y' ORDER BY payment_terms_name;
END
GO
-- Every submitted version of one supplier's response, newest first, each with its priced lines.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetRfqResponseVersions
    @rfq_supplier_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT resp.rfq_response_sno, resp.rfq_supplier_sno, resp.version_no, resp.is_current,
           resp.quotation_ref_no, CONVERT(VARCHAR(10), resp.quotation_date, 23) AS quotation_date, CONVERT(VARCHAR(10), resp.valid_upto, 23) AS valid_upto,
           resp.currency_code, resp.payment_terms, resp.delivery_days,
           resp.remarks, resp.change_note, resp.freight_charges, resp.freight_gst_pct, resp.freight_type, resp.other_charges, resp.other_charges_gst_pct,
           resp.items_total, resp.grand_total, resp.quotation_file, resp.submitted_by, CONVERT(VARCHAR(19), resp.submitted_at, 120) AS submitted_at,
           CAST(CASE WHEN rs.taken_response_sno = resp.rfq_response_sno THEN 1 ELSE 0 END AS BIT) AS is_taken,
           (SELECT ri.rfq_response_item_sno, ri.rfq_item_sno, ri.prod_sno, pm.prod_name, ri.specification, ri.qty, ri.unit, um.uom_name AS unit_name,
                   ri.is_quoted, ri.unit_price, ri.discount_pct, ri.tax_pct, ri.total_amount, ri.delivery_days, ri.remarks,
                   JSON_QUERY(ri.additional_json) AS additional
              FROM dbo.rfq_response_item ri
              LEFT JOIN dbo.product_master pm ON pm.prod_sno = ri.prod_sno
              LEFT JOIN dbo.uom_master um ON um.uom_sno = ri.unit
             WHERE ri.rfq_response_sno = resp.rfq_response_sno
             ORDER BY ri.rfq_item_sno
             FOR JSON PATH) AS items
    FROM dbo.rfq_response resp
    JOIN dbo.rfq_supplier rs ON rs.rfq_supplier_sno = resp.rfq_supplier_sno
    WHERE resp.rfq_supplier_sno = @rfq_supplier_sno
    ORDER BY resp.version_no DESC;

    SELECT log_sno, event_type, event_by, event_note, CONVERT(VARCHAR(19), event_at, 120) AS event_at
    FROM dbo.rfq_supplier_log
    WHERE rfq_supplier_sno = @rfq_supplier_sno
    ORDER BY log_sno DESC;
END
GO
-- "Take as final quotation": turns one submitted version into a normal supplier quotation (PO approval workflow etc.)
-- by calling the existing sp_nt_CreateSupplierQuotation. {rfq_response_sno, taken_by}
-- No outer transaction on purpose: sp_nt_CreateSupplierQuotation owns its transaction and ROLLBACKs on error, which
-- would otherwise doom ours. The link-back below is its own small transaction; if it fails the new quotation is
-- switched off again so nothing half-linked is left behind.
CREATE OR ALTER PROCEDURE dbo.sp_nt_TakeRfqResponse
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) <> 1 THROW 53130, N'Invalid JSON input.', 1;

    DECLARE @rfq_response_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.rfq_response_sno') AS INT),
            @taken_by VARCHAR(20) = NULLIF(JSON_VALUE(@jsonInput, '$.taken_by'), '');
    IF @rfq_response_sno IS NULL THROW 53131, N'rfq_response_sno is required.', 1;
    IF @taken_by IS NULL THROW 53132, N'taken_by is required.', 1;

    DECLARE @rfq_supplier_sno INT, @rfq_sno INT, @vendor_sno INT, @rs_status VARCHAR(20), @rfq_status CHAR(1), @version INT,
            @pr_basic_sno INT, @pr_no VARCHAR(50), @split_group INT, @com INT, @div INT, @brn INT, @dept INT, @rfq_no VARCHAR(30),
            @ref VARCHAR(50), @qdate DATE, @valid DATE, @cur VARCHAR(10), @terms NVARCHAR(200), @days INT, @remarks NVARCHAR(200),
            @file NVARCHAR(500), @fr DECIMAL(18,2), @frg DECIMAL(9,3), @oc DECIMAL(18,2), @ocg DECIMAL(9,3), @frt VARCHAR(10);

    SELECT @rfq_supplier_sno = resp.rfq_supplier_sno, @rfq_sno = resp.rfq_sno, @version = resp.version_no,
           @ref = resp.quotation_ref_no, @qdate = ISNULL(resp.quotation_date, CAST(resp.submitted_at AS DATE)), @valid = resp.valid_upto,
           @cur = resp.currency_code, @terms = resp.payment_terms, @days = resp.delivery_days, @remarks = resp.remarks,
           @file = resp.quotation_file, @fr = resp.freight_charges, @frg = resp.freight_gst_pct, @frt = resp.freight_type, @oc = resp.other_charges, @ocg = resp.other_charges_gst_pct,
           @vendor_sno = rs.vendor_sno, @rs_status = rs.status, @rfq_status = r.status,
           @pr_basic_sno = r.pr_basic_sno, @pr_no = r.pr_no, @split_group = r.split_group,
           @com = r.com_sno, @div = r.div_sno, @brn = r.brn_sno, @dept = r.dept_sno, @rfq_no = r.rfq_no
    FROM dbo.rfq_response resp
    JOIN dbo.rfq_supplier rs ON rs.rfq_supplier_sno = resp.rfq_supplier_sno
    JOIN dbo.rfq_info r ON r.rfq_sno = resp.rfq_sno
    WHERE resp.rfq_response_sno = @rfq_response_sno;

    IF @rfq_supplier_sno IS NULL THROW 53133, N'Quotation response not found.', 1;
    IF @rfq_status <> 'O' THROW 53134, N'This RFQ is closed.', 1;
    IF @rs_status = 'TAKEN' THROW 53135, N'A quotation has already been taken from this supplier for this RFQ.', 1;
    IF @rs_status <> 'SUBMITTED' THROW 53136, N'Only a submitted quotation can be taken - the supplier has been asked to revise it or has declined.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.rfq_response_item WHERE rfq_response_sno = @rfq_response_sno AND is_quoted = 1 AND unit_price > 0)
        THROW 53137, N'This response has no priced items.', 1;

    IF @ref IS NULL OR @ref = '' SET @ref = LEFT(@rfq_no + '-V' + CAST(@version AS VARCHAR(5)), 50);

    -- Same lookup sp_nt_CreateSupplierQuotation does. Checked here first because that procedure ROLLBACKs when it
    -- fails, and SQL Server does not allow a ROLLBACK inside the INSERT ... EXEC used below - the buyer would only
    -- see a cryptic error instead of this one.
    IF NOT EXISTS (
        SELECT 1 FROM dbo.workflow_types wt
        JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
        WHERE wt.brn_sno = @brn AND wt.dept_sno = @dept AND wt.com_sno = @com AND wt.div_sno = @div
          AND awm.entity_type = dbo.fn_resolve_approval_entity('PurchaseOrder', 'STANDARD')
          AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y'))
        THROW 53139, N'No active approval workflow is configured for this branch and department, so the quotation cannot be created yet.', 1;

    DECLARE @payload NVARCHAR(MAX) =
    (
        SELECT @pr_basic_sno AS pr_basic_sno, @pr_no AS pr_no, @vendor_sno AS vendor_sno, @ref AS quotation_ref_no,
               CONVERT(VARCHAR(10), @qdate, 23) AS quotation_date, CONVERT(VARCHAR(10), @valid, 23) AS valid_upto,
               @cur AS currency_code, @terms AS payment_terms, @days AS delivery_days, LEFT(@remarks, 200) AS remarks,
               @taken_by AS created_by, @com AS com_sno, @div AS div_sno, @brn AS brn_sno, @dept AS dept_sno,
               @file AS sq_quotation_file, @fr AS freight_charges, @frt AS freight_type, @frg AS freight_gst_pct, @ocg AS other_charges_gst_pct, @oc AS other_charges, @split_group AS split_group,
               (SELECT ri.pr_item_sno, ri.prod_sno, ri.specification, ri.qty, ri.unit, ri.unit_price, ri.discount_pct, ri.tax_pct,
                       ri.total_amount, ri.delivery_days, ri.remarks, JSON_QUERY(ri.additional_json) AS additional
                  FROM dbo.rfq_response_item ri
                 WHERE ri.rfq_response_sno = @rfq_response_sno AND ri.is_quoted = 1 AND ri.unit_price > 0
                 ORDER BY ri.rfq_item_sno
                 FOR JSON PATH) AS items
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );

    CREATE TABLE #created (success INT, message NVARCHAR(MAX), c3 INT NULL, c4 INT NULL);
    BEGIN TRY
        INSERT INTO #created EXEC dbo.sp_nt_CreateSupplierQuotation @payload;
    END TRY
    BEGIN CATCH
        DECLARE @em NVARCHAR(1500) = ERROR_MESSAGE();
        IF @@TRANCOUNT > 0 ROLLBACK;
        SET @em = LEFT(N'The quotation could not be created from this response: ' + ISNULL(@em, N'unknown error'), 2000);
        THROW 53140, @em, 1;
    END CATCH

    DECLARE @ok INT, @msg NVARCHAR(MAX), @sq_basic_sno INT;
    SELECT TOP 1 @ok = success, @msg = message, @sq_basic_sno = c3 FROM #created;
    IF ISNULL(@ok, 0) <> 1 OR @sq_basic_sno IS NULL
    BEGIN
        SET @msg = LEFT(ISNULL(@msg, N'The quotation could not be created.'), 2000);
        THROW 53138, @msg, 1;
    END

    BEGIN TRY
        BEGIN TRAN;
        -- sp_nt_CreateSupplierQuotation does not store the GST % on freight / other charges; carry them over here.
        UPDATE dbo.supplier_quotation_info
        SET rfq_sno = @rfq_sno, rfq_response_sno = @rfq_response_sno, freight_gst_pct = @frg, other_charges_gst_pct = @ocg, freight_type = ISNULL(@frt, 'PAY')
        WHERE sq_basic_sno = @sq_basic_sno;

        UPDATE dbo.rfq_supplier
        SET status = 'TAKEN', taken_response_sno = @rfq_response_sno, taken_sq_basic_sno = @sq_basic_sno, taken_by = @taken_by, taken_at = GETDATE()
        WHERE rfq_supplier_sno = @rfq_supplier_sno;

        INSERT INTO dbo.rfq_supplier_log (rfq_sno, rfq_supplier_sno, event_type, event_by, event_note)
        VALUES (@rfq_sno, @rfq_supplier_sno, 'TAKEN', @taken_by, CONCAT(N'Version ', @version, N' taken as the final quotation (quotation #', @sq_basic_sno, N')'));
        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        UPDATE dbo.supplier_quotation_info SET is_active = 0 WHERE sq_basic_sno = @sq_basic_sno;
        THROW;
    END CATCH

    SELECT @sq_basic_sno AS sq_basic_sno, @ref AS quotation_ref_no, @vendor_sno AS vendor_sno, @rfq_no AS rfq_no, @version AS version_no;
END
GO
