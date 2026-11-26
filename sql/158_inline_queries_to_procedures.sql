-- ============================================================================
-- 158_inline_queries_to_procedures.sql   (Non_trade_Dev ONLY, re-runnable, NOT APPLIED until the user OKs it)
--
-- Request 2026-11-10: "see all node js code, if a direct query is present convert it into a procedure and implement it in
-- Non_trade_Dev, because everything is carried out through procedures".
--
-- backend-stpl still ran 14 plain SELECT / INSERT / UPDATE statements through request.query(). Each becomes a procedure here and the
-- Node code now calls request.execute(). Behaviour is unchanged: same rows, same columns, same filters, same order. Read-only except
-- sp_nt_InsertKycOrgMapping and sp_nt_SavePoPdfUrl, which run exactly the INSERT / UPDATE the code ran before.
--
--   Common/Services/CommonMasterServices.js (the /api/common_basic_details screen pickers)
--     sp_nt_GetBasicDetailsEmployee      vw_verified_employees, optional ecno
--     sp_nt_GetCompanyBasicDetails       vw_company_basic_details, optional id / name / type filters + row limit
--     sp_nt_GetCompaniesList / sp_nt_GetDivisionsByCompany / sp_nt_GetBranchesByCompanyDivision / sp_nt_GetDepartmentsByHierarchy
--                                        the cascading pickers (nothing calls them today, converted so no inline SQL is left)
--   Kyc/repository/Kyc.repository.js
--     sp_nt_GetKycSupplierContact        name / e-mail / supplier code of a KYC (also used by PurchaseTeam for the PO mail)
--     sp_nt_ValidateKycOrgMapping        returns a row only when com/div/brn/dept really form a chain in the masters
--     sp_nt_InsertKycOrgMapping          one kyc_cmp_info row, returns kyc_cmp_sno
--     sp_nt_GetKycOrgMappings            the mappings of a KYC with their names
--   PR/repository/PR.repository.js
--     sp_nt_GetPrWorkflowDepartments     org scopes that have a PR workflow for a variant (NORMAL / VENDOR_DRIVEN)
--   PurchaseTeam/repository/PurchaseTeam.repository.js
--     sp_nt_GetQuotationSelectionState   status, current approver and stage JSON of a quotation
--     sp_nt_GetPoTermsConditions         terms_conditions stored on a PO
--     sp_nt_SavePoPdfUrl                 po_request_info.po_pdf_url
--     sp_nt_GetVendorPrimaryBank         primary bank account of a supplier (PO PDF payment block)
--   ServiceAgreement/repository/ServiceAgreement.repository.js
--     sp_nt_GetPoVendorSno               vendor_sno of a PO
--
-- Rollback: DROP PROCEDURE for each name above (see sql/backups/inline_queries_to_procedures_2026-11-10/ROLLBACK_backend.sql);
--           the previous Node code is the only thing that needs the old inline statements.
-- Apply: cd backend-stpl && node sql/run_sql.mjs sql/158_inline_queries_to_procedures.sql
-- ============================================================================

-- ── Common pickers ──────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBasicDetailsEmployee
    @ecno NVARCHAR(106) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ename, ecno
    FROM dbo.vw_verified_employees
    WHERE @ecno IS NULL OR ecno = @ecno;
END
GO

