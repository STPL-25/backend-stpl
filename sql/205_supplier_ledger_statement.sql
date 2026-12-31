-- Supplier Ledgers as a real ledger account: dated entries with Debit / Credit, built from the source documents.
-- (acct_journal cannot be used: purchases are booked to GRNI Clearing, so Supplier Payable only ever gets the payment side.)
--   Credit (we owe more):  purchase invoice (full supplier invoice amount), credit note, "ADD" charge on a payment
--   Debit  (we owe less):  money paid, TDS held back, debit note, "LESS" deduction on a payment
-- Only payments that went out (status 'Processed') count; a bank-rejected payment goes back to Approved and drops out.
-- Advance / note set-off on a later payment is not an entry: the advance and the note are already entries of their own.
-- Balance = Credit - Debit (positive = payable to the supplier). Re-runnable.
-- Rollback: sql/backups/205_supplier_ledger_statement_ROLLBACK.sql (then re-run sql/204 for the old list procedure)
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER VIEW dbo.vw_nt_SupplierLedgerEntries
AS
    SELECT i.vendor_sno, CAST(ISNULL(i.invoice_date, i.created_date) AS DATE) AS entry_date, 1 AS sort_no, i.invoice_sno AS source_sno,
           CAST('Purchase' AS VARCHAR(20)) AS voucher_type,
           CAST(i.invoice_no AS NVARCHAR(100)) AS voucher_no,
           CAST(CONCAT(N'Supplier invoice ', i.vendor_invoice_no) AS NVARCHAR(1000)) AS particulars,
           COALESCE(i.com_sno, po.com_sno) AS com_sno,
           CAST(0 AS DECIMAL(18,2)) AS debit, CAST(i.invoice_amount AS DECIMAL(18,2)) AS credit
    FROM dbo.invoice_info i
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = i.po_basic_sno
    WHERE i.is_active = 'Y' AND ISNULL(i.invoice_amount, 0) <> 0

    UNION ALL
    SELECT p.vendor_sno, CAST(ISNULL(p.processed_at, p.payment_date) AS DATE), 4, p.payment_sno,
           CASE WHEN p.payment_type = 'ADVANCE' THEN 'Advance' ELSE 'Payment' END,
           CAST(p.payment_no AS NVARCHAR(100)),
           CAST(CONCAT(CASE WHEN p.payment_type = 'ADVANCE' THEN N'Advance paid' ELSE N'Paid' END,
                       N' by ' + NULLIF(p.mode, N''), N' · UTR ' + NULLIF(u.utr_no, N''), N' · against ' + inv.nos) AS NVARCHAR(1000)),
           p.com_sno, CAST(ISNULL(p.net_paid, p.amount) AS DECIMAL(18,2)), 0
    FROM dbo.payment_info p
    OUTER APPLY (SELECT TOP 1 b.utr_no FROM dbo.payment_batch_item b
                 WHERE b.payment_sno = p.payment_sno AND b.returned_to_run = 'N' ORDER BY b.batch_item_sno DESC) u
    OUTER APPLY (SELECT STRING_AGG(CAST(x.vendor_invoice_no AS NVARCHAR(MAX)), N', ') AS nos
                 FROM (SELECT DISTINCT i.vendor_invoice_no
                       FROM dbo.payment_allocation_details pa
                       JOIN dbo.invoice_allocation_details ia ON ia.invoice_alloc_sno = pa.invoice_alloc_sno
                       JOIN dbo.invoice_info i ON i.invoice_sno = ia.invoice_sno
                       WHERE pa.payment_sno = p.payment_sno) x) inv
    WHERE p.is_active = 'Y' AND p.status = 'Processed' AND ISNULL(p.net_paid, p.amount) <> 0

    UNION ALL
    SELECT p.vendor_sno, CAST(ISNULL(p.processed_at, p.payment_date) AS DATE), 5, p.payment_sno,
           'TDS', CAST(p.payment_no AS NVARCHAR(100)), CAST(N'TDS deducted' AS NVARCHAR(1000)), p.com_sno,
           CAST(p.tds_amount AS DECIMAL(18,2)), 0
    FROM dbo.payment_info p
    WHERE p.is_active = 'Y' AND p.status = 'Processed' AND ISNULL(p.tds_amount, 0) <> 0

    UNION ALL
    SELECT p.vendor_sno, CAST(ISNULL(p.processed_at, p.payment_date) AS DATE), 6, x.line_sno,
           CASE WHEN x.line_kind = 'LESS' THEN 'Deduction' ELSE 'Charge' END,
           CAST(p.payment_no AS NVARCHAR(100)), CAST(x.description AS NVARCHAR(1000)), p.com_sno,
           CAST(CASE WHEN x.line_kind = 'LESS' THEN x.amount ELSE 0 END AS DECIMAL(18,2)),
           CAST(CASE WHEN x.line_kind = 'LESS' THEN 0 ELSE x.amount END AS DECIMAL(18,2))
    FROM dbo.payment_extra_line x
    JOIN dbo.payment_info p ON p.payment_sno = x.payment_sno
    WHERE p.is_active = 'Y' AND p.status = 'Processed'

    UNION ALL
    SELECT n.vendor_sno, CAST(n.debit_note_date AS DATE), 2, n.debit_note_sno,
           'Debit Note', CAST(n.debit_note_no AS NVARCHAR(100)),
           CAST(CONCAT(N'Debit note', N' on invoice ' + NULLIF(n.vendor_invoice_no, N''), N' · ' + NULLIF(n.remarks, N'')) AS NVARCHAR(1000)),
           n.com_sno, CAST(n.total_amount AS DECIMAL(18,2)), 0
    FROM dbo.debit_note_basic_info n
    WHERE n.is_active = 'Y'

    UNION ALL
    SELECT n.vendor_sno, CAST(n.credit_note_date AS DATE), 3, n.credit_note_sno,
           'Credit Note', CAST(n.credit_note_no AS NVARCHAR(100)),
           CAST(CONCAT(N'Credit note', N' · ' + NULLIF(n.remarks, N'')) AS NVARCHAR(1000)),
           n.com_sno, 0, CAST(n.total_amount AS DECIMAL(18,2))
    FROM dbo.credit_note_basic_info n
    WHERE n.is_active = 'Y';
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSupplierLedgers
    @Ecno VARCHAR(50),
    @kyc_basic_info_sno INT = NULL      -- given: also return that supplier's ledger entries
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
               JOIN dbo.screens sc ON sc.screen_id = s.screen_id AND sc.comp = 'SupplierLedgerPage'
               CROSS APPLY OPENJSON(s.permissions) p
               WHERE TRY_CAST(p.value AS INT) = 2)
        SET @allowed = 1;

    SELECT @allowed AS allowed;
    IF @allowed = 0 RETURN;

    SELECT h.head_sno, h.head_code, h.head_name, p.head_name AS group_name, h.created_at,
           k.kyc_basic_info_sno, k.company_name, k.supp_code, k.gst_no, k.pan_no,
           k.contact_person, k.mobile_number, k.email,
           ISNULL(t.debit, 0) AS total_debit, ISNULL(t.credit, 0) AS total_credit
    FROM dbo.acct_account_head h
    JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = h.kyc_basic_info_sno
    LEFT JOIN dbo.acct_account_head p ON p.head_sno = h.parent_head_sno
    LEFT JOIN (SELECT vendor_sno, SUM(debit) AS debit, SUM(credit) AS credit
               FROM dbo.vw_nt_SupplierLedgerEntries GROUP BY vendor_sno) t ON t.vendor_sno = k.kyc_basic_info_sno
    WHERE h.is_active = 'Y' AND (@kyc_basic_info_sno IS NULL OR k.kyc_basic_info_sno = @kyc_basic_info_sno)
    ORDER BY h.head_name, h.head_sno;

    IF @kyc_basic_info_sno IS NULL RETURN;

    SELECT e.entry_date, e.voucher_type, e.voucher_no, e.particulars, c.com_name, e.debit, e.credit, e.sort_no, e.source_sno
    FROM dbo.vw_nt_SupplierLedgerEntries e
    LEFT JOIN dbo.company_master c ON c.com_sno = e.com_sno
    WHERE e.vendor_sno = @kyc_basic_info_sno
    ORDER BY e.entry_date, e.sort_no, e.source_sno;
END
GO
