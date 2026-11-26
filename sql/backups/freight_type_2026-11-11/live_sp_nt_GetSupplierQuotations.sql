CREATE   PROCEDURE [dbo].[sp_nt_GetSupplierQuotations]
    @pr_basic_sno INT,
    @pr_no        VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        sq.*,
        (
            SELECT
                sqi.sq_item_sno,
                sqi.sq_basic_sno,
                sqi.pr_item_sno,
                sqi.prod_sno,
                pm.prod_name,
                sqi.specification,
                sqi.qty        AS unit,
                sqi.unit       AS unit_sno,
                um.uom_name    AS unit_name,
                sqi.unit_price,
                sqi.discount_pct,
                sqi.tax_pct,
                sqi.total_amount,
                sqi.delivery_days,
                sqi.remarks,
                JSON_QUERY(sqi.additional_json) AS additional,
                sqi.is_active
            FROM supplier_quotation_items sqi
            INNER JOIN product_master pm
                ON sqi.prod_sno = pm.prod_sno
            LEFT JOIN uom_master um
                ON um.uom_sno = sqi.unit
            WHERE sqi.sq_basic_sno = sq.sq_basic_sno
              AND sqi.is_active = 1
            FOR JSON PATH
        ) AS sq_items,
        (
            SELECT
                sa.sq_adv_sno,
                sa.sq_basic_sno,
                sa.quotation_ref_no,
                sa.payment_terms,
                sa.advance_payment_pct,
                sa.gst_applicable,
                sa.gst_pct,
                sa.reason,
                sa.note,
                sa.adv_issue_stages,
                sa.is_active,
                sa.created_by,
                sa.created_date
            FROM dbo.supplier_advance sa
            WHERE sa.sq_basic_sno = sq.sq_basic_sno
              AND sa.is_active = 'Y'
            FOR JSON PATH
        ) AS supplier_advance
    FROM supplier_quotation_info sq
    WHERE
        sq.is_active   = 1
        AND sq.pr_basic_sno = @pr_basic_sno
        AND sq.pr_no        = @pr_no;
END;