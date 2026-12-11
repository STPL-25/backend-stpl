-- ============================================================================
-- 169  Approve / reject decision -> notify the requester: lookup procedure
-- Database : Non_trade_Dev first (prod Non_Trade later, same file)
--
-- Why
-- ---
-- Every approval screen (PR, quotation/PO, supplier KYC, Service Agreement, Service PO,
-- Service GRN, Special Agreement) must tell the person who RAISED the request when an
-- approver approves or rejects it, naming the approver and quoting the reason. The
-- approval procedures do not return the requester, the document number or the
-- approver's display name, and each entity keeps its requester in a differently named
-- column (created_by / entered_by). This one read-only procedure resolves all of it so
-- the Node services (backend-stpl and grn-service) share a single lookup instead of
-- each writing inline queries.
--
-- Contract
--   @entity_type  PR | QUOTATION | KYC | SERVICE_AGREEMENT | SERVICE_PO | SERVICE_GRN |
--                 SPECIAL_AGREEMENT | GRN | NULL  (NULL = names only; grn-service's payment, asset,
--                 stock-requisition and excess-receipt approvals already carry their requester in
--                 the approval result row)
--   @ref_id       the entity's numeric key (pr_basic_sno, sq_basic_sno, kyc_basic_info_sno,
--                 agreement_sno, cycle_sno, grn_sno, special_agreement_sno, grn_basic_sno)
--   @ref_no       PR only: pr_no, used when the caller has no pr_basic_sno
--   @actor_id     ecno / non-staff login_id of the person who approved or rejected
--   @next_id      ecno / login_id of the approver the request moved to (optional)
--   Always returns exactly one row:
--     requester_id, doc_no, related_no, entity_label, actor_name, next_name
--   Unknown entity / id -> requester_id NULL (the caller then sends nothing).
--
-- Read-only: it changes no data. Rollback = DROP PROCEDURE dbo.sp_nt_GetDecisionNotifyContext
-- (sql/backups/pre_decision_notify_context_2026-11-26_ROLLBACK.sql).
-- ============================================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetDecisionNotifyContext
    @entity_type VARCHAR(40)   = NULL,
    @ref_id      BIGINT        = NULL,
    @ref_no      NVARCHAR(100) = NULL,
    @actor_id    VARCHAR(30)   = NULL,
    @next_id     VARCHAR(30)   = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @requester  VARCHAR(30),
            @doc        NVARCHAR(200),
            @related    NVARCHAR(100),
            @label      NVARCHAR(60),
            @actor_name NVARCHAR(200),
            @next_name  NVARCHAR(200);

    SET @actor_id = NULLIF(LTRIM(RTRIM(@actor_id)), '');
    SET @next_id  = NULLIF(LTRIM(RTRIM(@next_id)), '');

    -- Staff first (HR masters behind vw_verified_employees), then non-staff logins (ED001, IA001 ...).
    IF @actor_id IS NOT NULL
    BEGIN
        SELECT TOP 1 @actor_name = ename FROM dbo.vw_verified_employees WHERE ecno = @actor_id;
        IF @actor_name IS NULL
            SELECT TOP 1 @actor_name = full_name FROM dbo.nt_nonstaff_login WHERE login_id = @actor_id;
    END;

    -- 'FINAL_STAGE' is the approval procedures' own marker for "nobody is next".
    IF @next_id IS NOT NULL AND @next_id <> 'FINAL_STAGE'
    BEGIN
        SELECT TOP 1 @next_name = ename FROM dbo.vw_verified_employees WHERE ecno = @next_id;
        IF @next_name IS NULL
            SELECT TOP 1 @next_name = full_name FROM dbo.nt_nonstaff_login WHERE login_id = @next_id;
    END;

    IF @entity_type = 'PR'
    BEGIN
        SET @label = N'Purchase Requisition';
        SELECT TOP 1 @requester = created_by, @doc = pr_no
        FROM dbo.pr_basic_info
        WHERE (@ref_id IS NOT NULL AND pr_basic_sno = @ref_id)
           OR (@ref_id IS NULL AND pr_no = @ref_no);
    END
    ELSE IF @entity_type = 'QUOTATION'
    BEGIN
        SET @label = N'Quotation';
        SELECT TOP 1 @requester = created_by, @doc = quotation_ref_no, @related = pr_no
        FROM dbo.supplier_quotation_info
        WHERE sq_basic_sno = @ref_id;
    END
    ELSE IF @entity_type = 'KYC'
    BEGIN
        SET @label = N'Supplier KYC';
        SELECT TOP 1 @requester = created_by,
                     @doc = ISNULL(NULLIF(company_name, N''), reference_no)
        FROM dbo.kyc_basic_info
        WHERE kyc_basic_info_sno = @ref_id;
    END
    ELSE IF @entity_type = 'SERVICE_AGREEMENT'
    BEGIN
        SET @label = N'Service Agreement';
        SELECT TOP 1 @requester = created_by, @doc = agreement_no
        FROM dbo.service_agreement
        WHERE agreement_sno = @ref_id;
    END
    ELSE IF @entity_type = 'SERVICE_PO'
    BEGIN
        SET @label = N'Service PO';
        -- A cycle the system generated (recurring / Fixed) has no entered_by: its requester is whoever raised the agreement.
        SELECT TOP 1 @requester = ISNULL(NULLIF(LTRIM(RTRIM(c.entered_by)), ''), a.created_by),
                     @doc = ISNULL(NULLIF(c.pr_no, N''), a.agreement_no),
                     @related = a.agreement_no
        FROM dbo.service_po_cycle c
        LEFT JOIN dbo.service_agreement a ON a.agreement_sno = c.agreement_sno
        WHERE c.cycle_sno = @ref_id;
    END
    ELSE IF @entity_type = 'SERVICE_GRN'
    BEGIN
        SET @label = N'Service GRN';
        SELECT TOP 1 @requester = entered_by, @doc = grn_no
        FROM dbo.service_grn
        WHERE grn_sno = @ref_id;
    END
    ELSE IF @entity_type = 'SPECIAL_AGREEMENT'
    BEGIN
        SET @label = N'Special Agreement';
        SELECT TOP 1 @requester = created_by, @doc = agreement_no
        FROM dbo.special_agreement
        WHERE special_agreement_sno = @ref_id;
    END
    ELSE IF @entity_type = 'GRN'
    BEGIN
        -- grn-service's GRN approval row carries created_by but not the GRN number.
        SET @label = N'GRN';
        SELECT TOP 1 @requester = created_by, @doc = grn_no
        FROM dbo.grn_basic_info
        WHERE grn_basic_sno = @ref_id;
    END;

    SELECT NULLIF(LTRIM(RTRIM(@requester)), '') AS requester_id,
           @doc                                 AS doc_no,
           @related                             AS related_no,
           @label                               AS entity_label,
           @actor_name                          AS actor_name,
           @next_name                           AS next_name;
END
