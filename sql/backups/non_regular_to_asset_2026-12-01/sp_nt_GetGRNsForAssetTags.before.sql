-- ============================================================
-- 59_asset_tags_exclude_perishable.sql   (Non_trade_Dev)
-- GRN Asset Tags: only product lines (prod_sno set) whose subcategory stock type is
-- Regular or Non-Regular get tags. Perishable lines are skipped everywhere
-- (unit count on the GRN list, tag generation, tag listing).
-- Re-runnable.
-- ============================================================

-- approved GRNs with how many taggable units / tags each has
CREATE   PROCEDURE dbo.sp_nt_GetGRNsForAssetTags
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