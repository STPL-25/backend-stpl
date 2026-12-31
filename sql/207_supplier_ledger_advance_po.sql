-- Supplier ledger: every entry carries its PO number; an advance says which PO it was paid against and on which invoice it was
-- set off; a payment says which advance it used. Procedure only - no amount changes. Re-runnable. Rollback: re-run sql/206.
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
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

    SELECT e.entry_date, e.voucher_type, e.voucher_no,
           -- an advance says which PO it was paid on and where it was set off; a payment says which advance it used
           CAST(CONCAT(e.particulars,
                       CASE WHEN e.voucher_type = 'Advance'
                            THEN CONCAT(N' · against PO ' + po.po_df_no, ISNULL(N' · set off on ' + used.on_bills, N' · not yet set off')) END,
                       CASE WHEN e.voucher_type = 'Payment' THEN N' · advance set off ' + taken.advances END) AS NVARCHAR(2000)) AS particulars,
           po.po_df_no AS po_no, c.com_name, e.debit, e.credit, e.sort_no, e.source_sno,
           e.bill_sno, b.vendor_invoice_no AS bill_no, b.invoice_no AS bill_ref, CAST(ISNULL(b.invoice_date, b.created_date) AS DATE) AS bill_date
    FROM dbo.vw_nt_SupplierLedgerEntries e
    LEFT JOIN dbo.invoice_info b ON b.invoice_sno = e.bill_sno
    LEFT JOIN dbo.company_master c ON c.com_sno = e.com_sno
    -- the PO: of the advance / payment itself for an advance, else of the bill, else of the note
    LEFT JOIN dbo.payment_info ap ON e.voucher_type = 'Advance' AND ap.payment_sno = e.source_sno
    LEFT JOIN dbo.debit_note_basic_info dn ON e.voucher_type = 'Debit Note' AND dn.debit_note_sno = e.source_sno
    LEFT JOIN dbo.credit_note_basic_info cn ON e.voucher_type = 'Credit Note' AND cn.credit_note_sno = e.source_sno
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = COALESCE(ap.po_basic_sno, b.po_basic_sno, dn.po_basic_sno, cn.po_basic_sno)
    OUTER APPLY (SELECT STRING_AGG(CAST(x.label AS NVARCHAR(MAX)), N', ') AS on_bills
                 FROM (SELECT DISTINCT CONCAT(N'invoice ' + i.vendor_invoice_no, N' (' + p2.payment_no + N')') AS label
                       FROM dbo.nt_supplier_advance_payment av
                       JOIN dbo.payment_adjustment a ON a.adj_type = 'ADVANCE' AND a.ref_sno = av.advance_sno
                       JOIN dbo.payment_info p2 ON p2.payment_sno = a.payment_sno AND p2.status = 'Processed'
                       LEFT JOIN dbo.vw_nt_SupplierPaymentBillShare s2 ON s2.payment_sno = p2.payment_sno
                       LEFT JOIN dbo.invoice_info i ON i.invoice_sno = s2.invoice_sno
                       WHERE e.voucher_type = 'Advance' AND av.payment_sno = e.source_sno) x) used
    OUTER APPLY (SELECT STRING_AGG(CAST(CONCAT(FORMAT(a.amount, 'N2', 'en-IN'), N' (' + ap2.payment_no + N')') AS NVARCHAR(MAX)), N', ') AS advances
                 FROM dbo.payment_adjustment a
                 JOIN dbo.nt_supplier_advance_payment av ON av.advance_sno = a.ref_sno
                 LEFT JOIN dbo.payment_info ap2 ON ap2.payment_sno = av.payment_sno
                 WHERE e.voucher_type = 'Payment' AND a.adj_type = 'ADVANCE' AND a.payment_sno = e.source_sno) taken
    WHERE e.vendor_sno = @kyc_basic_info_sno
    ORDER BY e.entry_date, e.sort_no, e.source_sno;
END
GO
