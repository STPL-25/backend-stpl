-- ============================================================
-- PR Tracking > "Team / Org View" shows only the PRs inside the caller's own access.
-- Database: Non_trade_Dev (MSSQL)
--
-- Reported 2026-12-07: "PR tracking screen show only user requisition PRs or only user accessed
-- company, division, branch and dept, not show all".
--
-- What the screen does:
--   * "My Requests" tab  -> sp_nt_GetMyPRTracking, WHERE created_by = @ecno. Already own-PRs-only; unchanged.
--   * "Team / Org View"  -> sp_nt_GetOrgPRTracking. The tab itself is gated by the "Approve" (7) permission on
--     the PRTrackingPage screen, but the procedure then trusted whatever com/div/brn/dept the caller sent.
--     Nothing compared that to the caller's own access (nt_user_permissions_json.hierarchy_json), so
--       - a hand-made request could read any company's PRs, and
--       - "All divisions / All branches / All departments" returned the whole company even when the user's
--         grant covered only part of it.
--
-- Fix (the convention already used by getPrRecords / getPoRecords / getApprovedPRs, see sql/78 + 80):
--   sp_nt_GetOrgPRTracking gets @HierarchyJson NVARCHAR(MAX) = NULL, a JSON array of
--   {com_sno, div_sno, brn_sno, dept_sno} rows (from sp_nt_GetUserHierarchy). A PR is returned only when
--   some row covers it: same company, and each of division / branch / department either NULL on the row
--   (= the whole parent) or equal to the PR's. NULL  = unfiltered (internal callers only); '[]' = nothing.
--   The Node layer always sends the caller's real hierarchy, '[]' when there is none (fail closed).
--
-- Department precision: unlike sp_nt_GetUserHierarchy's older consumers this also matches dept_sno, so a
-- grant limited to one department no longer exposes the rest of its branch.
--
-- Built from the LIVE Dev definition, not from sql/96: Dev's copy had since gained
-- `AND amends_po_sno IS NULL` in the PO lookup (PO amendments, grn sql/100). Apply on a database that has
-- po_request_info.amends_po_sno, otherwise drop that one predicate.
--
-- sp_nt_GetMyPRTracking is intentionally NOT touched: own PRs are always visible to their creator.
--
-- Re-runnable (CREATE OR ALTER). Rollback: backups/pr_tracking_org_scope_2026-12-07_ROLLBACK.sql
-- ============================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetOrgPRTracking
    @com_sno       INT,
    @div_sno       INT = NULL,
    @brn_sno       INT = NULL,
    @dept_sno      INT = NULL,
    @HierarchyJson NVARCHAR(MAX) = NULL   -- caller's allowed org rows; NULL = no filter, '[]' = nothing
