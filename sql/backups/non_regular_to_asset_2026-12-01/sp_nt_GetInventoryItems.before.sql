-- =============================================================================
-- 98_inventory_stock_level_product_match.sql
-- Database: Non_trade_Dev (MSSQL)
--
-- Problem
-- -------
-- A Product Stock Level Master row (backend-stpl/sql/65_product_stock_level_master.sql)
-- is entered for one product at one Company/Division/Branch (or one warehouse
-- location). sp_nt_GetInventoryItems only attached that row to an inventory
-- line whose own com/div/brn (or location) fell inside that scope. Inventory is
-- bucketed per com/div/brn/dept (item_code "AUTO-<prod>-B<brn>-D<dept>", see
-- 34_inventory_dept_scope_fix.sql), so the same product usually has several
-- inventory lines — and a master row set for one scope never reached the lines
-- of the same product held under another branch/department. Live example
-- (Dev): Pressure Cooker (CG00001) has a master row for 1/3/4 (min 10, max 100,
-- ROL 30) but its three stock lines sit at 1/1/1, 14/14/13 and 1/1/1/D1 — none
-- of them showed the policy, so the Status badge / Min / Max / ROL ignored it.
--
-- Fix
-- ---
-- The item_code's branch/department suffix is only an inventory bucket, not
-- part of the product's identity. The product (prod_sno <-> product code) is
-- what the master is about, so when no master row matches the line's own scope
-- the lookup now falls back to the same product's active master row anyway.
--
-- Precedence is unchanged where a scope DOES match — a policy set for the
-- line's own scope always wins over a policy borrowed from another scope:
--     LOCATION match (100) > branch (3) > division (2) > company (1)
--   > same product, other scope (0, new) — ties broken by the closest org:
--     same company, then same division, then the most recently created row.
--
-- Additive result columns (nothing removed or renamed):
--   master_match  'SCOPE' (row matched the line's own scope, the previous
--                 behaviour) | 'PRODUCT' (borrowed on product code alone) |
--                 NULL (the product has no master row at all)
--   master_sno    which master row decided it — the Inventory screen merges the
--                 several lines of one product into a single record and uses it
--                 to apply each master policy once, not once per line
--   prod_code     the product code (CG00001), shown instead of the per-bucket
--                 "AUTO-1-B1-D1" item code once lines are merged
-- Everything else in the result set and every filter is exactly as in the live
-- procedure (pulled with OBJECT_DEFINITION() before editing; the
-- 29/30/31/34 copies on disk are older).
-- =============================================================================

