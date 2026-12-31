-- A supplier's accounting ledger is created when their KYC is finally approved.
--
-- One ledger (acct_account_head row, LIABILITY, not a group) per approved KYC, under the "Sundry Creditors" group. The link is
-- acct_account_head.kyc_basic_info_sno, so it survives a later rename of the ledger or of the supplier.
-- Called by the API after sp_approve_kyc_datas returns the final approval (Kyc.service.js), not from inside that procedure: a
-- ledger failure must not undo an approval. The procedure is idempotent, so it can be run again for any approved KYC.
-- LIABILITY heads are not offered by the Product form's Account Head picker (sp_nt_GetAccountLedgerOptions: ASSET / EXPENSE).
--
-- Re-runnable. Rollback: sql/backups/203_supplier_ledger_on_kyc_approval_ROLLBACK.sql
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.acct_account_head', 'kyc_basic_info_sno') IS NULL
    ALTER TABLE dbo.acct_account_head ADD kyc_basic_info_sno INT NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_acct_account_head_kyc' AND object_id = OBJECT_ID('dbo.acct_account_head'))
    CREATE UNIQUE INDEX UX_acct_account_head_kyc ON dbo.acct_account_head (kyc_basic_info_sno) WHERE kyc_basic_info_sno IS NOT NULL;
GO

-- the group the supplier ledgers sit under (reused when one of that name already exists)
IF NOT EXISTS (SELECT 1 FROM dbo.acct_account_head WHERE head_name = N'Sundry Creditors' AND is_group = 'Y' AND is_active = 'Y')
    INSERT INTO dbo.acct_account_head (head_code, head_name, head_type, is_group, parent_head_sno, head_path, source, created_by)
    SELECT 'SUNDRYCR', N'Sundry Creditors', 'LIABILITY', 'Y', p.head_sno,
           ISNULL(p.head_path + N' > ', N'') + N'Sundry Creditors', 'KYC', 'sql/203'
    FROM (SELECT 1 AS one) x
    LEFT JOIN dbo.acct_account_head p ON p.head_code = 'TB0009' AND p.is_active = 'Y';   -- III. Current Liabilities
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateSupplierLedger
    @kyc_basic_info_sno INT,
    @created_by         VARCHAR(30) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @status VARCHAR(5), @name NVARCHAR(400), @code VARCHAR(50);
    SELECT @status = status, @name = LTRIM(RTRIM(company_name)), @code = supp_code
    FROM dbo.kyc_basic_info WHERE kyc_basic_info_sno = @kyc_basic_info_sno;

    IF @status IS NULL THROW 54001, N'KYC record not found.', 1;
    IF @status <> 'A' THROW 54002, N'A supplier ledger is created only for an approved KYC.', 1;
    IF ISNULL(@name, N'') = N'' THROW 54003, N'The KYC record has no company name.', 1;

    BEGIN TRANSACTION;

    DECLARE @head INT = (SELECT head_sno FROM dbo.acct_account_head WITH (UPDLOCK, HOLDLOCK) WHERE kyc_basic_info_sno = @kyc_basic_info_sno);
    DECLARE @created BIT = 0;

    IF @head IS NULL
    BEGIN
        DECLARE @parent INT, @ppath NVARCHAR(600);
        SELECT TOP 1 @parent = head_sno, @ppath = head_path FROM dbo.acct_account_head
        WHERE head_name = N'Sundry Creditors' AND is_group = 'Y' AND is_active = 'Y' ORDER BY head_sno;
        IF @parent IS NULL THROW 54004, N'The Sundry Creditors group is missing from the account heads.', 1;

        -- two suppliers may share a name: the supplier code (else the KYC number) tells their ledgers apart
        DECLARE @ledger NVARCHAR(120) = LEFT(@name, 120);
        IF EXISTS (SELECT 1 FROM dbo.acct_account_head WHERE is_active = 'Y' AND parent_head_sno = @parent AND head_name = @ledger)
        BEGIN
            DECLARE @suffix NVARCHAR(70) = N' (' + ISNULL(NULLIF(@code, ''), 'KYC ' + CAST(@kyc_basic_info_sno AS VARCHAR(12))) + N')';
            SET @ledger = LEFT(@name, 120 - LEN(@suffix) - 1) + @suffix;
            IF EXISTS (SELECT 1 FROM dbo.acct_account_head WHERE is_active = 'Y' AND parent_head_sno = @parent AND head_name = @ledger)
            BEGIN
                SET @suffix = N' (KYC ' + CAST(@kyc_basic_info_sno AS NVARCHAR(12)) + N')';
                SET @ledger = LEFT(@name, 120 - LEN(@suffix) - 1) + @suffix;
            END
        END

        INSERT INTO dbo.acct_account_head (head_code, head_name, head_type, is_group, parent_head_sno, head_path, source, created_by, kyc_basic_info_sno)
        VALUES ('SL' + RIGHT('000000' + CAST(@kyc_basic_info_sno AS VARCHAR(12)), 6), @ledger, 'LIABILITY', 'N', @parent,
                LEFT(@ppath + N' > ' + @ledger, 600), 'KYC', @created_by, @kyc_basic_info_sno);

        SET @head = SCOPE_IDENTITY();
        SET @created = 1;
    END

    COMMIT TRANSACTION;

    SELECT head_sno, head_code, head_name, head_path, @created AS created
    FROM dbo.acct_account_head WHERE head_sno = @head;
END
GO
