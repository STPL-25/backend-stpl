-- ============================================================
-- 172_vendor_category_from_supplier_category.sql
-- Database : Non_trade_Dev AND Non_Trade (production). Written to be correct on both: the two databases are on
--            different procedure vintages (Non_Trade has no fn_nt_KycVisible / company-scoped vendor pickers yet), so the
--            two vendor-list procedures that differ are created through EXEC() in the variant that fits the database.
-- Re-runnable: every object is CREATE OR ALTER, the backfill only touches rows that differ.
--
-- What this does
-- --------------
-- The KYC form asks for a "Supplier Category" - Product / Service / Product & Service (supplier_category master, saved as
-- kyc_basic_info.supplier_cat_code). kyc_basic_info.vendor_category - the column every "which page does this supplier
-- belong on" rule reads - was never written from that answer: it was only ever set to 'SERVICE' by the old Service
-- Vendor KYC provisioning. So a supplier who registered as "Service" was still listed as a goods supplier and was
-- missing from the Service Agreement picker.
--
--   vendor_category   meaning                         Purchase pages   Services pages
--   PRODUCT  (or NULL) goods supplier                  shown            -
--   SERVICE            service supplier                -                shown
--   BOTH               product and service supplier    shown            shown
--
--   1. fn_nt_VendorCategoryFromSupplierCat : supplier category code -> PRODUCT / SERVICE / BOTH. Decided from the master row's
--      NAME (the codes differ between the databases: Dev Product=PS, Prod Product=P), so it also covers a category added
--      later ("Services - Transport" -> SERVICE). Legacy goods categories (Canteen Supplier, OTHERS, ...) -> PRODUCT.
--      The literal values PRODUCT / SERVICE / BOTH (what the old Service Vendor KYC form stored) are accepted too.
--   2. trg_kyc_basic_info_vendor_category  : keeps vendor_category in step whenever supplier_cat_code is written, from ANY
--      path (new KYC, KYC resubmit, service-vendor provisioning, a manual fix) - no per-procedure patching.
--   3. one-time backfill of the existing rows.
--   4. Pickers now follow the category:
--        Purchase page  : sp_nt_GetApprovedVendors (quotation / RFQ vendors) and the NEW sp_nt_GetApprovedProductVendorsForPicker
--                         (ProductVendorMaster: Vendor-Driven PR + Special Agreement) -> PRODUCT, BOTH and legacy NULL.
--        Services pages : sp_nt_GetApprovedServiceKycVendorsForPicker and the SQL-side guard sp_nt_SaveServiceAgreementSuppliers
--                         -> SERVICE and BOTH.
--      Untouched on purpose: VendorMaster (Payment, Vendor Bill - they pay every approved supplier) and sp_nt_GetAssetSuppliers
--      (already "everything except SERVICE", which is right for PRODUCT and BOTH).
-- Rollback: backups/172_ROLLBACK_<db>.sql (written by _apply_172.mjs at apply time: old procedure bodies + the old per-row values).
-- ============================================================

SET NOCOUNT ON;
GO

-- ── 1. category code -> vendor_category ────────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_nt_VendorCategoryFromSupplierCat (@supplier_cat_code VARCHAR(20))
RETURNS VARCHAR(20)
AS
BEGIN
    DECLARE @code VARCHAR(20) = NULLIF(LTRIM(RTRIM(@supplier_cat_code)), '');
    IF @code IS NULL RETURN NULL;

    -- the Service Vendor KYC form stored the type itself in supplier_cat_code
    IF @code IN ('PRODUCT', 'SERVICE', 'BOTH') RETURN UPPER(@code);

    DECLARE @name NVARCHAR(100) =
        (SELECT TOP 1 supp_cat_name
           FROM dbo.supplier_category
          WHERE supp_cat_code = @code
          ORDER BY CASE WHEN is_active = 'Y' THEN 0 ELSE 1 END, supp_cat_sno);

    IF @name IS NULL RETURN NULL;    -- unknown code: say nothing, leave vendor_category as it is

    RETURN CASE
        WHEN @name LIKE '%both%'                                   THEN 'BOTH'
        WHEN @name LIKE '%service%' AND @name LIKE '%product%'     THEN 'BOTH'
        WHEN @name LIKE '%service%'                                THEN 'SERVICE'
        ELSE 'PRODUCT'
    END;
END;
GO

