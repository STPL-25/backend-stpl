-- Stores a submission as the next version.
-- {kyc_basic_info_sno, rfq_supplier_sno, quotation_ref_no?, quotation_date?, valid_upto, currency_code?, payment_terms?,
--  delivery_days?, remarks?, change_note (required from v2), freight_charges?, freight_gst_pct?, other_charges?,
--  other_charges_gst_pct?, quotation_file?, submitted_by, items:[{rfq_item_sno, is_quoted, unit_price, discount_pct,
--  tax_pct, delivery_days, remarks, additional:[...]}]}
CREATE   PROCEDURE dbo.sp_nt_SubmitRfqResponse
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
                                  delivery_days, remarks, change_note, freight_charges, freight_gst_pct, other_charges, other_charges_gst_pct,
                                  quotation_file, is_current, submitted_by)
    VALUES (@rs, @rfq_sno, @ver, @ref, @qdate, @valid, @cur, @terms, @days, @remarks, @change, @fr, @frg, @oc, @ocg, @file, 'Y', @by);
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