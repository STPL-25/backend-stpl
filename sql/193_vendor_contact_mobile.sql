-- ============================================================
-- Supplier contact now also returns the mobile number (NOT YET APPLIED - needs the OK to run on Dev / prod).
--
-- sp_nt_GetKycSupplierContact is read by PurchaseTeam.getVendorContact (the PO e-mail) and Kyc.getSupplierContact. The PO is now
-- also sent on WhatsApp, which needs kyc_basic_info.mobile_number. Additive: the existing columns are unchanged, so every
-- current caller keeps working; until this runs the PO is simply not WhatsApped (the e-mail is unaffected).
-- Re-runnable.
-- ============================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetKycSupplierContact
    @kyc_basic_info_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT company_name, email, supp_code, mobile_number
    FROM dbo.kyc_basic_info
    WHERE kyc_basic_info_sno = @kyc_basic_info_sno;
END
GO
