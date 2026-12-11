-- ============================================================
-- 175_amc_warranty_covers.sql   (Non_trade_Dev)
--
-- Service Agreement > "AMC / Warranty" tab.
--   A supplier's quotation line can carry extra covers (Warranty / AMC / Others) - stored per line in
--   supplier_quotation_items.additional_json (sql/144). Once the goods have been received on a GRN and that
--   GRN is APPROVED, every such cover is listed on the Service Agreement screen so the department can see
--   what is still under warranty / AMC, from when, until when, and on what terms.
--
--   sp_nt_GetAmcWarrantyCovers   one row per (PO line x cover), only for lines received on an approved GRN
--
-- How a cover is traced:
--   GRN line -> PO line (grn_item_details.po_item_sno) -> PO (po_request_info: pr_basic_sno + vendor_sno)
--   -> the SELECTED + APPROVED quotation of that PR/supplier -> its line with the same pr_item_sno -> additional_json.
--   (sp_nt_ApproveSupplierQuotation builds the PO lines 1:1 from that quotation, keyed on pr_item_sno.)
--
-- Rules:
--   * "Approved GRN" = status 'Approved', or legacy 'Received' (rows created before the sql/40 approval gate;
--     sql/40 treats those as already approved). Pending / Rejected GRNs show nothing.
--   * Cover starts on the received date of the FIRST approved GRN that received the line (partial
--     deliveries: later GRNs do not restart the period); received_qty is the total across approved GRNs.
--   * ends = start + period (years, halves allowed -> whole months). status: ACTIVE, EXPIRING (<= 30 days
--     left), EXPIRED, or NO_PERIOD when the quotation gave no usable period.
--   * Org scope: @jsonInput { hierarchy: [{com_sno,div_sno,brn_sno}] } on the PO's company/division/branch
--     (same rule as sp_nt_GetServiceGrns). Absent = no filter; the API always sends it ([] = nothing).
--   * Read-only. Dates are returned as plain yyyy-mm-dd strings (no time zone to shift).
-- Rollback: DROP PROCEDURE dbo.sp_nt_GetAmcWarrantyCovers;   Re-runnable.
-- ============================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetAmcWarrantyCovers
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @h NVARCHAR(MAX) = CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_QUERY(@jsonInput, '$.hierarchy') END;
    DECLARE @today DATE = CAST(GETDATE() AS DATE);

    ;WITH cov AS (
        SELECT
            pid.po_item_sno, pid.po_basic_sno, pid.prod_sno, pid.specification,
            COALESCE(NULLIF(LTRIM(RTRIM(pid.prod_name)), ''), pm.prod_name, sm.service_name) AS product_name,
            po.po_df_no, po.vendor_sno, po.com_sno, po.div_sno, po.brn_sno, po.dept_sno,
            r.grn_basic_sno, r.grn_no, r.grn_created_date, r.received_date, r.approved_at,
            r.grn_count, r.received_qty, r.unit_name,
            c.cover_type, c.label, c.cost_type, c.terms,
            TRY_CAST(c.years AS DECIMAL(9, 2)) AS years_num
        FROM dbo.po_item_details pid
        JOIN dbo.po_request_info po ON po.po_basic_sno = pid.po_basic_sno AND po.is_active = 'Y'
        -- the first approved GRN that received this PO line (+ totals over all approved GRNs)
        CROSS APPLY (
            SELECT TOP 1
                   g.grn_basic_sno, g.grn_no, g.created_date AS grn_created_date, g.received_date, g.approved_at, gi.unit_name,
                   COUNT(*) OVER () AS grn_count,
                   SUM(gi.received_qty) OVER () AS received_qty
            FROM dbo.grn_item_details gi
            JOIN dbo.grn_basic_info g ON g.grn_basic_sno = gi.grn_basic_sno
            WHERE gi.po_item_sno = pid.po_item_sno
              AND gi.is_active = 'Y' AND g.is_active = 'Y'
              AND g.status IN ('Approved', 'Received')
              AND ISNULL(gi.received_qty, 0) > 0
            ORDER BY g.received_date, g.grn_basic_sno
        ) r
        -- the selected, approved quotation this line was ordered from
        CROSS APPLY (
            SELECT TOP 1 qi.additional_json
            FROM dbo.supplier_quotation_info q
            JOIN dbo.supplier_quotation_items qi ON qi.sq_basic_sno = q.sq_basic_sno AND qi.is_active = '1'
            WHERE q.pr_basic_sno = po.pr_basic_sno AND q.vendor_sno = po.vendor_sno
              AND q.status = 'A' AND q.is_selected = '1' AND q.is_active = '1'
              AND qi.pr_item_sno = pid.pr_item_sno
              AND qi.additional_json IS NOT NULL AND ISJSON(qi.additional_json) = 1
            ORDER BY q.sq_basic_sno DESC
        ) sq
        CROSS APPLY OPENJSON(sq.additional_json) WITH (
            cover_type NVARCHAR(20)  '$.type',
            label      NVARCHAR(100) '$.label',
            years      NVARCHAR(20)  '$.years',
            cost_type  NVARCHAR(20)  '$.cost_type',
            terms      NVARCHAR(MAX) '$.terms'
        ) c
        LEFT JOIN dbo.product_master pm ON pm.prod_sno = pid.prod_sno
        LEFT JOIN dbo.service_master sm ON sm.service_sno = pid.service_sno
        WHERE c.cover_type IN ('Warranty', 'AMC', 'Other')
          AND (@h IS NULL
               OR EXISTS (SELECT 1 FROM OPENJSON(@h) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') x
                          WHERE x.com_sno = po.com_sno
                            AND (x.div_sno IS NULL OR x.div_sno = po.div_sno)
                            AND (x.brn_sno IS NULL OR x.brn_sno = po.brn_sno)))
    ),
    dated AS (
        SELECT cov.*,
               CASE WHEN years_num > 0 THEN DATEADD(MONTH, CAST(ROUND(years_num * 12, 0) AS INT), received_date) END AS end_date
        FROM cov
    )
    SELECT
        CONCAT(d.po_item_sno, ':', d.cover_type)                                       AS cover_key,
        d.cover_type,
        CASE WHEN d.cover_type = 'Other' THEN ISNULL(NULLIF(LTRIM(RTRIM(d.label)), ''), 'Other') ELSE d.cover_type END AS cover_name,
        d.years_num                                                                     AS period_years,
        d.cost_type,
        d.terms,
        d.po_basic_sno,
        d.po_df_no                                                                      AS po_no,
        d.po_item_sno,
        d.prod_sno,
        d.product_name,
        d.specification,
        d.vendor_sno,
        k.company_name                                                                  AS vendor_name,
        d.com_sno, d.div_sno, d.brn_sno, d.dept_sno,
        v.com_name, v.brn_name, v.dept_name,
        d.grn_basic_sno,
        'GRN-' + CAST(YEAR(d.grn_created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(d.grn_no AS VARCHAR(6)), 6) AS grn_no,
        d.grn_count,
        d.received_qty,
        d.unit_name,
        CONVERT(VARCHAR(10), d.received_date, 120)                                      AS start_date,
        CONVERT(VARCHAR(10), d.end_date, 120)                                           AS end_date,
        CONVERT(VARCHAR(10), d.approved_at, 120)                                        AS grn_approved_date,
        CASE WHEN d.end_date IS NULL THEN NULL ELSE DATEDIFF(DAY, @today, d.end_date) END AS days_left,
        CASE WHEN d.end_date IS NULL THEN 'NO_PERIOD'
             WHEN d.end_date < @today THEN 'EXPIRED'
             WHEN DATEDIFF(DAY, @today, d.end_date) <= 30 THEN 'EXPIRING'
             ELSE 'ACTIVE' END                                                          AS cover_status
    FROM dated d
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = d.vendor_sno
    LEFT JOIN dbo.vw_ActiveDeptRecords v
           ON v.com_sno = d.com_sno AND v.div_sno = d.div_sno AND v.brn_sno = d.brn_sno AND v.dept_sno = d.dept_sno
    -- still-running covers first (soonest to end on top), expired ones last
    ORDER BY CASE WHEN d.end_date IS NOT NULL AND d.end_date < @today THEN 1 ELSE 0 END,
             CASE WHEN d.end_date IS NULL THEN 1 ELSE 0 END,
             d.end_date, d.po_basic_sno DESC, d.po_item_sno, d.cover_type;
END
GO
