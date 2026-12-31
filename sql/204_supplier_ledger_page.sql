-- "Supplier Ledgers": its own sidebar page (outside Masters) listing the ledger made for each approved supplier (sql/203).
-- Read only. The procedure checks the screen's View permission itself and returns no rows without it.
-- The chart of accounts has no company split, so the list is not limited by org access.
-- Re-runnable. Rollback: sql/backups/204_supplier_ledger_page_ROLLBACK.sql
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSupplierLedgers
    @Ecno VARCHAR(50)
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
           k.contact_person, k.mobile_number, k.email
    FROM dbo.acct_account_head h
    JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = h.kyc_basic_info_sno
    LEFT JOIN dbo.acct_account_head p ON p.head_sno = h.parent_head_sno
    WHERE h.is_active = 'Y'
    ORDER BY h.head_name, h.head_sno;
END
GO

IF NOT EXISTS (SELECT 1 FROM dbo.screens WHERE comp = 'SupplierLedgerPage')
    INSERT INTO dbo.screens (screen_name, screen_code, comp, comp_img, group_id, display_order, is_active)
    VALUES (N'Supplier Ledgers', 'S204', 'SupplierLedgerPage', 'BookOpen', 11, 21, 'Y');
GO

DECLARE @screen_id INT, @json NVARCHAR(200);
SELECT @screen_id = screen_id FROM dbo.screens WHERE comp = 'SupplierLedgerPage';
SET @json = N'{"ecno":"KTM1148","screen_id":' + CAST(@screen_id AS VARCHAR(10)) + N',"permission_ids":[2]}';
EXEC dbo.sp_nt_GrantScreenToUser @jsonInput = @json;
GO
