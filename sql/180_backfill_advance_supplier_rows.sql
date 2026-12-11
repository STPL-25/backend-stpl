/* =====================================================================================================================
   180 - Backfill the supplier-advance rows lost between grn sql/81 and sql/178
   ---------------------------------------------------------------------------------------------------------------------
   Between grn sql/81 and sql/178 sp_nt_CreatePaymentBatch had lost its ADVANCE branch, so an ADVANCE payment that was
   processed in that window was paid like a plain bill payment: no dbo.nt_supplier_advance_payment row, so the advance could
   never be netted off the supplier's bills.  sql/178 restored the branch for new payments; this puts back the two rows
   that were missed (Dev, found 2026-12-02):

       PAY-2026-000020  payment_sno 53148  PO 1137  vendor 122  Rs 975.00      journal JV-000093 (journal_sno 93)
       PAY-2026-000029  payment_sno 59187  PO 1138  vendor  96  Rs 55,997.38   journal JV-000211 (journal_sno 211)

   Each row copies what the restored branch writes (same columns, ADV-nnnnnn number, reference = the payment number).
   Idempotent: a payment that already has a row is skipped, so a second run inserts nothing.

   NOT touched here: the two journals above.  They debit Supplier Payable (head 7) instead of Advance to Suppliers (head 2).
   Posting a correcting journal is a separate decision - until then do not net these two advances against a bill.

   Rollback: backups/backfill_advance_supplier_rows_2026-12-02_ROLLBACK.sql
   ===================================================================================================================== */
SET NOCOUNT ON;
GO

INSERT INTO dbo.nt_supplier_advance_payment
       (vendor_sno, po_basic_sno, paid_date, amount, mode, reference_no, remarks, journal_sno, payment_sno, created_by)
SELECT  p.vendor_sno, p.po_basic_sno, CAST(p.payment_date AS DATE), ISNULL(p.net_paid, p.amount), p.mode, p.payment_no,
        LEFT(ISNULL(p.remarks, '') + ' [backfilled sql/180]', 500), p.journal_sno, p.payment_sno, p.modified_by
FROM dbo.payment_info p
WHERE p.payment_sno IN (53148, 59187)
  AND p.payment_type = 'ADVANCE'
  AND p.status = 'Processed'
  AND p.journal_sno IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.nt_supplier_advance_payment a WHERE a.payment_sno = p.payment_sno);
GO

UPDATE a
   SET a.advance_no = 'ADV-' + RIGHT('000000' + CAST(a.advance_sno AS VARCHAR(6)), 6)
  FROM dbo.nt_supplier_advance_payment a
 WHERE a.payment_sno IN (53148, 59187) AND a.advance_no IS NULL;
GO
