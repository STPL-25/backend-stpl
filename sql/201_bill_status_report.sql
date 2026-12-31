-- ============================================================
-- Bill Status Report: PR / PO / GRN / Payment / Recurring (Fixed, Unfixed) / Statutory, each as its own list, with the current status, why it is
-- pending, which login it is waiting on, and who rejected it and why.
--
-- sp_nt_GetBillStatusReport @Ecno, @Stage ('PR' | 'PO' | 'GRN' | 'PAY' | 'REC' | 'STAT'), @HierarchyJson
--   Result 1: { allowed }  - the screen's View permission (staff by ecno, non-staff by login id).
--   Result 2: rows (only when allowed). Every stage returns the same columns.
--
-- Access: a row is returned only when a @HierarchyJson grant covers its company / division / branch /
-- department (NULL on the grant = the whole parent). NULL or '[]' returns nothing (fail closed).
--
-- Read only. Also registers screen BillStatusReportPage and grants View to KTM1148; everyone else is
-- granted on the Role Approval screen.
-- Re-runnable. Rollback: backups/bill_status_report_ROLLBACK.sql
-- ============================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBillStatusReport
    @Ecno          VARCHAR(50),
    @Stage         VARCHAR(10),
    @HierarchyJson NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @screens NVARCHAR(MAX), @allowed BIT = 0;
    SELECT TOP 1 @screens = screens_json
    FROM dbo.nt_user_permissions_json
    WHERE is_active = 'Y' AND (ecno = @Ecno OR (ecno IS NULL AND login_id = @Ecno))
    ORDER BY CASE WHEN ecno = @Ecno THEN 0 ELSE 1 END, user_perm_json_sno DESC;

    IF EXISTS (SELECT 1
               FROM OPENJSON(@screens) WITH (screen_id INT '$.screen_id', permissions NVARCHAR(MAX) '$.permissions' AS JSON) s
               JOIN dbo.screens sc ON sc.screen_id = s.screen_id AND sc.comp = 'BillStatusReportPage'
               CROSS APPLY OPENJSON(s.permissions) p
               WHERE TRY_CAST(p.value AS INT) = 2)
        SET @allowed = 1;

    SELECT @allowed AS allowed;
    IF @allowed = 0 RETURN;

    CREATE TABLE #h (com_sno INT, div_sno INT, brn_sno INT, dept_sno INT);
    INSERT INTO #h
    SELECT com_sno, div_sno, brn_sno, dept_sno
    FROM OPENJSON(ISNULL(@HierarchyJson, N'[]'))
         WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno');

    CREATE TABLE #r (
        row_key          VARCHAR(60),
        doc_type         VARCHAR(30),
        doc_no           NVARCHAR(100),
        ref_no           NVARCHAR(200),
        doc_date         DATETIME,
        com_sno          INT, div_sno INT, brn_sno INT, dept_sno INT,
        party_name       NVARCHAR(250),
        amount           DECIMAL(18,2),
        status_group     VARCHAR(12),      -- Pending | Completed | Rejected | Cancelled
        current_status   NVARCHAR(150),
        pending_login    VARCHAR(50),      -- NULL when it waits on a team / outside party rather than one login
        pending_name     NVARCHAR(200),
        pending_reason   NVARCHAR(1000),
        pending_since    DATETIME,
        rejected_by      VARCHAR(50),
        rejected_on      DATETIME,
        reject_reason    NVARCHAR(1000),
        created_by       VARCHAR(50)
    );

    -- ── PR ──────────────────────────────────────────────────────────────────────
    IF @Stage = 'PR'
    INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                    status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                    rejected_by, rejected_on, reject_reason, created_by)
    SELECT CONCAT('PR-', p.pr_basic_sno), 'Purchase Requisition', p.pr_no, p.purpose, p.created_date,
           p.com_sno, p.div_sno, p.brn_sno, p.dept_sno, k.company_name,
           (SELECT SUM(i.total_cost) FROM dbo.pr_item_details i WHERE i.pr_basic_sno = p.pr_basic_sno AND i.is_active = 'Y'),
           CASE p.status WHEN 'A' THEN 'Completed' WHEN 'R' THEN 'Rejected' ELSE 'Pending' END,
           CASE WHEN p.status = 'A' THEN N'PR approved' WHEN p.status = 'R' THEN N'PR rejected'
                WHEN ai.awaiting_requester = 1 THEN N'Sent back to requester' ELSE N'PR approval pending' END,
           CASE WHEN p.status = 'P' THEN CASE WHEN ai.awaiting_requester = 1 THEN p.created_by ELSE p.current_approver_id END END,
           NULL,
           CASE WHEN p.status <> 'P' THEN NULL
                WHEN ai.awaiting_requester = 1 THEN CONCAT(N'Sent back for correction', N': ' + NULLIF(sb.comments, N''))
                WHEN p.current_approver_id IS NULL THEN N'No approver is assigned - check the approval workflow for this department'
                ELSE CONCAT(N'Waiting for approval', N' (stage ' + CAST(ai.current_seq + 1 AS NVARCHAR(10)) + N')') END,
           CASE WHEN p.status = 'P' THEN COALESCE(ai.current_since, p.modified_date, p.created_date) END,
           rj.status_by, rj.status_date, rj.commends, p.created_by
    FROM dbo.pr_basic_info p
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = p.vendor_sno
    OUTER APPLY (SELECT TOP 1 a.instance_id, a.current_seq, a.current_since, a.awaiting_requester FROM dbo.approval_instance a
                 WHERE a.entity_type = 'PurchaseRequisition' AND a.entity_ref_id = p.pr_basic_sno ORDER BY a.instance_id DESC) ai
    OUTER APPLY (SELECT TOP 1 l.comments FROM dbo.approval_action_log l
                 WHERE l.instance_id = ai.instance_id AND l.action = 'SEND_BACK' ORDER BY l.log_id DESC) sb
    OUTER APPLY (SELECT TOP 1 h.status_by, h.status_date, h.commends FROM dbo.pr_history_data h
                 WHERE h.pr_basic_sno = p.pr_basic_sno AND h.status = 'R' AND p.status = 'R' ORDER BY h.pr_history_sno DESC) rj
    WHERE p.is_active = 'Y';

    -- ── PO: requisitions waiting for a quotation, quotation approvals, then the orders themselves ─────────
    IF @Stage = 'PO'
    BEGIN
        -- one row per requisition bucket (a PR split into groups is quoted bucket by bucket)
        SELECT x.pr_basic_sno,
               CASE WHEN x.grp IS NOT NULL AND COUNT(*) OVER (PARTITION BY x.pr_basic_sno) > 1
                    THEN CONCAT(x.pr_no, '/', x.grp) ELSE x.pr_no END AS split_pr_no
        INTO #split
        FROM (SELECT DISTINCT p.pr_basic_sno, p.pr_no, i.[group] AS grp
              FROM dbo.pr_basic_info p
              JOIN dbo.pr_item_details i ON i.pr_basic_sno = p.pr_basic_sno AND i.is_active = 'Y'
              WHERE p.is_active = 'Y' AND p.status = 'A') x;

        -- approved requisition, nothing quoted or ordered yet
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno,
                        status_group, current_status, pending_name, pending_reason, pending_since, created_by)
        SELECT CONCAT('PRQ-', s.split_pr_no), 'Awaiting Quotation', s.split_pr_no, p.purpose, p.created_date,
               p.com_sno, p.div_sno, p.brn_sno, p.dept_sno,
               'Pending', N'PR approved, no quotation yet', N'Purchase Team',
               N'PR is approved; supplier quotation has not been entered', COALESCE(p.modified_date, p.created_date), p.created_by
        FROM #split s
        JOIN dbo.pr_basic_info p ON p.pr_basic_sno = s.pr_basic_sno
        WHERE NOT EXISTS (SELECT 1 FROM dbo.supplier_quotation_info q WHERE q.pr_basic_sno = s.pr_basic_sno AND q.is_active = '1'
                            AND (q.pr_no = s.split_pr_no OR q.pr_no IS NULL))
          AND NOT EXISTS (SELECT 1 FROM dbo.po_request_info o WHERE o.pr_basic_sno = s.pr_basic_sno AND o.is_active = 'Y'
                            AND (o.split_pr_no = s.split_pr_no OR o.split_pr_no IS NULL));

        -- quoted but no PO yet: the one quotation that says where the requisition stands
        ;WITH q AS (
            SELECT q.*,
                   ROW_NUMBER() OVER (PARTITION BY q.pr_basic_sno, q.pr_no
                                      ORDER BY CASE WHEN q.status = 'P' AND q.approver_ecno IS NOT NULL THEN 1
                                                    WHEN q.status = 'P' THEN 2 ELSE 3 END, q.sq_basic_sno DESC) AS rn,
                   MAX(CASE WHEN q.status = 'A' THEN 1 ELSE 0 END) OVER (PARTITION BY q.pr_basic_sno, q.pr_no) AS has_approved
            FROM dbo.supplier_quotation_info q
            WHERE q.is_active = '1'
        )
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                        rejected_by, reject_reason, created_by)
        SELECT CONCAT('SQ-', q.sq_basic_sno), 'Quotation / PO Approval', COALESCE(q.pr_no, p.pr_no), q.quotation_ref_no, q.created_date,
               p.com_sno, p.div_sno, p.brn_sno, p.dept_sno, k.company_name,
               (SELECT SUM(i.total_amount) FROM dbo.supplier_quotation_items i WHERE i.sq_basic_sno = q.sq_basic_sno AND i.is_active = '1'),
               CASE q.status WHEN 'R' THEN 'Rejected' ELSE 'Pending' END,
               CASE WHEN q.status = 'R' THEN N'Quotation rejected'
                    WHEN q.approver_ecno IS NOT NULL THEN N'PO approval pending'
                    ELSE N'Quotation entered, not sent for approval' END,
               CASE WHEN q.status = 'P' THEN q.approver_ecno END,
               CASE WHEN q.status = 'P' AND q.approver_ecno IS NULL THEN N'Purchase Team' END,
               CASE WHEN q.status <> 'P' THEN NULL
                    WHEN q.approver_ecno IS NOT NULL THEN N'Selected quotation is waiting for approval'
                    ELSE N'No quotation has been selected yet' END,
               CASE WHEN q.status = 'P' THEN COALESCE(q.modifed_date, q.created_date) END,
               rj.status_by, rj.comment, q.created_by
        FROM q
        JOIN dbo.pr_basic_info p ON p.pr_basic_sno = q.pr_basic_sno AND p.is_active = 'Y'
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = q.vendor_sno
        OUTER APPLY (SELECT TOP 1 h.status_by, h.comment FROM dbo.supplier_quotation_history h
                     WHERE h.sq_basic_sno = q.sq_basic_sno AND h.action_type = 'REJECTED' AND q.status = 'R'
                     ORDER BY h.sq_history_sno DESC) rj
        WHERE q.rn = 1 AND q.has_approved = 0 AND q.status IN ('P', 'R');

        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                        rejected_by, reject_reason, created_by)
        SELECT CONCAT('PO-', o.po_basic_sno), 'Purchase Order', o.po_df_no, COALESCE(o.split_pr_no, p.pr_no), o.po_date,
               o.com_sno, o.div_sno, o.brn_sno, o.dept_sno, k.company_name,
               (SELECT SUM(i.net_cost) FROM dbo.po_item_details i WHERE i.po_basic_sno = o.po_basic_sno AND i.is_active IN ('Y', '1')),
               CASE WHEN o.status = 'R' THEN 'Rejected'
                    WHEN o.status = 'A' AND (o.merged_into_po_sno IS NOT NULL OR o.receipt_status = 'Received') THEN 'Completed'
                    ELSE 'Pending' END,
               CASE WHEN o.status = 'R' THEN N'PO rejected'
                    WHEN o.status = 'P' THEN N'PO approval pending'
                    WHEN o.merged_into_po_sno IS NOT NULL THEN CONCAT(N'Merged into ', m.po_df_no)
                    WHEN o.receipt_status = 'Received' THEN N'Goods fully received'
                    WHEN o.receipt_status = 'Partially Received' THEN N'Partially received'
                    ELSE N'PO approved, goods not received' END,
               CASE WHEN o.status = 'P' THEN o.current_approver_id END,
               CASE WHEN o.status = 'A' AND o.merged_into_po_sno IS NULL AND ISNULL(o.receipt_status, 'Open') <> 'Received' THEN N'Supplier' END,
               CASE WHEN o.status = 'P' THEN N'Waiting for PO approval'
                    WHEN o.status <> 'A' OR o.merged_into_po_sno IS NOT NULL OR o.receipt_status = 'Received' THEN NULL
                    WHEN o.receipt_status = 'Partially Received' THEN N'Balance quantity is yet to be delivered'
                    ELSE CONCAT(N'Delivery awaited', N' (supplier response: ' + NULLIF(o.supplier_ack_status, '') + N')') END,
               CASE WHEN o.status = 'P' OR (o.status = 'A' AND o.merged_into_po_sno IS NULL AND ISNULL(o.receipt_status, 'Open') <> 'Received')
                    THEN o.po_date END,
               rj.status_by, rj.comment, NULL
        FROM dbo.po_request_info o
        LEFT JOIN dbo.pr_basic_info p ON p.pr_basic_sno = o.pr_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = o.vendor_sno
        LEFT JOIN dbo.po_request_info m ON m.po_basic_sno = o.merged_into_po_sno
        OUTER APPLY (SELECT TOP 1 h.status_by, h.comment FROM dbo.po_history_data h
                     WHERE h.po_basic_sno = o.po_basic_sno AND h.status = 'R' AND o.status = 'R' ORDER BY h.po_history_sno DESC) rj
        WHERE o.is_active = 'Y';
    END

    -- ── GRN ─────────────────────────────────────────────────────────────────────
    IF @Stage = 'GRN'
    BEGIN
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_login, pending_reason, pending_since,
                        rejected_by, rejected_on, reject_reason, created_by)
        SELECT CONCAT('GRN-', g.grn_basic_sno), 'GRN',
               CONCAT('GRN-', YEAR(g.created_date), '-', RIGHT(CONCAT('000000', g.grn_no), 6)), o.po_df_no, g.created_date,
               g.com_sno, g.div_sno, g.brn_sno, g.dept_sno, k.company_name,
               COALESCE(g.invoice_amount, (SELECT SUM(i.total_grn_cost) FROM dbo.grn_item_details i WHERE i.grn_basic_sno = g.grn_basic_sno AND i.is_active = 'Y')),
               CASE WHEN g.status = 'Rejected' THEN 'Rejected' WHEN g.status IN ('Approved', 'Received') THEN 'Completed' ELSE 'Pending' END,
               CASE WHEN g.status = 'Pending Approval' THEN N'GRN approval pending' ELSE g.status END,
               CASE WHEN g.status = 'Pending Approval' THEN g.current_approver_id END,
               CASE WHEN g.status = 'Pending Approval' THEN N'Waiting for GRN approval'
                    WHEN g.status NOT IN ('Approved', 'Received', 'Rejected') THEN N'GRN not yet submitted for approval' END,
               CASE WHEN g.status NOT IN ('Approved', 'Received', 'Rejected') THEN COALESCE(g.modified_date, g.created_date) END,
               rj.status_by, rj.created_at, rj.comment, g.created_by
        FROM dbo.grn_basic_info g
        LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = g.po_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = g.vendor_sno
        OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.grn_approval_history h
                     WHERE h.grn_basic_sno = g.grn_basic_sno AND h.action_type = 'REJECTED' AND g.status = 'Rejected'
                     ORDER BY h.history_sno DESC) rj
        WHERE g.is_active = 'Y';

        -- goods are at the gate but no GRN has been raised
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name,
                        status_group, current_status, pending_name, pending_reason, pending_since, created_by)
        SELECT CONCAT('GE-', e.gate_entry_sno), 'Gate Entry', e.gate_entry_no, o.po_df_no, e.created_at,
               o.com_sno, o.div_sno, o.brn_sno, o.dept_sno, k.company_name,
               'Pending', N'Gate entry done, GRN not raised', N'Stores', N'GRN has not been raised for this delivery', e.created_at, e.created_by
        FROM dbo.nt_gate_entry e
        JOIN dbo.po_request_info o ON o.po_basic_sno = e.po_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = o.vendor_sno
        WHERE e.status = 'In'
          AND NOT EXISTS (SELECT 1 FROM dbo.grn_basic_info g WHERE g.gate_entry_sno = e.gate_entry_sno AND g.is_active = 'Y');

        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name,
                        status_group, current_status, pending_login, pending_reason, pending_since,
                        rejected_by, rejected_on, reject_reason, created_by)
        SELECT CONCAT('SGRN-', g.grn_sno), 'Service GRN', CAST(g.grn_no AS NVARCHAR(100)), o.po_df_no, g.created_at,
               g.com_sno, g.div_sno, g.brn_sno, g.dept_sno, k.company_name,
               CASE g.status WHEN 'Rejected' THEN 'Rejected' WHEN 'Approved' THEN 'Completed' ELSE 'Pending' END,
               CASE g.status WHEN 'Pending Approval' THEN N'Service GRN approval pending' ELSE g.status END,
               CASE WHEN g.status = 'Pending Approval' THEN g.current_approver_id END,
               CASE WHEN g.status = 'Pending Approval' THEN N'Waiting for department approval' END,
               CASE WHEN g.status = 'Pending Approval' THEN g.created_at END,
               rj.status_by, rj.created_at, rj.comment, g.entered_by
        FROM dbo.service_grn g
        LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = g.po_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = g.vendor_sno
        OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.service_grn_history h
                     WHERE h.grn_sno = g.grn_sno AND h.action_type = 'REJECTED' AND g.status = 'Rejected'
                     ORDER BY h.history_sno DESC) rj;
    END

    -- ── Payment: every payment, then every bill that still has money not in any payment ───────────────────
    IF @Stage = 'PAY'
    BEGIN
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                        rejected_by, rejected_on, reject_reason, created_by)
        SELECT CONCAT('PAY-', p.payment_sno), CASE WHEN p.payment_type = 'ADVANCE' THEN 'Advance Payment' ELSE 'Payment' END,
               p.payment_no,
               COALESCE((SELECT STRING_AGG(CAST(d.invoice_no AS NVARCHAR(MAX)), ', ')
                         FROM (SELECT DISTINCT i.invoice_no
                               FROM dbo.payment_allocation_details a
                               JOIN dbo.invoice_allocation_details ia ON ia.invoice_alloc_sno = a.invoice_alloc_sno
                               JOIN dbo.invoice_info i ON i.invoice_sno = ia.invoice_sno
                               WHERE a.payment_sno = p.payment_sno) d),
                        o.po_df_no),
               p.created_date, p.com_sno, p.div_sno, p.brn_sno, p.dept_sno, k.company_name, COALESCE(p.net_paid, p.amount),
               CASE WHEN p.status = 'Cancelled' THEN 'Cancelled'
                    WHEN p.status = 'Rejected' OR bk.failed = 1 THEN 'Rejected'
                    WHEN p.status = 'Processed' AND ISNULL(bi.bank_status, '') <> 'PENDING' THEN 'Completed'
                    ELSE 'Pending' END,
               CASE WHEN p.status = 'Cancelled' THEN N'Cancelled'
                    WHEN p.status = 'Rejected' THEN N'Payment rejected'
                    WHEN bk.failed = 1 THEN N'Bank failed the payment'
                    WHEN p.status = 'Pending Approval' THEN N'Payment approval pending'
                    WHEN bi.bank_status = 'PENDING' THEN N'In process at the bank'
                    WHEN p.status = 'Approved' THEN N'Approved, not yet paid'
                    WHEN bi.bank_status = 'PAID' THEN N'Paid (bank confirmed)'
                    WHEN p.batch_sno IS NOT NULL THEN N'Sent to bank, no bank confirmation recorded'
                    ELSE N'Paid' END,
               CASE WHEN p.status = 'Pending Approval' THEN p.current_approver_id END,
               CASE WHEN p.status = 'Approved' THEN N'Accounts'
                    WHEN p.status = 'Processed' AND bi.bank_status = 'PENDING' THEN N'Bank' END,
               CASE WHEN p.status = 'Pending Approval' THEN N'Waiting for payment approval'
                    WHEN p.status = 'Approved' AND bk.failed = 1 THEN N'Failed at the bank - pay again or correct the details'
                    WHEN p.status = 'Approved' AND bi.bank_status = 'PENDING' THEN N'Bank has not completed it yet'
                    WHEN p.status = 'Approved' THEN N'Approved; waiting to be included in a payment run'
                    WHEN p.status = 'Processed' AND bi.bank_status = 'PENDING' THEN N'Bank has not completed it yet' END,
               CASE p.status WHEN 'Pending Approval' THEN COALESCE(ai.current_since, p.created_date) WHEN 'Approved' THEN p.approved_at END,
               CASE WHEN bk.failed = 1 THEN 'BANK' ELSE rj.status_by END,
               CASE WHEN bk.failed = 1 THEN bi.bank_updated_at ELSE rj.created_at END,
               CASE WHEN bk.failed = 1 THEN bi.bank_reason ELSE rj.comment END,
               p.created_by
        FROM dbo.payment_info p
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = p.vendor_sno
        LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = p.po_basic_sno
        OUTER APPLY (SELECT TOP 1 x.bank_status, x.bank_reason, x.bank_updated_at FROM dbo.payment_batch_item x
                     WHERE x.payment_sno = p.payment_sno ORDER BY x.batch_item_sno DESC) bi
        CROSS APPLY (SELECT CASE WHEN bi.bank_status IN ('REJECTED', 'RETURNED') THEN 1 ELSE 0 END AS failed) bk
        OUTER APPLY (SELECT TOP 1 a.current_since FROM dbo.approval_instance a
                     WHERE a.entity_type = 'Payment' AND a.entity_ref_id = p.payment_sno ORDER BY a.instance_id DESC) ai
        OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.payment_approval_history h
                     WHERE h.payment_sno = p.payment_sno AND h.action_type IN ('REJECTED', 'CANCELLED')
                       AND p.status IN ('Rejected', 'Cancelled')
                     ORDER BY h.history_sno DESC) rj
        WHERE p.is_active = 'Y';

        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_name, pending_reason, pending_since,
                        rejected_by, rejected_on, reject_reason, created_by)
        SELECT CONCAT('BILL-', i.invoice_sno), 'Bill not in payment', i.invoice_no,
               CONCAT_WS(' / ', NULLIF(i.vendor_invoice_no, ''), o.po_df_no), i.created_date,
               COALESCE(i.com_sno, o.com_sno), COALESCE(i.div_sno, o.div_sno), COALESCE(i.brn_sno, o.brn_sno), COALESCE(i.dept_sno, o.dept_sno),
               k.company_name,
               CASE WHEN a.lines = 0 THEN i.invoice_amount ELSE a.released + a.held - u.used END,
               CASE WHEN i.ho_status = 'Returned' THEN 'Rejected' ELSE 'Pending' END,
               CASE WHEN i.ho_status = 'Returned' THEN N'Returned by HO'
                    WHEN i.ho_status = 'To send' THEN N'Bill not sent to HO'
                    WHEN i.ho_status = 'Sent' THEN N'Sent to HO, not received'
                    WHEN a.lines = 0 THEN N'Bill not matched'
                    WHEN a.released - u.used <= 1 THEN N'Amount on hold'
                    WHEN u.used > 0 THEN N'Balance not yet paid'
                    ELSE N'Payment not raised' END,
               CASE WHEN i.ho_status IN ('To send', 'Returned') THEN N'Stores'
                    WHEN i.ho_status = 'Sent' THEN N'Head Office' ELSE N'Accounts' END,
               CASE WHEN i.ho_status = 'Returned' THEN N'HO returned the bill; it has to be sent again'
                    WHEN i.ho_status = 'To send' THEN N'Payable only after the bill is sent to and received by HO'
                    WHEN i.ho_status = 'Sent' THEN N'HO has not marked the bill as received'
                    WHEN a.lines = 0 THEN N'Bill is not yet matched with a GRN / service entry'
                    WHEN a.released - u.used <= 1 THEN CONCAT(N'Held: ', CAST(a.held AS DECIMAL(18,2)), N' (received quantity or value does not match the bill)')
                    ELSE CONCAT(N'No payment has been raised for ', CAST(a.released - u.used AS DECIMAL(18,2)),
                                N'; held: ' + NULLIF(CAST(CAST(a.held AS DECIMAL(18,2)) AS NVARCHAR(30)), N'0.00')) END,
               i.created_date,
               ho.acted_by, ho.acted_at, ho.acted_remarks, i.created_by
        FROM dbo.invoice_info i
        LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = i.po_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = i.vendor_sno
        CROSS APPLY (SELECT COUNT(*) AS lines, ISNULL(SUM(x.release_amount), 0) AS released, ISNULL(SUM(x.hold_amount), 0) AS held
                     FROM dbo.invoice_allocation_details x WHERE x.invoice_sno = i.invoice_sno AND x.is_active = 'Y') a
        CROSS APPLY (SELECT ISNULL(SUM(pa.amount), 0) AS used
                     FROM dbo.payment_allocation_details pa
                     JOIN dbo.invoice_allocation_details x ON x.invoice_alloc_sno = pa.invoice_alloc_sno
                     JOIN dbo.payment_info p ON p.payment_sno = pa.payment_sno
                     WHERE x.invoice_sno = i.invoice_sno AND p.is_active = 'Y' AND p.status NOT IN ('Cancelled', 'Rejected')) u
        OUTER APPLY (SELECT TOP 1 d.acted_by, d.acted_at, d.acted_remarks FROM dbo.invoice_ho_dispatch_item d
                     WHERE d.invoice_sno = i.invoice_sno AND i.ho_status = 'Returned' ORDER BY d.item_sno DESC) ho
        WHERE i.is_active = 'Y'
          AND (a.lines = 0 OR a.released - u.used > 1 OR a.held > 1);
    END

    -- ── Agreements: Fixed / Unfixed recurring (REC) and statutory dues (STAT). The old loan agreements stay hidden. ──
    IF @Stage IN ('REC', 'STAT')
    INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                    status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                    rejected_by, rejected_on, reject_reason, created_by)
    SELECT CONCAT('AGR-', a.agreement_sno),
           CASE t.service_type_code WHEN 'FIXED_RECURRING' THEN 'Fixed Agreement' WHEN 'VARIABLE_RECURRING' THEN 'Unfixed Agreement'
                ELSE 'Statutory Agreement' END,
           a.agreement_no, m.service_name, a.created_at, a.com_sno, a.div_sno, a.brn_sno, a.dept_sno, k.company_name,
           CASE WHEN t.service_type_code <> 'VARIABLE_RECURRING' THEN a.rate_amount * a.qty END,
           CASE a.status WHEN 'P' THEN 'Pending' WHEN 'R' THEN 'Rejected' ELSE 'Completed' END,
           CASE a.status WHEN 'P' THEN N'Agreement approval pending' WHEN 'R' THEN N'Agreement rejected'
                WHEN 'X' THEN N'Agreement expired' ELSE N'Agreement approved' END,
           CASE WHEN a.status = 'P' THEN a.current_approver_id END,
           CASE WHEN a.status = 'P' AND a.current_approver_id IS NULL THEN N'Requester' END,
           CASE WHEN a.status <> 'P' THEN NULL
                WHEN last.action_type = 'SENT_BACK' THEN CONCAT(N'Sent back', N': ' + NULLIF(last.comment, N''))
                ELSE N'Waiting for agreement approval' END,
           CASE WHEN a.status = 'P' THEN COALESCE(last.created_at, a.created_at) END,
           rj.status_by, rj.created_at, rj.comment, a.created_by
    FROM dbo.service_agreement a
    JOIN dbo.service_master m ON m.service_sno = a.service_sno
    JOIN dbo.service_type_master t ON t.service_type_sno = m.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = a.vendor_sno
    OUTER APPLY (SELECT TOP 1 h.action_type, h.comment, h.created_at FROM dbo.service_agreement_history h
                 WHERE h.agreement_sno = a.agreement_sno ORDER BY h.history_sno DESC) last
    OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.service_agreement_history h
                 WHERE h.agreement_sno = a.agreement_sno AND h.action_type = 'REJECTED' AND a.status = 'R'
                 ORDER BY h.history_sno DESC) rj
    WHERE a.is_active = 'Y'
      AND ((@Stage = 'REC' AND t.service_type_code IN ('FIXED_RECURRING', 'VARIABLE_RECURRING'))
        OR (@Stage = 'STAT' AND t.service_type_code = 'STATUTORY'
            AND NOT EXISTS (SELECT 1 FROM dbo.service_agreement_statutory l WHERE l.agreement_sno = a.agreement_sno AND l.facility_type IS NOT NULL)));

    -- each billing period of a Fixed / Unfixed agreement, up to its Service PO
    IF @Stage = 'REC'
    INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                    status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                    rejected_by, rejected_on, reject_reason, created_by)
    SELECT CONCAT('CYC-', c.cycle_sno),
           CASE t.service_type_code WHEN 'FIXED_RECURRING' THEN 'Fixed Period' ELSE 'Unfixed Period' END,
           CONCAT(a.agreement_no, N' / ', FORMAT(c.billing_period_start, 'MMM yyyy')),
           CONCAT_WS(N' / ', m.service_name, o.po_df_no), c.created_at, c.com_sno, c.div_sno, c.brn_sno, c.dept_sno,
           COALESCE((SELECT STRING_AGG(CAST(kv.company_name AS NVARCHAR(MAX)), ', ')
                     FROM dbo.service_po_cycle_vendor v JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
                     WHERE v.cycle_sno = c.cycle_sno), k.company_name),
           c.net_cost,
           CASE c.status WHEN 'GENERATED' THEN 'Completed' WHEN 'REJECTED' THEN 'Rejected' ELSE 'Pending' END,
           CASE c.status WHEN 'GENERATED' THEN N'Service PO generated' WHEN 'REJECTED' THEN N'Service PO rejected'
                WHEN 'PENDING_APPROVAL' THEN N'Service PO approval pending'
                WHEN 'PENDING_ENTRY' THEN CASE t.service_type_code WHEN 'FIXED_RECURRING' THEN N'Invoice not uploaded' ELSE N'Amount not entered' END
                ELSE c.status END,
           CASE WHEN c.status = 'PENDING_APPROVAL' THEN c.current_approver_id END,
           CASE WHEN c.status = 'PENDING_ENTRY' THEN N'User department' END,
           CASE c.status WHEN 'PENDING_APPROVAL' THEN N'Waiting for Service PO approval'
                WHEN 'PENDING_ENTRY' THEN CASE t.service_type_code WHEN 'FIXED_RECURRING' THEN N'Supplier invoice is yet to be uploaded'
                                          ELSE N'Amount for this period is yet to be entered' END END,
           CASE WHEN c.status IN ('PENDING_APPROVAL', 'PENDING_ENTRY') THEN COALESCE(c.entered_at, c.created_at) END,
           rj.status_by, rj.created_at, rj.comment, c.entered_by
    FROM dbo.service_po_cycle c
    JOIN dbo.service_agreement a ON a.agreement_sno = c.agreement_sno
    JOIN dbo.service_master m ON m.service_sno = a.service_sno
    JOIN dbo.service_type_master t ON t.service_type_sno = m.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = a.vendor_sno
    LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = c.po_basic_sno
    OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.service_po_cycle_history h
                 WHERE h.cycle_sno = c.cycle_sno AND h.action_type = 'REJECTED' AND c.status = 'REJECTED'
                 ORDER BY h.history_sno DESC) rj
    WHERE a.is_active = 'Y' AND t.service_type_code IN ('FIXED_RECURRING', 'VARIABLE_RECURRING');

    -- statutory amounts to pay, and agreement due dates still waiting for their amount
    IF @Stage = 'STAT'
    BEGIN
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_name, pending_reason, pending_since, reject_reason, created_by)
        SELECT CONCAT('STP-', s.stat_sno), CASE s.kind WHEN 'OTHER' THEN 'Other Statutory' ELSE s.kind END,
               CONCAT_WS(N' / ', s.head_name, s.period_label), CONCAT_WS(N' / ', s.ref_no, p.payment_no, b.batch_no),
               s.created_at, s.com_sno, s.div_sno, s.brn_sno, s.dept_sno, COALESCE(y.payee_name, s.party_name), s.amount,
               CASE s.status WHEN 'Open' THEN 'Pending' WHEN 'Cancelled' THEN 'Cancelled' ELSE 'Completed' END,
               CASE WHEN s.status = 'Open' AND s.due_date < CAST(GETDATE() AS DATE) THEN N'Overdue, not paid'
                    WHEN s.status = 'Open' THEN N'Not paid' ELSE s.status END,
               CASE WHEN s.status = 'Open' THEN N'Accounts' END,
               CASE WHEN s.status = 'Open' THEN CONCAT(N'Not yet included in a statutory payment', N'; due ' + CONVERT(NVARCHAR(10), s.due_date, 105)) END,
               CASE WHEN s.status = 'Open' THEN s.created_at END,
               s.cancel_reason, s.created_by
        FROM dbo.statutory_payable s
        LEFT JOIN dbo.statutory_payee y ON y.payee_sno = s.payee_sno
        LEFT JOIN dbo.statutory_batch b ON b.batch_sno = s.batch_sno
        LEFT JOIN dbo.payment_info p ON p.payment_sno = s.payment_sno;

        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, amount,
                        status_group, current_status, pending_name, pending_reason, pending_since, reject_reason, created_by)
        SELECT CONCAT('SAC-', c.cycle_sno), 'Statutory Due', CONCAT_WS(N' / ', m.service_name, c.period_label), a.agreement_no,
               c.created_at, a.com_sno, a.div_sno, a.brn_sno, a.dept_sno, COALESCE(c.amount, a.rate_amount * a.qty),
               CASE c.status WHEN 'Waiting' THEN 'Pending' ELSE 'Cancelled' END,
               CASE c.status WHEN 'Waiting' THEN N'Amount not entered' ELSE N'Skipped' END,
               CASE WHEN c.status = 'Waiting' THEN N'Accounts' END,
               CASE WHEN c.status = 'Waiting' THEN CONCAT(N'Amount for this due date is yet to be entered', N'; due ' + CONVERT(NVARCHAR(10), c.due_date, 105)) END,
               CASE WHEN c.status = 'Waiting' THEN c.created_at END,
               c.skip_reason, a.created_by
        FROM dbo.statutory_agreement_cycle c
        JOIN dbo.service_agreement a ON a.agreement_sno = c.agreement_sno AND a.is_active = 'Y'
        JOIN dbo.service_master m ON m.service_sno = a.service_sno
        WHERE c.status IN ('Waiting', 'Skipped');   -- a Posted due is already an amount above
    END

    -- ── access filter + names ──────────────────────────────────────────────────
    DELETE r FROM #r r
    WHERE NOT EXISTS (SELECT 1 FROM #h h
                      WHERE h.com_sno = r.com_sno
                        AND (h.div_sno IS NULL OR h.div_sno = r.div_sno)
                        AND (h.brn_sno IS NULL OR h.brn_sno = r.brn_sno)
                        AND (h.dept_sno IS NULL OR h.dept_sno = r.dept_sno));

    CREATE TABLE #people (id VARCHAR(50) COLLATE DATABASE_DEFAULT, name NVARCHAR(200));
    INSERT INTO #people SELECT ecno, MAX(ename) FROM dbo.vw_verified_employees GROUP BY ecno;
    INSERT INTO #people SELECT n.login_id, n.full_name FROM dbo.nt_nonstaff_login n
    WHERE NOT EXISTS (SELECT 1 FROM #people p WHERE p.id = n.login_id COLLATE DATABASE_DEFAULT);

    SELECT r.row_key, r.doc_type, r.doc_no, r.ref_no, CONVERT(VARCHAR(19), r.doc_date, 120) AS doc_date,
           org.com_name, org.div_name, org.brn_name, CASE WHEN r.dept_sno IS NOT NULL THEN org.dept_name END AS dept_name,
           r.party_name, r.amount, r.status_group, r.current_status,
           r.pending_login, COALESCE(pp.name, r.pending_name) AS pending_name, r.pending_reason,
           CONVERT(VARCHAR(19), r.pending_since, 120) AS pending_since,
           CASE WHEN r.status_group = 'Pending' THEN DATEDIFF(DAY, r.pending_since, GETDATE()) END AS pending_days,
           r.rejected_by, COALESCE(rp.name, r.rejected_by) AS rejected_by_name,
           CONVERT(VARCHAR(19), r.rejected_on, 120) AS rejected_on, r.reject_reason,
           r.created_by, cp.name AS created_by_name
    FROM #r r
    OUTER APPLY (SELECT TOP 1 v.com_name, v.div_name, v.brn_name, v.dept_name FROM dbo.vw_ActiveDeptRecords v
                 WHERE v.brn_sno = r.brn_sno AND (r.dept_sno IS NULL OR v.dept_sno = r.dept_sno)) org
    LEFT JOIN #people pp ON pp.id = r.pending_login COLLATE DATABASE_DEFAULT
    LEFT JOIN #people rp ON rp.id = r.rejected_by COLLATE DATABASE_DEFAULT
    LEFT JOIN #people cp ON cp.id = r.created_by COLLATE DATABASE_DEFAULT
    ORDER BY r.doc_date DESC, r.row_key;
END
GO

IF NOT EXISTS (SELECT 1 FROM dbo.screens WHERE comp = 'BillStatusReportPage')
    INSERT INTO dbo.screens (screen_name, screen_code, comp, comp_img, group_id, display_order, is_active)
    VALUES (N'Bill Status Report', 'S201', 'BillStatusReportPage', 'FileBarChart', 11, 20, 'Y');
GO

DECLARE @screen_id INT, @json NVARCHAR(200);
SELECT @screen_id = screen_id FROM dbo.screens WHERE comp = 'BillStatusReportPage';
SET @json = N'{"ecno":"KTM1148","screen_id":' + CAST(@screen_id AS VARCHAR(10)) + N',"permission_ids":[2]}';
EXEC dbo.sp_nt_GrantScreenToUser @jsonInput = @json;
GO
