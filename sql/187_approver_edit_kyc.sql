-- ============================================================
-- 187: Approver "Can Edit Data" - KYC approval                          (Stage 2, part 2)
-- Database: Non_trade_Dev. Re-runnable (CREATE OR ALTER). Needs sql/185 (approval_edit_history) and grn-service sql/92
-- (dbo.fn_nt_KycSnapshot) first.
-- Rollback: sql/backups/187_approver_edit_kyc_2026-12-07_ROLLBACK.sql
--
-- On the KYC Approval screen the approver whose stage has "Can Edit Data" = Yes may change every detail of the supplier KYC that
-- is waiting on them: company details, GST / MSME / PAN, how the supplier is paid (bank accounts or its own portal), addresses,
-- contacts and the documents. The approval CONTINUES at the same stage (status, approver and workflow are not touched, nothing is
-- sent back to the supplier); the change is stored in dbo.approval_edit_history (entity_type 'KYC', entity_ref = the KYC's
-- kyc_basic_info_sno).
--   1. fn_nt_KycEditGate           the one place that says "this caller may edit this KYC now" (the list uses it too)
--   2. sp_nt_ApproverEditKycOpen   what the edit form shows (the KYC as it is on file + the choices), refused when the gate says no
--   3. sp_nt_ApproverEditKyc       the edit (gate -> lock -> before -> apply -> after -> log)
--   4. sp_get_kyc_approval         can_edit on every KYC (same gate)
-- Gate = what sp_approve_kyc_datas would accept from this caller: status 'P', the KYC's approver_ecno is the caller, the caller is
-- a stage of the workflow's CURRENT definition (latest active workflow_stage row) and every stage of that workflow the caller holds
-- has can_edit_data = 'Y' (sp_approve_kyc_datas picks one of them without saying which, so the edit needs all of them to agree).
-- Locked: company / division / branch / department, supplier code, workflow, status, approver, who created it.
-- The rules are the same as the supplier's own correction form (sp_nt_KycResubmitSave): another live KYC may not hold the same GST
-- number (or PAN when not GST registered), at least one address and contact, a bank account unless paid through the portal, a PAN
-- card on file; what was fetched for an old GST number / PAN is cleared when that number changes.
-- Error codes 52320-52339.
-- ============================================================
CREATE OR ALTER FUNCTION dbo.fn_nt_KycEditGate (@kyc_basic_info_sno INT, @ecno VARCHAR(30))
RETURNS TABLE
AS
RETURN
(
    SELECT TOP 1
           CAST(j.[key] AS INT)                          AS stage_seq,
           JSON_VALUE(j.[value], '$.stage')              AS stage_name,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM OPENJSON(ws.stages) j2
                                  WHERE JSON_VALUE(j2.[value], '$.approver_ecno') = @ecno
                                    AND ISNULL(JSON_VALUE(j2.[value], '$.can_edit_data'), 'N') <> 'Y')
                     THEN 0 ELSE 1 END AS BIT)           AS can_edit
    FROM dbo.kyc_basic_info k
    CROSS APPLY (SELECT TOP 1 CASE WHEN ISJSON(w.stage_order_json) = 1 THEN w.stage_order_json ELSE N'[]' END AS stages
                 FROM dbo.workflow_stage w
                 WHERE w.workflow_types_id = k.workflow_types_id AND w.is_active = 'Y'
                 ORDER BY w.stage_id DESC) ws
    CROSS APPLY OPENJSON(ws.stages) j
    WHERE k.kyc_basic_info_sno = @kyc_basic_info_sno AND ISNULL(k.is_active, 'Y') <> 'N' AND k.status = 'P'
      AND @ecno IS NOT NULL AND k.approver_ecno = @ecno
      AND JSON_VALUE(j.[value], '$.approver_ecno') = @ecno
    ORDER BY CAST(j.[key] AS INT)
);
GO