-- Every filter is optional. Names are matched as "contains" (the code used LIKE '%value%'). @limit <= 0 / NULL = no limit.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetCompanyBasicDetails
    @com_sno   INT = NULL,
    @div_sno   INT = NULL,
    @brn_sno   INT = NULL,
    @dept_sno  INT = NULL,
    @com_name  NVARCHAR(100) = NULL,
    @div_name  NVARCHAR(100) = NULL,
    @brn_name  NVARCHAR(100) = NULL,
    @dept_name NVARCHAR(100) = NULL,
    @div_type  NVARCHAR(100) = NULL,
    @limit     INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (CASE WHEN ISNULL(@limit, 0) > 0 THEN @limit ELSE 2147483647 END)
           com_sno, com_name, com_prefix, div_sno, div_name, div_prefix, div_type,
           brn_sno, brn_name, brn_prefix, dept_sno, dept_name, dept_code
    FROM dbo.vw_company_basic_details
    WHERE (@com_sno   IS NULL OR com_sno  = @com_sno)
      AND (@div_sno   IS NULL OR div_sno  = @div_sno)
      AND (@brn_sno   IS NULL OR brn_sno  = @brn_sno)
      AND (@dept_sno  IS NULL OR dept_sno = @dept_sno)
      AND (@com_name  IS NULL OR com_name  LIKE '%' + @com_name  + '%')
      AND (@div_name  IS NULL OR div_name  LIKE '%' + @div_name  + '%')
      AND (@brn_name  IS NULL OR brn_name  LIKE '%' + @brn_name  + '%')
      AND (@dept_name IS NULL OR dept_name LIKE '%' + @dept_name + '%')
      AND (@div_type  IS NULL OR div_type  LIKE '%' + @div_type  + '%')
    ORDER BY com_name, div_name, brn_name, dept_name;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetCompaniesList
    @searchTerm NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT com_sno, com_name, com_prefix
    FROM dbo.vw_company_basic_details
    WHERE @searchTerm IS NULL OR com_name LIKE '%' + @searchTerm + '%'
    ORDER BY com_name;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetDivisionsByCompany
    @com_sno    INT,
    @searchTerm NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT div_sno, div_name, div_prefix, div_type
    FROM dbo.vw_company_basic_details
    WHERE com_sno = @com_sno AND div_sno IS NOT NULL
      AND (@searchTerm IS NULL OR div_name LIKE '%' + @searchTerm + '%')
    ORDER BY div_name;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBranchesByCompanyDivision
    @com_sno    INT,
    @div_sno    INT,
    @searchTerm NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT brn_sno, brn_name, brn_prefix
    FROM dbo.vw_company_basic_details
    WHERE com_sno = @com_sno AND div_sno = @div_sno AND brn_sno IS NOT NULL
      AND (@searchTerm IS NULL OR brn_name LIKE '%' + @searchTerm + '%')
    ORDER BY brn_name;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetDepartmentsByHierarchy
    @com_sno    INT,
    @div_sno    INT,
    @brn_sno    INT,
    @searchTerm NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT dept_sno, dept_name, dept_code
    FROM dbo.vw_company_basic_details
    WHERE com_sno = @com_sno AND div_sno = @div_sno AND brn_sno = @brn_sno AND dept_sno IS NOT NULL
      AND (@searchTerm IS NULL OR dept_name LIKE '%' + @searchTerm + '%')
    ORDER BY dept_name;
END
GO

-- ── KYC ─────────────────────────────────────────────────────────────────────
-- Used by Kyc.repository.getSupplierContact and PurchaseTeam.repository.getVendorContact (vendor_sno IS the kyc_basic_info_sno).
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetKycSupplierContact
    @kyc_basic_info_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT company_name, email, supp_code
    FROM dbo.kyc_basic_info
    WHERE kyc_basic_info_sno = @kyc_basic_info_sno;
END
GO

-- One row back = the department really belongs to that branch / division / company (all active). No row = nonsensical combination.
CREATE OR ALTER PROCEDURE dbo.sp_nt_ValidateKycOrgMapping
    @com_sno  INT,
    @div_sno  INT,
    @brn_sno  INT,
    @dept_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT d.dept_sno
    FROM dbo.dept_master d
    JOIN dbo.branch_master   b ON b.brn_sno = d.brn_sno
    JOIN dbo.division_master v ON v.div_sno = b.div_sno
    WHERE d.dept_sno = @dept_sno
      AND d.brn_sno  = @brn_sno
      AND b.div_sno  = @div_sno
      AND v.com_sno  = @com_sno
      AND d.is_active = 'Y' AND b.is_active = 'Y' AND v.is_active = 'Y';
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_InsertKycOrgMapping
    @kyc_basic_info_sno INT,
    @com_sno            INT,
    @div_sno            INT,
    @brn_sno            INT,
    @dept_sno           INT,
    @is_primary         CHAR(1) = 'N',
    @created_by         NVARCHAR(100) = N''
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO dbo.kyc_cmp_info
        (kyc_basic_info_sno, com_sno, div_sno, brn_sno, dept_sno, is_primary, created_by, created_date, is_active)
    OUTPUT INSERTED.kyc_cmp_sno
    VALUES
        (@kyc_basic_info_sno, @com_sno, @div_sno, @brn_sno, @dept_sno, @is_primary, @created_by, GETDATE(), 'Y');
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetKycOrgMappings
    @kyc_basic_info_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT k.kyc_cmp_sno, k.com_sno, k.div_sno, k.brn_sno, k.dept_sno, k.is_primary,
           c.com_name, v.div_name, b.brn_name, d.dept_name
    FROM dbo.kyc_cmp_info k
    JOIN dbo.company_master  c ON c.com_sno = k.com_sno
    JOIN dbo.division_master v ON v.div_sno = k.div_sno
    JOIN dbo.branch_master   b ON b.brn_sno = k.brn_sno
    JOIN dbo.dept_master     d ON d.dept_sno = k.dept_sno
    WHERE k.kyc_basic_info_sno = @kyc_basic_info_sno AND k.is_active = 'Y'
    ORDER BY k.is_primary DESC, k.kyc_cmp_sno;
