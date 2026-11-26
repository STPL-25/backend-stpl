-- Every submitted version of one supplier's response, newest first, each with its priced lines.
CREATE   PROCEDURE dbo.sp_nt_GetRfqResponseVersions
    @rfq_supplier_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT resp.rfq_response_sno, resp.rfq_supplier_sno, resp.version_no, resp.is_current,
           resp.quotation_ref_no, CONVERT(VARCHAR(10), resp.quotation_date, 23) AS quotation_date, CONVERT(VARCHAR(10), resp.valid_upto, 23) AS valid_upto,
           resp.currency_code, resp.payment_terms, resp.delivery_days,
           resp.remarks, resp.change_note, resp.freight_charges, resp.freight_gst_pct, resp.other_charges, resp.other_charges_gst_pct,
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