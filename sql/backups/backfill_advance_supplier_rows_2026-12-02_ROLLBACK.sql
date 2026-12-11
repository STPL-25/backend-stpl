/* Rollback for sql/180_backfill_advance_supplier_rows.sql.
   Removes only the two backfilled rows, and only while nothing has been netted against them (adjusted_amount = 0).
   If either advance has already been used on a bill, stop: that payment has to be reversed first. */
SET NOCOUNT ON;
GO
IF EXISTS (SELECT 1 FROM dbo.nt_supplier_advance_payment WHERE payment_sno IN (53148, 59187) AND adjusted_amount > 0)
    THROW 56180, 'An advance from sql/180 has already been adjusted against a bill - reverse that payment before rolling back.', 1;
GO
DELETE FROM dbo.nt_supplier_advance_payment
 WHERE payment_sno IN (53148, 59187) AND adjusted_amount = 0 AND remarks LIKE '%[[]backfilled sql/180]';
GO
