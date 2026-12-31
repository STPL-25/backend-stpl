-- Undo 212. Dropping the table discards the saved Step 1 confirmations.
DROP PROCEDURE IF EXISTS dbo.sp_nt_SavePOConfirmation;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetPOConfirmation;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetSplitGroups;
DROP TABLE IF EXISTS dbo.nt_po_confirmation;
GO