-- ------------------------------------------------------------
-- sp_nt_ApproverEditKycOpen: what the edit form shows.
--   RS1 gate + company details, RS2 addresses, RS3 bank accounts, RS4 contacts, RS5 documents on file (names only),
--   RS6 business types, RS7 bank account types, RS8 supplier categories (choices for the form).
-- ------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproverEditKycOpen
    @kyc_basic_info_sno INT,
    @ecno               VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @status CHAR(1), @appr VARCHAR(20), @found INT, @stage_seq INT, @stage_name NVARCHAR(200), @can_edit BIT;
    SELECT @found = kyc_basic_info_sno, @status = status, @appr = approver_ecno
    FROM dbo.kyc_basic_info
    WHERE kyc_basic_info_sno = @kyc_basic_info_sno AND ISNULL(is_active, 'Y') <> 'N';

    IF @found IS NULL
        THROW 52321, N'KYC not found.', 1;
    IF ISNULL(@status, '') <> 'P' OR @appr IS NULL OR @ecno IS NULL OR @appr <> @ecno
        THROW 52322, N'This KYC is not waiting for your approval, so it cannot be edited by you.', 1;
    SELECT @stage_seq = g.stage_seq, @stage_name = g.stage_name, @can_edit = g.can_edit
    FROM dbo.fn_nt_KycEditGate(@kyc_basic_info_sno, @ecno) g;
    IF ISNULL(@can_edit, 0) <> 1
        THROW 52323, N'Your approval stage is not allowed to edit the data (Can Edit Data is off for this stage).', 1;

    SELECT k.kyc_basic_info_sno, @stage_seq AS stage_seq, @stage_name AS stage_name,
           NULLIF(LTRIM(RTRIM(k.company_name)), '') AS company_name, NULLIF(LTRIM(RTRIM(k.legal_name)), '') AS legal_name,
           NULLIF(LTRIM(RTRIM(k.trade_name)), '') AS trade_name, NULLIF(LTRIM(RTRIM(k.contact_person)), '') AS contact_person,
           NULLIF(LTRIM(RTRIM(k.email)), '') AS email, NULLIF(LTRIM(RTRIM(k.mobile_number)), '') AS mobile_number,
           NULLIF(LTRIM(RTRIM(k.business_type)), '') AS business_type, NULLIF(LTRIM(RTRIM(k.supplier_cat_code)), '') AS supplier_cat_code,
           NULLIF(LTRIM(RTRIM(k.pan_no)), '') AS pan_no,
           ISNULL(k.is_gst_avail, 'N') AS is_gst_avail, NULLIF(LTRIM(RTRIM(k.gst_no)), '') AS gst_no,
           ISNULL(k.is_msme_avail, 'N') AS is_msme_avail, NULLIF(LTRIM(RTRIM(k.msme_no)), '') AS msme_no,
           NULLIF(LTRIM(RTRIM(k.msme_type)), '') AS msme_type,
           ISNULL(k.pay_via_portal, 'N') AS pay_via_portal, k.payment_portal_name, k.payment_portal_url, k.payment_instructions
    FROM dbo.kyc_basic_info k
    WHERE k.kyc_basic_info_sno = @kyc_basic_info_sno;

    SELECT a.kyc_address_sno, a.door_no, a.street, a.area, a.city, a.taluk, a.state, a.state_code, a.pincode, a.location_link,
           CASE WHEN a.is_primary = 'Y' OR a.address_type = 'PRIMARY' THEN 'Y' ELSE 'N' END AS is_primary
    FROM dbo.kyc_address_info a
    WHERE a.kyc_basic_info_sno = @kyc_basic_info_sno AND ISNULL(a.is_active, 'Y') <> 'N'
    ORDER BY a.kyc_address_sno;

    SELECT b.kyc_address_sno AS kyc_bank_sno, b.ac_holder_name, CAST(b.ac_number AS VARCHAR(30)) AS ac_number, b.ac_type,
           b.ifsc, b.bank_name, b.bank_branch_name, b.bank_address, ISNULL(b.is_primary, 'N') AS is_primary
    FROM dbo.kyc_bank_info b
    WHERE b.kyc_basic_info_sno = @kyc_basic_info_sno AND ISNULL(b.is_active, 'Y') <> 'N'
    ORDER BY b.kyc_address_sno;

    SELECT c.kyc_contact_sno, c.contact_name, c.contact_position, c.contact_mobile, c.contact_email,
           CASE WHEN c.contact_type = 'PRIMARY' THEN 'Y' ELSE 'N' END AS is_primary
    FROM dbo.kyc_contact_info c
    WHERE c.kyc_basic_info_sno = @kyc_basic_info_sno AND ISNULL(c.is_active, 'Y') <> 'N'
    ORDER BY c.kyc_contact_sno;

    SELECT d.kyc_document_sno, d.document_type, d.document_name, d.file_size, d.uploaded_date
    FROM dbo.kyc_document_info d
    WHERE d.kyc_basic_info_sno = @kyc_basic_info_sno AND ISNULL(d.is_active, 'Y') <> 'N'
    ORDER BY d.kyc_document_sno;

    SELECT CAST(business_types_id AS VARCHAR(20)) AS value, business_types_name AS label
    FROM dbo.business_types WHERE IsActive = 1 ORDER BY business_types_id;

    SELECT CAST(bank_account_type_sno AS VARCHAR(20)) AS value, account_type_name AS label
    FROM dbo.bank_account_type_master WHERE is_active = 'Y' ORDER BY bank_account_type_sno;

    SELECT supp_cat_code AS value, supp_cat_name AS label
    FROM dbo.supplier_category WHERE is_active = 'Y' ORDER BY supp_cat_name;
END
GO

