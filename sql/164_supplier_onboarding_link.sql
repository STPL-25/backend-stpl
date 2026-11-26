-- ============================================================================
-- 164_supplier_onboarding_link.sql   (Non_trade_Dev)
--
-- Supplier onboarding links: a buyer picks the COMPANIES a supplier is being invited for and sends the supplier a private link
-- (e-mail now; SMS / others later - the channel is stored, only e-mail is sent today). The link carries the companies in an
-- encrypted token; /supplier_onboarding refuses to open without a valid one. A KYC made from a link is registered ONLY for the
-- link's companies (kyc_cmp_info) and is listed only to users whose company access (nt_user_permissions_json) covers one of them.
--
-- Request (2026-11-17): "pass which companies the KYC has been registered for in the URL as encrypted and save into DB; on the send-URL
-- page give a mail id or SMS and choose companies; no company restriction must not mean it is open to all - if it is saved for
-- Garsons it must show only for Garsons".
--
-- What this adds
--   tables   supplier_onboarding_link, supplier_onboarding_link_company
--   function fn_nt_KycVisible(@kyc, @HierarchyJson)  1 = visible. NULL hierarchy = internal caller (no filter). A KYC with NO
--            active kyc_cmp_info row is unrestricted (every KYC that exists today, and staff-keyed ones) and stays visible to all;
--            a KYC WITH rows is visible only when a hierarchy row matches one of its companies (div/brn/dept NULL on either
--            side = the whole company/division/branch, same matching rule as every other scoped list).
--   procs    sp_nt_SupplierOnboardingLink{Create,Open,MarkSent,Renew,Revoke,List}, sp_nt_KycVisibleCheck
--   changed  sp_InsertKYCData       writes the link's companies + spends the link inside the KYC transaction
--            sp_get_kyc_info, sp_nt_GetSupplierStatusList, sp_nt_GetApprovedVendors, sp_nt_GetApprovedVendorsForServicePicker
--                                   take @HierarchyJson (see fn_nt_KycVisible). sp_nt_GetApprovedVendors had an EMPTY CATCH that
--                                   turned any error into an empty vendor list - it now re-throws.
--   screen   Supplier Onboarding Link (KYC group). NOT granted to anyone: grant it on Role Approval.
--
-- NOT scoped on purpose: KYC Approval (sp_get_kyc_approval) stays "whatever is assigned to me" - hiding an item from its own
-- approver would stall the workflow. Transactional screens in grn-service (payments, GST, notes) are not touched.
--
-- Errors 58751-58770 are written for the person who sees them. Re-runnable. Rollback: sql/backups/supplier_onboarding_link_2026-11-17_ROLLBACK.sql
-- (the four list procs and sp_InsertKYCData are restored from that file's saved bodies).
-- ============================================================================

-- ── 1. tables ────────────────────────────────────────────────────────────────────────────────────────────────────────
IF OBJECT_ID('dbo.supplier_onboarding_link', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.supplier_onboarding_link (
        link_sno           INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_supplier_onboarding_link PRIMARY KEY,
        channel            VARCHAR(10)   NOT NULL CONSTRAINT DF_sol_channel DEFAULT 'EMAIL'
                             CONSTRAINT CK_sol_channel CHECK (channel IN ('EMAIL', 'SMS', 'WHATSAPP')),
        recipient          NVARCHAR(200) NOT NULL,          -- e-mail address (a mobile number once SMS / WhatsApp are set up)
        supplier_name      NVARCHAR(200) NULL,              -- who we are inviting, only for the greeting / the list
        note               NVARCHAR(500) NULL,
        status             CHAR(1)       NOT NULL CONSTRAINT DF_sol_status DEFAULT 'A'
                             CONSTRAINT CK_sol_status CHECK (status IN ('A', 'U', 'R')),   -- Active / Used / Revoked (expired = by date)
        expires_at         DATETIME      NOT NULL,
        sent_status        CHAR(1)       NULL CONSTRAINT CK_sol_sent CHECK (sent_status IN ('Y', 'N')),   -- last send: Y / N, NULL = never tried
        sent_note          NVARCHAR(300) NULL,
        sent_date          DATETIME      NULL,
        send_count         INT           NOT NULL CONSTRAINT DF_sol_sendcount DEFAULT 0,
        opened_date        DATETIME      NULL,              -- first time the supplier opened it
        open_count         INT           NOT NULL CONSTRAINT DF_sol_opencount DEFAULT 0,
        used_date          DATETIME      NULL,
        kyc_basic_info_sno INT           NULL,              -- the KYC made from it
        created_by         VARCHAR(50)   NOT NULL,
        created_date       DATETIME      NOT NULL CONSTRAINT DF_sol_created DEFAULT GETDATE(),
        revoked_by         VARCHAR(50)   NULL,
        revoked_date       DATETIME      NULL
    );
    CREATE INDEX IX_sol_created ON dbo.supplier_onboarding_link (created_date DESC);
END
GO

IF OBJECT_ID('dbo.supplier_onboarding_link_company', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.supplier_onboarding_link_company (
        link_company_sno INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_sol_company PRIMARY KEY,
        link_sno         INT NOT NULL CONSTRAINT FK_sol_company_link REFERENCES dbo.supplier_onboarding_link (link_sno),
        com_sno          INT NOT NULL,
        CONSTRAINT UQ_sol_company UNIQUE (link_sno, com_sno)
    );
END
GO

-- ── 2. who may see a KYC ─────────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_nt_KycVisible (@kyc_basic_info_sno INT, @HierarchyJson NVARCHAR(MAX))
RETURNS BIT
AS
BEGIN
    IF @HierarchyJson IS NULL RETURN 1;      -- internal caller, no filter (user-facing callers always send '[]' or real rows)

    -- no company rows = not company-restricted (every KYC made before sql/164, and any staff-keyed one)
    IF NOT EXISTS (SELECT 1 FROM dbo.kyc_cmp_info WHERE kyc_basic_info_sno = @kyc_basic_info_sno AND is_active = 'Y') RETURN 1;

    IF EXISTS (
        SELECT 1
        FROM dbo.kyc_cmp_info k
        JOIN OPENJSON(@HierarchyJson) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno') h
          ON h.com_sno = k.com_sno
         AND (k.div_sno  IS NULL OR h.div_sno  IS NULL OR h.div_sno  = k.div_sno)
         AND (k.brn_sno  IS NULL OR h.brn_sno  IS NULL OR h.brn_sno  = k.brn_sno)
         AND (k.dept_sno IS NULL OR h.dept_sno IS NULL OR h.dept_sno = k.dept_sno)
        WHERE k.kyc_basic_info_sno = @kyc_basic_info_sno AND k.is_active = 'Y'
    ) RETURN 1;

    RETURN 0;
END
GO

-- One supplier by id (the status timeline / full details / verification screens): 1 row, visible 0 / 1.
CREATE OR ALTER PROCEDURE dbo.sp_nt_KycVisibleCheck
    @kyc_basic_info_sno INT,
    @HierarchyJson      NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT CAST(dbo.fn_nt_KycVisible(@kyc_basic_info_sno, @HierarchyJson) AS BIT) AS visible;
END
GO

-- ── 3. the link ──────────────────────────────────────────────────────────────────────────────────────────────────────
-- @jsonInput: { recipient, channel?, supplier_name?, note?, companies:[com_sno,...], valid_days?, created_by, hierarchy? }
-- hierarchy (the caller's own scope): every chosen company must be inside it - nobody invites a supplier for a company they cannot see.
-- RS1: link row.  RS2: its companies.
CREATE OR ALTER PROCEDURE dbo.sp_nt_SupplierOnboardingLinkCreate
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @recipient  NVARCHAR(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.recipient'))), N'');
    DECLARE @channel    VARCHAR(10)   = UPPER(ISNULL(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.channel'))), ''), 'EMAIL'));
    DECLARE @supplier   NVARCHAR(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.supplier_name'))), N'');
    DECLARE @note       NVARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.note'))), N'');
    DECLARE @created_by VARCHAR(50)   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.created_by'))), '');
    DECLARE @days       INT           = ISNULL(TRY_CONVERT(INT, JSON_VALUE(@jsonInput, '$.valid_days')), 7);
    DECLARE @hierarchy  NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy');

    IF @channel NOT IN ('EMAIL', 'SMS', 'WHATSAPP') THROW 58751, 'The link can be sent by e-mail, SMS or WhatsApp only.', 1;
    IF @recipient IS NULL THROW 58752, 'Enter the supplier''s e-mail address.', 1;
    IF @created_by IS NULL THROW 58753, 'Who is sending the link is missing.', 1;
    IF @days < 1 SET @days = 1;
    IF @days > 30 SET @days = 30;

    DECLARE @companies TABLE (com_sno INT NOT NULL PRIMARY KEY);
    INSERT INTO @companies (com_sno)
    SELECT DISTINCT TRY_CONVERT(INT, [value]) FROM OPENJSON(@jsonInput, '$.companies') WHERE TRY_CONVERT(INT, [value]) IS NOT NULL;

    IF NOT EXISTS (SELECT 1 FROM @companies) THROW 58754, 'Choose at least one company for this supplier.', 1;

    IF EXISTS (
        SELECT 1 FROM @companies c
        WHERE NOT EXISTS (SELECT 1 FROM dbo.company_master m WHERE m.com_sno = c.com_sno AND ISNULL(m.is_active, 'Y') <> 'N')
    ) THROW 58755, 'One of the chosen companies does not exist or is not active.', 1;

    IF @hierarchy IS NOT NULL AND EXISTS (
        SELECT 1 FROM @companies c
        WHERE NOT EXISTS (SELECT 1 FROM OPENJSON(@hierarchy) WITH (com_sno INT '$.com_sno') h WHERE h.com_sno = c.com_sno)
    ) THROW 58756, 'You can invite a supplier only for the companies you have access to.', 1;

    BEGIN TRANSACTION;
    DECLARE @link_sno INT;
    INSERT INTO dbo.supplier_onboarding_link (channel, recipient, supplier_name, note, expires_at, created_by)
    VALUES (@channel, @recipient, @supplier, @note, DATEADD(DAY, @days, GETDATE()), @created_by);
    SET @link_sno = SCOPE_IDENTITY();

    INSERT INTO dbo.supplier_onboarding_link_company (link_sno, com_sno)
    SELECT @link_sno, com_sno FROM @companies ORDER BY com_sno;
    COMMIT TRANSACTION;

    SELECT link_sno, channel, recipient, supplier_name, expires_at, created_by FROM dbo.supplier_onboarding_link WHERE link_sno = @link_sno;
    SELECT lc.com_sno, c.com_name
    FROM dbo.supplier_onboarding_link_company lc
    JOIN dbo.company_master c ON c.com_sno = lc.com_sno
    WHERE lc.link_sno = @link_sno
    ORDER BY c.com_name;
END
GO

-- RS1: the link (no row = no such link).  RS2: its companies.   state: ACTIVE / USED / REVOKED / EXPIRED
-- @mark_opened = 1 records that the supplier opened the page (first time + a counter).
CREATE OR ALTER PROCEDURE dbo.sp_nt_SupplierOnboardingLinkOpen
    @link_sno    INT,
    @mark_opened BIT = 0
AS
BEGIN
    SET NOCOUNT ON;

    IF @mark_opened = 1
        UPDATE dbo.supplier_onboarding_link
           SET opened_date = ISNULL(opened_date, GETDATE()), open_count = open_count + 1
         WHERE link_sno = @link_sno AND status = 'A' AND expires_at > GETDATE();

    SELECT l.link_sno, l.channel, l.recipient, l.supplier_name, l.expires_at, l.created_by,
           CASE WHEN l.status = 'U' THEN 'USED'
                WHEN l.status = 'R' THEN 'REVOKED'
                WHEN l.expires_at <= GETDATE() THEN 'EXPIRED'
                ELSE 'ACTIVE' END AS state
    FROM dbo.supplier_onboarding_link l
    WHERE l.link_sno = @link_sno;

    SELECT lc.com_sno, c.com_name
    FROM dbo.supplier_onboarding_link_company lc
    JOIN dbo.company_master c ON c.com_sno = lc.com_sno
    WHERE lc.link_sno = @link_sno
    ORDER BY c.com_name;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_SupplierOnboardingLinkMarkSent
    @link_sno INT,
    @sent     BIT,
    @note     NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.supplier_onboarding_link
       SET sent_status = CASE WHEN @sent = 1 THEN 'Y' ELSE 'N' END,
           sent_note   = CASE WHEN @sent = 1 THEN NULL ELSE LEFT(@note, 300) END,
           sent_date   = CASE WHEN @sent = 1 THEN GETDATE() ELSE sent_date END,
           send_count  = send_count + CASE WHEN @sent = 1 THEN 1 ELSE 0 END
     WHERE link_sno = @link_sno;
END
GO

-- Send it again (a new token is made by the API): a link that is still unused gets a fresh expiry.
CREATE OR ALTER PROCEDURE dbo.sp_nt_SupplierOnboardingLinkRenew
    @link_sno   INT,
    @valid_days INT = 7
AS
BEGIN
    SET NOCOUNT ON;
    IF @valid_days < 1 SET @valid_days = 1;
    IF @valid_days > 30 SET @valid_days = 30;

    DECLARE @status CHAR(1) = (SELECT status FROM dbo.supplier_onboarding_link WHERE link_sno = @link_sno);
    IF @status IS NULL THROW 58760, 'That onboarding link does not exist.', 1;
    IF @status = 'U' THROW 58761, 'The supplier already used this link to register - it cannot be sent again.', 1;
    IF @status = 'R' THROW 58762, 'This link was cancelled - make a new one.', 1;

    UPDATE dbo.supplier_onboarding_link SET expires_at = DATEADD(DAY, @valid_days, GETDATE()) WHERE link_sno = @link_sno;
    EXEC dbo.sp_nt_SupplierOnboardingLinkOpen @link_sno = @link_sno, @mark_opened = 0;
    SELECT recipient, supplier_name, channel FROM dbo.supplier_onboarding_link WHERE link_sno = @link_sno;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_SupplierOnboardingLinkRevoke
    @link_sno   INT,
    @revoked_by VARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @status CHAR(1) = (SELECT status FROM dbo.supplier_onboarding_link WHERE link_sno = @link_sno);
    IF @status IS NULL THROW 58760, 'That onboarding link does not exist.', 1;
    IF @status = 'U' THROW 58761, 'The supplier already used this link to register.', 1;
    IF @status = 'R' THROW 58762, 'This link was already cancelled.', 1;

    UPDATE dbo.supplier_onboarding_link SET status = 'R', revoked_by = @revoked_by, revoked_date = GETDATE() WHERE link_sno = @link_sno;
    SELECT link_sno, 'REVOKED' AS state FROM dbo.supplier_onboarding_link WHERE link_sno = @link_sno;
END
GO

-- The Send Link screen's history: links I made, plus links for any company I may see.
-- @jsonInput: { ecno, hierarchy }.  hierarchy NULL = everything (internal).
CREATE OR ALTER PROCEDURE dbo.sp_nt_SupplierOnboardingLinkList
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ecno      VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.ecno');
    DECLARE @hierarchy NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy');

    SELECT TOP (300)
        l.link_sno, l.channel, l.recipient, l.supplier_name, l.note,
        CASE WHEN l.status = 'U' THEN 'USED' WHEN l.status = 'R' THEN 'REVOKED'
             WHEN l.expires_at <= GETDATE() THEN 'EXPIRED' ELSE 'ACTIVE' END AS state,
        l.expires_at, l.created_by, l.created_date,
        l.sent_status, l.sent_note, l.sent_date, l.send_count, l.opened_date, l.open_count,
        l.used_date, l.kyc_basic_info_sno, k.company_name AS kyc_company_name, k.status AS kyc_status,
        ISNULL((SELECT lc.com_sno, c.com_name
                FROM dbo.supplier_onboarding_link_company lc
                JOIN dbo.company_master c ON c.com_sno = lc.com_sno
                WHERE lc.link_sno = l.link_sno
                ORDER BY c.com_name
                FOR JSON PATH), '[]') AS companies
    FROM dbo.supplier_onboarding_link l
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = l.kyc_basic_info_sno
    WHERE @hierarchy IS NULL
       OR l.created_by = @ecno
       OR EXISTS (
            SELECT 1
            FROM dbo.supplier_onboarding_link_company lc
            JOIN OPENJSON(@hierarchy) WITH (com_sno INT '$.com_sno') h ON h.com_sno = lc.com_sno
            WHERE lc.link_sno = l.link_sno)
    ORDER BY l.link_sno DESC;
END
GO

-- ── 4. sp_InsertKYCData: writes the link's companies and spends the link (live Dev body + one block) ───────────────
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

        -- 1b. Registered through a supplier onboarding link (sql/164): the link's companies are the ONLY companies this KYC
        --     is registered for (kyc_cmp_info). Spending the link and writing the companies are in this transaction, so a KYC
        --     made from a link can never exist without its companies, and one link can never make two KYCs (a second,
        --     concurrent submit finds the link already spent and the whole insert rolls back).
        --     $.onboarding_link_sno is set by the server only after it opened the link; the API strips any value a client sends.
        DECLARE @onboarding_link_sno INT = TRY_CONVERT(INT, JSON_VALUE(@jsonInput, '$.onboarding_link_sno'));
        IF @onboarding_link_sno IS NOT NULL
        BEGIN
            UPDATE dbo.supplier_onboarding_link
               SET status = 'U', used_date = GETDATE(), kyc_basic_info_sno = @kyc_basic_info_sno
             WHERE link_sno = @onboarding_link_sno AND status = 'A' AND expires_at > GETDATE();
            IF @@ROWCOUNT = 0
                THROW 58757, 'This onboarding link has already been used, has expired or was cancelled. Ask our purchase team for a new one.', 1;

            INSERT INTO dbo.kyc_cmp_info (kyc_basic_info_sno, com_sno, div_sno, brn_sno, dept_sno, is_primary, created_by, created_date, is_active)
            SELECT @kyc_basic_info_sno, lc.com_sno, NULL, NULL, NULL,
                   CASE WHEN ROW_NUMBER() OVER (ORDER BY lc.link_company_sno) = 1 THEN 'Y' ELSE 'N' END,
                   CONCAT('LINK-', @onboarding_link_sno), GETDATE(), 'Y'
            FROM dbo.supplier_onboarding_link_company lc
            WHERE lc.link_sno = @onboarding_link_sno;
        END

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

-- ── 5. company-scoped supplier lists ─────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE [dbo].[sp_get_kyc_info]
    @HierarchyJson NVARCHAR(MAX) = NULL   -- NULL = no filter (internal callers); the API always sends the user's own scope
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
    WHERE dbo.fn_nt_KycVisible(bf.kyc_basic_info_sno, @HierarchyJson) = 1
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSupplierStatusList
    @HierarchyJson NVARCHAR(MAX) = NULL   -- NULL = no filter; the API always sends the user's own scope (sql/164)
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
    ) h
    WHERE dbo.fn_nt_KycVisible(k.kyc_basic_info_sno, @HierarchyJson) = 1;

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

-- Quotation vendor picker. Same rows as before (approved KYCs, vw_get_kyc) filtered by the caller's company scope.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedVendors
    @HierarchyJson NVARCHAR(MAX) = NULL   -- NULL = no filter; the API always sends the user's own scope
AS
BEGIN TRY
    SELECT v.*
    FROM dbo.vw_get_kyc v
    WHERE dbo.fn_nt_KycVisible(v.kyc_basic_info_sno, @HierarchyJson) = 1;
END TRY
BEGIN CATCH
    THROW;   -- was an empty CATCH: an error came back as an empty vendor list
END CATCH
GO

-- Masters > VendorMaster dropdown (approved, active suppliers). Masters send { hierarchy } in @jsonInput (sql/79 convention).
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedVendorsForServicePicker
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HierarchyJson NVARCHAR(MAX) = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
        SET @HierarchyJson = JSON_QUERY(@jsonInput, '$.hierarchy');

    SELECT kyc_basic_info_sno, company_name, supp_code, email, mobile_number
    FROM dbo.kyc_basic_info
    WHERE status = 'A' AND is_active = 'Y'
      AND dbo.fn_nt_KycVisible(kyc_basic_info_sno, @HierarchyJson) = 1
    ORDER BY company_name;
END
GO

-- ── 6. the staff screen ──────────────────────────────────────────────────────────────────────────────────────────────
-- KYC group (group_id 2), under Supplier Status. Granted to nobody here: give it to the people who invite suppliers on Role Approval.
IF NOT EXISTS (SELECT 1 FROM dbo.screens WHERE comp = 'SupplierOnboardingLinkPage')
    INSERT INTO dbo.screens (screen_name, screen_code, comp, comp_img, group_id, display_order, is_active)
    VALUES (N'Supplier Onboarding Link', 'SOLINK', 'SupplierOnboardingLinkPage', 'Send', 2, 5, 'Y');
GO
