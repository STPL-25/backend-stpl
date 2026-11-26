-- One RFQ for the Quotation Entry screen (opening it marks it Viewed). {kyc_basic_info_sno, rfq_supplier_sno}
-- Result sets: 1 header, 2 items (with the supplier's latest prices), 3 latest response header, 4 version history,
--              5 payment-terms choices.
CREATE   PROCEDURE dbo.sp_nt_GetRfqDetailForSupplier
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
           resp.freight_charges, resp.freight_gst_pct, resp.other_charges, resp.other_charges_gst_pct,
           resp.items_total, resp.grand_total, resp.quotation_file, CONVERT(VARCHAR(19), resp.submitted_at, 120) AS submitted_at
    FROM dbo.rfq_response resp WHERE resp.rfq_response_sno = @cur_resp;

    -- 4. version history
    SELECT resp.version_no, CONVERT(VARCHAR(19), resp.submitted_at, 120) AS submitted_at, resp.grand_total,
           CONVERT(VARCHAR(10), resp.valid_upto, 23) AS valid_upto, resp.change_note, resp.quotation_file
    FROM dbo.rfq_response resp WHERE resp.rfq_supplier_sno = @rs ORDER BY resp.version_no DESC;

    -- 5. payment-terms master
    SELECT payment_terms_name FROM dbo.payment_terms_master WHERE is_active = 'Y' ORDER BY payment_terms_name;
END