-- ------------------------------------------------------------
-- sp_nt_ApproverEditKyc
-- @jsonInput: {"kyc_basic_info_sno":114,"edited_by":"<session ecno>","reason":"..",
--              "form":{ "basic":{company_name, legal_name, trade_name, contact_person, email, mobile_number, business_type,
--                                supplier_cat_code, pan_no, is_gst_avail, gst_no, is_msme_avail, msme_no, msme_type, pay_via_portal,
--                                payment_portal_name, payment_portal_url, payment_instructions},
--                       "addresses":[{kyc_address_sno?, door_no, street, area, city, taluk, state, state_code, pincode, location_link, is_primary}],
--                       "banks":[{kyc_bank_sno?, ac_holder_name, ac_number, ac_type, ifsc, bank_name, bank_branch_name, bank_address, is_primary}],
--                       "contacts":[{kyc_contact_sno?, contact_name, contact_position, contact_mobile, contact_email, is_primary}] },
--              "documents":[{document_type, document_name, document_path, file_size}],   -- files already checked and on the FTP server
--              "remove_documents":[<kyc_document_sno>]}
--   addresses / banks / contacts are the FULL lists to keep: a row left out is removed (soft: is_active = 'N'), a row without its
--   sno is added. A new document replaces the one on file of its type ("other_file" only adds).
--   The backend has already checked formats and lengths (same rules as the supplier's correction form).
-- ------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproverEditKyc
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    -- No XACT_ABORT (same reason as sp_nt_PrApprovalAct): a validation THROW must leave the caller's transaction (if any)
    -- rollback-able to our savepoint instead of dooming it.

    IF ISJSON(@jsonInput) <> 1 OR JSON_QUERY(@jsonInput, '$.form.basic') IS NULL
        THROW 52320, N'The form could not be read. Reload the page and try again.', 1;

    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @k            INT            = TRY_CAST(JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno') AS INT),
            @by           VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.edited_by'))), ''),
            @reason       NVARCHAR(1000) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.reason'))), ''),
            @payload      NVARCHAR(MAX)  = JSON_QUERY(@jsonInput, '$.form'),
            @documents    NVARCHAR(MAX)  = ISNULL(NULLIF(JSON_QUERY(@jsonInput, '$.documents'), N''), N'[]'),
            @remove_docs  NVARCHAR(MAX)  = ISNULL(NULLIF(JSON_QUERY(@jsonInput, '$.remove_documents'), N''), N'[]'),
            @found        INT, @status CHAR(1), @appr VARCHAR(20),
            @cur_gst      VARCHAR(20), @cur_pan VARCHAR(20), @cur_btype NVARCHAR(100), @cur_cat VARCHAR(20),
            @stage_seq    INT, @stage_name NVARCHAR(200), @can_edit BIT,
            @before NVARCHAR(MAX), @after NVARCHAR(MAX), @edit_sno BIGINT;

    IF ISJSON(@documents) = 0 OR ISJSON(@remove_docs) = 0
        THROW 52320, N'The form could not be read. Reload the page and try again.', 1;

    BEGIN TRY
        IF @own_tran = 1
            BEGIN TRAN;
        ELSE
            SAVE TRAN aq_edit_kyc;

        IF @k IS NULL OR @by IS NULL
            THROW 52321, N'KYC not found.', 1;

        -- ── lock the row, then the gate ─────────────────────────────────────────────────────────────────────────────
        SELECT @found = kyc_basic_info_sno, @status = status, @appr = approver_ecno, @cur_gst = gst_no, @cur_pan = pan_no,
               @cur_btype = business_type, @cur_cat = supplier_cat_code
        FROM dbo.kyc_basic_info WITH (UPDLOCK, HOLDLOCK)
        WHERE kyc_basic_info_sno = @k AND ISNULL(is_active, 'Y') <> 'N';

        IF @found IS NULL
            THROW 52321, N'KYC not found.', 1;
        IF ISNULL(@status, '') <> 'P' OR @appr IS NULL OR @appr <> @by
            THROW 52322, N'This KYC is not waiting for your approval, so it cannot be edited by you.', 1;

        SELECT @stage_seq = g.stage_seq, @stage_name = g.stage_name, @can_edit = g.can_edit
        FROM dbo.fn_nt_KycEditGate(@k, @by) g;
        IF ISNULL(@can_edit, 0) <> 1
            THROW 52323, N'Your approval stage is not allowed to edit the data (Can Edit Data is off for this stage).', 1;
        IF @reason IS NULL OR LEN(@reason) < 3
            THROW 52324, N'Give a reason for the change (at least 3 characters).', 1;

        -- ── the new company details ─────────────────────────────────────────────────────────────────────────────────
        DECLARE @company_name NVARCHAR(100), @legal_name VARCHAR(100), @trade_name VARCHAR(100), @contact_person NVARCHAR(100),
                @email NVARCHAR(100), @mobile VARCHAR(15), @business_type NVARCHAR(100), @supplier_cat VARCHAR(20), @pan VARCHAR(20),
                @is_gst CHAR(1), @gst VARCHAR(20), @is_msme CHAR(1), @msme VARCHAR(20), @msme_type VARCHAR(20),
                @portal CHAR(1), @portal_name NVARCHAR(300), @portal_url NVARCHAR(1000), @portal_instr NVARCHAR(2000);
        SELECT @company_name   = NULLIF(LTRIM(RTRIM(company_name)), N''),
               @legal_name     = NULLIF(LTRIM(RTRIM(legal_name)), ''),
               @trade_name     = NULLIF(LTRIM(RTRIM(trade_name)), ''),
               @contact_person = NULLIF(LTRIM(RTRIM(contact_person)), N''),
               @email          = NULLIF(LTRIM(RTRIM(email)), N''),
               @mobile         = NULLIF(LTRIM(RTRIM(mobile_number)), ''),
               @business_type  = NULLIF(LTRIM(RTRIM(business_type)), N''),
               @supplier_cat   = NULLIF(LTRIM(RTRIM(supplier_cat_code)), ''),
               @pan            = UPPER(NULLIF(LTRIM(RTRIM(pan_no)), '')),
               @is_gst         = CASE WHEN is_gst_avail = 'Y' THEN 'Y' ELSE 'N' END,
               @gst            = UPPER(NULLIF(LTRIM(RTRIM(gst_no)), '')),
               @is_msme        = CASE WHEN is_msme_avail = 'Y' THEN 'Y' ELSE 'N' END,
               @msme           = UPPER(NULLIF(LTRIM(RTRIM(msme_no)), '')),
               @msme_type      = NULLIF(LTRIM(RTRIM(msme_type)), ''),
               @portal         = CASE WHEN pay_via_portal = 'Y' THEN 'Y' ELSE 'N' END,
               @portal_name    = NULLIF(LTRIM(RTRIM(payment_portal_name)), N''),
               @portal_url     = NULLIF(LTRIM(RTRIM(payment_portal_url)), N''),
               @portal_instr   = NULLIF(LTRIM(RTRIM(payment_instructions)), N'')
        FROM OPENJSON(@payload, '$.basic') WITH (
            company_name NVARCHAR(100), legal_name VARCHAR(100), trade_name VARCHAR(100), contact_person NVARCHAR(100),
            email NVARCHAR(100), mobile_number VARCHAR(15), business_type NVARCHAR(100), supplier_cat_code VARCHAR(20),
            pan_no VARCHAR(20), is_gst_avail CHAR(1), gst_no VARCHAR(20), is_msme_avail CHAR(1), msme_no VARCHAR(20),
            msme_type VARCHAR(20), pay_via_portal CHAR(1), payment_portal_name NVARCHAR(300), payment_portal_url NVARCHAR(1000),
            payment_instructions NVARCHAR(2000));
        IF @is_gst = 'N' SET @gst = NULL;
        IF @is_msme = 'N' SELECT @msme = NULL, @msme_type = NULL;
        IF @portal = 'N' SELECT @portal_name = NULL, @portal_url = NULL, @portal_instr = NULL;

        IF @company_name IS NULL OR @contact_person IS NULL OR @email IS NULL OR @mobile IS NULL OR @business_type IS NULL OR @pan IS NULL
           OR (@is_gst = 'Y' AND @gst IS NULL) OR (@is_msme = 'Y' AND @msme IS NULL) OR (@portal = 'Y' AND (@portal_name IS NULL OR @portal_url IS NULL))
            THROW 52325, N'Some required company details are missing. Fill every field marked * and try again.', 1;

        -- the choices come from the masters (a value already on the KYC stays valid even if the master has since retired it)
        IF @business_type <> ISNULL(@cur_btype, N'')
           AND NOT EXISTS (SELECT 1 FROM dbo.business_types WHERE IsActive = 1 AND business_types_id = TRY_CONVERT(INT, @business_type))
            THROW 52332, N'Choose the business type from the list.', 1;
        IF @supplier_cat IS NOT NULL AND @supplier_cat <> ISNULL(@cur_cat, '')
           AND NOT EXISTS (SELECT 1 FROM dbo.supplier_category WHERE is_active = 'Y' AND supp_cat_code = @supplier_cat)
            THROW 52332, N'Choose the supplier category from the list.', 1;

        -- the same duplicate rule as a new KYC: GST number when registered, otherwise PAN (another approved / pending KYC)
        IF @is_gst = 'Y' AND EXISTS (SELECT 1 FROM dbo.kyc_basic_info x WHERE x.kyc_basic_info_sno <> @k AND x.is_active = 'Y'
                                        AND x.status IN ('A', 'P') AND x.gst_no = @gst)
            THROW 52326, N'Another supplier with this GST number is already registered or waiting for approval.', 1;
        IF @is_gst = 'N' AND EXISTS (SELECT 1 FROM dbo.kyc_basic_info x WHERE x.kyc_basic_info_sno <> @k AND x.is_active = 'Y'
                                        AND x.status IN ('A', 'P') AND x.pan_no = @pan)
            THROW 52327, N'Another supplier with this PAN is already registered or waiting for approval.', 1;

        -- every row the form names must be one of this KYC's active rows
        IF EXISTS (SELECT 1 FROM OPENJSON(@payload, '$.addresses') WITH (sno INT '$.kyc_address_sno') j
                    WHERE j.sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.kyc_address_info a WHERE a.kyc_address_sno = j.sno
                                                              AND a.kyc_basic_info_sno = @k AND ISNULL(a.is_active, 'Y') <> 'N'))
           OR EXISTS (SELECT 1 FROM OPENJSON(@payload, '$.banks') WITH (sno INT '$.kyc_bank_sno') j
                    WHERE j.sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.kyc_bank_info b WHERE b.kyc_address_sno = j.sno
                                                              AND b.kyc_basic_info_sno = @k AND ISNULL(b.is_active, 'Y') <> 'N'))
           OR EXISTS (SELECT 1 FROM OPENJSON(@payload, '$.contacts') WITH (sno INT '$.kyc_contact_sno') j
                    WHERE j.sno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.kyc_contact_info c WHERE c.kyc_contact_sno = j.sno
                                                              AND c.kyc_basic_info_sno = @k AND ISNULL(c.is_active, 'Y') <> 'N'))
           OR EXISTS (SELECT 1 FROM OPENJSON(@remove_docs) WITH (sno INT '$') j
                    WHERE j.sno IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.kyc_document_info d WHERE d.kyc_document_sno = j.sno
                                                         AND d.kyc_basic_info_sno = @k AND ISNULL(d.is_active, 'Y') <> 'N'))
            THROW 52328, N'This form no longer matches the KYC (someone may have changed it). Reload and make your changes again.', 1;

        SET @before = ISNULL(dbo.fn_nt_KycSnapshot(@k), N'{}');

        -- ── company details ─────────────────────────────────────────────────────────────────────────────────────────
        UPDATE k SET
            company_name = @company_name, legal_name = @legal_name, trade_name = @trade_name, contact_person = @contact_person,
            email = @email, mobile_number = @mobile, business_type = @business_type, supplier_cat_code = @supplier_cat,
            pan_no = @pan, is_gst_avail = @is_gst, gst_no = @gst, is_msme_avail = @is_msme, msme_no = @msme, msme_type = @msme_type,
            pay_via_portal = @portal, payment_portal_name = @portal_name, payment_portal_url = @portal_url, payment_instructions = @portal_instr,
            -- what was fetched for the old GST / PAN does not describe the new one
            gst_status     = CASE WHEN ISNULL(k.gst_no, '') = ISNULL(@gst, '') THEN k.gst_status END,
            gst_blk_status = CASE WHEN ISNULL(k.gst_no, '') = ISNULL(@gst, '') THEN k.gst_blk_status END,
            txp_type       = CASE WHEN ISNULL(k.gst_no, '') = ISNULL(@gst, '') THEN k.txp_type END,
            date_of_reg    = CASE WHEN ISNULL(k.gst_no, '') = ISNULL(@gst, '') THEN k.date_of_reg END,
            pan_status     = CASE WHEN ISNULL(k.pan_no, '') = @pan THEN k.pan_status END,
            modified_by = @by, modified_date = GETDATE()
        FROM dbo.kyc_basic_info k
        WHERE k.kyc_basic_info_sno = @k;

        -- ── addresses: left out -> inactive, kept -> updated, new -> added ─────────────────────────────────────────
        DECLARE @addr TABLE (sno INT NULL, door_no NVARCHAR(600), street NVARCHAR(400), area NVARCHAR(400), city NVARCHAR(400),
                             taluk NVARCHAR(400), state NVARCHAR(400), state_code INT, pincode VARCHAR(10), location_link NVARCHAR(1000), is_primary CHAR(1));
        INSERT @addr
        SELECT kyc_address_sno, door_no, street, area, city, NULLIF(LTRIM(RTRIM(taluk)), N''), state, TRY_CONVERT(INT, state_code), pincode,
               NULLIF(LTRIM(RTRIM(location_link)), N''), CASE WHEN is_primary = 'Y' THEN 'Y' ELSE 'N' END
        FROM OPENJSON(@payload, '$.addresses') WITH (kyc_address_sno INT, door_no NVARCHAR(600), street NVARCHAR(400), area NVARCHAR(400),
            city NVARCHAR(400), taluk NVARCHAR(400), state NVARCHAR(400), state_code NVARCHAR(10), pincode VARCHAR(10),
            location_link NVARCHAR(1000), is_primary CHAR(1));

        UPDATE a SET is_active = 'N'
        FROM dbo.kyc_address_info a
        WHERE a.kyc_basic_info_sno = @k AND ISNULL(a.is_active, 'Y') <> 'N'
          AND NOT EXISTS (SELECT 1 FROM @addr j WHERE j.sno = a.kyc_address_sno);
        UPDATE a SET door_no = j.door_no, street = j.street, area = j.area, city = j.city, taluk = j.taluk, state = j.state,
                     state_code = j.state_code, pincode = j.pincode, location_link = j.location_link, is_primary = j.is_primary,
                     address_type = CASE WHEN j.is_primary = 'Y' THEN 'PRIMARY' ELSE 'SECONDARY' END
        FROM dbo.kyc_address_info a JOIN @addr j ON j.sno = a.kyc_address_sno
        WHERE a.kyc_basic_info_sno = @k;
        INSERT INTO dbo.kyc_address_info (kyc_basic_info_sno, address_type, door_no, street, area, city, taluk, state, state_code,
                                          pincode, location_link, is_primary, created_date, is_active, status)
        SELECT @k, CASE WHEN j.is_primary = 'Y' THEN 'PRIMARY' ELSE 'SECONDARY' END, j.door_no, j.street, j.area, j.city, j.taluk,
               j.state, j.state_code, j.pincode, j.location_link, j.is_primary, GETDATE(), 'Y', 'P'
        FROM @addr j WHERE j.sno IS NULL;

        -- ── bank accounts (all inactive when the supplier is paid through its portal) ─────────────────────────────
        DECLARE @bank TABLE (sno INT NULL, ac_holder_name NVARCHAR(100), ac_number BIGINT, ac_type NVARCHAR(100), ifsc NVARCHAR(100),
                             bank_name NVARCHAR(100), bank_branch_name NVARCHAR(100), bank_address VARCHAR(300), is_primary CHAR(1));
        IF @portal = 'N'
            INSERT @bank
            SELECT kyc_bank_sno, NULLIF(LTRIM(RTRIM(ac_holder_name)), N''), TRY_CONVERT(BIGINT, NULLIF(LTRIM(RTRIM(ac_number)), '')),
                   NULLIF(LTRIM(RTRIM(ac_type)), N''), UPPER(NULLIF(LTRIM(RTRIM(ifsc)), N'')), NULLIF(LTRIM(RTRIM(bank_name)), N''),
                   NULLIF(LTRIM(RTRIM(bank_branch_name)), N''), NULLIF(LTRIM(RTRIM(bank_address)), ''),
                   CASE WHEN is_primary = 'Y' THEN 'Y' ELSE 'N' END
            FROM OPENJSON(@payload, '$.banks') WITH (kyc_bank_sno INT, ac_holder_name NVARCHAR(100), ac_number VARCHAR(30),
                ac_type NVARCHAR(100), ifsc NVARCHAR(100), bank_name NVARCHAR(100), bank_branch_name NVARCHAR(100),
                bank_address VARCHAR(300), is_primary CHAR(1));
        IF EXISTS (SELECT 1 FROM @bank WHERE ac_number IS NULL OR ac_holder_name IS NULL OR ifsc IS NULL OR bank_name IS NULL
                                         OR bank_branch_name IS NULL OR ac_type IS NULL)
            THROW 52329, N'A bank account is missing its details. Fill every bank field marked * and try again.', 1;
        IF EXISTS (SELECT 1 FROM @bank j
                   WHERE NOT EXISTS (SELECT 1 FROM dbo.bank_account_type_master m WHERE m.is_active = 'Y' AND CAST(m.bank_account_type_sno AS NVARCHAR(20)) = j.ac_type)
                     AND NOT EXISTS (SELECT 1 FROM dbo.kyc_bank_info b WHERE b.kyc_address_sno = j.sno AND b.ac_type = j.ac_type))
            THROW 52332, N'Choose the bank account type from the list.', 1;

        UPDATE b SET is_active = 'N'
        FROM dbo.kyc_bank_info b
        WHERE b.kyc_basic_info_sno = @k AND ISNULL(b.is_active, 'Y') <> 'N'
          AND NOT EXISTS (SELECT 1 FROM @bank j WHERE j.sno = b.kyc_address_sno);
        UPDATE b SET ac_holder_name = j.ac_holder_name, ac_number = j.ac_number, ac_type = j.ac_type, ifsc = j.ifsc,
                     bank_name = j.bank_name, bank_branch_name = j.bank_branch_name, bank_address = j.bank_address,
                     is_primary = j.is_primary
        FROM dbo.kyc_bank_info b JOIN @bank j ON j.sno = b.kyc_address_sno
        WHERE b.kyc_basic_info_sno = @k;
        INSERT INTO dbo.kyc_bank_info (kyc_basic_info_sno, ac_holder_name, ac_number, ac_type, ifsc, bank_name, bank_branch_name,
                                       bank_address, is_primary, created_date, is_active, status)
        SELECT @k, j.ac_holder_name, j.ac_number, j.ac_type, j.ifsc, j.bank_name, j.bank_branch_name, j.bank_address, j.is_primary,
               GETDATE(), 'Y', 'P'
        FROM @bank j WHERE j.sno IS NULL;

        -- ── contacts ────────────────────────────────────────────────────────────────────────────────────────────────
        DECLARE @contact TABLE (sno INT NULL, contact_name VARCHAR(50), contact_position VARCHAR(50), contact_mobile VARCHAR(15),
                                contact_email VARCHAR(50), is_primary CHAR(1));
        INSERT @contact
        SELECT kyc_contact_sno, contact_name, NULLIF(LTRIM(RTRIM(contact_position)), ''), contact_mobile, contact_email,
               CASE WHEN is_primary = 'Y' THEN 'Y' ELSE 'N' END
        FROM OPENJSON(@payload, '$.contacts') WITH (kyc_contact_sno INT, contact_name VARCHAR(50), contact_position VARCHAR(50),
            contact_mobile VARCHAR(15), contact_email VARCHAR(50), is_primary CHAR(1));

        UPDATE c SET is_active = 'N'
        FROM dbo.kyc_contact_info c
        WHERE c.kyc_basic_info_sno = @k AND ISNULL(c.is_active, 'Y') <> 'N'
          AND NOT EXISTS (SELECT 1 FROM @contact j WHERE j.sno = c.kyc_contact_sno);
        UPDATE c SET contact_name = j.contact_name, contact_position = j.contact_position, contact_mobile = j.contact_mobile,
                     contact_email = j.contact_email, contact_type = CASE WHEN j.is_primary = 'Y' THEN 'PRIMARY' ELSE 'SECONDARY' END
        FROM dbo.kyc_contact_info c JOIN @contact j ON j.sno = c.kyc_contact_sno
        WHERE c.kyc_basic_info_sno = @k;
        INSERT INTO dbo.kyc_contact_info (kyc_basic_info_sno, contact_type, contact_name, contact_position, contact_mobile,
                                          contact_email, created_date, is_active, status)
        SELECT @k, CASE WHEN j.is_primary = 'Y' THEN 'PRIMARY' ELSE 'SECONDARY' END, j.contact_name, j.contact_position,
               j.contact_mobile, j.contact_email, GETDATE(), 'Y', 'P'
        FROM @contact j WHERE j.sno IS NULL;

        -- ── documents: removed ones go inactive; a new one replaces the one on file of its type ("other_file" only adds) ──
        DECLARE @doc TABLE (document_type VARCHAR(20), document_name NVARCHAR(255), document_path NVARCHAR(500), file_size BIGINT);
        INSERT @doc
        SELECT document_type, document_name, document_path, file_size
        FROM OPENJSON(@documents) WITH (document_type VARCHAR(20), document_name NVARCHAR(255), document_path NVARCHAR(500), file_size BIGINT)
        WHERE NULLIF(document_path, N'') IS NOT NULL AND NULLIF(document_type, '') IS NOT NULL;

        UPDATE d SET is_active = 'N'
        FROM dbo.kyc_document_info d
        WHERE d.kyc_basic_info_sno = @k AND ISNULL(d.is_active, 'Y') <> 'N'
          AND d.kyc_document_sno IN (SELECT sno FROM OPENJSON(@remove_docs) WITH (sno INT '$'));
        UPDATE d SET is_active = 'N'
        FROM dbo.kyc_document_info d
        WHERE d.kyc_basic_info_sno = @k AND ISNULL(d.is_active, 'Y') <> 'N' AND d.document_type <> 'other_file'
          AND EXISTS (SELECT 1 FROM @doc j WHERE j.document_type = d.document_type);
        INSERT INTO dbo.kyc_document_info (kyc_basic_info_sno, document_type, document_name, document_path, file_size, uploaded_date, is_active, status)
        SELECT @k, j.document_type, j.document_name, j.document_path, j.file_size, GETDATE(), 'Y', 'P'
        FROM @doc j;

        -- what a KYC must have, checked on the result
        IF NOT EXISTS (SELECT 1 FROM dbo.kyc_address_info WHERE kyc_basic_info_sno = @k AND ISNULL(is_active, 'Y') <> 'N')
            THROW 52330, N'Add at least one address.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.kyc_contact_info WHERE kyc_basic_info_sno = @k AND ISNULL(is_active, 'Y') <> 'N')
            THROW 52330, N'Add at least one contact.', 1;
        IF @portal = 'N' AND NOT EXISTS (SELECT 1 FROM dbo.kyc_bank_info WHERE kyc_basic_info_sno = @k AND ISNULL(is_active, 'Y') <> 'N')
            THROW 52330, N'Add a bank account, or choose the supplier is paid through its own portal.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.kyc_document_info WHERE kyc_basic_info_sno = @k AND ISNULL(is_active, 'Y') <> 'N'
                        AND document_type = 'pan_file')
            THROW 52330, N'A PAN card must stay on file.', 1;

        SET @after = ISNULL(dbo.fn_nt_KycSnapshot(@k), N'{}');
        IF @before = @after
            THROW 52331, N'Nothing was changed.', 1;

        DECLARE @ref VARCHAR(60) = CAST(@k AS VARCHAR(60));
        EXEC dbo.sp_nt_LogApprovalEdit @entity_type = 'KYC', @entity_ref = @ref, @stage_seq = @stage_seq, @stage_name = @stage_name,
             @acted_as = 'STAGE', @edited_by = @by, @reason = @reason, @before_json = @before, @after_json = @after, @edit_sno = @edit_sno OUTPUT;

        IF @own_tran = 1 COMMIT TRAN;

        SELECT 'EDIT_SAVED' AS result, @k AS kyc_basic_info_sno,
               (SELECT COALESCE(NULLIF(LTRIM(RTRIM(company_name)), ''), legal_name, trade_name) FROM dbo.kyc_basic_info WHERE kyc_basic_info_sno = @k) AS company_name,
               @stage_seq AS stage_seq, @stage_name AS stage_name, @edit_sno AS edit_sno;
    END TRY
    BEGIN CATCH
        IF @own_tran = 1
        BEGIN
            IF XACT_STATE() <> 0 ROLLBACK TRAN;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRAN aq_edit_kyc;      -- undo only our own writes; the caller decides the rest
        END;
        THROW;
    END CATCH
