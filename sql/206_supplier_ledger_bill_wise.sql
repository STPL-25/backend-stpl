-- Supplier ledger, bill-wise: every entry now says which supplier invoice it belongs to (bill_sno / bill_no / bill_date), so the
-- page can show one invoice with its purchase, advance, notes, TDS and payments in date order.
--   * a payment over several invoices comes out as one row per invoice (amounts add back exactly to the payment);
--     TDS follows the per-invoice TDS records when they add up to the payment's TDS, else the allocation
--   * an advance sits on the bill it was adjusted against, else the first invoice of its purchase order
--   * a debit / credit note sits on the invoice of the same PO line, else the same supplier invoice number, else the same PO
--   * no invoice yet: bill_sno is NULL ("not against a bill")
-- Replaces the view and procedure of sql/205; totals are unchanged. Re-runnable. Rollback: re-run sql/205.
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- How each processed payment is split over its invoices. money_part / tds_part are cumulative fractions (from, to).
CREATE OR ALTER VIEW dbo.vw_nt_SupplierPaymentBillShare
AS
    WITH alloc AS (
        SELECT pa.payment_sno, ia.invoice_sno, CAST(SUM(pa.amount) AS DECIMAL(18,4)) AS amt
        FROM dbo.payment_allocation_details pa
        JOIN dbo.invoice_allocation_details ia ON ia.invoice_alloc_sno = pa.invoice_alloc_sno
        GROUP BY pa.payment_sno, ia.invoice_sno
    ), t AS (
        SELECT payment_sno, invoice_sno, CAST(SUM(tds_amount) AS DECIMAL(18,4)) AS tds
        FROM dbo.tds_deduction WHERE payment_sno IS NOT NULL GROUP BY payment_sno, invoice_sno
    ), x AS (
        SELECT a.payment_sno, a.invoice_sno, a.amt,
               CASE WHEN ABS(SUM(ISNULL(t.tds, 0)) OVER (PARTITION BY a.payment_sno) - ISNULL(p.tds_amount, 0)) < 0.01
                    THEN ISNULL(t.tds, 0) ELSE a.amt * ISNULL(p.tds_amount, 0) / NULLIF(SUM(a.amt) OVER (PARTITION BY a.payment_sno), 0) END AS tds
        FROM alloc a
        JOIN dbo.payment_info p ON p.payment_sno = a.payment_sno
        LEFT JOIN t ON t.payment_sno = a.payment_sno AND t.invoice_sno = a.invoice_sno
    ), w AS (
        SELECT payment_sno, invoice_sno, ISNULL(tds, 0) AS tds_w,
               CASE WHEN amt - ISNULL(tds, 0) > 0 THEN amt - ISNULL(tds, 0) ELSE 0 END AS money_w, amt
        FROM x
    )
    SELECT payment_sno, invoice_sno,
           CAST((SUM(money_w) OVER (PARTITION BY payment_sno ORDER BY invoice_sno ROWS UNBOUNDED PRECEDING) - money_w)
                / NULLIF(SUM(money_w) OVER (PARTITION BY payment_sno), 0) AS DECIMAL(28,12)) AS money_from,
           CAST(SUM(money_w) OVER (PARTITION BY payment_sno ORDER BY invoice_sno ROWS UNBOUNDED PRECEDING)
                / NULLIF(SUM(money_w) OVER (PARTITION BY payment_sno), 0) AS DECIMAL(28,12)) AS money_to,
           CAST((SUM(tds_w) OVER (PARTITION BY payment_sno ORDER BY invoice_sno ROWS UNBOUNDED PRECEDING) - tds_w)
                / NULLIF(SUM(tds_w) OVER (PARTITION BY payment_sno), 0) AS DECIMAL(28,12)) AS tds_from,
           CAST(SUM(tds_w) OVER (PARTITION BY payment_sno ORDER BY invoice_sno ROWS UNBOUNDED PRECEDING)
                / NULLIF(SUM(tds_w) OVER (PARTITION BY payment_sno), 0) AS DECIMAL(28,12)) AS tds_to
    FROM w;
GO