-- ── 2. keep it in step on every write ──────────────────────────────────────────
-- AFTER INSERT/UPDATE. On UPDATE it only reacts when supplier_cat_code was part of the statement, so a direct fix to
-- vendor_category (or any other column) is never overridden. Rows without a category are left alone.
CREATE OR ALTER TRIGGER dbo.trg_kyc_basic_info_vendor_category
ON dbo.kyc_basic_info
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM deleted) AND NOT UPDATE(supplier_cat_code) RETURN;

    UPDATE k
       SET vendor_category = f.vc
      FROM dbo.kyc_basic_info k
      JOIN inserted i ON i.kyc_basic_info_sno = k.kyc_basic_info_sno
     CROSS APPLY (SELECT dbo.fn_nt_VendorCategoryFromSupplierCat(i.supplier_cat_code) AS vc) f
     WHERE f.vc IS NOT NULL
       AND ISNULL(k.vendor_category, '') COLLATE Latin1_General_BIN2 <> f.vc COLLATE Latin1_General_BIN2;
END;
GO

-- ── 3. backfill existing rows (any status - a pending KYC carries its category into approval) ────────────────
UPDATE k
   SET vendor_category = f.vc
  FROM dbo.kyc_basic_info k
 CROSS APPLY (SELECT dbo.fn_nt_VendorCategoryFromSupplierCat(k.supplier_cat_code) AS vc) f
 WHERE f.vc IS NOT NULL
   AND ISNULL(k.vendor_category, '') COLLATE Latin1_General_BIN2 <> f.vc COLLATE Latin1_General_BIN2;
PRINT CONCAT('vendor_category set on ', @@ROWCOUNT, ' kyc_basic_info row(s).');
GO

