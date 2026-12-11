-- ── sp_nt_GetAssetRegister ────────────────────────────────────────────────
-- @jsonInput: { hierarchy:[{com_sno,div_sno,brn_sno}], dept_sno?, search?, only_in_use? }
-- One row per issued line (department + product + issue). The UI groups by product.
CREATE     PROCEDURE dbo.sp_nt_GetAssetRegister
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
        JOIN dbo.subcategory_master sc    ON sc.subcat_sno = p.subcat_sno AND sc.subcat_stock_type = 'Non-Regular'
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