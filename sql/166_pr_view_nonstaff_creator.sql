-- 166_pr_view_nonstaff_creator.sql
-- 2026-11-20  PR26270050 (pr_basic_sno 1067), created by NON-STAFF login IA001, was missing from the
-- approver's queue (TC10004) and from every other reader of vw_PR_Basic_Info: the view INNER JOINed
-- vw_verified_employees (HR staff only) on created_by, which dropped any PR raised by a non-staff login.
-- Fix: creator may be staff (vw_verified_employees) OR non-staff (nt_nonstaff_login); created_by_name falls back
-- to the non-staff full_name. A creator in neither list is still excluded (same as before). Column list unchanged,
-- so dependants (sp_get_pr_details_for_approval, sp_nt_GetApprovedPRsForPurchase, sp_nt_GetPRTrackingTimeline,
-- sp_nt_LogPOSentToSupplier) need no change.
-- Rollback: sql/backups/vw_pr_basic_info_2026-11-20_ROLLBACK.sql
-- Approval-queue view: add the header-level attachment (additive column,
-- everything else unchanged from 74_vendor_driven_extension_tables.sql).
CREATE OR ALTER VIEW dbo.vw_PR_Basic_Info
AS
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
    COALESCE(vve.ename, nsl_c.full_name) AS created_by_name,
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
    pbf.category,
    pbf.source_invoice_sno,

    -- Vendor-Driven fields (additive) — NULL/'NORMAL' for every ordinary PR.
    pbf.request_mode,
    pvd.vendor_sno,
    vk.company_name              AS vendor_name,
    pvd.payment_cycle_days,
    pvd.attachment               AS vendor_driven_attachment,

    -- group number of this split row (NULL when the PR has no items)
    g.grp                       AS [group],

    -- append /group ONLY when the PR is actually split into >1 group
    CASE
       WHEN g.grp IS NOT NULL AND g.group_count > 1
            THEN pbf.pr_no + '/' + CAST(g.grp AS VARCHAR(10))
        ELSE pbf.pr_no
    END                         AS pr_no,

    pbf.workflow_types_id,
    pbf.current_approver_id,
    pbf.status,

    -- PR Item Details as JSON array (only items of THIS group)
    (
        SELECT
            pid.pr_item_sno,
            pid.pr_basic_sno,
            pid.item_type,
            pid.prod_sno,
            pm.prod_name,
            pm.prod_code,
            pm.prod_notes,
            pid.service_sno,
            sm.service_name,
            sm.service_code,
            pid.specification,
            pid.qty,
            pid.unit,
            uom.uom_name,
            uom.uom_code,
            pid.est_cost,
            pid.total_cost,
            pid.remarks,
            pid.created_by,
            pid.created_date,
            pid.modified_by,
            pid.modified_date,
            pid.is_active,
            pid.[group],
            pid.pr_no,
            pvid.item_rate                AS rate,
            pvid.gst_pct,
            pvid.discount_pct,
            pvid.taxable_amount,
            pvid.gst_amount,
            pid.pr_prod_file              AS item_attachment
        FROM pr_item_details pid
        LEFT JOIN dbo.pr_vendor_driven_item_details pvid
            ON pvid.pr_item_sno = pid.pr_item_sno
        LEFT JOIN uom_master uom
            ON uom.uom_sno = pid.unit
        LEFT JOIN product_master pm
            ON pid.prod_sno = pm.prod_sno
        LEFT JOIN service_master sm
            ON pid.service_sno = sm.service_sno
        WHERE pid.pr_basic_sno = pbf.pr_basic_sno
          AND pid.is_active = 'Y'
          AND (pid.[group] = g.grp OR (pid.[group] IS NULL AND g.grp IS NULL))
        FOR JSON PATH
    ) AS pr_item_details,

    -- Workflow stage JSON
    (
        SELECT
            ws.stage_order_json
        FROM workflow_stage ws
        WHERE ws.workflow_types_id = pbf.workflow_types_id
          AND ws.is_active = 'Y'
    ) AS stage_order_json,

    (
        SELECT
            phd.status_by, COALESCE(vve.ename, nsl.full_name) AS ename, phd.status_date, phd.commends, phd.pr_edit_data
        FROM pr_history_data phd
        LEFT JOIN vw_verified_employees vve
            ON phd.status_by = vve.ecno
        LEFT JOIN dbo.nt_nonstaff_login nsl
            ON phd.status_by = nsl.login_id
        WHERE phd.pr_basic_sno = pbf.pr_basic_sno
        FOR JSON PATH
    ) AS pr_history_data

FROM pr_basic_info pbf
INNER JOIN workflow_types wt
    ON pbf.workflow_types_id = wt.workflow_types_id
INNER JOIN vw_ActiveDeptRecords vadr
    ON pbf.brn_sno   = vadr.brn_sno
   AND pbf.dept_sno  = vadr.dept_sno
LEFT JOIN vw_verified_employees vve
    ON pbf.created_by = vve.ecno
LEFT JOIN dbo.nt_nonstaff_login nsl_c
    ON nsl_c.login_id = pbf.created_by
LEFT JOIN dbo.pr_vendor_driven_info pvd
    ON pvd.pr_basic_sno = pbf.pr_basic_sno
LEFT JOIN dbo.kyc_basic_info vk
    ON vk.kyc_basic_info_sno = pvd.vendor_sno
OUTER APPLY (
    -- one row per distinct group in this PR; group_count = number of groups
    SELECT
        pid.[group]      AS grp,
        COUNT(*) OVER () AS group_count
    FROM pr_item_details pid
    WHERE pid.pr_basic_sno = pbf.pr_basic_sno
      AND pid.is_active = 'Y'
    GROUP BY pid.[group]
) g
-- creator must exist as staff (HR) OR as a non-staff login (same rule as before, non-staff now counted)
WHERE vve.ecno IS NOT NULL OR nsl_c.login_id IS NOT NULL;
GO
