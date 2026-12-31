-- Undo sql/204: hide the page (the permission entry then points at an inactive screen) and drop the procedure.
UPDATE dbo.screens SET is_active = 'N' WHERE comp = 'SupplierLedgerPage';
GO
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetSupplierLedgers;
GO
