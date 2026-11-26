-- "Take as final quotation": turns one submitted version into a normal supplier quotation (PO approval workflow etc.)
-- by calling the existing sp_nt_CreateSupplierQuotation. {rfq_response_sno, taken_by}
-- No outer transaction on purpose: sp_nt_CreateSupplierQuotation owns its transaction and ROLLBACKs on error, which
-- would otherwise doom ours. The link-back below is its own small transaction; if it fails the new quotation is
-- switched off again so nothing half-linked is left behind.
CREATE   PROCEDURE dbo.sp_nt_TakeRfqResponse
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
            @file NVARCHAR(500), @fr DECIMAL(18,2), @frg DECIMAL(9,3), @oc DECIMAL(18,2), @ocg DECIMAL(9,3);

    SELECT @rfq_supplier_sno = resp.rfq_supplier_sno, @rfq_sno = resp.rfq_sno, @version = resp.version_no,
           @ref = resp.quotation_ref_no, @qdate = ISNULL(resp.quotation_date, CAST(resp.submitted_at AS DATE)), @valid = resp.valid_upto,
           @cur = resp.currency_code, @terms = resp.payment_terms, @days = resp.delivery_days, @remarks = resp.remarks,
           @file = resp.quotation_file, @fr = resp.freight_charges, @frg = resp.freight_gst_pct, @oc = resp.other_charges, @ocg = resp.other_charges_gst_pct,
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
               @file AS sq_quotation_file, @fr AS freight_charges, @oc AS other_charges, @split_group AS split_group,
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
        SET rfq_sno = @rfq_sno, rfq_response_sno = @rfq_response_sno, freight_gst_pct = @frg, other_charges_gst_pct = @ocg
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