END
GO

-- ── sp_get_kyc_approval: can_edit (sql/187) ──
-- Only change vs the previous definition (sql/184): one extra column per KYC, can_edit.
-- ── sp_get_kyc_approval ──
CREATE OR ALTER PROCEDURE dbo.sp_get_kyc_approval
    @Ecno VARCHAR(20),
    @View VARCHAR(10) = NULL,          -- NULL = KYC waiting on @Ecno (as before); 'all' = every KYC @Ecno is involved in (Pending / Approved / Rejected)
    @Hierarchy NVARCHAR(MAX) = NULL,   -- [{com_sno,div_sno,brn_sno}] the caller can see (view = 'all')
    @Limit INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        IF NULLIF(LTRIM(RTRIM(@Ecno)), '') IS NULL
            THROW 50001, 'Ecno cannot be null or empty.', 1;

        DECLARE @all BIT = CASE WHEN LOWER(ISNULL(@View, '')) = 'all' THEN 1 ELSE 0 END;

        SELECT TOP (ISNULL(@Limit, 2147483647)) v.*,
               CAST(NULL AS NVARCHAR(200)) AS business_type_name,
               rs.resubmit_count, rs.resubmitted_date, rs.resubmit_note, rs.last_reject_reason,
               -- sql/182: the workflow's path (with each stage's condition) and who approved / rejected it, so a decided KYC can be read back
               CASE v.status WHEN 'P' THEN 'P' WHEN 'A' THEN 'A' WHEN 'R' THEN 'R' END AS bucket,
               CAST(CASE WHEN v.status = 'P' AND v.approver_ecno = @Ecno THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
               -- sql/187: may the caller edit this KYC now (same gate as sp_nt_ApproverEditKyc)
               CAST(ISNULL((SELECT g.can_edit FROM dbo.fn_nt_KycEditGate(v.kyc_basic_info_sno, @Ecno) g), 0) AS BIT) AS can_edit,
               CASE WHEN v.status = 'P' AND v.approver_ecno = @Ecno THEN 'P' ELSE md.decision END AS my_bucket,
               (SELECT TOP 1 ws.stage_order_json FROM dbo.workflow_stage ws
                 WHERE ws.workflow_types_id = v.workflow_types_id AND ws.is_active = 'Y' ORDER BY ws.stage_id DESC) AS stage_order_json,
               (SELECT kh.status, kh.status_by, COALESCE(ve.ename, ns.full_name) AS ename, kh.status_date
                  FROM dbo.kyc_history kh
                  LEFT JOIN dbo.vw_verified_employees ve ON ve.ecno = kh.status_by
                  LEFT JOIN dbo.nt_nonstaff_login ns ON ns.login_id = kh.status_by
                 WHERE kh.kyc_basic_info_sno = v.kyc_basic_info_sno AND kh.is_active = 'Y'
                 ORDER BY kh.kyc_history_sno FOR JSON PATH) AS kyc_history_data
        INTO #kyc
        FROM dbo.vw_get_all_kyc_info v
        OUTER APPLY (
            SELECT COUNT(*) AS resubmit_count,
                   MAX(r.created_date) AS resubmitted_date,
                   (SELECT TOP 1 r2.supplier_note FROM dbo.kyc_resubmission r2
                     WHERE r2.kyc_basic_info_sno = v.kyc_basic_info_sno ORDER BY r2.resubmission_sno DESC) AS resubmit_note,
                   (SELECT TOP 1 l.reject_reason FROM dbo.kyc_resubmission r3
                      JOIN dbo.kyc_resubmit_link l ON l.link_sno = r3.link_sno
                     WHERE r3.kyc_basic_info_sno = v.kyc_basic_info_sno ORDER BY r3.resubmission_sno DESC) AS last_reject_reason
            FROM dbo.kyc_resubmission r
            WHERE r.kyc_basic_info_sno = v.kyc_basic_info_sno
        ) rs
        -- sql/184: this person's latest approve / reject on the KYC
        OUTER APPLY (SELECT TOP 1 CASE h.status WHEN 'A' THEN 'A' ELSE 'R' END AS decision
                     FROM dbo.kyc_history h
                     WHERE h.kyc_basic_info_sno = v.kyc_basic_info_sno AND h.status_by = @Ecno AND h.status IN ('A', 'R')
                     ORDER BY h.kyc_history_sno DESC) md
        WHERE (@all = 0 AND v.approver_ecno = @Ecno AND v.status = 'P')
           OR (@all = 1 AND @Ecno IS NOT NULL AND v.status IN ('P', 'A', 'R') AND ISNULL(v.is_active, 'Y') <> 'N'
               -- sql/184: waiting on @Ecno, or approved / rejected by @Ecno - nobody else's KYC
               AND ((v.status = 'P' AND v.approver_ecno = @Ecno) OR md.decision IS NOT NULL))
        ORDER BY CASE WHEN @all = 1 THEN v.kyc_basic_info_sno END DESC;

        -- View column kyc_bank_info is fixed-width; long/multi-account JSON overflowed it (error 2628).
        ALTER TABLE #kyc ALTER COLUMN kyc_bank_info NVARCHAR(MAX) NULL;

        UPDATE k
        SET business_type_name = COALESCE(bt.business_types_name, NULLIF(LTRIM(RTRIM(k.business_type)), '')),
            kyc_bank_info = ISNULL((
                SELECT kbi.ac_holder_name, kbi.ac_number, kbi.ac_type,
                       COALESCE(bat.account_type_name, NULLIF(LTRIM(RTRIM(kbi.ac_type)), '')) AS ac_type_name,
                       kbi.ifsc, kbi.bank_name, kbi.bank_branch_name, kbi.bank_address, kbi.is_primary
                FROM dbo.kyc_bank_info kbi
                LEFT JOIN dbo.bank_account_type_master bat
                       ON bat.bank_account_type_sno = TRY_CONVERT(INT, kbi.ac_type)
                WHERE kbi.kyc_basic_info_sno = k.kyc_basic_info_sno AND ISNULL(kbi.is_active, 'Y') <> 'N'
                FOR JSON PATH), '[]')
        FROM #kyc k
        LEFT JOIN dbo.business_types bt
               ON bt.business_types_id = TRY_CONVERT(INT, k.business_type);

        SELECT * FROM #kyc;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO
