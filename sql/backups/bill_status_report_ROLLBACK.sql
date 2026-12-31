-- Rollback of sql/201. The screen row is only switched off (grants to it then show nothing).
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetBillStatusReport;
GO
UPDATE dbo.screens SET is_active = 'N' WHERE comp = 'BillStatusReportPage';
GO