END
GO

-- ── PR ──────────────────────────────────────────────────────────────────────
-- Which organisation scopes (company / division / branch / department) have an approval workflow a requisition can be raised
-- against. Mirrors usp_InsertPurchaseRequest / usp_InsertVendorDrivenPurchaseRequest: an exact com/div/brn/dept row in
-- workflow_types, in a workflow whose entity_type is what fn_resolve_approval_entity gives for the variant. Read-only.
-- @variant: 'NORMAL' (regular requisition) or 'VENDOR_DRIVEN'.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPrWorkflowDepartments
    @variant VARCHAR(30) = 'NORMAL'
AS
BEGIN
    SET NOCOUNT ON;
    -- Without the routing function (sql/124 not applied) the procedures use these literals.
    DECLARE @entity VARCHAR(50) =
        CASE WHEN @variant = 'VENDOR_DRIVEN' THEN 'VendorDrivenPurchaseRequisition' ELSE 'PurchaseRequisition' END;
    IF OBJECT_ID('dbo.fn_resolve_approval_entity') IS NOT NULL
        EXEC sp_executesql
            N'SELECT @e = dbo.fn_resolve_approval_entity(''PurchaseRequisition'', @v)',
            N'@v VARCHAR(50), @e VARCHAR(50) OUTPUT',
            @v = @variant, @e = @entity OUTPUT;

    SELECT DISTINCT wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno
    FROM dbo.workflow_types wt
    INNER JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
    WHERE awm.entity_type = @entity
      AND awm.is_active = 'Y'
      AND wt.is_active = 'Y'
      AND wt.dept_sno IS NOT NULL;
END
GO

-- ── Purchase team / PO ──────────────────────────────────────────────────────
-- While a quotation is still in PO approval only the current approver may pick the winner; the stage JSON says whether that
-- stage is flagged can_select_quotation. Returns no row when the quotation does not exist / is inactive.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetQuotationSelectionState
    @sq_basic_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT sq.status, sq.approver_ecno,
           (SELECT TOP 1 ws.stage_order_json FROM dbo.workflow_stage ws
             WHERE ws.workflow_types_id = sq.workflow_types_id AND ws.is_active = 'Y') AS stage_order_json
    FROM dbo.supplier_quotation_info sq
    WHERE sq.sq_basic_sno = @sq_basic_sno AND sq.is_active = 1;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPoTermsConditions
    @po_basic_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT terms_conditions FROM dbo.po_request_info WHERE po_basic_sno = @po_basic_sno;
END
GO

-- Persists the FTP URL of the emailed PO PDF against its po_request_info row.
CREATE OR ALTER PROCEDURE dbo.sp_nt_SavePoPdfUrl
    @po_basic_sno INT,
    @url          NVARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.po_request_info SET po_pdf_url = @url WHERE po_basic_sno = @po_basic_sno;
END
GO

-- Primary bank account of a supplier (for the PO PDF's payment block); the primary one first, else the oldest.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetVendorPrimaryBank
    @vendor_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP 1 b.ac_holder_name, b.ac_number, b.ifsc, b.bank_name, b.bank_branch_name
    FROM dbo.kyc_bank_info b
    WHERE b.kyc_basic_info_sno = @vendor_sno AND ISNULL(b.is_active, 'Y') <> 'N'
    ORDER BY CASE WHEN b.is_primary = 'Y' THEN 0 ELSE 1 END, b.kyc_address_sno;
END
GO

-- ── Service agreement ───────────────────────────────────────────────────────
-- The PO's supplier (kyc_basic_info_sno); sp_nt_GetServicePoDispatchInfo does not return it and the supplier-portal bell is
-- addressed by it.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPoVendorSno
    @po_basic_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT vendor_sno FROM dbo.po_request_info WHERE po_basic_sno = @po_basic_sno;
END
GO