AS
BEGIN
    SET NOCOUNT ON;

    ;WITH PRList AS (
        SELECT
            pbf.pr_basic_sno,
            pbf.pr_no,
            pbf.status                 AS pr_status,
            pbf.purpose,
            pbf.required_date,
            pbf.created_date,
            pbf.created_by,
            vve.ename                  AS created_by_name,
            COALESCE(pbf.current_approver_id,
                     CASE WHEN po.po_basic_sno IS NULL THEN sqa.approver_ecno END) AS current_approver_id,
            vadr.com_name, vadr.div_name, vadr.brn_name, vadr.dept_name,
            sq.sq_basic_sno,
            sq.status                  AS quotation_status,
            po.po_basic_sno,
            po.status                  AS po_status,
            po.supplier_ack_status,
            ds.dispatch_slip_sno,
            ge.gate_entry_sno,
            ge.status                  AS gate_entry_status,
            grn.grn_basic_sno,
            grn.status                 AS grn_status,
            CASE
                WHEN grn.grn_basic_sno IS NOT NULL AND grn.status IN ('Received', 'Partial') THEN 'Received Stock'
                WHEN grn.grn_basic_sno IS NOT NULL                                            THEN 'GRN'
                WHEN ge.gate_entry_sno IS NOT NULL                                             THEN 'Gate Entry'
                WHEN ds.dispatch_slip_sno IS NOT NULL                                          THEN 'Dispatched'
                WHEN po.po_basic_sno IS NOT NULL AND po.status = 'A'                           THEN 'PO Sent / In Transit'
                WHEN po.po_basic_sno IS NOT NULL                                               THEN 'PO Approval'
                WHEN sqa.approver_ecno IS NOT NULL                                             THEN 'PO Approval'
                WHEN sq.sq_basic_sno IS NOT NULL                                               THEN 'Purchase Quotation'
                WHEN pbf.status = 'A'                                                          THEN 'PR Approved — Awaiting Quotation/PO'
                WHEN pbf.status = 'R'                                                          THEN 'PR Rejected'
                ELSE 'PR Approval Pending'
            END AS current_stage
        FROM dbo.pr_basic_info pbf
        INNER JOIN dbo.vw_ActiveDeptRecords vadr
            ON pbf.brn_sno = vadr.brn_sno AND pbf.dept_sno = vadr.dept_sno
        INNER JOIN dbo.vw_verified_employees vve
            ON pbf.created_by = vve.ecno
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.supplier_quotation_info
            WHERE pr_basic_sno = pbf.pr_basic_sno ORDER BY sq_basic_sno DESC
        ) sq
        OUTER APPLY (
            SELECT TOP 1 approver_ecno FROM dbo.supplier_quotation_info
            WHERE pr_basic_sno = pbf.pr_basic_sno AND status = 'P' AND approver_ecno IS NOT NULL
            ORDER BY sq_basic_sno DESC
        ) sqa
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.po_request_info
            WHERE pr_basic_sno = pbf.pr_basic_sno AND amends_po_sno IS NULL ORDER BY po_basic_sno DESC
        ) po
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.nt_dispatch_slip
            WHERE po_basic_sno = po.po_basic_sno ORDER BY dispatch_slip_sno DESC
        ) ds
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.nt_gate_entry
            WHERE po_basic_sno = po.po_basic_sno ORDER BY gate_entry_sno DESC
        ) ge
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.grn_basic_info
            WHERE po_basic_sno = po.po_basic_sno ORDER BY grn_basic_sno DESC
        ) grn
        WHERE pbf.is_active = 'Y'
          AND pbf.com_sno  = @com_sno
          AND (@div_sno  IS NULL OR pbf.div_sno  = @div_sno)
          AND (@brn_sno  IS NULL OR pbf.brn_sno  = @brn_sno)
          AND (@dept_sno IS NULL OR pbf.dept_sno = @dept_sno)
          -- the caller's own access: some grant row must cover this PR's company / division / branch / department
          AND (@HierarchyJson IS NULL OR EXISTS (
                SELECT 1
                FROM OPENJSON(@HierarchyJson)
                     WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno') h
                WHERE h.com_sno = pbf.com_sno
                  AND (h.div_sno  IS NULL OR h.div_sno  = pbf.div_sno)
                  AND (h.brn_sno  IS NULL OR h.brn_sno  = pbf.brn_sno)
                  AND (h.dept_sno IS NULL OR h.dept_sno = pbf.dept_sno)))
    )
    SELECT
        r.*,
        COALESCE(NULLIF(LTRIM(RTRIM(ea.ename)), ''), nsa.full_name) AS current_approver_name
    FROM PRList r
    LEFT JOIN dbo.vw_verified_employees ea ON ea.ecno = r.current_approver_id
    LEFT JOIN dbo.nt_nonstaff_login nsa    ON nsa.login_id = r.current_approver_id
    WHERE r.current_stage NOT IN ('Received Stock', 'PR Rejected')
    ORDER BY r.created_date DESC, r.pr_basic_sno DESC;
END;
GO
