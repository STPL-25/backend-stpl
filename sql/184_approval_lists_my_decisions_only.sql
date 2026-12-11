-- 184_approval_lists_my_decisions_only.sql   (Non_trade_Dev ONLY, re-runnable)
--
-- WHY: the Pending / Approved / Rejected lists on every approval page (sql/109, 181, 182) returned everything the signed-in user was
-- "involved" in - records they created, records waiting on someone else, records only visible through their company / division /
-- branch scope. The lists should be personal:
--     Pending  = waiting on THIS user (their own stage, or as an alternate once the escalation time has passed)
--     Approved = records THIS user approved
--     Rejected = records THIS user rejected
-- WHAT: each list procedure's view = 'all' filter now keeps only those rows, and every row carries my_bucket ('P' | 'A' | 'R' - the list
-- it belongs on FOR THIS USER; the user's latest approve / reject on the record decides A or R). `bucket` is unchanged and still the
-- record's real state, so the page can say "With <next approver>" on something this user approved that is still in flight.
-- The default (no view) behaviour, the approve / reject procedures and every column that already existed are untouched.
-- Covers: Service Agreement, Service PO, Special Agreement, Purchase Requisition, Purchase Order (quotation) and KYC lists.
--         The GRN list is grn-service/sql/112 (same database).
--
-- Rollback: the matching sql/backups/*_ROLLBACK.sql (the live definitions as they were before this file).
GO

-- ── sp_nt_GetServiceAgreementsForApproval ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServiceAgreementsForApproval
    @Ecno VARCHAR(50),
    @View VARCHAR(10) = NULL,          -- NULL = pending for @Ecno (as before); 'all' = every agreement @Ecno is involved in (Pending / Approved / Rejected)
    @Hierarchy NVARCHAR(MAX) = NULL,   -- [{com_sno,div_sno,brn_sno}] the caller can see (view = 'all')
    @Limit INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @all BIT = CASE WHEN LOWER(ISNULL(@View, '')) = 'all' THEN 1 ELSE 0 END;

    SELECT TOP (ISNULL(@Limit, 2147483647)) sa.agreement_sno, sa.agreement_no, sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,
           sa.service_sno, sm.service_name, st.service_type_code, st.service_type_name,
           sa.vendor_sno, k.company_name AS vendor_name,
           (
               SELECT v.vendor_sno, kv.company_name AS vendor_name, v.share_amount, v.share_pct
               FROM dbo.service_agreement_vendor v
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
               WHERE v.agreement_sno = sa.agreement_sno
               ORDER BY v.sort_order, v.agreement_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           sa.qty, sa.rate_amount, sa.rate_uom_sno, um.uom_name AS rate_uom_name,
           sa.recurrence_cadence_sno, rc.cadence_name,
           sa.po_generation_day, sa.notify_days_before,
           sa.period_start_date, sa.period_end_date, sa.agreement_doc_url, sa.remarks, sa.terms_conditions,
           sa.ceiling_amount, sa.advance_type, sa.advance_amount,
           stt.facility_type, stt.facility_ref_no, stt.sanctioned_amount, stt.drawing_power,
           stt.rate_type, stt.benchmark_rate_pct, stt.spread_pct, stt.interest_rate_pct,
           stt.benchmark_name, stt.disbursed_amount, stt.disbursement_date, stt.interest_payment_day, stt.day_count_basis,
           cv.cur_version AS version_no,
           (SELECT ver.action_type FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno AND ver.version_no = cv.cur_version) AS submit_action,
           (SELECT ver.terms_json FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno AND ver.version_no = cv.cur_version - 1) AS prev_terms_json,
           sa.current_approver_id, sa.status, sa.created_by, sa.created_at,
           CASE sa.status WHEN 'P' THEN 'P' WHEN 'A' THEN 'A' WHEN 'X' THEN 'A' WHEN 'R' THEN 'R' END AS bucket,
           CAST(CASE WHEN sa.status = 'P' AND sa.current_approver_id = @Ecno THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
           CASE WHEN sa.status = 'P' AND sa.current_approver_id = @Ecno THEN 'P' ELSE md.decision END AS my_bucket,
           (
               SELECT TOP 8 h.action_type, h.status_by, h.comment, h.created_at
               FROM dbo.service_agreement_history h
               WHERE h.agreement_sno = sa.agreement_sno
               ORDER BY h.history_sno DESC
               FOR JSON PATH
           ) AS history_json,
           (
               SELECT TOP 1 ws.stage_order_json
               FROM dbo.workflow_stage ws
               WHERE ws.workflow_types_id = sa.workflow_types_id AND ws.is_active = 'Y' ORDER BY ws.stage_id DESC
           ) AS stage_order_json
    FROM dbo.service_agreement sa
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.uom_master um ON um.uom_sno = sa.rate_uom_sno
    LEFT JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = sa.recurrence_cadence_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    OUTER APPLY (SELECT MAX(ver.version_no) AS cur_version FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno) cv
    -- sql/184: this user's latest approve / reject on the agreement
    OUTER APPLY (SELECT TOP 1 CASE h.action_type WHEN 'APPROVED' THEN 'A' ELSE 'R' END AS decision
                 FROM dbo.service_agreement_history h
                 WHERE h.agreement_sno = sa.agreement_sno AND h.status_by = @Ecno AND h.action_type IN ('APPROVED', 'REJECTED')
                 ORDER BY h.history_sno DESC) md
    WHERE sa.is_active = 'Y'
      AND ((@all = 0 AND sa.status = 'P' AND sa.current_approver_id = @Ecno)
        OR (@all = 1 AND @Ecno IS NOT NULL AND sa.status IN ('P', 'A', 'X', 'R')
            -- sql/184: waiting on @Ecno, or approved / rejected by @Ecno - nobody else's agreements
            AND ((sa.status = 'P' AND sa.current_approver_id = @Ecno) OR md.decision IS NOT NULL)))
    ORDER BY sa.agreement_sno DESC;
END;
GO

-- ── sp_nt_GetServicePoCyclesForApproval ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServicePoCyclesForApproval
    @Ecno VARCHAR(50),
    @View VARCHAR(10) = NULL,          -- NULL = pending for @Ecno (as before); 'all' = every cycle @Ecno is involved in (Pending / Approved / Rejected)
    @Hierarchy NVARCHAR(MAX) = NULL,   -- [{com_sno,div_sno,brn_sno}] the caller can see (view = 'all')
    @Limit INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @all BIT = CASE WHEN LOWER(ISNULL(@View, '')) = 'all' THEN 1 ELSE 0 END;

    SELECT TOP (ISNULL(@Limit, 2147483647)) spc.cycle_sno, spc.agreement_sno, sa.agreement_no,
           sm.service_name, st.service_type_code, st.service_type_name,
           k.company_name AS vendor_name,
           (
               SELECT cv.vendor_sno, kv.company_name AS vendor_name, cv.share_pct, cv.rate_amount, cv.net_cost
               FROM dbo.service_po_cycle_vendor cv
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = cv.vendor_sno
               WHERE cv.cycle_sno = spc.cycle_sno
               ORDER BY cv.cycle_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           spc.billing_period_start, spc.qty, spc.rate_amount, spc.discount_pct, spc.gst_pct, spc.net_cost,
           sa.ceiling_amount, sa.advance_type, sa.advance_amount, spc.status, spc.current_approver_id, spc.entered_by, spc.entered_at, spc.remarks,
           CASE spc.status WHEN 'PENDING_APPROVAL' THEN 'P' WHEN 'GENERATED' THEN 'A' WHEN 'REJECTED' THEN 'R' END AS bucket,
           CAST(CASE WHEN spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
           CASE WHEN spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno THEN 'P' ELSE md.decision END AS my_bucket,
           (
               SELECT TOP 8 h.action_type, h.status_by, h.comment, h.created_at
               FROM dbo.service_po_cycle_history h
               WHERE h.cycle_sno = spc.cycle_sno
               ORDER BY h.history_sno DESC
               FOR JSON PATH
           ) AS history_json,
           stt.facility_type, stt.rate_type, stt.interest_rate_pct, stt.sanctioned_amount,
           (
               SELECT TOP 1 ws.stage_order_json
               FROM dbo.workflow_stage ws
               WHERE ws.workflow_types_id = spc.workflow_types_id AND ws.is_active = 'Y' ORDER BY ws.stage_id DESC
           ) AS stage_order_json
    FROM dbo.service_po_cycle spc
    JOIN dbo.service_agreement sa ON sa.agreement_sno = spc.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    -- sql/184: this user's latest approve / reject on the cycle
    OUTER APPLY (SELECT TOP 1 CASE h.action_type WHEN 'APPROVED' THEN 'A' ELSE 'R' END AS decision
                 FROM dbo.service_po_cycle_history h
                 WHERE h.cycle_sno = spc.cycle_sno AND h.status_by = @Ecno AND h.action_type IN ('APPROVED', 'REJECTED')
                 ORDER BY h.history_sno DESC) md
    WHERE (@all = 0 AND spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno)
       OR (@all = 1 AND @Ecno IS NOT NULL AND spc.status IN ('PENDING_APPROVAL', 'GENERATED', 'REJECTED')
           -- sql/184: waiting on @Ecno, or approved / rejected by @Ecno - nobody else's cycles
           AND ((spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno) OR md.decision IS NOT NULL))
    ORDER BY spc.cycle_sno DESC;
END;
GO

-- ── sp_nt_GetSpecialAgreements ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSpecialAgreements
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    -- @jsonInput: { approver_ecno? (pending for one approver), view?: 'all', ecno?, hierarchy?: [{com_sno,div_sno,brn_sno}], limit? }
    -- view = 'all' (sql/181): every agreement that went through approval and that ecno created, is waiting on, acted on, or can see
    -- through their company / division / branch scope - each with bucket (P / A / R) and awaiting_me.
    DECLARE @approver VARCHAR(30) = NULLIF(JSON_VALUE(@jsonInput, '$.approver_ecno'), ''),
            @view VARCHAR(10) = LOWER(ISNULL(NULLIF(JSON_VALUE(@jsonInput, '$.view'), ''), 'mine')),
            @ecno VARCHAR(30) = NULLIF(JSON_VALUE(@jsonInput, '$.ecno'), ''),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy'),
            @limit INT = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.limit') AS INT), 2147483647);
    DECLARE @me VARCHAR(30) = ISNULL(@ecno, @approver);
    SELECT TOP (@limit) sa.special_agreement_sno, sa.agreement_no, sa.agreement_type,
           sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,
           d.com_name, d.div_name, d.brn_name, d.dept_name,
           sa.vendor_sno, k.company_name AS vendor_name, k.supp_code,
           sa.period_start_date, sa.period_end_date, sa.agreement_doc_url, sa.remarks, sa.terms_conditions,
           sa.status AS status_raw,
           CASE WHEN sa.status = 'A' AND sa.period_end_date < CAST(GETDATE() AS DATE) THEN 'X' ELSE sa.status END AS status,
           sa.version_no, sa.current_approver_id, sa.created_by, sa.created_at, sa.modified_at,
           CASE sa.status WHEN 'P' THEN 'P' WHEN 'A' THEN 'A' WHEN 'R' THEN 'R' END AS bucket,
           CAST(CASE WHEN sa.status = 'P' AND @me IS NOT NULL AND sa.current_approver_id = @me THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
           CASE WHEN sa.status = 'P' AND @me IS NOT NULL AND sa.current_approver_id = @me THEN 'P' ELSE md.decision END AS my_bucket,
           (
               SELECT it.item_sno, it.prod_sno, p.prod_name, p.prod_code, p.uom_sno, um.uom_name,
                      it.rate_amount, it.max_qty, it.remarks
               FROM dbo.special_agreement_item it
               JOIN dbo.product_master p ON p.prod_sno = it.prod_sno
               LEFT JOIN dbo.uom_master um ON um.uom_sno = p.uom_sno
               WHERE it.special_agreement_sno = sa.special_agreement_sno AND it.is_active = 'Y'
               ORDER BY it.item_sno
               FOR JSON PATH
           ) AS items_json,
           (
               SELECT h.action_type, h.status_by, h.comment, h.version_no, h.created_at
               FROM dbo.special_agreement_history h
               WHERE h.special_agreement_sno = sa.special_agreement_sno
               ORDER BY h.history_sno DESC
               FOR JSON PATH
           ) AS history_json,
           (SELECT TOP 1 ws.stage_order_json FROM dbo.workflow_stage ws
            WHERE ws.workflow_types_id = sa.workflow_types_id AND ws.is_active = 'Y' ORDER BY ws.stage_id DESC) AS stage_order_json
    FROM dbo.special_agreement sa
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    OUTER APPLY (SELECT TOP 1 v.com_name, v.div_name, v.brn_name, v.dept_name FROM dbo.vw_ActiveDeptRecords v
                 WHERE v.dept_sno = sa.dept_sno AND v.brn_sno = sa.brn_sno AND v.div_sno = sa.div_sno AND v.com_sno = sa.com_sno) d
    -- sql/184: this user's latest approve / reject on the agreement
    OUTER APPLY (SELECT TOP 1 CASE h.action_type WHEN 'APPROVED' THEN 'A' ELSE 'R' END AS decision
                 FROM dbo.special_agreement_history h
                 WHERE h.special_agreement_sno = sa.special_agreement_sno AND h.status_by = @me AND h.action_type IN ('APPROVED', 'REJECTED')
                 ORDER BY h.history_sno DESC) md
    WHERE sa.is_active = 'Y'
      AND ((@view <> 'all' AND (@approver IS NULL OR (sa.status = 'P' AND sa.current_approver_id = @approver)))
        OR (@view = 'all' AND @ecno IS NOT NULL AND sa.status IN ('P', 'A', 'R')
            -- sql/184: waiting on @ecno, or approved / rejected by @ecno - nobody else's agreements
            AND ((sa.status = 'P' AND sa.current_approver_id = @ecno) OR md.decision IS NOT NULL)))
    ORDER BY sa.special_agreement_sno DESC;
END;
GO

-- ── sp_get_pr_details_for_approval ──
CREATE OR ALTER PROCEDURE dbo.sp_get_pr_details_for_approval
    @Ecno           VARCHAR(20),
    @HierarchyJson  NVARCHAR(MAX) = NULL,
    @View           VARCHAR(10)   = NULL,   -- NULL = what is waiting on @Ecno (as before); 'all' = every requisition @Ecno is involved in (Pending / Approved / Rejected)
    @Limit          INT           = NULL
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY

        DECLARE @all BIT = CASE WHEN LOWER(ISNULL(@View, '')) = 'all' THEN 1 ELSE 0 END;

        SELECT TOP (ISNULL(@Limit, 2147483647))
            vw.*,
            CASE WHEN vw.current_approver_id = @Ecno THEN 'PRIMARY' WHEN aw.awaiting = 1 THEN 'ALTERNATE' ELSE 'NONE' END AS my_role,
            CASE vw.status WHEN 'P' THEN 'P' WHEN 'A' THEN 'A' WHEN 'R' THEN 'R' END AS bucket,
            CAST(aw.awaiting AS BIT) AS awaiting_me,
            CASE WHEN aw.awaiting = 1 THEN 'P' ELSE md.decision END AS my_bucket,
            ai.cycle_no             AS approval_cycle_no,
            ai.awaiting_requester   AS awaiting_requester,
            ai.current_since        AS stage_pending_since
        FROM dbo.vw_PR_Basic_Info vw
        LEFT JOIN dbo.approval_instance ai
               ON ai.entity_type = 'PurchaseRequisition' AND ai.entity_ref_id = vw.pr_basic_sno
        -- is it this person's turn: they hold the stage, or are its alternate and the escalation time has passed
        OUTER APPLY (
            SELECT CASE WHEN vw.status = 'P' AND (
                vw.current_approver_id = @Ecno
                OR EXISTS (
                    SELECT 1
                    FROM dbo.approval_instance a2
                    CROSS APPLY OPENJSON(a2.stages_json) st
                    WHERE a2.entity_type = 'PurchaseRequisition'
                      AND a2.entity_ref_id = vw.pr_basic_sno
                      AND a2.status = 'P' AND a2.awaiting_requester = 0
                      AND st.[key] = CAST(a2.current_seq AS NVARCHAR(10))
                      AND EXISTS (SELECT 1 FROM OPENJSON(st.value, '$.alternates') a WHERE a.value COLLATE DATABASE_DEFAULT = @Ecno)
                      AND DATEDIFF(MINUTE, a2.current_since, GETDATE())
                          >= ISNULL(TRY_CAST(JSON_VALUE(st.value, '$.escalation_hours') AS INT), 24) * 60
                )
            ) THEN 1 ELSE 0 END AS awaiting
        ) aw
        -- sql/184: this person's latest approve / reject on the requisition (the approval engine's action log, else the legacy history)
        OUTER APPLY (
            SELECT TOP 1 x.decision
            FROM (
                SELECT CASE l.action WHEN 'APPROVE' THEN 'A' ELSE 'R' END AS decision, l.acted_at AS decided_at
                FROM dbo.approval_action_log l JOIN dbo.approval_instance a3 ON a3.instance_id = l.instance_id
                WHERE a3.entity_type = 'PurchaseRequisition' AND a3.entity_ref_id = vw.pr_basic_sno AND l.acted_by = @Ecno AND l.action IN ('APPROVE', 'REJECT')
                UNION ALL
                SELECT CASE phd.status WHEN 'A' THEN 'A' ELSE 'R' END, phd.status_date
                FROM dbo.pr_history_data phd
                WHERE phd.pr_basic_sno = vw.pr_basic_sno AND phd.status_by = @Ecno AND phd.status IN ('A', 'R')
            ) x
            ORDER BY x.decided_at DESC
        ) md
        WHERE (
                @all = 0
                AND aw.awaiting = 1
                AND (
                    @HierarchyJson IS NULL
                    OR EXISTS (
                        SELECT 1
                        FROM OPENJSON(@HierarchyJson)
                        WITH (
                            com_sno INT '$.com_sno',
                            div_sno INT '$.div_sno',
                            brn_sno INT '$.brn_sno'
                        ) h
                        WHERE h.com_sno = vw.com_sno
                          AND (h.div_sno IS NULL OR h.div_sno = vw.div_sno)
                          AND (h.brn_sno IS NULL OR h.brn_sno = vw.brn_sno)
                    )
                )
              )
           OR (
                -- sql/184: waiting on this person (their stage, or as an alternate after escalation), or approved / rejected by this person
                @all = 1 AND @Ecno IS NOT NULL AND vw.status IN ('P', 'A', 'R')
                AND (aw.awaiting = 1 OR md.decision IS NOT NULL)
              )
        ORDER BY CASE WHEN @all = 1 THEN vw.pr_basic_sno END DESC, vw.pr_basic_sno

    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO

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
        WHERE sq.is_active = 1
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
            WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'A') THEN 'A'
            WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'P' AND z.approver_ecno IS NOT NULL) THEN 'P'
            WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'R') THEN 'R'
        END AS bucket,
        CAST(CASE WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'P' AND z.approver_ecno = @Ecno)
                  THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
        -- sql/184: the list this requisition belongs on for this person
        CASE WHEN EXISTS (SELECT 1 FROM supplier_quotation_info z WHERE z.pr_no = pg.split_pr_no AND z.is_active = 1 AND z.status = 'P' AND z.approver_ecno = @Ecno) THEN 'P'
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
                      AND sid.is_active = 1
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
                      AND sh.is_active = 1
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
              AND sq.is_active    = 1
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
GO

-- ── sp_get_kyc_approval ──
CREATE OR ALTER PROCEDURE dbo.sp_get_kyc_approval
    @Ecno VARCHAR(20),
    @View VARCHAR(10) = NULL,          -- NULL = KYC waiting on @Ecno (as before); 'all' = every KYC @Ecno is involved in (Pending / Approved / Rejected)
    @Hierarchy NVARCHAR(MAX) = NULL,   -- [{com_sno,div_sno,brn_sno}] the caller can see (view = 'all')
    @Limit INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        IF NULLIF(LTRIM(RTRIM(@Ecno)), '') IS NULL
            THROW 50001, 'Ecno cannot be null or empty.', 1;

        DECLARE @all BIT = CASE WHEN LOWER(ISNULL(@View, '')) = 'all' THEN 1 ELSE 0 END;

        SELECT TOP (ISNULL(@Limit, 2147483647)) v.*,
               CAST(NULL AS NVARCHAR(200)) AS business_type_name,
               rs.resubmit_count, rs.resubmitted_date, rs.resubmit_note, rs.last_reject_reason,
               -- sql/182: the workflow's path (with each stage's condition) and who approved / rejected it, so a decided KYC can be read back
               CASE v.status WHEN 'P' THEN 'P' WHEN 'A' THEN 'A' WHEN 'R' THEN 'R' END AS bucket,
               CAST(CASE WHEN v.status = 'P' AND v.approver_ecno = @Ecno THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
               CASE WHEN v.status = 'P' AND v.approver_ecno = @Ecno THEN 'P' ELSE md.decision END AS my_bucket,
               (SELECT TOP 1 ws.stage_order_json FROM dbo.workflow_stage ws
                 WHERE ws.workflow_types_id = v.workflow_types_id AND ws.is_active = 'Y' ORDER BY ws.stage_id DESC) AS stage_order_json,
               (SELECT kh.status, kh.status_by, COALESCE(ve.ename, ns.full_name) AS ename, kh.status_date
                  FROM dbo.kyc_history kh
                  LEFT JOIN dbo.vw_verified_employees ve ON ve.ecno = kh.status_by
                  LEFT JOIN dbo.nt_nonstaff_login ns ON ns.login_id = kh.status_by
                 WHERE kh.kyc_basic_info_sno = v.kyc_basic_info_sno AND kh.is_active = 'Y'
                 ORDER BY kh.kyc_history_sno FOR JSON PATH) AS kyc_history_data
        INTO #kyc
        FROM dbo.vw_get_all_kyc_info v
        OUTER APPLY (
            SELECT COUNT(*) AS resubmit_count,
                   MAX(r.created_date) AS resubmitted_date,
                   (SELECT TOP 1 r2.supplier_note FROM dbo.kyc_resubmission r2
                     WHERE r2.kyc_basic_info_sno = v.kyc_basic_info_sno ORDER BY r2.resubmission_sno DESC) AS resubmit_note,
                   (SELECT TOP 1 l.reject_reason FROM dbo.kyc_resubmission r3
                      JOIN dbo.kyc_resubmit_link l ON l.link_sno = r3.link_sno
                     WHERE r3.kyc_basic_info_sno = v.kyc_basic_info_sno ORDER BY r3.resubmission_sno DESC) AS last_reject_reason
            FROM dbo.kyc_resubmission r
            WHERE r.kyc_basic_info_sno = v.kyc_basic_info_sno
        ) rs
        -- sql/184: this person's latest approve / reject on the KYC
        OUTER APPLY (SELECT TOP 1 CASE h.status WHEN 'A' THEN 'A' ELSE 'R' END AS decision
                     FROM dbo.kyc_history h
                     WHERE h.kyc_basic_info_sno = v.kyc_basic_info_sno AND h.status_by = @Ecno AND h.status IN ('A', 'R')
                     ORDER BY h.kyc_history_sno DESC) md
        WHERE (@all = 0 AND v.approver_ecno = @Ecno AND v.status = 'P')
           OR (@all = 1 AND @Ecno IS NOT NULL AND v.status IN ('P', 'A', 'R') AND ISNULL(v.is_active, 'Y') <> 'N'
               -- sql/184: waiting on @Ecno, or approved / rejected by @Ecno - nobody else's KYC
               AND ((v.status = 'P' AND v.approver_ecno = @Ecno) OR md.decision IS NOT NULL))
        ORDER BY CASE WHEN @all = 1 THEN v.kyc_basic_info_sno END DESC;

        -- View column kyc_bank_info is fixed-width; long/multi-account JSON overflowed it (error 2628).
        ALTER TABLE #kyc ALTER COLUMN kyc_bank_info NVARCHAR(MAX) NULL;

        UPDATE k
        SET business_type_name = COALESCE(bt.business_types_name, NULLIF(LTRIM(RTRIM(k.business_type)), '')),
            kyc_bank_info = ISNULL((
                SELECT kbi.ac_holder_name, kbi.ac_number, kbi.ac_type,
                       COALESCE(bat.account_type_name, NULLIF(LTRIM(RTRIM(kbi.ac_type)), '')) AS ac_type_name,
                       kbi.ifsc, kbi.bank_name, kbi.bank_branch_name, kbi.bank_address, kbi.is_primary
                FROM dbo.kyc_bank_info kbi
                LEFT JOIN dbo.bank_account_type_master bat
                       ON bat.bank_account_type_sno = TRY_CONVERT(INT, kbi.ac_type)
                WHERE kbi.kyc_basic_info_sno = k.kyc_basic_info_sno AND ISNULL(kbi.is_active, 'Y') <> 'N'
                FOR JSON PATH), '[]')
        FROM #kyc k
        LEFT JOIN dbo.business_types bt
               ON bt.business_types_id = TRY_CONVERT(INT, k.business_type);

        SELECT * FROM #kyc;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO

