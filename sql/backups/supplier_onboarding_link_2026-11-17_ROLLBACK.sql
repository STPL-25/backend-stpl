-- ============================================================================
-- ROLLBACK of sql/164_supplier_onboarding_link.sql  (generated 2026-11-17 from the live Non_trade_Dev bodies before the migration)
--   1. restores the five changed procedures
--   2. drops the new procedures and the function
--   3. drops the two new tables ONLY WHEN EMPTY (a link that was already used owns kyc_cmp_info rows - see the note below)
--   4. hides the screen (soft delete)
-- kyc_cmp_info rows written for KYCs made through a link are NOT removed here: removing them would make those KYCs visible to every
-- company again. Delete them by hand only if that is really what you want:
--   UPDATE dbo.kyc_cmp_info SET is_active = 'N' WHERE created_by LIKE 'LINK-%';
-- ============================================================================
-- original sp_InsertKYCData
-- ============================================================
-- 129_kyc_insert_workflow_no_hardcode.sql
-- sp_InsertKYCData no longer hard-codes the workflow type id (Dev fell back to 5, Non_Trade was pinned
-- to 16). KYC is organisation-independent, so the workflow is looked up from the configured KYC workflow
-- (fn_scopeless_workflow_types) and the insert fails loudly if none is configured.
-- Apply to Non_Trade deliberately: resolves to the lowest-id active KYC type (16 today).
-- ============================================================
-- sp_InsertKYCData: KYC routed through the mapping
CREATE OR ALTER PROCEDURE [dbo].[sp_InsertKYCData]
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE
            @kyc_basic_info_sno INT,
            @company_name       NVARCHAR(255),
            @contact_name       NVARCHAR(100),
            @email              NVARCHAR(100),
            @mobile_number      VARCHAR(15),
            @business_type      NVARCHAR(50),
            @is_gst_avail       CHAR(1),
            @gst_no             VARCHAR(20),
            @is_msme_avail      CHAR(1),
            @msme_no            VARCHAR(20),
            @pan_no             VARCHAR(20),
            @created_by         VARCHAR(50),
            @addresses          NVARCHAR(MAX),
            @bankDetails        NVARCHAR(MAX),
            @contacts           NVARCHAR(MAX),
            @document           NVARCHAR(MAX),
            @approver_ecno      VARCHAR(20),
            @supplier_cat_code  VARCHAR(20),
            @legal_name         VARCHAR(100),
            @trade_name         VARCHAR(100),
            @txp_type           VARCHAR(10),
            @gst_status         VARCHAR(1),
            @gst_blk_status     VARCHAR(10),
            @date_of_reg        date,
            @workflow_types_id  INT,
            @pay_via_portal     CHAR(1),
            @portal_name        NVARCHAR(150),
            @portal_url         NVARCHAR(500),
            @pay_instructions   NVARCHAR(1000);
        -- Extract scalar values from JSON
        SELECT
            @company_name  = JSON_VALUE(@jsonInput, '$.company_name'),
            @contact_name  = JSON_VALUE(@jsonInput, '$.contact_name'),
            @email         = JSON_VALUE(@jsonInput, '$.email'),
            @mobile_number = JSON_VALUE(@jsonInput, '$.mobile_number'),
            @business_type = JSON_VALUE(@jsonInput, '$.business_type'),
            @is_gst_avail  = CASE WHEN JSON_VALUE(@jsonInput, '$.is_gst_avail')  = 'true' THEN 'Y' ELSE 'N' END,
            @gst_no        = JSON_VALUE(@jsonInput, '$.gst_no'),
            @is_msme_avail = CASE WHEN JSON_VALUE(@jsonInput, '$.is_msme_avail') = 'true' THEN 'Y' ELSE 'N' END,
            @msme_no       = JSON_VALUE(@jsonInput, '$.msme_no'),
            @pan_no        = JSON_VALUE(@jsonInput, '$.pan_no'),
            @created_by    = ISNULL(JSON_VALUE(@jsonInput, '$.created_by'), ''),
            @supplier_cat_code=JSON_VALUE(@jsonInput, '$.supplier_cat_code'),
            @legal_name=JSON_VALUE(@jsonInput, '$.legal_name'),
            @trade_name= JSON_VALUE(@jsonInput, '$.trade_name'),
            @txp_type=  JSON_VALUE(@jsonInput, '$.txp_type'),
            @gst_status  =  JSON_VALUE(@jsonInput, '$.gst_status'),
            @gst_blk_status=  JSON_VALUE(@jsonInput, '$.gst_blk_status'),
            @date_of_reg  =JSON_VALUE(@jsonInput, '$.date_of_reg');



        -- Supplier pays via its own website/portal instead of a bank account.
        SET @pay_via_portal = CASE WHEN JSON_VALUE(@jsonInput, '$.pay_via_portal') IN ('true','1','Y') THEN 'Y' ELSE 'N' END;
        SET @portal_name      = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.payment_portal_name'))), '');
        SET @portal_url       = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.payment_portal_url'))), '');
        SET @pay_instructions = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.payment_instructions'))), '');
        IF @pay_via_portal = 'Y' AND (@portal_name IS NULL OR @portal_url IS NULL)
            THROW 50021, 'Portal payment needs the portal name and portal URL.', 1;

        -- KYC is not tied to company/division/branch/department: one KYC workflow serves every organisation,
        -- so take the lowest-id active workflow type routed to KYC. No hard-coded id.
        SET @workflow_types_id = dbo.fn_scopeless_workflow_types(dbo.fn_resolve_approval_entity('KYC', 'SUPPLIER'));
        IF @workflow_types_id IS NULL
            THROW 50008, 'No active KYC approval workflow is configured.', 1;
      SELECT @approver_ecno = JSON_VALUE(s2.value, '$.approver_ecno')
        FROM vw_workflow_stages AS ws
        CROSS APPLY OPENJSON(ws.stages_json) AS s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) AS s2
        WHERE ws.workflow_types_id = @workflow_types_id
          AND s.[key]  = '0'
          AND s2.[key] = '0';

        --IF @approver_ecno IS NULL
        --    THROW 50007, 'No approver found for the first stage of the workflow.', 1;


        SET @addresses   = JSON_QUERY(@jsonInput, '$.addresses');
        SET @bankDetails = JSON_QUERY(@jsonInput, '$.bankDetails');
        SET @contacts    = JSON_QUERY(@jsonInput, '$.contacts');
        SET @document    = JSON_VALUE(@jsonInput, '$.document');

        -- 1. Insert into kyc_basic_info
        INSERT INTO kyc_basic_info (
            company_name, contact_person, email, mobile_number,
            business_type, is_gst_avail, gst_no, is_msme_avail,
            msme_no, pan_no, created_by, created_date, is_active, status ,workflow_types_id ,approver_ecno ,supplier_cat_code,
            legal_name,trade_name,txp_type, gst_status,gst_blk_status ,date_of_reg,
            pay_via_portal, payment_portal_name, payment_portal_url, payment_instructions
        )
        VALUES (
            @company_name, @contact_name, @email, @mobile_number,
            @business_type, @is_gst_avail, @gst_no, @is_msme_avail,
            @msme_no, @pan_no, @created_by, GETDATE(), 'Y', 'P' ,@workflow_types_id ,@approver_ecno ,@supplier_cat_code
            ,@legal_name,@trade_name,@txp_type,@gst_status,@gst_blk_status,@date_of_reg,
            @pay_via_portal, @portal_name, @portal_url, @pay_instructions
        );

        SET @kyc_basic_info_sno = SCOPE_IDENTITY();

        -- 2. Insert into kyc_address_info
        IF ISJSON(@addresses) = 1
        BEGIN
            INSERT INTO kyc_address_info (
                kyc_basic_info_sno, address_type, door_no, street, area, city,
                taluk, state, state_code, pincode, location_link, is_primary,
                created_date, is_active, status
            )
            SELECT
                @kyc_basic_info_sno,
                CASE WHEN JSON_VALUE(value, '$.isPrimary') = 'true' THEN 'PRIMARY' ELSE 'SECONDARY' END,
                JSON_VALUE(value, '$.door_no'),
                JSON_VALUE(value, '$.street'),
                JSON_VALUE(value, '$.area'),
                JSON_VALUE(value, '$.city'),
                JSON_VALUE(value, '$.taluk'),
                JSON_VALUE(value, '$.state'),
                TRY_CONVERT(INT, JSON_VALUE(value, '$.state_code')),
                JSON_VALUE(value, '$.pincode'),
                NULLIF(JSON_VALUE(value, '$.location_link'), ''),
                CASE WHEN JSON_VALUE(value, '$.isPrimary') = 'true' THEN 'Y' ELSE 'N' END,
                GETDATE(), 'Y', 'P'
            FROM OPENJSON(@addresses);
        END

        -- 3. Insert into kyc_bank_info (none when the supplier pays via its portal)
        IF @pay_via_portal = 'N' AND ISJSON(@bankDetails) = 1
        BEGIN
            INSERT INTO kyc_bank_info (
                kyc_basic_info_sno, ac_holder_name, ac_number, ac_type, ifsc,
                bank_name, bank_branch_name, bank_address, is_primary,
                created_date, is_active, status
            )
            SELECT
                @kyc_basic_info_sno,
                JSON_VALUE(value, '$.ac_holder_name'),
                JSON_VALUE(value, '$.ac_number'),
                JSON_VALUE(value, '$.ac_type'),
                JSON_VALUE(value, '$.ifsc'),
                JSON_VALUE(value, '$.bank_name'),
                JSON_VALUE(value, '$.bank_branch_name'),
                JSON_VALUE(value, '$.bank_address'),
                CASE WHEN JSON_VALUE(value, '$.isPrimary') = 'true' THEN 'Y' ELSE 'N' END,
                GETDATE(), 'Y', 'P'
            FROM OPENJSON(@bankDetails);
        END

        -- 4. Insert into kyc_contact_info
        IF ISJSON(@contacts) = 1
        BEGIN
            INSERT INTO kyc_contact_info (
                kyc_basic_info_sno, contact_type, contact_name, contact_position,
                contact_mobile, contact_email, created_date, is_active, status
            )
            SELECT
                @kyc_basic_info_sno,
                CASE WHEN JSON_VALUE(value, '$.isPrimary') = 'true' THEN 'PRIMARY' ELSE 'SECONDARY' END,
                JSON_VALUE(value, '$.ownername'),
                JSON_VALUE(value, '$.ownerposition'),
                JSON_VALUE(value, '$.ownermobile'),
                JSON_VALUE(value, '$.owneremail'),
                GETDATE(), 'Y', 'P'
            FROM OPENJSON(@contacts);
        END

        -- 5. Insert into kyc_document_info
        IF ISJSON(@document) = 1
        BEGIN
            INSERT INTO kyc_document_info (
                kyc_basic_info_sno, document_type, document_name,
                document_path, file_size, uploaded_date, is_active, status
            )
            SELECT
                @kyc_basic_info_sno,
                JSON_VALUE(value, '$.documentType'),
                JSON_VALUE(value, '$.filename'),
                JSON_VALUE(value, '$.url'),
                JSON_VALUE(value, '$.size'),
                GETDATE(), 'Y', 'P'
            FROM OPENJSON(@document);
        END

        COMMIT TRANSACTION;
                  SELECT
            @kyc_basic_info_sno AS kyc_basic_info_sno,
            'KYC Data Saved Successfully' AS message,
            'Success' AS Status;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        DECLARE @ErrorMessage  NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @ErrorSeverity INT            = ERROR_SEVERITY();
        DECLARE @ErrorState    INT            = ERROR_STATE();

        SELECT @ErrorMessage AS errorMessage, 'Error' AS Status;
        RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
    END CATCH