CREATE OR ALTER VIEW dbo.vw_nt_SupplierLedgerEntries
AS
    SELECT i.vendor_sno, CAST(ISNULL(i.invoice_date, i.created_date) AS DATE) AS entry_date, 1 AS sort_no, i.invoice_sno AS source_sno,
           CAST('Purchase' AS VARCHAR(20)) AS voucher_type,
           CAST(i.invoice_no AS NVARCHAR(100)) AS voucher_no,
           CAST(CONCAT(N'Supplier invoice ', i.vendor_invoice_no) AS NVARCHAR(1000)) AS particulars,
           COALESCE(i.com_sno, po.com_sno) AS com_sno,
           CAST(0 AS DECIMAL(18,2)) AS debit, CAST(i.invoice_amount AS DECIMAL(18,2)) AS credit, i.invoice_sno AS bill_sno
    FROM dbo.invoice_info i
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = i.po_basic_sno
    WHERE i.is_active = 'Y' AND ISNULL(i.invoice_amount, 0) <> 0

    UNION ALL
    SELECT p.vendor_sno, CAST(ISNULL(p.processed_at, p.payment_date) AS DATE), 4, p.payment_sno,
           CASE WHEN p.payment_type = 'ADVANCE' THEN 'Advance' ELSE 'Payment' END,
           CAST(p.payment_no AS NVARCHAR(100)),
           CAST(CONCAT(CASE WHEN p.payment_type = 'ADVANCE' THEN N'Advance paid' ELSE N'Paid' END,
                       N' by ' + NULLIF(p.mode, N''), N' · UTR ' + NULLIF(u.utr_no, N''), N' · against ' + inv.nos) AS NVARCHAR(1000)),
           p.com_sno,
           CASE WHEN sh.invoice_sno IS NULL THEN CAST(ISNULL(p.net_paid, p.amount) AS DECIMAL(18,2))
                ELSE CAST(ROUND(ISNULL(p.net_paid, p.amount) * sh.money_to, 2) - ROUND(ISNULL(p.net_paid, p.amount) * sh.money_from, 2) AS DECIMAL(18,2)) END,
           0,
           CASE WHEN p.payment_type = 'ADVANCE' THEN COALESCE(adj.invoice_sno, pob.invoice_sno) ELSE sh.invoice_sno END
    FROM dbo.payment_info p
    LEFT JOIN dbo.vw_nt_SupplierPaymentBillShare sh ON sh.payment_sno = p.payment_sno AND p.payment_type <> 'ADVANCE' AND sh.money_to IS NOT NULL
    OUTER APPLY (SELECT TOP 1 s2.invoice_sno
                 FROM dbo.nt_supplier_advance_payment av
                 JOIN dbo.payment_adjustment a ON a.adj_type = 'ADVANCE' AND a.ref_sno = av.advance_sno
                 JOIN dbo.payment_info p2 ON p2.payment_sno = a.payment_sno AND p2.status = 'Processed'
                 JOIN dbo.vw_nt_SupplierPaymentBillShare s2 ON s2.payment_sno = p2.payment_sno
                 WHERE av.payment_sno = p.payment_sno AND p.payment_type = 'ADVANCE'
                 ORDER BY a.adjustment_sno, s2.invoice_sno) adj
    OUTER APPLY (SELECT TOP 1 i.invoice_sno FROM dbo.invoice_info i
                 WHERE i.po_basic_sno = p.po_basic_sno AND i.vendor_sno = p.vendor_sno AND i.is_active = 'Y'
                 ORDER BY ISNULL(i.invoice_date, i.created_date), i.invoice_sno) pob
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
           CASE WHEN sh.invoice_sno IS NULL THEN CAST(p.tds_amount AS DECIMAL(18,2))
                ELSE CAST(ROUND(p.tds_amount * sh.tds_to, 2) - ROUND(p.tds_amount * sh.tds_from, 2) AS DECIMAL(18,2)) END, 0,
           sh.invoice_sno
    FROM dbo.payment_info p
    LEFT JOIN dbo.vw_nt_SupplierPaymentBillShare sh ON sh.payment_sno = p.payment_sno AND sh.tds_to IS NOT NULL
    WHERE p.is_active = 'Y' AND p.status = 'Processed' AND ISNULL(p.tds_amount, 0) <> 0

    UNION ALL
    SELECT p.vendor_sno, CAST(ISNULL(p.processed_at, p.payment_date) AS DATE), 6, x.line_sno,
           CASE WHEN x.line_kind = 'LESS' THEN 'Deduction' ELSE 'Charge' END,
           CAST(p.payment_no AS NVARCHAR(100)), CAST(x.description AS NVARCHAR(1000)), p.com_sno,
           CAST(CASE WHEN x.line_kind = 'LESS' THEN x.amount ELSE 0 END AS DECIMAL(18,2)),
           CAST(CASE WHEN x.line_kind = 'LESS' THEN 0 ELSE x.amount END AS DECIMAL(18,2)),
           (SELECT MIN(sh.invoice_sno) FROM dbo.vw_nt_SupplierPaymentBillShare sh WHERE sh.payment_sno = p.payment_sno)
    FROM dbo.payment_extra_line x
    JOIN dbo.payment_info p ON p.payment_sno = x.payment_sno
    WHERE p.is_active = 'Y' AND p.status = 'Processed'

    UNION ALL
    SELECT n.vendor_sno, CAST(n.debit_note_date AS DATE), 2, n.debit_note_sno,
           'Debit Note', CAST(n.debit_note_no AS NVARCHAR(100)),
           CAST(CONCAT(N'Debit note', N' on invoice ' + NULLIF(n.vendor_invoice_no, N''), N' · ' + NULLIF(n.remarks, N'')) AS NVARCHAR(1000)),
           n.com_sno, CAST(n.total_amount AS DECIMAL(18,2)), 0,
           COALESCE(
               (SELECT MIN(i.invoice_sno) FROM dbo.debit_note_item_details d
                JOIN dbo.invoice_allocation_details ia ON ia.po_item_sno = d.po_item_sno AND ia.is_active = 'Y'
                JOIN dbo.invoice_info i ON i.invoice_sno = ia.invoice_sno AND i.is_active = 'Y' AND i.vendor_sno = n.vendor_sno
                WHERE d.debit_note_sno = n.debit_note_sno),
               (SELECT MIN(i.invoice_sno) FROM dbo.invoice_info i
                WHERE i.vendor_sno = n.vendor_sno AND i.is_active = 'Y' AND i.vendor_invoice_no = n.vendor_invoice_no),
               (SELECT MIN(i.invoice_sno) FROM dbo.invoice_info i
                WHERE i.po_basic_sno = n.po_basic_sno AND i.vendor_sno = n.vendor_sno AND i.is_active = 'Y'))
    FROM dbo.debit_note_basic_info n
    WHERE n.is_active = 'Y'

    UNION ALL
    SELECT n.vendor_sno, CAST(n.credit_note_date AS DATE), 3, n.credit_note_sno,
           'Credit Note', CAST(n.credit_note_no AS NVARCHAR(100)),
           CAST(CONCAT(N'Credit note', N' · ' + NULLIF(n.remarks, N'')) AS NVARCHAR(1000)),
           n.com_sno, 0, CAST(n.total_amount AS DECIMAL(18,2)),
           COALESCE(
               (SELECT MIN(i.invoice_sno) FROM dbo.credit_note_item_details d
                JOIN dbo.invoice_allocation_details ia ON ia.po_item_sno = d.po_item_sno AND ia.is_active = 'Y'
                JOIN dbo.invoice_info i ON i.invoice_sno = ia.invoice_sno AND i.is_active = 'Y' AND i.vendor_sno = n.vendor_sno
                WHERE d.credit_note_sno = n.credit_note_sno),
               (SELECT MIN(i.invoice_sno) FROM dbo.invoice_info i
                WHERE i.po_basic_sno = n.po_basic_sno AND i.vendor_sno = n.vendor_sno AND i.is_active = 'Y'))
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

    SELECT e.entry_date, e.voucher_type, e.voucher_no, e.particulars, c.com_name, e.debit, e.credit, e.sort_no, e.source_sno,
           e.bill_sno, b.vendor_invoice_no AS bill_no, b.invoice_no AS bill_ref, CAST(ISNULL(b.invoice_date, b.created_date) AS DATE) AS bill_date
    FROM dbo.vw_nt_SupplierLedgerEntries e
    LEFT JOIN dbo.invoice_info b ON b.invoice_sno = e.bill_sno
    LEFT JOIN dbo.company_master c ON c.com_sno = e.com_sno
    WHERE e.vendor_sno = @kyc_basic_info_sno
    ORDER BY e.entry_date, e.sort_no, e.source_sno;
END
GO
