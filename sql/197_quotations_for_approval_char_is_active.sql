/*
  197 - sp_nt_GetQuotationsForApproval failed: "Conversion failed when converting the varchar value 'N' to data type int".

  Why: supplier_quotation_info / supplier_quotation_items / supplier_quotation_history.is_active are CHAR columns.
  Rows soft-deleted elsewhere carry 'N' (Dev: 2 quotations, 5 items), and "is_active = 1" forces SQL Server to
  convert 'N' to INT, which fails the whole list. Comparing with the string '1' treats 'N' as inactive, as intended.

  Only change vs the previous definition (sql/186): is_active = 1  ->  is_active = '1' (sq, z, sid, sh).
*/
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
        WHERE sq.is_active = '1'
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
            WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = '1' AND z.status = 'A') THEN 'A'
            WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = '1' AND z.status = 'P' AND z.approver_ecno IS NOT NULL) THEN 'P'
            WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = '1' AND z.status = 'R') THEN 'R'
        END AS bucket,
        CAST(CASE WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = '1' AND z.status = 'P' AND z.approver_ecno = @Ecno)
                  THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
        -- sql/184: the list this requisition belongs on for this person
        CASE WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = '1' AND z.status = 'P' AND z.approver_ecno = @Ecno) THEN 'P'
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
                      AND sid.is_active = '1'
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
                      AND sh.is_active = '1'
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
              AND sq.is_active    = '1'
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