END;
GO

-- original sp_get_kyc_info
CREATE OR ALTER PROCEDURE [dbo].[sp_get_kyc_info]
AS
BEGIN
    SELECT 
       
        bf.*, -- your basic info columns
        
        -- Aggregate addresses into JSON array
        ISNULL((SELECT address_type,door_no,street,area,city,taluk,state,pincode,location_link FROM kyc_address_info af 
         WHERE af.kyc_basic_info_sno = bf.kyc_basic_info_sno 
         FOR JSON PATH), '[]') AS kyc_address,
        
        -- Aggregate bank info into JSON array
        ISNULL((SELECT ac_holder_name,ac_number,ac_type,ifsc,bank_name,bank_branch_name,bank_address,is_primary FROM kyc_bank_info kbi 
         WHERE kbi.kyc_basic_info_sno = bf.kyc_basic_info_sno 
         FOR JSON PATH), '[]') AS kyc_bank_info,
        
        -- Aggregate contacts into JSON array
        ISNULL((SELECT contact_type,contact_name,contact_position,contact_mobile,contact_email,created_date,is_active FROM kyc_contact_info ci 
         WHERE ci.kyc_basic_info_sno = bf.kyc_basic_info_sno 
         FOR JSON PATH), '[]') AS kyc_contact_details,
        
        -- Aggregate documents into JSON array
        ISNULL((SELECT document_type,document_name,document_path,uploaded_date,is_active FROM kyc_document_info di 
         WHERE di.kyc_basic_info_sno = bf.kyc_basic_info_sno 
         FOR JSON PATH), '[]') AS kyc_uploaded_doc
         
    FROM kyc_basic_info bf