-- ── 4a. Purchase page: quotation / RFQ vendor list ─────────────────────────────
-- Company-scoped variant (Dev, sql/164): approved KYCs the caller may see, Product / Product & Service only.
-- Non_Trade (no fn_nt_KycVisible yet) keeps its unscoped signature, with the same category filter.
IF OBJECT_ID(N'dbo.fn_nt_KycVisible') IS NOT NULL
BEGIN
    EXEC (N'
-- Quotation vendor picker (Purchase page). Approved KYCs (vw_get_kyc) filtered by the caller''s company scope and by supplier
-- category: Product and Product & Service suppliers only (a Service-only supplier belongs to the Services pages). sql/172.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedVendors
    @HierarchyJson NVARCHAR(MAX) = NULL   -- NULL = no filter; the API always sends the user''s own scope
AS
BEGIN TRY
    SELECT v.*
    FROM dbo.vw_get_kyc v
    JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = v.kyc_basic_info_sno
    WHERE dbo.fn_nt_KycVisible(v.kyc_basic_info_sno, @HierarchyJson) = 1
      AND (k.vendor_category IS NULL OR k.vendor_category IN (''PRODUCT'', ''BOTH''));
END TRY
BEGIN CATCH
    THROW;
END CATCH');
END
ELSE
BEGIN
    EXEC (N'
-- Quotation vendor picker (Purchase page). Approved KYCs (vw_get_kyc), Product and Product & Service suppliers only (a
-- Service-only supplier belongs to the Services pages). sql/172. THROW in the CATCH: the old empty CATCH turned any error into
-- an empty vendor list (fixed the same way on Dev).
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedVendors
AS
BEGIN TRY
    SELECT v.*
    FROM dbo.vw_get_kyc v
    JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = v.kyc_basic_info_sno
    WHERE (k.vendor_category IS NULL OR k.vendor_category IN (''PRODUCT'', ''BOTH''));
END TRY
BEGIN CATCH
    THROW;
END CATCH');
END
GO

-- ── 4b. Purchase flows that name a supplier up front: Vendor-Driven PR, Special Agreement (Masters key ProductVendorMaster) ──
IF OBJECT_ID(N'dbo.fn_nt_KycVisible') IS NOT NULL
BEGIN
    EXEC (N'
-- Masters > ProductVendorMaster dropdown: approved, active Product / Product & Service suppliers. Masters send { hierarchy } in
-- @jsonInput, same as VendorMaster (sql/79, sql/164). sql/172.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedProductVendorsForPicker
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HierarchyJson NVARCHAR(MAX) = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
        SET @HierarchyJson = JSON_QUERY(@jsonInput, ''$.hierarchy'');

    SELECT kyc_basic_info_sno, company_name, supp_code, email, mobile_number
    FROM dbo.kyc_basic_info
    WHERE status = ''A'' AND is_active = ''Y''
      AND (vendor_category IS NULL OR vendor_category IN (''PRODUCT'', ''BOTH''))
      AND dbo.fn_nt_KycVisible(kyc_basic_info_sno, @HierarchyJson) = 1
    ORDER BY company_name;
END');
END
ELSE
BEGIN
    EXEC (N'
-- Masters > ProductVendorMaster dropdown: approved, active Product / Product & Service suppliers. Accepts (and ignores) the
-- { hierarchy } @jsonInput Masters sends, so the backend can call it like VendorMaster. sql/172.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedProductVendorsForPicker
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT kyc_basic_info_sno, company_name, supp_code, email, mobile_number
    FROM dbo.kyc_basic_info
    WHERE status = ''A'' AND is_active = ''Y''
      AND (vendor_category IS NULL OR vendor_category IN (''PRODUCT'', ''BOTH''))
    ORDER BY company_name;
END');
END
GO

-- ── 5a. Services pages: Service Agreement supplier picker ─────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedServiceKycVendorsForPicker
AS
BEGIN
    SET NOCOUNT ON;

    -- Service and Product & Service suppliers (sql/172; was vendor_category = 'SERVICE' only)
    SELECT kyc_basic_info_sno, company_name, supp_code, email, mobile_number
    FROM dbo.kyc_basic_info
    WHERE status = 'A' AND is_active = 'Y' AND vendor_category IN ('SERVICE', 'BOTH')
    ORDER BY company_name;
END;
GO

-- ── 5b. Services pages: the SQL-side chokepoint every Service Agreement create/update goes through ───────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_SaveServiceAgreementSuppliers
    @agreement_sno INT,
    @vendors_json NVARCHAR(MAX),
    @fallback_vendor_sno INT,
    @total_amount DECIMAL(18,2),
    @out_primary_vendor_sno INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @parsed TABLE (ord INT NOT NULL, vendor_sno INT NULL, share_amount DECIMAL(18,2) NULL);

    IF @vendors_json IS NOT NULL AND ISJSON(@vendors_json) = 1 AND LEFT(LTRIM(@vendors_json), 1) = '['
        INSERT INTO @parsed (ord, vendor_sno, share_amount)
        SELECT CAST(j.[key] AS INT) + 1,
               TRY_CAST(JSON_VALUE(j.[value], '$.vendor_sno') AS INT),
               TRY_CAST(JSON_VALUE(j.[value], '$.share_amount') AS DECIMAL(18,2))
        FROM OPENJSON(@vendors_json) AS j;

    IF NOT EXISTS (SELECT 1 FROM @parsed) AND @fallback_vendor_sno IS NOT NULL
        INSERT INTO @parsed (ord, vendor_sno, share_amount) VALUES (1, @fallback_vendor_sno, @total_amount);

    IF NOT EXISTS (SELECT 1 FROM @parsed)
        THROW 58150, 'At least one supplier is required.', 1;
    IF EXISTS (SELECT 1 FROM @parsed WHERE vendor_sno IS NULL OR share_amount IS NULL OR share_amount <= 0)
        THROW 58151, 'Every supplier needs a vendor and a share amount greater than zero.', 1;
    IF EXISTS (SELECT vendor_sno FROM @parsed GROUP BY vendor_sno HAVING COUNT(*) > 1)
        THROW 58152, 'The same supplier is listed more than once in the split.', 1;
    -- Service and Product & Service suppliers (sql/172; was vendor_category = 'SERVICE' only)
    IF EXISTS (
        SELECT 1 FROM @parsed p
        WHERE NOT EXISTS (
            SELECT 1 FROM dbo.kyc_basic_info k
            WHERE k.kyc_basic_info_sno = p.vendor_sno AND k.status = 'A' AND k.is_active = 'Y'
              AND k.vendor_category IN ('SERVICE', 'BOTH')
        )
    )
        THROW 58153, 'One or more suppliers are not approved Service or Product & Service suppliers.', 1;

    DECLARE @sum DECIMAL(18,2) = (SELECT SUM(share_amount) FROM @parsed);
    IF ABS(@sum - @total_amount) > 0.01
    BEGIN
        DECLARE @msg NVARCHAR(400) =
            N'Supplier shares total ' + CONVERT(NVARCHAR(30), @sum) +
            N' but the amount per cycle (rate x quantity) is ' + CONVERT(NVARCHAR(30), @total_amount) +
            N'. The shares must add up exactly.';
        THROW 58154, @msg, 1;
    END

    DELETE FROM dbo.service_agreement_vendor WHERE agreement_sno = @agreement_sno;

    INSERT INTO dbo.service_agreement_vendor (agreement_sno, vendor_sno, share_amount, share_pct, sort_order)
    SELECT @agreement_sno, vendor_sno, share_amount, ROUND(share_amount * 100.0 / @total_amount, 6), ord
    FROM @parsed
    ORDER BY ord;

    SELECT TOP 1 @out_primary_vendor_sno = vendor_sno FROM @parsed ORDER BY ord;
END;
GO