CREATE   PROCEDURE dbo.sp_nt_GetInventoryItems
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @category  VARCHAR(50)  = NULL;
    DECLARE @warehouse VARCHAR(100) = NULL;
    DECLARE @status    VARCHAR(20)  = NULL;
    DECLARE @com_sno   INT          = NULL;
    DECLARE @div_sno   INT          = NULL;
    DECLARE @brn_sno   INT          = NULL;
    DECLARE @dept_sno  INT          = NULL;
    DECLARE @exclude_non_regular BIT = 0;
    DECLARE @HierarchyJson NVARCHAR(MAX) = NULL;

    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @category  = JSON_VALUE(@jsonInput, '$.category');
        SET @warehouse = JSON_VALUE(@jsonInput, '$.warehouse');
        SET @status    = JSON_VALUE(@jsonInput, '$.status');
        SET @com_sno   = JSON_VALUE(@jsonInput, '$.com_sno');
        SET @div_sno   = JSON_VALUE(@jsonInput, '$.div_sno');
        SET @brn_sno   = JSON_VALUE(@jsonInput, '$.brn_sno');
        SET @dept_sno  = JSON_VALUE(@jsonInput, '$.dept_sno');
        SET @exclude_non_regular = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.exclude_non_regular') AS BIT), 0);
        SET @HierarchyJson = JSON_QUERY(@jsonInput, '$.hierarchy');
    END

    SELECT
        i.item_sno, i.item_code, i.item_name, i.category, i.sub_category, i.uom,
        i.current_stock, i.min_stock, i.max_stock, i.reorder_qty, i.warehouse,
        i.location AS location_code,
        wl.location_name,
        i.cost_price, i.selling_price, i.status, i.hsn_code, i.description, i.prod_sno,
        pm.prod_code,
        i.com_sno, c.com_name,
        i.div_sno, dv.div_name,
        i.brn_sno, br.brn_name,
        i.dept_sno, dp.dept_name,
        sl.stock_level_sno AS master_sno,
        sl.min_qty       AS master_min_qty,
        sl.max_qty       AS master_max_qty,
        sl.reorder_level AS master_reorder_level,
        sl.scope_type    AS master_scope_type,
        CASE WHEN sl.match_rank IS NULL THEN NULL
             WHEN sl.match_rank > 0     THEN 'SCOPE'
             ELSE 'PRODUCT' END AS master_match,
        scm.subcat_stock_type,
        scm.perishable_days,
        CONVERT(VARCHAR(10), lr.last_received_date, 120) AS last_received_date,
        CASE WHEN lr.last_received_date IS NOT NULL
             THEN DATEDIFF(DAY, lr.last_received_date, GETDATE())
             ELSE NULL END AS days_since_last_received,
        CASE WHEN scm.subcat_stock_type = 'Perishable'
                  AND scm.perishable_days IS NOT NULL
                  AND i.current_stock > 0
                  AND lr.last_received_date IS NOT NULL
                  AND DATEDIFF(DAY, lr.last_received_date, GETDATE()) > scm.perishable_days
             THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS is_expiry_stock,
        CONVERT(VARCHAR(30), i.created_at, 120) AS created_at,
        CONVERT(VARCHAR(30), i.updated_at, 120) AS updated_at
    FROM dbo.nt_inventory_items i
    LEFT JOIN dbo.company_master c   ON c.com_sno  = i.com_sno
    LEFT JOIN dbo.division_master dv ON dv.div_sno = i.div_sno
    LEFT JOIN dbo.branch_master br   ON br.brn_sno = i.brn_sno
    LEFT JOIN dbo.dept_master dp     ON dp.dept_sno = i.dept_sno
    LEFT JOIN dbo.product_master pm      ON pm.prod_sno   = i.prod_sno
    LEFT JOIN dbo.subcategory_master scm ON scm.subcat_sno = pm.subcat_sno
    LEFT JOIN dbo.warehouse_location_master wl ON wl.location_code = i.location
    OUTER APPLY (
        -- Every active master row for THIS product is a candidate; rows that
        -- fit the line's own scope rank above rows borrowed from another scope.
        SELECT TOP 1
            p.stock_level_sno, p.min_qty, p.max_qty, p.reorder_level, p.scope_type,
            CASE
                WHEN p.scope_type = 'LOCATION'
                     AND wl.location_sno IS NOT NULL AND p.location_sno = wl.location_sno THEN 100
                WHEN p.scope_type = 'ORG' AND p.com_sno = i.com_sno
                     AND (p.div_sno IS NULL OR p.div_sno = i.div_sno)
                     AND (p.brn_sno IS NULL OR p.brn_sno = i.brn_sno) THEN
                    CASE WHEN p.brn_sno IS NOT NULL THEN 3
                         WHEN p.div_sno IS NOT NULL THEN 2
                         ELSE 1 END
                ELSE 0
            END AS match_rank
        FROM dbo.product_stock_level_master p
        WHERE i.prod_sno IS NOT NULL
          AND p.prod_sno = i.prod_sno
          AND p.is_active = 'Y'
        ORDER BY
            match_rank DESC,
            CASE WHEN p.com_sno = i.com_sno THEN 1 ELSE 0 END DESC,
            CASE WHEN p.div_sno = i.div_sno THEN 1 ELSE 0 END DESC,
            p.stock_level_sno DESC
    ) sl
    OUTER APPLY (
        SELECT MAX(gb.received_date) AS last_received_date
        FROM dbo.grn_item_details gi
        JOIN dbo.grn_basic_info gb ON gb.grn_basic_sno = gi.grn_basic_sno
        WHERE i.prod_sno IS NOT NULL
          AND gi.prod_sno = i.prod_sno
          AND gi.is_active = 'Y'
          AND gb.is_active = 'Y'
    ) lr
    WHERE (@category  IS NULL OR i.category  = @category)
      AND (@warehouse IS NULL OR i.warehouse = @warehouse)
      AND (@status    IS NULL OR i.status    = @status)
      AND (@com_sno   IS NULL OR i.com_sno   = @com_sno)
      AND (@div_sno   IS NULL OR i.div_sno   = @div_sno)
      AND (@brn_sno   IS NULL OR i.brn_sno   = @brn_sno)
      AND (@dept_sno  IS NULL OR i.dept_sno  = @dept_sno)
      AND (@exclude_non_regular = 0 OR ISNULL(scm.subcat_stock_type, 'Regular') NOT IN ('Non-Regular', 'Perishable'))
      AND (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno') h
                WHERE h.com_sno = i.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = i.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = i.brn_sno)
                  AND (h.dept_sno IS NULL OR h.dept_sno = i.dept_sno)
          )
      )
    ORDER BY i.item_sno DESC;
END;