-- ============================================================
-- Supplier KYC: how the supplier wants to RECEIVE purchase orders (NOT YET APPLIED - needs the OK to run on Dev / prod).
--
--   po_channel  EMAIL | WHATSAPP | SMS   (NULL = EMAIL, the old behaviour)
--   po_email    where the PO e-mail goes   (NULL = the KYC e-mail)
--   po_mobile   where the PO WhatsApp / SMS goes (NULL = the KYC mobile number)
--
-- Additive and re-runnable. sp_InsertKYCData is NOT touched (it is large and differs between Dev and Non_Trade): the service saves
-- these three values right after the insert with sp_nt_SaveKycPoDelivery. sp_nt_GetKycSupplierContact (sql/193) returns them too.
-- ============================================================
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF COL_LENGTH('dbo.kyc_basic_info', 'po_channel') IS NULL ALTER TABLE dbo.kyc_basic_info ADD po_channel VARCHAR(10) NULL;
IF COL_LENGTH('dbo.kyc_basic_info', 'po_email')   IS NULL ALTER TABLE dbo.kyc_basic_info ADD po_email   NVARCHAR(100) NULL;
IF COL_LENGTH('dbo.kyc_basic_info', 'po_mobile')  IS NULL ALTER TABLE dbo.kyc_basic_info ADD po_mobile  VARCHAR(15) NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_kyc_basic_info_po_channel')
    ALTER TABLE dbo.kyc_basic_info ADD CONSTRAINT CK_kyc_basic_info_po_channel CHECK (po_channel IS NULL OR po_channel IN ('EMAIL', 'WHATSAPP', 'SMS'));
GO

-- sp_nt_SaveKycPoDelivery { kyc_basic_info_sno, po_channel?, po_email?, po_mobile? }  ->  updated
CREATE OR ALTER PROCEDURE dbo.sp_nt_SaveKycPoDelivery
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @sno     INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno') AS INT),
            @channel VARCHAR(10)   = UPPER(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.po_channel'))), '')),
            @email   NVARCHAR(100) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.po_email'))), ''),
            @mobile  VARCHAR(15)   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.po_mobile'))), '');

    IF @sno IS NULL THROW 58801, 'kyc_basic_info_sno is required.', 1;
    IF @channel IS NOT NULL AND @channel NOT IN ('EMAIL', 'WHATSAPP', 'SMS') THROW 58802, 'Receive purchase orders by E-mail, WhatsApp or SMS.', 1;

    UPDATE dbo.kyc_basic_info SET po_channel = @channel, po_email = @email, po_mobile = @mobile WHERE kyc_basic_info_sno = @sno;
    SELECT @@ROWCOUNT AS updated;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetKycSupplierContact
    @kyc_basic_info_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT company_name, email, supp_code, mobile_number, po_channel, po_email, po_mobile
    FROM dbo.kyc_basic_info
    WHERE kyc_basic_info_sno = @kyc_basic_info_sno;
END
GO
