-- ============================================================
-- 186: Approver "Can Edit Data" - PO approval (supplier quotation)       (Stage 2, part 1)
-- Database: Non_trade_Dev. Re-runnable (CREATE OR ALTER). Needs sql/185 (approval_edit_history) first.
-- Rollback: sql/backups/186_approver_edit_quotation_2026-12-07_ROLLBACK.sql
--
-- On the PO approval screen the approver whose stage has "Can Edit Data" = Yes may change every detail of the quotation
-- that is waiting on them: the header (ref no, dates, currency, terms, delivery days, remarks, document), freight / other
-- charges, buyback, advance payment, and the lines (add / remove / quantity, price, discount, GST, delivery days, remarks,
-- Warranty / AMC covers). The approval CONTINUES at the same stage; the change is stored in dbo.approval_edit_history
-- (entity_type 'PO_QUOTATION', entity_ref = the quotation's sq_basic_sno).
--   1. fn_nt_QuotationEditGate        the one place that says "this caller may edit this quotation now" (the list uses it too)
--   2. fn_quotation_edit_snapshot     before / after picture of a quotation
--   3. sp_nt_ApproverEditQuotation    the edit (gate -> lock -> before -> apply -> recompute -> after -> log)
--   4. sp_nt_GetQuotationsForApproval can_edit on every quotation (same gate)
-- Gate = what sp_nt_ApproveSupplierQuotation would accept from this caller: status 'P', the quotation's approver_ecno is the
-- caller, the caller is a stage of the workflow's CURRENT definition (latest active workflow_stage row, first matching stage),
-- and that stage has can_edit_data = 'Y'. The client's copy of the stages is never trusted.
-- Locked (they decide which workflow / supplier applies): company, division, branch, department, supplier, the PR link.
-- Derived values are worked out here: line totals, MSME flag, intrastate flag. Error codes 52300-52319.
-- ============================================================
CREATE OR ALTER FUNCTION dbo.fn_nt_QuotationEditGate (@sq_basic_sno INT, @ecno VARCHAR(30))
RETURNS TABLE
AS
RETURN
(
    SELECT TOP 1
           CAST(j.[key] AS INT)                          AS stage_seq,
           JSON_VALUE(j.[value], '$.stage')              AS stage_name,
           CAST(CASE WHEN JSON_VALUE(j.[value], '$.can_edit_data') = 'Y' THEN 1 ELSE 0 END AS BIT) AS can_edit
    FROM dbo.supplier_quotation_info sq
    CROSS APPLY (SELECT TOP 1 CASE WHEN ISJSON(w.stage_order_json) = 1 THEN w.stage_order_json ELSE N'[]' END AS stages
                 FROM dbo.workflow_stage w
                 WHERE w.workflow_types_id = sq.workflow_types_id AND w.is_active = 'Y'
                 ORDER BY w.stage_id DESC) ws
    CROSS APPLY OPENJSON(ws.stages) j
    WHERE sq.sq_basic_sno = @sq_basic_sno AND sq.is_active = 1 AND sq.status = 'P'
      AND @ecno IS NOT NULL AND sq.approver_ecno = @ecno
      AND JSON_VALUE(j.[value], '$.approver_ecno') = @ecno
    ORDER BY CAST(j.[key] AS INT)
);
GO

CREATE OR ALTER FUNCTION dbo.fn_quotation_edit_snapshot (@sq_basic_sno INT)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    RETURN (
        SELECT
            JSON_QUERY((SELECT q.quotation_ref_no, q.quotation_date, q.valid_upto, q.currency_code, q.payment_terms, q.delivery_days, q.remarks,
                               q.freight_type, q.freight_charges, q.freight_gst_pct, q.other_charges, q.other_charges_gst_pct,
                               q.buyback_available, q.buyback_value, q.advance_payment_required, q.advance_payment_pct,
                               q.sq_quotation_file AS document
                        FROM dbo.supplier_quotation_info q WHERE q.sq_basic_sno = @sq_basic_sno
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS header,
            JSON_QUERY((SELECT a.advance_payment_pct, a.gst_applicable, a.gst_pct, a.reason, a.note,
                               JSON_QUERY(CASE WHEN ISJSON(a.adv_issue_stages) = 1 THEN a.adv_issue_stages END) AS stages
                        FROM dbo.supplier_advance a WHERE a.sq_basic_sno = @sq_basic_sno AND a.is_active = 'Y'
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS advance,
            (SELECT i.pr_item_sno, COALESCE(pm.prod_name, sm.service_name) AS name, ISNULL(i.specification, '') AS specification,
                    i.qty, i.unit, um.uom_name AS uom, i.unit_price, i.discount_pct, i.tax_pct, i.total_amount, i.delivery_days,
                    ISNULL(i.remarks, '') AS remarks,
                    JSON_QUERY(CASE WHEN ISJSON(i.additional_json) = 1 THEN i.additional_json END) AS additional
             FROM dbo.supplier_quotation_items i
             LEFT JOIN dbo.product_master pm ON pm.prod_sno = i.prod_sno
             LEFT JOIN dbo.pr_item_details pid ON pid.pr_item_sno = i.pr_item_sno
             LEFT JOIN dbo.service_master sm ON sm.service_sno = pid.service_sno
             LEFT JOIN dbo.uom_master um ON um.uom_sno = i.unit
             WHERE i.sq_basic_sno = @sq_basic_sno AND i.is_active = 1
             ORDER BY i.pr_item_sno
             FOR JSON PATH) AS items,
            -- what is payable: items + charges (with their GST) - buyback; a "To Pay" freight is not billed
            (SELECT ROUND(ISNULL(it.s, 0)
                          + CASE WHEN UPPER(ISNULL(q.freight_type, 'PAY')) = 'TO_PAY' THEN 0 ELSE ISNULL(q.freight_charges, 0) * (1 + ISNULL(q.freight_gst_pct, 0) / 100.0) END
                          + ISNULL(q.other_charges, 0) * (1 + ISNULL(q.other_charges_gst_pct, 0) / 100.0)
                          - CASE WHEN q.buyback_available = 1 THEN ISNULL(q.buyback_value, 0) ELSE 0 END, 2)
             FROM dbo.supplier_quotation_info q
             OUTER APPLY (SELECT SUM(i.total_amount) AS s FROM dbo.supplier_quotation_items i WHERE i.sq_basic_sno = q.sq_basic_sno AND i.is_active = 1) it
             WHERE q.sq_basic_sno = @sq_basic_sno) AS payable
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
END
GO

-- @jsonInput: {"sq_basic_sno":45,"edited_by":"<session ecno>","reason":"..",
--              "quotation_ref_no":"..","quotation_date":"2026-12-01","valid_upto":"..","currency_code":"INR","payment_terms":"..",
--              "delivery_days":10,"remarks":"..","sq_quotation_file":"<url, blank = keep the stored one>",
--              "freight_type":"PAY|TO_PAY","freight_charges":0,"freight_gst_pct":0,"other_charges":0,"other_charges_gst_pct":0,
--              "buyback_available":false,"buyback_value":0,"advance_payment_required":false,"advance_payment_pct":0,
--              "advance_payment_data":{"gst_pct":18,"gst_applicable":true,"reason":"..","note":"..","stages":[..]},
--              "items":[{"pr_item_sno":12,"specification":"..","qty":5,"unit_price":100,"discount_pct":0,"tax_pct":18,
--                        "delivery_days":7,"remarks":"..","additional":[..]}]}
--   items is the FULL list to keep: a line left out is removed, a pr_item_sno not on the quotation yet is added.
--   A field that is missing keeps the stored value; an empty string clears a text field.
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproverEditQuotation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    -- No XACT_ABORT (same reason as sp_nt_PrApprovalAct): a validation THROW must leave the caller's transaction (if any)
    -- rollback-able to our savepoint instead of dooming it.

    IF ISJSON(@jsonInput) <> 1
        THROW 52300, N'Invalid JSON input.', 1;

    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @sq_basic_sno INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.sq_basic_sno') AS INT),
            @by           VARCHAR(30)   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.edited_by'))), ''),
            @reason       NVARCHAR(1000) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.reason'))), ''),
            @vendor_sno   INT, @com_sno INT, @pr_basic_sno INT, @pr_no VARCHAR(50), @status CHAR(1), @appr VARCHAR(20), @sq_adv_sno INT,
            @stage_seq    INT, @stage_name NVARCHAR(200), @can_edit BIT,
            @before NVARCHAR(MAX), @after NVARCHAR(MAX), @edit_sno BIGINT;

    BEGIN TRY
        IF @own_tran = 1
            BEGIN TRAN;
        ELSE
            SAVE TRAN aq_edit_quotation;

        IF @sq_basic_sno IS NULL OR @by IS NULL
            THROW 52301, N'Quotation not found.', 1;

        -- ── lock the row, then the gate ─────────────────────────────────────────────────────────────────────────────
        DECLARE @cur_ref VARCHAR(50), @cur_cur VARCHAR(10), @cur_terms VARCHAR(200), @cur_remarks VARCHAR(200), @cur_days INT,
                @cur_qdate DATE, @cur_valid DATE, @cur_ftype VARCHAR(10), @cur_fch DECIMAL(18,2), @cur_och DECIMAL(18,2),
                @cur_fgst DECIMAL(5,2), @cur_ogst DECIMAL(5,2), @cur_bb BIT, @cur_bbv DECIMAL(38,0), @cur_adv BIT, @cur_advp DECIMAL(38,0);
        SELECT @vendor_sno = vendor_sno, @com_sno = com_sno, @pr_basic_sno = pr_basic_sno, @pr_no = pr_no, @status = status,
               @appr = approver_ecno, @sq_adv_sno = sq_adv_sno,
               @cur_ref = quotation_ref_no, @cur_cur = currency_code, @cur_terms = payment_terms, @cur_remarks = remarks,
               @cur_days = delivery_days, @cur_qdate = quotation_date, @cur_valid = valid_upto, @cur_ftype = freight_type,
               @cur_fch = freight_charges, @cur_och = other_charges, @cur_fgst = freight_gst_pct, @cur_ogst = other_charges_gst_pct,
               @cur_bb = buyback_available, @cur_bbv = buyback_value, @cur_adv = advance_payment_required, @cur_advp = advance_payment_pct
        FROM dbo.supplier_quotation_info WITH (UPDLOCK, HOLDLOCK)
        WHERE sq_basic_sno = @sq_basic_sno AND is_active = 1;

        IF @vendor_sno IS NULL
            THROW 52301, N'Quotation not found.', 1;
        IF ISNULL(@status, 'P') <> 'P' OR @appr IS NULL OR @appr <> @by
            THROW 52302, N'This quotation is not waiting for your approval, so it cannot be edited by you.', 1;

        SELECT @stage_seq = g.stage_seq, @stage_name = g.stage_name, @can_edit = g.can_edit
        FROM dbo.fn_nt_QuotationEditGate(@sq_basic_sno, @by) g;
        IF ISNULL(@can_edit, 0) <> 1
            THROW 52303, N'Your approval stage is not allowed to edit the data (Can Edit Data is off for this stage).', 1;
        IF @reason IS NULL OR LEN(@reason) < 3
            THROW 52304, N'Give a reason for the change (at least 3 characters).', 1;

        -- ── header ──────────────────────────────────────────────────────────────────────────────────────────────────
        DECLARE @quotation_ref_no NVARCHAR(500)  = ISNULL(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.quotation_ref_no'))), @cur_ref),
                @quotation_date   DATE           = CASE WHEN JSON_VALUE(@jsonInput, '$.quotation_date') IS NULL THEN @cur_qdate ELSE TRY_CAST(NULLIF(JSON_VALUE(@jsonInput, '$.quotation_date'), '') AS DATE) END,
                @valid_upto       DATE           = CASE WHEN JSON_VALUE(@jsonInput, '$.valid_upto') IS NULL THEN @cur_valid ELSE TRY_CAST(NULLIF(JSON_VALUE(@jsonInput, '$.valid_upto'), '') AS DATE) END,
                @currency_code    NVARCHAR(100)  = ISNULL(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.currency_code'))), ''), @cur_cur),
                @payment_terms    NVARCHAR(1000) = ISNULL(JSON_VALUE(@jsonInput, '$.payment_terms'), @cur_terms),
                @remarks          NVARCHAR(1000) = ISNULL(JSON_VALUE(@jsonInput, '$.remarks'), @cur_remarks),
                @delivery_days    INT            = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.delivery_days') AS INT), @cur_days),
                @sq_quotation_file NVARCHAR(MAX) = NULLIF(JSON_VALUE(@jsonInput, '$.sq_quotation_file'), ''),
                @freight_type     VARCHAR(10)    = CASE WHEN JSON_VALUE(@jsonInput, '$.freight_type') IS NULL THEN @cur_ftype
                                                        WHEN UPPER(REPLACE(REPLACE(JSON_VALUE(@jsonInput, '$.freight_type'), ' ', '_'), '-', '_')) = 'TO_PAY' THEN 'TO_PAY' ELSE 'PAY' END,
                @freight_charges  DECIMAL(38,4)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.freight_charges') AS DECIMAL(38,4)), ISNULL(@cur_fch, 0)),
                @other_charges    DECIMAL(38,4)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.other_charges') AS DECIMAL(38,4)), ISNULL(@cur_och, 0)),
                @freight_gst_pct  DECIMAL(38,4)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.freight_gst_pct') AS DECIMAL(38,4)), ISNULL(@cur_fgst, 0)),
                @other_gst_pct    DECIMAL(38,4)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.other_charges_gst_pct') AS DECIMAL(38,4)), ISNULL(@cur_ogst, 0)),
                @buyback_available BIT           = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.buyback_available') AS BIT), ISNULL(@cur_bb, 0)),
                @buyback_value    DECIMAL(38,4)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.buyback_value') AS DECIMAL(38,4)), ISNULL(@cur_bbv, 0)),
                @adv_required     BIT            = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_required') AS BIT), ISNULL(@cur_adv, 0)),
                @adv_pct          DECIMAL(38,4)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_pct') AS DECIMAL(38,4)), ISNULL(@cur_advp, 0)),
                @adv_json         NVARCHAR(MAX)  = JSON_QUERY(@jsonInput, '$.advance_payment_data'),
                @adv_gst_pct      DECIMAL(10,3)  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_data.gst_pct') AS DECIMAL(10,3)), 0),
                @adv_reason       NVARCHAR(500)  = JSON_VALUE(@jsonInput, '$.advance_payment_data.reason'),
                @adv_note         NVARCHAR(500)  = JSON_VALUE(@jsonInput, '$.advance_payment_data.note'),
                @adv_stages       NVARCHAR(MAX)  = JSON_QUERY(@jsonInput, '$.advance_payment_data.stages'),
                @adv_gst_appl     CHAR(1)        = CASE WHEN ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_data.gst_applicable') AS BIT), 0) = 1 THEN 'Y' ELSE 'N' END,
                @is_msme          CHAR(1), @msme_type VARCHAR(20), @is_intrastate BIT;

        IF @quotation_date IS NULL
            THROW 52305, N'The quotation date is required and must be a valid date.', 1;
        IF JSON_VALUE(@jsonInput, '$.valid_upto') IS NOT NULL AND JSON_VALUE(@jsonInput, '$.valid_upto') <> '' AND @valid_upto IS NULL
            THROW 52305, N'The valid-upto date is not a valid date.', 1;
        IF LEN(@quotation_ref_no) > 50 OR LEN(@currency_code) > 10 OR LEN(@payment_terms) > 200 OR LEN(@remarks) > 200
            THROW 52313, N'Quotation ref no can be at most 50, payment terms and remarks at most 200 characters.', 1;
        IF @delivery_days < 0 OR @delivery_days > 99999
            THROW 52311, N'Delivery days must be between 0 and 99999.', 1;
        IF @freight_gst_pct < 0 OR @freight_gst_pct > 100 OR @other_gst_pct < 0 OR @other_gst_pct > 100
            THROW 52308, N'Charges GST % must be between 0 and 100.', 1;
        IF @freight_charges < 0 OR @other_charges < 0 OR @freight_charges > 99999999 OR @other_charges > 99999999
            THROW 52309, N'Freight / other charges cannot be negative or above 99,999,999.', 1;
        IF @buyback_value < 0 OR @buyback_value > 99999999 OR @adv_pct < 0 OR @adv_pct > 100
            THROW 52309, N'Buyback cannot be negative or above 99,999,999, and the advance % must be between 0 and 100.', 1;

        -- To Pay: the receiver pays the transporter directly, so nothing is billed for freight (no amount, no GST).
        IF @freight_type = 'TO_PAY' SELECT @freight_charges = 0, @freight_gst_pct = 0;
        IF @buyback_available = 0 SET @buyback_value = 0;
        IF @adv_required = 0 SET @adv_pct = 0;

        -- ── lines ───────────────────────────────────────────────────────────────────────────────────────────────────
        IF JSON_QUERY(@jsonInput, '$.items') IS NULL OR NOT EXISTS (SELECT 1 FROM OPENJSON(@jsonInput, '$.items'))
            THROW 52306, N'At least one line is required.', 1;

        CREATE TABLE #aq_items (pr_item_sno INT NULL, specification NVARCHAR(1000) NULL, qty DECIMAL(18,4) NULL, unit_price DECIMAL(18,4) NULL,
                                discount_pct DECIMAL(18,4) NULL, tax_pct DECIMAL(18,4) NULL, delivery_days INT NULL, remarks NVARCHAR(1000) NULL,
                                additional_json NVARCHAR(MAX) NULL, total DECIMAL(38,6) NULL);
        INSERT INTO #aq_items (pr_item_sno, specification, qty, unit_price, discount_pct, tax_pct, delivery_days, remarks, additional_json)
        SELECT n.pr_item_sno, n.specification, n.qty, n.unit_price, ISNULL(n.discount_pct, 0), ISNULL(n.tax_pct, 0), ISNULL(n.delivery_days, 0), n.remarks, n.additional_json
        FROM OPENJSON(@jsonInput, '$.items') WITH (
                 pr_item_sno INT '$.pr_item_sno', specification NVARCHAR(1000) '$.specification', qty DECIMAL(18,4) '$.qty',
                 unit_price DECIMAL(18,4) '$.unit_price', discount_pct DECIMAL(18,4) '$.discount_pct', tax_pct DECIMAL(18,4) '$.tax_pct',
                 delivery_days INT '$.delivery_days', remarks NVARCHAR(1000) '$.remarks', additional_json NVARCHAR(MAX) '$.additional' AS JSON) n;

        IF EXISTS (SELECT 1 FROM #aq_items WHERE pr_item_sno IS NULL)
            THROW 52310, N'Every line must be one of the requisition''s items.', 1;
        IF EXISTS (SELECT 1 FROM #aq_items GROUP BY pr_item_sno HAVING COUNT(*) > 1)
            THROW 52310, N'A line is listed twice.', 1;
        -- an item that is not on this quotation yet must be an item of the requisition (and of this quotation's split group)
        DECLARE @grp INT = CASE WHEN CHARINDEX('/', @pr_no) > 0 THEN TRY_CAST(SUBSTRING(@pr_no, CHARINDEX('/', @pr_no) + 1, 10) AS INT) END;
        IF EXISTS (SELECT 1 FROM #aq_items n
                   WHERE NOT EXISTS (SELECT 1 FROM dbo.supplier_quotation_items qi WHERE qi.sq_basic_sno = @sq_basic_sno AND qi.pr_item_sno = n.pr_item_sno)
                     AND NOT EXISTS (SELECT 1 FROM dbo.pr_item_details p
                                     WHERE p.pr_item_sno = n.pr_item_sno AND p.pr_basic_sno = @pr_basic_sno AND p.is_active = 'Y'
                                       AND ((@grp IS NULL AND p.[group] IS NULL) OR p.[group] = @grp)))
            THROW 52310, N'One of the lines is not an item of this requisition.', 1;
        IF EXISTS (SELECT 1 FROM #aq_items WHERE qty IS NULL OR qty <= 0 OR qty > 9999999.999 OR unit_price IS NULL OR unit_price <= 0 OR unit_price > 9999999.99
                                              OR discount_pct < 0 OR discount_pct > 100 OR tax_pct < 0 OR tax_pct > 100 OR delivery_days < 0 OR delivery_days > 99999)
            THROW 52311, N'On every line the quantity and unit price must be above zero (within the allowed size), discount and GST between 0 and 100.', 1;
        IF EXISTS (SELECT 1 FROM #aq_items WHERE LEN(ISNULL(specification, N'')) > 200 OR LEN(ISNULL(remarks, N'')) > 200)
            THROW 52313, N'Specification and remarks can be at most 200 characters per line.', 1;
        IF EXISTS (SELECT 1 FROM #aq_items WHERE additional_json IS NOT NULL AND ISJSON(additional_json) <> 1)
            THROW 52314, N'The Warranty / AMC details of a line are not valid.', 1;
        UPDATE #aq_items SET additional_json = NULL WHERE additional_json IS NULL OR additional_json = N'[]';

        -- the line total is worked out here, never taken from the screen
        UPDATE #aq_items SET total = ROUND(CAST(CAST(qty AS FLOAT) * CAST(unit_price AS FLOAT) * (1 - CAST(discount_pct AS FLOAT) / 100.0) * (1 + CAST(tax_pct AS FLOAT) / 100.0) AS DECIMAL(38,6)), 2);
        IF EXISTS (SELECT 1 FROM #aq_items WHERE total > 99999999.99)
            THROW 52312, N'A line total exceeds the allowed limit.', 1;

        -- MSME + intrastate come from the supplier KYC / billing GST, never from the client.
        SELECT @is_msme = si.is_msme, @msme_type = si.msme_type, @is_intrastate = si.is_intrastate
        FROM dbo.fn_nt_QuotationSupplyInfo(@vendor_sno, @com_sno) si;

        SET @before = dbo.fn_quotation_edit_snapshot(@sq_basic_sno);

        UPDATE dbo.supplier_quotation_info
        SET quotation_ref_no = @quotation_ref_no, quotation_date = @quotation_date, valid_upto = @valid_upto,
            currency_code = @currency_code, payment_terms = @payment_terms, delivery_days = @delivery_days, remarks = @remarks,
            buyback_available = @buyback_available, buyback_value = @buyback_value,
            advance_payment_required = @adv_required, advance_payment_pct = @adv_pct,
            freight_charges = @freight_charges, other_charges = @other_charges, freight_gst_pct = @freight_gst_pct,
            freight_type = @freight_type, other_charges_gst_pct = @other_gst_pct,
            is_msme = @is_msme, msme_type = @msme_type, is_intrastate = @is_intrastate,
            sq_quotation_file = ISNULL(@sq_quotation_file, sq_quotation_file),
            modifed_by = @by, modifed_date = CAST(GETDATE() AS DATE)
        WHERE sq_basic_sno = @sq_basic_sno;

        -- lines: drop the ones left out, update the ones that stay, add the new ones (product / unit come from the requisition)
        UPDATE qi SET qi.is_active = 0
        FROM dbo.supplier_quotation_items qi
        WHERE qi.sq_basic_sno = @sq_basic_sno AND qi.is_active = 1
          AND NOT EXISTS (SELECT 1 FROM #aq_items n WHERE n.pr_item_sno = qi.pr_item_sno);

        UPDATE qi
        SET qi.specification = n.specification, qi.qty = n.qty, qi.unit_price = n.unit_price, qi.discount_pct = n.discount_pct,
            qi.tax_pct = n.tax_pct, qi.total_amount = n.total, qi.delivery_days = n.delivery_days, qi.remarks = n.remarks,
            qi.additional_json = n.additional_json, qi.is_active = 1
        FROM dbo.supplier_quotation_items qi
        JOIN #aq_items n ON n.pr_item_sno = qi.pr_item_sno
        WHERE qi.sq_basic_sno = @sq_basic_sno;

        INSERT INTO dbo.supplier_quotation_items
            (sq_basic_sno, pr_item_sno, prod_sno, specification, qty, unit, unit_price, discount_pct, tax_pct, total_amount, delivery_days, remarks, is_active, additional_json)
        SELECT @sq_basic_sno, n.pr_item_sno, p.prod_sno, n.specification, n.qty, p.unit, n.unit_price, n.discount_pct, n.tax_pct, n.total,
               n.delivery_days, n.remarks, 1, n.additional_json
        FROM #aq_items n
        JOIN dbo.pr_item_details p ON p.pr_item_sno = n.pr_item_sno
        WHERE NOT EXISTS (SELECT 1 FROM dbo.supplier_quotation_items qi WHERE qi.sq_basic_sno = @sq_basic_sno AND qi.pr_item_sno = n.pr_item_sno);

        -- advance: switched off -> deactivate; on -> update the existing row or create one
        IF @adv_required = 1 AND @adv_json IS NOT NULL
        BEGIN
            IF @sq_adv_sno IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.supplier_advance WHERE sq_adv_sno = @sq_adv_sno)
                UPDATE dbo.supplier_advance
                SET quotation_ref_no = LEFT(@quotation_ref_no, 50), payment_terms = LEFT(@payment_terms, 50), advance_payment_pct = @adv_pct,
                    gst_applicable = @adv_gst_appl, gst_pct = @adv_gst_pct, reason = LEFT(@adv_reason, 200), note = LEFT(@adv_note, 200),
                    adv_issue_stages = @adv_stages, is_active = 'Y'
                WHERE sq_adv_sno = @sq_adv_sno;
            ELSE
            BEGIN
                INSERT INTO dbo.supplier_advance
                    (sq_basic_sno, quotation_ref_no, payment_terms, advance_payment_pct, gst_applicable, gst_pct, reason, note, adv_issue_stages, is_active, created_by, created_date)
                VALUES
                    (@sq_basic_sno, LEFT(@quotation_ref_no, 50), LEFT(@payment_terms, 50), @adv_pct, @adv_gst_appl, @adv_gst_pct,
                     LEFT(@adv_reason, 200), LEFT(@adv_note, 200), @adv_stages, 'Y', @by, CAST(GETDATE() AS DATE));
                SET @sq_adv_sno = SCOPE_IDENTITY();
                UPDATE dbo.supplier_quotation_info SET sq_adv_sno = @sq_adv_sno WHERE sq_basic_sno = @sq_basic_sno;
            END
        END
        ELSE
            UPDATE dbo.supplier_advance SET is_active = 'N' WHERE sq_basic_sno = @sq_basic_sno AND is_active = 'Y';

        SET @after = dbo.fn_quotation_edit_snapshot(@sq_basic_sno);
        IF @before = @after
            THROW 52307, N'Nothing was changed.', 1;

        DECLARE @ref VARCHAR(60) = CAST(@sq_basic_sno AS VARCHAR(60));
        EXEC dbo.sp_nt_LogApprovalEdit @entity_type = 'PO_QUOTATION', @entity_ref = @ref, @stage_seq = @stage_seq, @stage_name = @stage_name,
             @acted_as = 'STAGE', @edited_by = @by, @reason = @reason, @before_json = @before, @after_json = @after, @edit_sno = @edit_sno OUTPUT;

        DROP TABLE #aq_items;
        IF @own_tran = 1 COMMIT TRAN;

        SELECT 'EDIT_SAVED' AS result, @sq_basic_sno AS sq_basic_sno, @pr_no AS pr_no, @stage_seq AS stage_seq, @stage_name AS stage_name, @edit_sno AS edit_sno;
    END TRY
    BEGIN CATCH
        IF OBJECT_ID('tempdb..#aq_items') IS NOT NULL DROP TABLE #aq_items;
        IF @own_tran = 1
        BEGIN
            IF XACT_STATE() <> 0 ROLLBACK TRAN;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRAN aq_edit_quotation;      -- undo only our own writes; the caller decides the rest
        END;
        THROW;
    END CATCH
END
GO

-- ── sp_nt_GetQuotationsForApproval: can_edit (sql/186) ──
-- Only change vs the previous definition (sql/184): one extra column per quotation, can_edit.
-- ── sp_nt_GetQuotationsForApproval ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetQuotationsForApproval
    @Ecno VARCHAR(20),
    @HierarchyJson NVARCHAR(MAX) = NULL,
    @View VARCHAR(10) = NULL,          -- NULL = quotations waiting on @Ecno (as before); 'all' = every requisition @Ecno is involved in (Pending / Approved / Rejected)
    @Limit INT = NULL
AS
BEGIN TRY
    SET NOCOUNT ON;

    DECLARE @all BIT = CASE WHEN LOWER(ISNULL(@View, '')) = 'all' THEN 1 ELSE 0 END;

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
          AND (
                (@all = 0 AND sq.status IN ('P') AND sq.approver_ecno = @Ecno)
             OR (@all = 1 AND @Ecno IS NOT NULL
                 -- sql/184: a requisition whose quotation is with this person now, or that this person approved / rejected
                 AND ((sq.status = 'P' AND sq.approver_ecno = @Ecno)
                      OR EXISTS (SELECT 1 FROM supplier_quotation_history sh
                                 WHERE sh.pr_no = sq.pr_no AND sh.status_by = @Ecno AND sh.action_type IN ('APPROVED', 'FINAL_APPROVED', 'REJECTED'))))
              )
    )

    SELECT TOP (ISNULL(@Limit, 2147483647))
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

        -- ── sql/182: where the requisition's quotation stands (Approved once one quotation is, else Pending while it is with an approver) ──
        CASE
            WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'A') THEN 'A'
            WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'P' AND z.approver_ecno IS NOT NULL) THEN 'P'
            WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'R') THEN 'R'
        END AS bucket,
        CAST(CASE WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'P' AND z.approver_ecno = @Ecno)
                  THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
        -- sql/184: the list this requisition belongs on for this person
        CASE WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'P' AND z.approver_ecno = @Ecno) THEN 'P'
             ELSE (SELECT TOP 1 CASE sh.action_type WHEN 'REJECTED' THEN 'R' ELSE 'A' END
                   FROM supplier_quotation_history sh
                   WHERE sh.pr_no = pg.split_pr_no AND sh.status_by = @Ecno AND sh.action_type IN ('APPROVED', 'FINAL_APPROVED', 'REJECTED')
                   ORDER BY sh.sq_history_sno DESC)
        END AS my_bucket,

        -- ── PR Items (original) ───────────────────────────────────
        JSON_QUERY(
        (
            SELECT
                pid.pr_item_sno,
                pid.pr_basic_sno,
                pid.prod_sno,
                COALESCE(pm.prod_name, svcm1.service_name) AS prod_name,
                COALESCE(pm.prod_code, svcm1.service_code) AS prod_code,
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
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = pid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = pid.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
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
                -- sql/186: may the caller edit this quotation now (same gate as sp_nt_ApproverEditQuotation)
                CAST(ISNULL((SELECT g.can_edit FROM dbo.fn_nt_QuotationEditGate(sq.sq_basic_sno, @Ecno) g), 0) AS BIT) AS can_edit,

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
                        COALESCE(pm2.prod_name, svcm2.service_name) AS prod_name,
                        COALESCE(pm2.prod_code, svcm2.service_code) AS prod_code,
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
                    LEFT JOIN dbo.product_master pm2 ON pm2.prod_sno = sid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp2 ON svcp2.pr_item_sno = sid.pr_item_sno AND svcp2.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm2 ON svcm2.service_sno = svcp2.service_sno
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
              AND (@all = 1 OR (sq.status IN ('P') AND sq.approver_ecno = @Ecno))
            ORDER BY
                CAST(CASE WHEN ISNULL(sq.is_selected, 0) = 1 THEN 1 ELSE 0 END AS BIT) DESC,
                sq.sq_basic_sno
            FOR JSON PATH   -- ✅ produces: [{ quotation1 }, { quotation2 }, ...]
        )) AS quotations

    FROM pr_groups pg
    INNER JOIN eligible_prs ep
        ON ep.pr_basic_sno = pg.pr_basic_sno
       AND (ep.grp = pg.grp OR (ep.grp IS NULL AND pg.grp IS NULL))
    WHERE @all = 1
       OR (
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
        CASE WHEN @all = 1 THEN pg.pr_basic_sno END DESC,
        CASE WHEN @all = 0 THEN pg.pr_basic_sno END,
        pg.grp;

END TRY
BEGIN CATCH
    DECLARE @ErrorMessage  NVARCHAR(4000) = ERROR_MESSAGE(),
            @ErrorSeverity INT            = ERROR_SEVERITY(),
            @ErrorState    INT            = ERROR_STATE();

    RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
END CATCH;
GO
