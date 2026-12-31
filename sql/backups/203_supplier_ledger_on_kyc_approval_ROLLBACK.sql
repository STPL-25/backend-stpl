-- Undo sql/203. The ledgers already created stay (deactivated) because journal lines may point at them.
SET QUOTED_IDENTIFIER ON;
GO
DROP PROCEDURE IF EXISTS dbo.sp_nt_CreateSupplierLedger;
GO
UPDATE dbo.acct_account_head SET is_active = 'N', modified_at = GETDATE() WHERE source = 'KYC';
GO
DROP INDEX IF EXISTS UX_acct_account_head_kyc ON dbo.acct_account_head;
GO
IF COL_LENGTH('dbo.acct_account_head', 'kyc_basic_info_sno') IS NOT NULL
    ALTER TABLE dbo.acct_account_head DROP COLUMN kyc_basic_info_sno;
GO