END
GO

-- original sp_nt_GetSupplierStatusList
-- ============================================================
-- Supplier Status — every supplier with where its approval stands.
-- Database : Non_trade_Dev (re-runnable; same objects can be created in Non_Trade)
--
-- Request (2026-09-24): a page for the EXISTING suppliers showing whether each
-- is approved or still awaiting approval (and, for a pending one, who it is
-- waiting on and what the rest of the chain is).
--
-- Why new procedures rather than sp_get_kyc_info / sp_get_kyc_approval:
--   * sp_get_kyc_info returns every kyc_basic_info row but with all the JSON
--     address/bank/contact/document blobs — far more than a status list needs —
--     and no approver names, no stage position, no service-vendor requests.
--   * sp_get_kyc_approval is "pending for ONE approver".
--   Neither is touched; both keep serving the KYC Data View / KYC Approval
--   screens exactly as before.
--
-- Two places hold a supplier's approval:
--   source 'KYC'         kyc_basic_info + kyc_history (regular supplier KYC; also the
--                        row a Service Vendor KYC is provisioned into on approval,
--                        vendor_category = 'SERVICE')
--   source 'SERVICE_KYC' service_vendor_kyc + service_vendor_kyc_history — ONLY the
--                        requests not yet provisioned into kyc_basic_info (pending /
--                        rejected ones), so an approved service vendor is listed once.
--
-- What is NOT available and therefore not shown: approval COMMENTS for regular
-- KYC. sp_approve_kyc_datas receives `comments` from the API but never stores
-- them (kyc_history has no comment column). Service Vendor KYC does store them
-- (service_vendor_kyc_history.comment) and they are returned.
--
-- Names resolve staff first, then non-staff (nt_nonstaff_login.full_name), via one
-- small #people table filled per call — the same approach as sql/96.
-- ============================================================

