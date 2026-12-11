-- ============================================================
-- PR Tracking: who may open ONE PR's timeline (the detail panel + its live-update room).
-- Database: Non_trade_Dev (MSSQL)
--
-- Follow-up to sql/188. 188 limited the Team/Org LIST to the caller's own access, but
-- GET /api/pr_tracking/getTimeline/:pr_no (and the socket room pr:track:<pr_no>) answered for ANY PR number
-- to ANY logged-in user — quotations, supplier names, PO / GRN details, approver comments.
--
-- sp_nt_CanViewPRTracking(@pr_no, @ecno, @HierarchyJson) -> one row: found, allowed, reason.
-- A PR is viewable when the caller
--   CREATOR   raised it, or
--   SCOPE     holds an access row covering its company / division / branch / department
--             (the same rule as the Org list: NULL level on the row = the whole parent), or
--   INVOLVED  appears anywhere in its journey — the same people the timeline itself names: whoever it is
--             with now, every approver / alternate of its workflow and of its quotations' workflows, anyone who
--             acted, was forwarded to, or was sent it (PR, quotation, PO), and whoever received / posted its
--             gate entry and GRN. This is what keeps a notification's "Track PR" link working for an approver
--             whose own org access does not include the PR's department.
--
-- @HierarchyJson here is NOT the "NULL = no filter" of the list procedures: this is an access CHECK, so
-- NULL / '[]' / no match all mean "no scope grant" (fail closed). Only the Node layer's real hierarchy can grant.
-- found = 0 when no active PR has that number (the caller then answers 404 as before).
--
-- New object only; nothing existing is altered. Re-runnable (CREATE OR ALTER).
-- Rollback: backups/pr_tracking_access_check_2026-12-07_ROLLBACK.sql
-- ============================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_CanViewPRTracking
    @pr_no         VARCHAR(30),
    @ecno          VARCHAR(50),
    @HierarchyJson NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @base_pr_no VARCHAR(20) =
        LEFT(@pr_no, CASE WHEN CHARINDEX('/', @pr_no) > 0 THEN CHARINDEX('/', @pr_no) - 1 ELSE LEN(@pr_no) END);

    DECLARE @pr_basic_sno INT, @wf INT, @created_by VARCHAR(50),
            @com INT, @div INT, @brn INT, @dept INT;
    SELECT @pr_basic_sno = pr_basic_sno, @wf = workflow_types_id, @created_by = created_by,
           @com = com_sno, @div = div_sno, @brn = brn_sno, @dept = dept_sno
    FROM dbo.pr_basic_info
    WHERE pr_no = @base_pr_no AND is_active = 'Y';

    IF @pr_basic_sno IS NULL
    BEGIN
        SELECT CAST(0 AS BIT) AS found, CAST(0 AS BIT) AS allowed, CAST(NULL AS VARCHAR(10)) AS reason;
        RETURN;
    END

    DECLARE @me VARCHAR(50) = NULLIF(LTRIM(RTRIM(@ecno)), '');
    DECLARE @reason VARCHAR(10) = NULL;

    IF @me IS NOT NULL
    BEGIN
        -- 1. the requester
        IF @created_by IS NOT NULL AND @created_by = @me
            SET @reason = 'CREATOR';

        -- 2. the caller's own org access covers the PR
        IF @reason IS NULL AND @com IS NOT NULL AND ISJSON(@HierarchyJson) = 1
           AND EXISTS (
                SELECT 1
                FROM OPENJSON(@HierarchyJson)
                     WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno') h
                WHERE h.com_sno = @com
                  AND (h.div_sno  IS NULL OR h.div_sno  = @div)
                  AND (h.brn_sno  IS NULL OR h.brn_sno  = @brn)
                  AND (h.dept_sno IS NULL OR h.dept_sno = @dept))
            SET @reason = 'SCOPE';

        -- 3. anyone who appears in the PR's journey
        IF @reason IS NULL
        BEGIN
            DECLARE @poIds TABLE (po_basic_sno INT PRIMARY KEY);
            -- same PO set as sp_nt_GetPRTrackingTimeline: the PR's POs, plus the main PO any of them was merged into
            -- (a merged PO is received — gate entry / GRN — under its main PO). Keep the two in step.
            INSERT INTO @poIds (po_basic_sno)
            SELECT po_basic_sno FROM dbo.po_request_info WHERE pr_basic_sno = @pr_basic_sno
            UNION SELECT merged_into_po_sno FROM dbo.po_request_info WHERE pr_basic_sno = @pr_basic_sno AND merged_into_po_sno IS NOT NULL;

            -- workflows whose stage chains apply: the PR's own plus every one a quotation was routed through
            DECLARE @wfs TABLE (workflow_types_id INT PRIMARY KEY);
            IF @wf IS NOT NULL INSERT INTO @wfs VALUES (@wf);
            INSERT INTO @wfs (workflow_types_id)
            SELECT DISTINCT workflow_types_id FROM dbo.supplier_quotation_info
            WHERE pr_basic_sno = @pr_basic_sno AND workflow_types_id IS NOT NULL
              AND workflow_types_id NOT IN (SELECT workflow_types_id FROM @wfs);

            DECLARE @inst INT;
            SELECT @inst = instance_id FROM dbo.approval_instance
            WHERE entity_type = 'PurchaseRequisition' AND entity_ref_id = @pr_basic_sno;

            IF EXISTS (
                SELECT 1 FROM (
                    SELECT current_approver_id AS c FROM dbo.pr_basic_info          WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT approver_ecno       FROM dbo.pr_history_data   WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT status_by           FROM dbo.pr_history_data   WHERE pr_basic_sno = @pr_basic_sno
                    -- the stage chains: every named approver, and every alternate
                    UNION ALL SELECT JSON_VALUE(s.value, '$.approver_ecno')
                              FROM dbo.workflow_stage ws CROSS APPLY OPENJSON(ws.stage_order_json) s
                              WHERE ws.is_active = 'Y' AND ws.workflow_types_id IN (SELECT workflow_types_id FROM @wfs)
                    UNION ALL SELECT a.value
                              FROM dbo.workflow_stage ws CROSS APPLY OPENJSON(ws.stage_order_json) s
                              CROSS APPLY OPENJSON(JSON_QUERY(s.value, '$.alternates')) a
                              WHERE ws.is_active = 'Y' AND ws.workflow_types_id IN (SELECT workflow_types_id FROM @wfs)
                    -- the conditional-approval engine's own snapshot of this PR's chain, and its action log (forwards, send-backs)
                    UNION ALL SELECT JSON_VALUE(s.value, '$.approver_ecno')
                              FROM dbo.approval_instance i CROSS APPLY OPENJSON(i.stages_json) s WHERE i.instance_id = @inst
                    UNION ALL SELECT a.value
                              FROM dbo.approval_instance i CROSS APPLY OPENJSON(i.stages_json) s
                              CROSS APPLY OPENJSON(JSON_QUERY(s.value, '$.alternates')) a WHERE i.instance_id = @inst
                    UNION ALL SELECT acted_by    FROM dbo.approval_action_log WHERE instance_id = @inst
                    UNION ALL SELECT target_ecno FROM dbo.approval_action_log WHERE instance_id = @inst
                    -- the purchase quotation(s)
                    UNION ALL SELECT created_by       FROM dbo.supplier_quotation_info    WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT approver_ecno    FROM dbo.supplier_quotation_info    WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT transferred_from FROM dbo.supplier_quotation_info    WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT transferred_to   FROM dbo.supplier_quotation_info    WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT approver_ecno    FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT status_by        FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT selected_by      FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT transferred_from FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT transferred_to   FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
                    -- the PO(s), gate entry and GRN
                    UNION ALL SELECT current_approver_id FROM dbo.po_request_info  WHERE pr_basic_sno = @pr_basic_sno
                    UNION ALL SELECT approver_ecno       FROM dbo.po_history_data  WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
                    UNION ALL SELECT status_by           FROM dbo.po_history_data  WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
                    UNION ALL SELECT created_by          FROM dbo.nt_gate_entry    WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
                    UNION ALL SELECT receiver_ecno       FROM dbo.nt_gate_entry    WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
                    UNION ALL SELECT created_by          FROM dbo.grn_basic_info   WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
                    UNION ALL SELECT status_by           FROM dbo.grn_history_data WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
                ) x
                WHERE LTRIM(RTRIM(x.c)) = @me)
                SET @reason = 'INVOLVED';
        END
    END

    SELECT CAST(1 AS BIT) AS found,
           CAST(CASE WHEN @reason IS NULL THEN 0 ELSE 1 END AS BIT) AS allowed,
           @reason AS reason;
END;
GO