-- ── 1. sp_nt_GetSupplierStatusList ──────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSupplierStatusList
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #s (
        source              VARCHAR(12)   COLLATE DATABASE_DEFAULT NOT NULL,
        record_id           INT           NOT NULL,
        company_name        NVARCHAR(300) NULL,
        supp_code           VARCHAR(50)   NULL,
        status              CHAR(1)       NULL,
        category            VARCHAR(20)   NOT NULL,
        contact_person      NVARCHAR(200) NULL,
        email               NVARCHAR(200) NULL,
        mobile_number       VARCHAR(50)   NULL,
        gst_no              VARCHAR(50)   NULL,
        pan_no              VARCHAR(50)   NULL,
        business_type_name  NVARCHAR(200) NULL,
        created_by          VARCHAR(50)   COLLATE DATABASE_DEFAULT NULL,
        created_date        DATETIME      NULL,
        current_approver_id VARCHAR(50)   COLLATE DATABASE_DEFAULT NULL,
        stage_no            INT           NULL,
        total_stages        INT           NULL,
        last_action_by      VARCHAR(50)   COLLATE DATABASE_DEFAULT NULL,
        last_action_date    DATETIME      NULL
    );

    -- ── A. regular KYC (and provisioned service vendors) ─────────────────────
    INSERT INTO #s
    SELECT
        'KYC',
        k.kyc_basic_info_sno,
        COALESCE(NULLIF(LTRIM(RTRIM(k.company_name)), ''), NULLIF(LTRIM(RTRIM(k.legal_name)), ''), NULLIF(LTRIM(RTRIM(k.trade_name)), '')),
        k.supp_code,
        k.status,
        CASE WHEN k.vendor_category = 'SERVICE' THEN 'Service Vendor' ELSE 'Supplier' END,
        k.contact_person,
        k.email,
        k.mobile_number,
        k.gst_no,
        k.pan_no,
        COALESCE(bt.business_types_name, NULLIF(LTRIM(RTRIM(k.business_type)), '')),
        k.created_by,
        k.created_date,
        CASE WHEN k.status = 'P' THEN k.approver_ecno END,
        CASE WHEN k.status = 'P' THEN (
            SELECT TOP 1 CAST(st.[key] AS INT) + 1
            FROM dbo.workflow_stage ws
            CROSS APPLY OPENJSON(ws.stage_order_json) AS st
            WHERE ws.workflow_types_id = k.workflow_types_id AND ws.is_active = 'Y'
              AND JSON_VALUE(st.value, '$.approver_ecno') = k.approver_ecno
        ) END,
        (
            SELECT COUNT(*)
            FROM dbo.workflow_stage ws
            CROSS APPLY OPENJSON(ws.stage_order_json) AS st
            WHERE ws.workflow_types_id = k.workflow_types_id AND ws.is_active = 'Y'
        ),
        COALESCE(h.status_by, k.modified_by),
        COALESCE(CAST(h.status_date AS DATETIME), k.modified_date)
    FROM dbo.kyc_basic_info k
    LEFT JOIN dbo.business_types bt ON bt.business_types_id = TRY_CONVERT(INT, k.business_type)
    OUTER APPLY (
        SELECT TOP 1 status_by, status_date
        FROM dbo.kyc_history
        WHERE kyc_basic_info_sno = k.kyc_basic_info_sno
        ORDER BY kyc_history_sno DESC
    ) h;

    -- ── names ────────────────────────────────────────────────────────────────
    CREATE TABLE #codes (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY);
    INSERT INTO #codes (code)
    SELECT DISTINCT LTRIM(RTRIM(c)) FROM (
        SELECT created_by AS c FROM #s
        UNION SELECT current_approver_id FROM #s
        UNION SELECT last_action_by FROM #s
    ) x
    WHERE c IS NOT NULL AND LTRIM(RTRIM(c)) <> '';

    CREATE TABLE #people (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY, name NVARCHAR(200) COLLATE DATABASE_DEFAULT NULL);
    INSERT INTO #people (code, name)
    SELECT c.code, MAX(COALESCE(NULLIF(LTRIM(RTRIM(e.ename)), ''), ns.full_name))
    FROM #codes c
    LEFT JOIN dbo.vw_verified_employees e ON e.ecno = c.code
    LEFT JOIN dbo.nt_nonstaff_login ns   ON ns.login_id = c.code
    GROUP BY c.code;

    SELECT
        s.source, s.record_id, s.company_name, s.supp_code, s.status, s.category,
        s.contact_person, s.email, s.mobile_number, s.gst_no, s.pan_no, s.business_type_name,
        s.created_by, pc.name AS created_by_name, s.created_date,
        s.current_approver_id, pa.name AS current_approver_name, s.stage_no, s.total_stages,
        s.last_action_by, pl.name AS last_action_by_name, s.last_action_date
    FROM #s s
    LEFT JOIN #people pc ON pc.code = s.created_by
    LEFT JOIN #people pa ON pa.code = s.current_approver_id
    LEFT JOIN #people pl ON pl.code = s.last_action_by
    ORDER BY
        CASE s.status WHEN 'P' THEN 0 WHEN 'A' THEN 1 ELSE 2 END,   -- pending first
        s.created_date DESC, s.record_id DESC;

    DROP TABLE #people;
    DROP TABLE #codes;
    DROP TABLE #s;
END;
GO

-- original sp_nt_GetApprovedVendors


CREATE OR ALTER PROCEDURE sp_nt_GetApprovedVendors
AS
BEGIN TRY

select * from vw_get_kyc 



END TRY


BEGIN CATCH


END CATCH
GO

-- original sp_nt_GetApprovedVendorsForServicePicker
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedVendorsForServicePicker
AS
BEGIN
    SET NOCOUNT ON;
    SELECT kyc_basic_info_sno, company_name, supp_code, email, mobile_number
    FROM dbo.kyc_basic_info
    WHERE status = 'A' AND is_active = 'Y'
    ORDER BY company_name;
END;
GO

DROP PROCEDURE IF EXISTS dbo.sp_nt_KycVisibleCheck;
DROP PROCEDURE IF EXISTS dbo.sp_nt_SupplierOnboardingLinkCreate;
DROP PROCEDURE IF EXISTS dbo.sp_nt_SupplierOnboardingLinkOpen;
DROP PROCEDURE IF EXISTS dbo.sp_nt_SupplierOnboardingLinkMarkSent;
DROP PROCEDURE IF EXISTS dbo.sp_nt_SupplierOnboardingLinkRenew;
DROP PROCEDURE IF EXISTS dbo.sp_nt_SupplierOnboardingLinkRevoke;
DROP PROCEDURE IF EXISTS dbo.sp_nt_SupplierOnboardingLinkList;
GO
DROP FUNCTION IF EXISTS dbo.fn_nt_KycVisible;
GO
IF OBJECT_ID('dbo.supplier_onboarding_link', 'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.supplier_onboarding_link)
BEGIN
    DROP TABLE IF EXISTS dbo.supplier_onboarding_link_company;
    DROP TABLE dbo.supplier_onboarding_link;
END
ELSE IF OBJECT_ID('dbo.supplier_onboarding_link', 'U') IS NOT NULL
    PRINT 'supplier_onboarding_link still holds rows - the two tables were kept.';
GO
UPDATE dbo.screens SET is_active = 'N' WHERE comp = 'SupplierOnboardingLinkPage';
GO
