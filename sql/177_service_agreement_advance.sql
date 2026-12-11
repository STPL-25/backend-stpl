-- sql/177: ADVANCE on Service Agreements (Fixed and Unfixed) - Returnable / Non-Returnable - shown on every Service PO raised for the agreement.
--
-- WHAT
--   An agreement can carry ONE optional advance: a type (RETURNABLE = a deposit the supplier gives back, NON_RETURNABLE = paid and
--   adjusted/kept) and an amount. Nothing is required: no type = no advance. A Statutory due never has one.
--   It is captured on the agreement form (create / edit / renew), kept in every version snapshot (History + the approver's
--   "what changed" diff), listed on the agreement and approval screens, and - the moment a Service PO is created - COPIED onto
--   the PO itself (po_request_info.advance_type / advance_amount) so every login that can see the PO sees it: Service PO page and
--   approval, Service GRN, the PO PDF (po_header), and the supplier portal PO list + detail. PR tracking's po.* picks it up too.
--
-- HOW (design choices, not confirmed with the user)
--   * One advance per AGREEMENT, shown on each PO raised under it. With several suppliers each PO carries that supplier's SHARE of the
--     advance (by share %; the last supplier takes the rounding remainder so the shares always add back to the agreement's advance).
--   * This records the advance as a TERM on the agreement and its POs. Paying it is sql/178 (Payment Run); sp_nt_SyncPoAdvancePayments (quotation
--     advances) is untouched.
--   * No check constraint on po_request_info (the per-supplier share can round to nothing; the proc stores NULL then).
--
-- Re-runnable (columns/constraint are guarded; procs are CREATE OR ALTER, regenerated from the live definitions).
-- Rollback: sql/backups/service_agreement_advance_2026-12-02_ROLLBACK.sql (procs exactly as they were; the new columns are left in place, they are nullable).

IF COL_LENGTH('dbo.service_agreement', 'advance_type') IS NULL
    ALTER TABLE dbo.service_agreement ADD advance_type VARCHAR(20) NULL;
GO
IF COL_LENGTH('dbo.service_agreement', 'advance_amount') IS NULL
    ALTER TABLE dbo.service_agreement ADD advance_amount DECIMAL(18,2) NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_service_agreement_advance' AND parent_object_id = OBJECT_ID('dbo.service_agreement'))
    ALTER TABLE dbo.service_agreement ADD CONSTRAINT CK_service_agreement_advance CHECK (
        (advance_type IS NULL AND advance_amount IS NULL)
        OR (advance_type IN ('RETURNABLE', 'NON_RETURNABLE') AND advance_amount IS NOT NULL AND advance_amount > 0));   -- IS NOT NULL: a CHECK lets UNKNOWN through
GO
IF COL_LENGTH('dbo.po_request_info', 'advance_type') IS NULL
    ALTER TABLE dbo.po_request_info ADD advance_type VARCHAR(20) NULL;
GO
IF COL_LENGTH('dbo.po_request_info', 'advance_amount') IS NULL
    ALTER TABLE dbo.po_request_info ADD advance_amount DECIMAL(18,2) NULL;
GO

-- ── sp_nt_CreateServiceAgreement ──
-- ── 5. create: Statutory = no supplier, optional document ───────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateServiceAgreement
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @com_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        DECLARE @div_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        DECLARE @brn_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        DECLARE @dept_sno           INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        DECLARE @service_sno        INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.service_sno') AS INT);
        DECLARE @vendor_sno         INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
        DECLARE @qty                DECIMAL(18,4) = TRY_CAST(JSON_VALUE(@jsonInput, '$.qty') AS DECIMAL(18,4));
        DECLARE @rate_amount        DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.rate_amount') AS DECIMAL(18,2));
        DECLARE @rate_uom_sno       INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.rate_uom_sno') AS INT);
        DECLARE @recurrence_cadence_sno INT       = TRY_CAST(JSON_VALUE(@jsonInput, '$.recurrence_cadence_sno') AS INT);
        DECLARE @po_generation_day  SMALLINT      = TRY_CAST(JSON_VALUE(@jsonInput, '$.po_generation_day') AS SMALLINT);
        DECLARE @notify_days_before SMALLINT      = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.notify_days_before') AS SMALLINT), 0);
        DECLARE @period_start_date  DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_start_date') AS DATE);
        DECLARE @period_end_date    DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_end_date') AS DATE);
        DECLARE @agreement_doc_url  NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.agreement_doc_url');
        DECLARE @remarks            NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks');
        DECLARE @terms_conditions   NVARCHAR(MAX) = JSON_VALUE(@jsonInput, '$.terms_conditions');
        DECLARE @ceiling_amount     DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.ceiling_amount') AS DECIMAL(18,2));
        DECLARE @created_by         VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.created_by');
        DECLARE @vendors_json       NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.vendors');
        DECLARE @statutory_json     NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.statutory');
        DECLARE @due_json           NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.statutory_due');
        -- sql/177: optional advance paid to the supplier (Fixed / Unfixed only)
        DECLARE @advance_type   VARCHAR(20)   = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.advance_type')))), '');
        DECLARE @advance_amount DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_amount') AS DECIMAL(18,2));

        -- sql/157: the type decides what else is required, so it is read first.
        DECLARE @service_type_code VARCHAR(30);
        SELECT @service_type_code = st.service_type_code
        FROM dbo.service_master sm
        JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
        WHERE sm.service_sno = @service_sno AND sm.is_active = 'Y';
        DECLARE @is_statutory BIT = CASE WHEN @service_type_code = 'STATUTORY' THEN 1 ELSE 0 END;

        IF @is_statutory = 1
        BEGIN
            -- a government / utility due: no supplier, one unit, no ceiling; the document is optional
            SELECT @vendor_sno = NULL, @vendors_json = NULL, @qty = 1, @rate_uom_sno = NULL, @ceiling_amount = NULL,
                   @agreement_doc_url = ISNULL(NULLIF(LTRIM(RTRIM(@agreement_doc_url)), ''), N'');
        END
        ELSE IF @vendors_json IS NOT NULL AND ISJSON(@vendors_json) = 1
            -- The first supplier in the split is the primary (service_agreement.vendor_sno).
            SET @vendor_sno = ISNULL(TRY_CAST(JSON_VALUE(@vendors_json, '$[0].vendor_sno') AS INT), @vendor_sno);

        IF @com_sno IS NULL OR @div_sno IS NULL OR @brn_sno IS NULL OR @dept_sno IS NULL
            OR @service_sno IS NULL OR (@vendor_sno IS NULL AND @is_statutory = 0) OR @created_by IS NULL
            THROW 58101, 'com_sno, div_sno, brn_sno, dept_sno, service_sno, at least one supplier and created_by are required.', 1;

        IF @qty IS NULL OR @qty <= 0
            THROW 58102, 'qty must be a positive quantity.', 1;

        IF @rate_amount IS NULL OR @rate_amount <= 0
            THROW 58103, 'rate_amount must be a positive amount (an approximate value is fine for an Unfixed or Statutory agreement).', 1;

        IF @period_start_date IS NULL OR @period_end_date IS NULL OR @period_end_date <= @period_start_date
            THROW 58104, 'period_start_date and period_end_date are required, and the period must end after it starts.', 1;

        IF @is_statutory = 0 AND (@agreement_doc_url IS NULL OR LTRIM(RTRIM(@agreement_doc_url)) = '')
            THROW 58105, 'agreement_doc_url is required — upload the agreement document before submitting.', 1;

        IF @recurrence_cadence_sno IS NULL
            THROW 58106, 'recurrence_cadence_sno is required — see sp_nt_GetRecurrenceCadenceRecords for valid options.', 1;

        DECLARE @interval_unit VARCHAR(10);
        SELECT @interval_unit = interval_unit FROM dbo.recurrence_cadence_master WHERE recurrence_cadence_sno = @recurrence_cadence_sno AND is_active = 'Y';
        IF @interval_unit IS NULL
            THROW 58107, 'recurrence_cadence_sno does not reference an active recurrence cadence.', 1;

        IF @interval_unit = 'MONTH'
        BEGIN
            IF @po_generation_day IS NULL OR @po_generation_day NOT BETWEEN 1 AND 31
                THROW 58108, 'po_generation_day (1-31) is required for a month-based recurrence cadence.', 1;
        END
        ELSE
            SET @po_generation_day = NULL;

        IF @service_type_code IS NULL OR @service_type_code NOT IN ('FIXED_RECURRING', 'VARIABLE_RECURRING', 'STATUTORY')
            THROW 58109, 'service_sno must reference an active Fixed, Unfixed or Statutory service.', 1;

        IF @service_type_code = 'FIXED_RECURRING'
            SET @ceiling_amount = NULL;
        ELSE IF @ceiling_amount IS NOT NULL AND @ceiling_amount <= 0
            THROW 58112, 'ceiling_amount must be a positive amount when provided.', 1;

        -- sql/177: advance = Returnable (a deposit the supplier gives back) or Non-Returnable (adjusted/kept). Optional; a Statutory due has none.
        IF @is_statutory = 1
            SELECT @advance_type = NULL, @advance_amount = NULL;
        ELSE
        BEGIN
            IF @advance_type IS NOT NULL AND @advance_type NOT IN ('RETURNABLE', 'NON_RETURNABLE')
                THROW 58113, 'advance_type must be RETURNABLE or NON_RETURNABLE.', 1;
            IF @advance_type IS NULL
                SET @advance_amount = NULL;
            ELSE IF @advance_amount IS NULL OR @advance_amount <= 0
                THROW 58114, 'advance_amount must be a positive amount when an advance type is chosen.', 1;
        END

        -- ── Resolve the ServiceAgreement workflow for this org scope ───────
        DECLARE @workflow_types_id INT, @first_approver VARCHAR(30);
        SELECT @workflow_types_id = wt.workflow_types_id
        FROM dbo.workflow_types wt
        INNER JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
        WHERE wt.com_sno = @com_sno AND wt.div_sno = @div_sno
          AND wt.brn_sno = @brn_sno AND wt.dept_sno = @dept_sno
          AND awm.entity_type = dbo.fn_resolve_approval_entity('ServiceAgreement', @service_type_code)
          AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y');

        IF @workflow_types_id IS NULL
            THROW 58110, 'No ServiceAgreement workflow configuration found for this company/division/branch/department.', 1;

        SELECT @first_approver = JSON_VALUE(s2.value, '$.approver_ecno')
        FROM dbo.vw_workflow_stages AS ws
        CROSS APPLY OPENJSON(ws.stages_json) AS s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) AS s2
        WHERE ws.workflow_types_id = @workflow_types_id
          AND s.[key] = '0' AND s2.[key] = '0';

        IF @first_approver IS NULL
            THROW 58111, 'No approver found for the first stage of the ServiceAgreement workflow.', 1;

        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
        DECLARE @seq  INT;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(agreement_no, 4) AS INT)), 0) + 1
        FROM dbo.service_agreement WITH (UPDLOCK, HOLDLOCK)
        WHERE agreement_no LIKE 'AGR-' + @year + '-%';
        DECLARE @agreement_no VARCHAR(30) = 'AGR-' + @year + '-' + RIGHT('0000' + CAST(@seq AS VARCHAR(4)), 4);

        INSERT INTO dbo.service_agreement (
            agreement_no, com_sno, div_sno, brn_sno, dept_sno, service_sno, vendor_sno,
            qty, rate_amount, rate_uom_sno, recurrence_cadence_sno, po_generation_day, notify_days_before,
            period_start_date, period_end_date, agreement_doc_url, remarks, terms_conditions, ceiling_amount,
            advance_type, advance_amount,
            workflow_types_id, current_approver_id, status, is_active, created_by
        )
        VALUES (
            @agreement_no, @com_sno, @div_sno, @brn_sno, @dept_sno, @service_sno, @vendor_sno,
            @qty, @rate_amount, @rate_uom_sno, @recurrence_cadence_sno, @po_generation_day, @notify_days_before,
            @period_start_date, @period_end_date, @agreement_doc_url, @remarks, @terms_conditions, @ceiling_amount,
            @advance_type, @advance_amount,
            @workflow_types_id, @first_approver, 'P', 'Y', @created_by
        );

        DECLARE @agreement_sno INT = SCOPE_IDENTITY();

        IF @is_statutory = 1
            EXEC dbo.sp_nt_SaveServiceAgreementStatutoryDue @agreement_sno = @agreement_sno, @due_json = @due_json;
        ELSE
        BEGIN
            DECLARE @total_per_cycle DECIMAL(18,2) = ROUND(@rate_amount * @qty, 2), @primary_vendor INT;
            EXEC dbo.sp_nt_SaveServiceAgreementSuppliers
                @agreement_sno = @agreement_sno, @vendors_json = @vendors_json, @fallback_vendor_sno = @vendor_sno,
                @total_amount = @total_per_cycle, @out_primary_vendor_sno = @primary_vendor OUTPUT;
            IF @primary_vendor IS NOT NULL AND @primary_vendor <> @vendor_sno
                UPDATE dbo.service_agreement SET vendor_sno = @primary_vendor WHERE agreement_sno = @agreement_sno;

            EXEC dbo.sp_nt_SaveServiceAgreementStatutory
                @agreement_sno = @agreement_sno, @service_type_code = @service_type_code, @statutory_json = @statutory_json;
        END

        DECLARE @version_no INT;
        EXEC dbo.sp_nt_SnapshotServiceAgreementVersion
            @agreement_sno = @agreement_sno, @action_type = 'SUBMITTED', @submitted_by = @created_by,
            @out_version_no = @version_no OUTPUT;

        INSERT INTO dbo.service_agreement_history (agreement_sno, action_type, status_by, comment, version_no)
        VALUES (@agreement_sno, 'SUBMITTED', @created_by, NULL, @version_no);

        COMMIT TRANSACTION;

        SELECT @agreement_sno AS agreement_sno, @agreement_no AS agreement_no, 'SUCCESS' AS result,
               N'Service agreement submitted for approval.' AS message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

-- ── sp_nt_UpdateServiceAgreement ──
-- ── 6. edit / renew: same rules ─────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateServiceAgreement
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @agreement_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.agreement_sno') AS INT);
        DECLARE @com_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        DECLARE @div_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        DECLARE @brn_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        DECLARE @dept_sno           INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        DECLARE @service_sno        INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.service_sno') AS INT);
        DECLARE @vendor_sno         INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
        DECLARE @qty                DECIMAL(18,4) = TRY_CAST(JSON_VALUE(@jsonInput, '$.qty') AS DECIMAL(18,4));
        DECLARE @rate_amount        DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.rate_amount') AS DECIMAL(18,2));
        DECLARE @rate_uom_sno       INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.rate_uom_sno') AS INT);
        DECLARE @recurrence_cadence_sno INT       = TRY_CAST(JSON_VALUE(@jsonInput, '$.recurrence_cadence_sno') AS INT);
        DECLARE @po_generation_day  SMALLINT      = TRY_CAST(JSON_VALUE(@jsonInput, '$.po_generation_day') AS SMALLINT);
        DECLARE @notify_days_before SMALLINT      = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.notify_days_before') AS SMALLINT), 0);
        DECLARE @period_start_date  DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_start_date') AS DATE);
        DECLARE @period_end_date    DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_end_date') AS DATE);
        DECLARE @agreement_doc_url  NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.agreement_doc_url');
        DECLARE @remarks            NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks');
        DECLARE @terms_conditions   NVARCHAR(MAX) = JSON_VALUE(@jsonInput, '$.terms_conditions');
        DECLARE @ceiling_amount     DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.ceiling_amount') AS DECIMAL(18,2));
        DECLARE @edited_by          VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.edited_by');
        DECLARE @vendors_json       NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.vendors');
        DECLARE @statutory_json     NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.statutory');
        DECLARE @due_json           NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.statutory_due');
        -- sql/177: optional advance paid to the supplier (Fixed / Unfixed only)
        DECLARE @advance_type   VARCHAR(20)   = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.advance_type')))), '');
        DECLARE @advance_amount DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_amount') AS DECIMAL(18,2));

        IF @agreement_sno IS NULL OR @edited_by IS NULL
            THROW 58120, 'agreement_sno and edited_by are required.', 1;

        DECLARE @current_status CHAR(1), @old_period_end DATE;
        SELECT @current_status = status, @old_period_end = period_end_date
        FROM dbo.service_agreement WHERE agreement_sno = @agreement_sno AND is_active = 'Y';
        IF @current_status IS NULL
            THROW 58121, 'Service agreement not found or inactive.', 1;
        IF @current_status NOT IN ('A', 'R', 'X')
            THROW 58122, 'Only an Approved, Rejected or Expired agreement can be edited or renewed (it is currently Pending approval).', 1;

        DECLARE @is_renewal BIT = CASE WHEN @current_status = 'X' THEN 1 ELSE 0 END;

        -- sql/157: the type decides what else is required, so it is read first.
        DECLARE @service_type_code VARCHAR(30);
        SELECT @service_type_code = st.service_type_code
        FROM dbo.service_master sm
        JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
        WHERE sm.service_sno = @service_sno AND sm.is_active = 'Y';
        DECLARE @is_statutory BIT = CASE WHEN @service_type_code = 'STATUTORY' THEN 1 ELSE 0 END;

        IF @is_statutory = 1
            SELECT @vendor_sno = NULL, @vendors_json = NULL, @qty = 1, @rate_uom_sno = NULL, @ceiling_amount = NULL,
                   @agreement_doc_url = ISNULL(NULLIF(LTRIM(RTRIM(@agreement_doc_url)), ''), N'');
        ELSE IF @vendors_json IS NOT NULL AND ISJSON(@vendors_json) = 1
            SET @vendor_sno = ISNULL(TRY_CAST(JSON_VALUE(@vendors_json, '$[0].vendor_sno') AS INT), @vendor_sno);

        IF @com_sno IS NULL OR @div_sno IS NULL OR @brn_sno IS NULL OR @dept_sno IS NULL OR @service_sno IS NULL
           OR (@vendor_sno IS NULL AND @is_statutory = 0)
            THROW 58123, 'com_sno, div_sno, brn_sno, dept_sno, service_sno and at least one supplier are required.', 1;
        IF @qty IS NULL OR @qty <= 0
            THROW 58124, 'qty must be a positive quantity.', 1;
        IF @rate_amount IS NULL OR @rate_amount <= 0
            THROW 58125, 'rate_amount must be a positive amount.', 1;
        IF @period_start_date IS NULL OR @period_end_date IS NULL OR @period_end_date <= @period_start_date
            THROW 58126, 'period_start_date and period_end_date are required, and the period must end after it starts.', 1;
        IF @is_statutory = 0 AND (@agreement_doc_url IS NULL OR LTRIM(RTRIM(@agreement_doc_url)) = '')
            THROW 58127, 'agreement_doc_url is required.', 1;

        IF @is_renewal = 1
        BEGIN
            IF @period_start_date <= @old_period_end
            BEGIN
                DECLARE @renew_msg NVARCHAR(300) = N'A renewal must start after the expired term ended (' + CONVERT(NVARCHAR(10), @old_period_end, 23) + N').';
                THROW 58133, @renew_msg, 1;
            END
            IF @period_end_date < CAST(GETDATE() AS DATE)
                THROW 58134, 'The renewed period has already ended — choose a term that runs beyond today.', 1;
        END

        DECLARE @interval_unit VARCHAR(10);
        SELECT @interval_unit = interval_unit FROM dbo.recurrence_cadence_master WHERE recurrence_cadence_sno = @recurrence_cadence_sno AND is_active = 'Y';
        IF @interval_unit IS NULL
            THROW 58128, 'recurrence_cadence_sno does not reference an active recurrence cadence.', 1;
        IF @interval_unit = 'MONTH'
        BEGIN
            IF @po_generation_day IS NULL OR @po_generation_day NOT BETWEEN 1 AND 31
                THROW 58129, 'po_generation_day (1-31) is required for a month-based recurrence cadence.', 1;
        END
        ELSE
            SET @po_generation_day = NULL;

        IF @service_type_code IS NULL OR @service_type_code NOT IN ('FIXED_RECURRING', 'VARIABLE_RECURRING', 'STATUTORY')
            THROW 58135, 'service_sno must reference an active Fixed, Unfixed or Statutory service.', 1;
        IF @service_type_code = 'FIXED_RECURRING'
            SET @ceiling_amount = NULL;
        ELSE IF @ceiling_amount IS NOT NULL AND @ceiling_amount <= 0
            THROW 58132, 'ceiling_amount must be a positive amount when provided.', 1;

        -- sql/177: advance = Returnable (a deposit the supplier gives back) or Non-Returnable (adjusted/kept). Optional; a Statutory due has none.
        IF @is_statutory = 1
            SELECT @advance_type = NULL, @advance_amount = NULL;
        ELSE
        BEGIN
            IF @advance_type IS NOT NULL AND @advance_type NOT IN ('RETURNABLE', 'NON_RETURNABLE')
                THROW 58136, 'advance_type must be RETURNABLE or NON_RETURNABLE.', 1;
            IF @advance_type IS NULL
                SET @advance_amount = NULL;
            ELSE IF @advance_amount IS NULL OR @advance_amount <= 0
                THROW 58137, 'advance_amount must be a positive amount when an advance type is chosen.', 1;
        END

        DECLARE @workflow_types_id INT, @first_approver VARCHAR(30);
        SELECT @workflow_types_id = wt.workflow_types_id
        FROM dbo.workflow_types wt
        INNER JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
        WHERE wt.com_sno = @com_sno AND wt.div_sno = @div_sno
          AND wt.brn_sno = @brn_sno AND wt.dept_sno = @dept_sno
          AND awm.entity_type = dbo.fn_resolve_approval_entity('ServiceAgreement', @service_type_code)
          AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y');
        IF @workflow_types_id IS NULL
            THROW 58130, 'No ServiceAgreement workflow configuration found for this company/division/branch/department.', 1;

        SELECT @first_approver = JSON_VALUE(s2.value, '$.approver_ecno')
        FROM dbo.vw_workflow_stages AS ws
        CROSS APPLY OPENJSON(ws.stages_json) AS s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) AS s2
        WHERE ws.workflow_types_id = @workflow_types_id AND s.[key] = '0' AND s2.[key] = '0';
        IF @first_approver IS NULL
            THROW 58131, 'No approver found for the first stage of the ServiceAgreement workflow.', 1;

        UPDATE dbo.service_agreement
        SET com_sno = @com_sno, div_sno = @div_sno, brn_sno = @brn_sno, dept_sno = @dept_sno,
            service_sno = @service_sno, vendor_sno = @vendor_sno, qty = @qty, rate_amount = @rate_amount,
            rate_uom_sno = @rate_uom_sno, recurrence_cadence_sno = @recurrence_cadence_sno,
            po_generation_day = @po_generation_day, notify_days_before = @notify_days_before,
            period_start_date = @period_start_date, period_end_date = @period_end_date,
            agreement_doc_url = @agreement_doc_url, remarks = @remarks, terms_conditions = @terms_conditions,
            ceiling_amount = @ceiling_amount, advance_type = @advance_type, advance_amount = @advance_amount,
            workflow_types_id = @workflow_types_id, current_approver_id = @first_approver,
            status = 'P', modified_by = @edited_by, modified_at = GETDATE()
        WHERE agreement_sno = @agreement_sno;

        IF @is_statutory = 1
            EXEC dbo.sp_nt_SaveServiceAgreementStatutoryDue @agreement_sno = @agreement_sno, @due_json = @due_json;
        ELSE
        BEGIN
            DECLARE @total_per_cycle DECIMAL(18,2) = ROUND(@rate_amount * @qty, 2), @primary_vendor INT;
            EXEC dbo.sp_nt_SaveServiceAgreementSuppliers
                @agreement_sno = @agreement_sno, @vendors_json = @vendors_json, @fallback_vendor_sno = @vendor_sno,
                @total_amount = @total_per_cycle, @out_primary_vendor_sno = @primary_vendor OUTPUT;
            IF @primary_vendor IS NOT NULL AND @primary_vendor <> @vendor_sno
                UPDATE dbo.service_agreement SET vendor_sno = @primary_vendor WHERE agreement_sno = @agreement_sno;

            EXEC dbo.sp_nt_SaveServiceAgreementStatutory
                @agreement_sno = @agreement_sno, @service_type_code = @service_type_code, @statutory_json = @statutory_json;
        END

        DECLARE @edit_action VARCHAR(20) = CASE WHEN @is_renewal = 1 THEN 'RENEWED' ELSE 'RESUBMITTED' END;
        DECLARE @version_no INT;
        EXEC dbo.sp_nt_SnapshotServiceAgreementVersion
            @agreement_sno = @agreement_sno, @action_type = @edit_action, @submitted_by = @edited_by,
            @out_version_no = @version_no OUTPUT;

        INSERT INTO dbo.service_agreement_history (agreement_sno, action_type, status_by, comment, version_no)
        VALUES (@agreement_sno, @edit_action, @edited_by, NULL, @version_no);

        COMMIT TRANSACTION;

        SELECT @agreement_sno AS agreement_sno, @version_no AS version_no, 'SUCCESS' AS result,
               CASE WHEN @is_renewal = 1 THEN N'Service agreement renewed and submitted for approval.'
                    ELSE N'Service agreement updated and resubmitted for approval.' END AS message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

-- ── sp_nt_SnapshotServiceAgreementVersion ──
-- ── 7. every version keeps the due block too ────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_SnapshotServiceAgreementVersion
    @agreement_sno INT,
    @action_type VARCHAR(20),
    @submitted_by VARCHAR(30),
    @submitted_at DATETIME = NULL,
    @outcome VARCHAR(10) = 'PENDING',
    @note NVARCHAR(300) = NULL,
    @out_version_no INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @terms NVARCHAR(MAX) = (
        SELECT sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,
               sa.service_sno, sm.service_name, st.service_type_code, st.service_type_name,
               sa.qty, sa.rate_amount, sa.rate_uom_sno, um.uom_name AS rate_uom_name,
               sa.recurrence_cadence_sno, rc.cadence_name, sa.po_generation_day, sa.notify_days_before,
               sa.period_start_date, sa.period_end_date, sa.agreement_doc_url,
               sa.remarks, sa.terms_conditions, sa.ceiling_amount, sa.advance_type, sa.advance_amount,
               (
                   SELECT v.vendor_sno, kv.company_name AS vendor_name, v.share_amount, v.share_pct
                   FROM dbo.service_agreement_vendor v
                   LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
                   WHERE v.agreement_sno = sa.agreement_sno
                   ORDER BY v.sort_order, v.agreement_vendor_sno
                   FOR JSON PATH
               ) AS suppliers,
               JSON_QUERY((SELECT s.facility_type, s.facility_ref_no, s.sanctioned_amount, s.drawing_power,
                          s.rate_type, s.benchmark_rate_pct, s.spread_pct, s.interest_rate_pct,
                          s.benchmark_name, s.disbursed_amount, s.disbursement_date, s.interest_payment_day, s.day_count_basis
                   FROM dbo.service_agreement_statutory s
                   WHERE s.agreement_sno = sa.agreement_sno
                   FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS statutory,
               -- sql/157
               JSON_QUERY((SELECT d.kind, d.amount_type, d.payee_sno, y.payee_name, d.reference_no
                   FROM dbo.service_agreement_statutory_due d
                   LEFT JOIN dbo.statutory_payee y ON y.payee_sno = d.payee_sno
                   WHERE d.agreement_sno = sa.agreement_sno AND d.is_active = 'Y'
                   FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS statutory_due
        FROM dbo.service_agreement sa
        JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
        JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
        LEFT JOIN dbo.uom_master um ON um.uom_sno = sa.rate_uom_sno
        LEFT JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = sa.recurrence_cadence_sno
        WHERE sa.agreement_sno = @agreement_sno
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );

    IF @terms IS NULL
        THROW 58180, 'Cannot snapshot: agreement not found.', 1;

    DECLARE @version_no INT =
        ISNULL((SELECT MAX(version_no) FROM dbo.service_agreement_version WITH (UPDLOCK, HOLDLOCK) WHERE agreement_sno = @agreement_sno), 0) + 1;

    UPDATE dbo.service_agreement_version
    SET superseded_at = GETDATE()
    WHERE agreement_sno = @agreement_sno AND superseded_at IS NULL;

    INSERT INTO dbo.service_agreement_version (
        agreement_sno, version_no, action_type, outcome, period_start_date, period_end_date,
        terms_json, note, submitted_by, submitted_at
    )
    SELECT @agreement_sno, @version_no, @action_type, @outcome, sa.period_start_date, sa.period_end_date,
           @terms, @note, @submitted_by, ISNULL(@submitted_at, GETDATE())
    FROM dbo.service_agreement sa
    WHERE sa.agreement_sno = @agreement_sno;

    SET @out_version_no = @version_no;
END;
GO

-- ── sp_nt_GetServiceAgreements ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServiceAgreements
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @com_sno INT = NULL, @div_sno INT = NULL, @brn_sno INT = NULL, @dept_sno INT = NULL, @status CHAR(1) = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @com_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        SET @div_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        SET @brn_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        SET @dept_sno = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        SET @status   = JSON_VALUE(@jsonInput, '$.status');
    END

    SELECT sa.agreement_sno, sa.agreement_no, sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,
           sa.service_sno, sm.service_name, st.service_type_code, st.service_type_name,
           sa.vendor_sno, k.company_name AS vendor_name,
           (
               SELECT v.vendor_sno, kv.company_name AS vendor_name, v.share_amount, v.share_pct
               FROM dbo.service_agreement_vendor v
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
               WHERE v.agreement_sno = sa.agreement_sno
               ORDER BY v.sort_order, v.agreement_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           (SELECT COUNT(*) FROM dbo.service_agreement_vendor v WHERE v.agreement_sno = sa.agreement_sno) AS supplier_count,
           sa.qty, sa.rate_amount, sa.rate_uom_sno, um.uom_name AS rate_uom_name,
           sa.recurrence_cadence_sno, rc.cadence_name, rc.interval_unit, rc.interval_value,
           sa.po_generation_day, sa.notify_days_before,
           sa.period_start_date, sa.period_end_date, sa.agreement_doc_url, sa.remarks, sa.terms_conditions,
           sa.ceiling_amount, sa.advance_type, sa.advance_amount,
           stt.facility_type, stt.facility_ref_no, stt.sanctioned_amount, stt.drawing_power,
           stt.rate_type, stt.benchmark_rate_pct, stt.spread_pct, stt.interest_rate_pct,
           stt.benchmark_name, stt.disbursed_amount, stt.disbursement_date, stt.interest_payment_day, stt.day_count_basis,
           (SELECT MAX(ver.version_no) FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno) AS version_no,
           (SELECT COUNT(*) FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno AND ver.action_type = 'RENEWED') AS renewal_count,
           sa.current_approver_id, sa.status, sa.created_by, sa.created_at
    FROM dbo.service_agreement sa
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.uom_master um ON um.uom_sno = sa.rate_uom_sno
    LEFT JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = sa.recurrence_cadence_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    WHERE sa.is_active = 'Y'
      AND (@com_sno IS NULL OR sa.com_sno = @com_sno)
      AND (@div_sno IS NULL OR sa.div_sno = @div_sno)
      AND (@brn_sno IS NULL OR sa.brn_sno = @brn_sno)
      AND (@dept_sno IS NULL OR sa.dept_sno = @dept_sno)
      AND (@status IS NULL OR sa.status = @status)
    ORDER BY sa.agreement_sno DESC;
END;
GO

-- ── sp_nt_GetServiceAgreementsForApproval ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServiceAgreementsForApproval
    @Ecno VARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT sa.agreement_sno, sa.agreement_no, sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,
           sa.service_sno, sm.service_name, st.service_type_code, st.service_type_name,
           sa.vendor_sno, k.company_name AS vendor_name,
           (
               SELECT v.vendor_sno, kv.company_name AS vendor_name, v.share_amount, v.share_pct
               FROM dbo.service_agreement_vendor v
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
               WHERE v.agreement_sno = sa.agreement_sno
               ORDER BY v.sort_order, v.agreement_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           sa.qty, sa.rate_amount, sa.rate_uom_sno, um.uom_name AS rate_uom_name,
           sa.recurrence_cadence_sno, rc.cadence_name,
           sa.po_generation_day, sa.notify_days_before,
           sa.period_start_date, sa.period_end_date, sa.agreement_doc_url, sa.remarks, sa.terms_conditions,
           sa.ceiling_amount, sa.advance_type, sa.advance_amount,
           stt.facility_type, stt.facility_ref_no, stt.sanctioned_amount, stt.drawing_power,
           stt.rate_type, stt.benchmark_rate_pct, stt.spread_pct, stt.interest_rate_pct,
           stt.benchmark_name, stt.disbursed_amount, stt.disbursement_date, stt.interest_payment_day, stt.day_count_basis,
           cv.cur_version AS version_no,
           (SELECT ver.action_type FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno AND ver.version_no = cv.cur_version) AS submit_action,
           (SELECT ver.terms_json FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno AND ver.version_no = cv.cur_version - 1) AS prev_terms_json,
           sa.current_approver_id, sa.status, sa.created_by, sa.created_at,
           (
               SELECT TOP 8 h.action_type, h.status_by, h.comment, h.created_at
               FROM dbo.service_agreement_history h
               WHERE h.agreement_sno = sa.agreement_sno
               ORDER BY h.history_sno DESC
               FOR JSON PATH
           ) AS history_json,
           (
               SELECT ws.stage_order_json
               FROM dbo.workflow_stage ws
               WHERE ws.workflow_types_id = sa.workflow_types_id AND ws.is_active = 'Y'
           ) AS stage_order_json
    FROM dbo.service_agreement sa
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.uom_master um ON um.uom_sno = sa.rate_uom_sno
    LEFT JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = sa.recurrence_cadence_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    OUTER APPLY (SELECT MAX(ver.version_no) AS cur_version FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno) cv
    WHERE sa.is_active = 'Y' AND sa.status = 'P' AND sa.current_approver_id = @Ecno
    ORDER BY sa.agreement_sno DESC;
END;
GO

-- ── sp_nt_GetServiceAgreementHistory ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServiceAgreementHistory
    @agreement_sno INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT sa.agreement_sno, sa.agreement_no, sa.status, sm.service_name, st.service_type_code, sa.advance_type, sa.advance_amount,
           (
               SELECT ver.version_no, ver.action_type, ver.outcome, ver.period_start_date, ver.period_end_date,
                      ver.submitted_by, ver.submitted_at, ver.decided_at, ver.superseded_at, ver.note,
                      JSON_QUERY(ver.terms_json) AS terms,
                      (
                          SELECT h.action_type, h.status_by, h.comment, h.created_at
                          FROM dbo.service_agreement_history h
                          WHERE h.agreement_sno = ver.agreement_sno AND ISNULL(h.version_no, 1) = ver.version_no
                          ORDER BY h.history_sno
                          FOR JSON PATH
                      ) AS events
               FROM dbo.service_agreement_version ver
               WHERE ver.agreement_sno = sa.agreement_sno
               ORDER BY ver.version_no DESC
               FOR JSON PATH
           ) AS versions_json,
           (
               SELECT c.cycle_sno, c.billing_period_start, c.qty, c.rate_amount, c.discount_pct, c.gst_pct,
                      c.net_cost, c.status, c.entered_by, c.entered_at,
                      (
                          SELECT cv.vendor_sno, kv.company_name AS vendor_name, cv.share_pct, cv.rate_amount,
                                 cv.net_cost, cv.po_basic_sno, po2.po_df_no AS po_no, po2.advance_type AS po_advance_type, po2.advance_amount AS po_advance_amount
                          FROM dbo.service_po_cycle_vendor cv
                          LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = cv.vendor_sno
                          LEFT JOIN dbo.po_request_info po2 ON po2.po_basic_sno = cv.po_basic_sno
                          WHERE cv.cycle_sno = c.cycle_sno
                          ORDER BY cv.cycle_vendor_sno
                          FOR JSON PATH
                      ) AS suppliers
               FROM dbo.service_po_cycle c
               WHERE c.agreement_sno = sa.agreement_sno
               ORDER BY c.billing_period_start DESC, c.cycle_sno DESC
               FOR JSON PATH
           ) AS cycles_json
    FROM dbo.service_agreement sa
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    WHERE sa.agreement_sno = @agreement_sno;
END;
GO

-- ── sp_nt_GetServicePoCycles ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServicePoCycles
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @com_sno INT = NULL, @div_sno INT = NULL, @brn_sno INT = NULL, @dept_sno INT = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @com_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        SET @div_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        SET @brn_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        SET @dept_sno = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
    END

    SELECT spc.cycle_sno, spc.agreement_sno, sa.agreement_no,
           spc.com_sno, spc.div_sno, spc.brn_sno, spc.dept_sno,
           sm.service_name, st.service_type_code, st.service_type_name,
           k.company_name AS vendor_name,
           (
               SELECT cv.vendor_sno, kv.company_name AS vendor_name, cv.share_pct, cv.rate_amount, cv.net_cost,
                      cv.po_basic_sno, po2.po_df_no AS po_no, po2.advance_type AS po_advance_type, po2.advance_amount AS po_advance_amount
               FROM dbo.service_po_cycle_vendor cv
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = cv.vendor_sno
               LEFT JOIN dbo.po_request_info po2 ON po2.po_basic_sno = cv.po_basic_sno
               WHERE cv.cycle_sno = spc.cycle_sno
               ORDER BY cv.cycle_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           (
               SELECT v.vendor_sno, kv.company_name AS vendor_name, v.share_amount, v.share_pct
               FROM dbo.service_agreement_vendor v
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
               WHERE v.agreement_sno = spc.agreement_sno
               ORDER BY v.sort_order, v.agreement_vendor_sno
               FOR JSON PATH
           ) AS agreement_vendors_json,
           spc.billing_period_start, spc.qty, spc.rate_amount, spc.discount_pct, spc.gst_pct, spc.net_cost,
           sa.ceiling_amount, sa.advance_type, sa.advance_amount, spc.status, spc.current_approver_id,
           stt.facility_type, stt.rate_type, stt.interest_rate_pct, stt.sanctioned_amount,
           spc.po_basic_sno, po.po_df_no AS po_no, po.po_date,
           spc.entered_by, spc.entered_at, spc.created_at
    FROM dbo.service_po_cycle spc
    JOIN dbo.service_agreement sa ON sa.agreement_sno = spc.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = spc.po_basic_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    WHERE (@com_sno IS NULL OR spc.com_sno = @com_sno)
      AND (@div_sno IS NULL OR spc.div_sno = @div_sno)
      AND (@brn_sno IS NULL OR spc.brn_sno = @brn_sno)
      AND (@dept_sno IS NULL OR spc.dept_sno = @dept_sno)
    ORDER BY spc.cycle_sno DESC;
END;
GO

-- ── sp_nt_GetServicePoCyclesForApproval ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServicePoCyclesForApproval
    @Ecno VARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT spc.cycle_sno, spc.agreement_sno, sa.agreement_no,
           sm.service_name, st.service_type_code, st.service_type_name,
           k.company_name AS vendor_name,
           (
               SELECT cv.vendor_sno, kv.company_name AS vendor_name, cv.share_pct, cv.rate_amount, cv.net_cost
               FROM dbo.service_po_cycle_vendor cv
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = cv.vendor_sno
               WHERE cv.cycle_sno = spc.cycle_sno
               ORDER BY cv.cycle_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           spc.billing_period_start, spc.qty, spc.rate_amount, spc.discount_pct, spc.gst_pct, spc.net_cost,
           sa.ceiling_amount, sa.advance_type, sa.advance_amount, spc.status, spc.current_approver_id, spc.entered_by, spc.entered_at, spc.remarks,
           (
               SELECT TOP 8 h.action_type, h.status_by, h.comment, h.created_at
               FROM dbo.service_po_cycle_history h
               WHERE h.cycle_sno = spc.cycle_sno
               ORDER BY h.history_sno DESC
               FOR JSON PATH
           ) AS history_json,
           stt.facility_type, stt.rate_type, stt.interest_rate_pct, stt.sanctioned_amount,
           (
               SELECT ws.stage_order_json
               FROM dbo.workflow_stage ws
               WHERE ws.workflow_types_id = spc.workflow_types_id AND ws.is_active = 'Y'
           ) AS stage_order_json
    FROM dbo.service_po_cycle spc
    JOIN dbo.service_agreement sa ON sa.agreement_sno = spc.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    WHERE spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno
    ORDER BY spc.cycle_sno DESC;
END;
GO

-- ── sp_nt_ApproveServicePoCycle ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproveServicePoCycle
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF ISJSON(@jsonInput) = 0
        BEGIN
            RAISERROR('Invalid JSON format for @jsonInput', 16, 1);
            RETURN;
        END

        DECLARE @cycle_sno       INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.cycle_sno') AS INT),
                @comments        VARCHAR(200)  = JSON_VALUE(@jsonInput, '$.comments'),
                @approval_stages NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.approval_stages'),
                @approved_by     VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.approved_by'),
                @action          VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.action'),
                @send_back_to    VARCHAR(30)   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.send_back_to'))), '');

        IF @cycle_sno IS NULL
        BEGIN
            RAISERROR('cycle_sno is required.', 16, 1);
            RETURN;
        END

        IF @action IS NULL OR LTRIM(RTRIM(LOWER(@action))) NOT IN ('approve', 'reject', 'forward', 'send_back')
        BEGIN
            RAISERROR('Invalid action. Must be ''approve'', ''reject'', ''forward'' or ''send_back''.', 16, 1);
            RETURN;
        END
        SET @action = LOWER(LTRIM(RTRIM(@action)));

        IF @approval_stages IS NULL OR ISJSON(@approval_stages) = 0
        BEGIN
            RAISERROR('Invalid or missing approval_stages in JSON', 16, 1);
            RETURN;
        END

        IF @approved_by IS NULL OR LTRIM(RTRIM(@approved_by)) = ''
        BEGIN
            RAISERROR('Approver EC number is required.', 16, 1);
            RETURN;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.service_po_cycle WHERE cycle_sno = @cycle_sno AND status = 'PENDING_APPROVAL')
        BEGIN
            RAISERROR('Service PO cycle not found or not awaiting approval.', 16, 1);
            RETURN;
        END

        BEGIN TRANSACTION;

        CREATE TABLE #po_approval_stages (
            seq_no INT, approver_ecno VARCHAR(30), stage VARCHAR(100),
            required_approvals VARCHAR(10), is_mandatory CHAR(1), escalation_hours VARCHAR(10),
            approver_condition VARCHAR(200), next_approver_ecno VARCHAR(30),
            can_forward CHAR(1), can_backward CHAR(1), can_edit_data CHAR(1)
        );

        INSERT INTO #po_approval_stages (
            seq_no, approver_ecno, stage, required_approvals, is_mandatory,
            escalation_hours, approver_condition, next_approver_ecno,
            can_forward, can_backward, can_edit_data
        )
        SELECT
            CAST(ojBase.[key] AS INT),
            JSON_VALUE(ojBase.[value], '$.approver_ecno'),
            JSON_VALUE(ojBase.[value], '$.stage'),
            JSON_VALUE(ojBase.[value], '$.required_approvals'),
            JSON_VALUE(ojBase.[value], '$.is_mandatory'),
            JSON_VALUE(ojBase.[value], '$.escalation_hours'),
            JSON_VALUE(ojBase.[value], '$.approver_condition'),
            JSON_VALUE(ojBase.[value], '$.next_approver_ecno'),
            JSON_VALUE(ojBase.[value], '$.can_forward'),
            JSON_VALUE(ojBase.[value], '$.can_backward'),
            JSON_VALUE(ojBase.[value], '$.can_edit_data')
        FROM OPENJSON(@approval_stages) AS ojBase;


        -- ── Forward / send back (sql/122) ─────────────────────────────────────
        -- Forward hands the item to the NEXT approver in the workflow without
        -- approving it; send back returns it to an EARLIER approver (who then
        -- approves it onward again). Both need the stage's can_forward /
        -- can_backward flag, and only the current approver may use them. The
        -- stage list is read from the workflow itself, not trusted from the client.
        IF @action IN ('forward', 'send_back')
        BEGIN
            DECLARE @fs_json NVARCHAR(MAX) = (
                SELECT TOP 1 ws.stage_order_json
                FROM dbo.workflow_stage ws
                JOIN dbo.service_po_cycle t ON t.workflow_types_id = ws.workflow_types_id
                WHERE t.cycle_sno = @cycle_sno AND ws.is_active = 'Y'
            );
            IF @fs_json IS NULL OR ISJSON(@fs_json) = 0 SET @fs_json = @approval_stages;

            DECLARE @fs TABLE (seq_no INT, approver_ecno VARCHAR(30), stage VARCHAR(100), can_forward CHAR(1), can_backward CHAR(1));
            INSERT INTO @fs (seq_no, approver_ecno, stage, can_forward, can_backward)
            SELECT CAST(j.[key] AS INT), JSON_VALUE(j.[value], '$.approver_ecno'), JSON_VALUE(j.[value], '$.stage'),
                   JSON_VALUE(j.[value], '$.can_forward'), JSON_VALUE(j.[value], '$.can_backward')
            FROM OPENJSON(@fs_json) j;

            IF NOT EXISTS (SELECT 1 FROM dbo.service_po_cycle WHERE cycle_sno = @cycle_sno AND status = 'PENDING_APPROVAL' AND current_approver_id = @approved_by)
            BEGIN
                RAISERROR('Only the current approver can forward or send back this cycle.', 16, 1);
                RETURN;
            END

            DECLARE @cur_seq INT = (SELECT MIN(seq_no) FROM @fs WHERE approver_ecno = @approved_by);
            IF @cur_seq IS NULL
            BEGIN
                RAISERROR('You are not an approver in this cycle''s workflow.', 16, 1);
                RETURN;
            END

            DECLARE @target VARCHAR(30) = NULL;
            IF @action = 'forward'
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM @fs WHERE seq_no = @cur_seq AND can_forward = 'Y')
                BEGIN
                    RAISERROR('Forwarding is not enabled for your approval stage.', 16, 1);
                    RETURN;
                END
                SELECT TOP 1 @target = approver_ecno FROM @fs WHERE seq_no > @cur_seq ORDER BY seq_no;
                IF @target IS NULL
                BEGIN
                    RAISERROR('There is no later approver to forward this to.', 16, 1);
                    RETURN;
                END
            END
            ELSE
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM @fs WHERE seq_no = @cur_seq AND can_backward = 'Y')
                BEGIN
                    RAISERROR('Sending back is not enabled for your approval stage.', 16, 1);
                    RETURN;
                END
                IF @send_back_to IS NULL OR NOT EXISTS (SELECT 1 FROM @fs WHERE approver_ecno = @send_back_to AND seq_no < @cur_seq)
                BEGIN
                    RAISERROR('Choose an earlier approver in the workflow to send this back to.', 16, 1);
                    RETURN;
                END
                IF @comments IS NULL OR LTRIM(RTRIM(@comments)) = ''
                BEGIN
                    RAISERROR('A reason is required when sending back.', 16, 1);
                    RETURN;
                END
                SET @target = @send_back_to;
            END

            DECLARE @fs_note NVARCHAR(500) = CASE WHEN @action = 'forward' THEN N'Forwarded to ' ELSE N'Sent back to ' END + @target
                + CASE WHEN NULLIF(LTRIM(RTRIM(@comments)), '') IS NULL THEN N'' ELSE N': ' + LTRIM(RTRIM(@comments)) END;

            INSERT INTO dbo.service_po_cycle_history (cycle_sno, action_type, status_by, comment)
            VALUES (@cycle_sno, CASE WHEN @action = 'forward' THEN 'FORWARDED' ELSE 'SENT_BACK' END, @approved_by, @fs_note);

            UPDATE dbo.service_po_cycle SET current_approver_id = @target WHERE cycle_sno = @cycle_sno;

            -- The new holder must be told even if they were notified about this item earlier in its life.
            UPDATE dbo.approval_notice_log SET status = 'FAILED', error_message = N'Re-notify after ' + @action, modified_at = GETDATE()
            WHERE entity_type = 'ServicePO' AND entity_id = @cycle_sno AND approver_ecno = @target AND status = 'SENT';

            DROP TABLE #po_approval_stages;
            COMMIT TRANSACTION;
            SELECT CASE WHEN @action = 'forward' THEN 'FORWARDED' ELSE 'SENT_BACK' END AS result,
                   @cycle_sno AS cycle_sno, @approved_by AS actioned_by, @target AS next_approver;
            RETURN;
        END

        IF @action = 'reject'
        BEGIN
            INSERT INTO dbo.service_po_cycle_history (cycle_sno, action_type, status_by, comment)
            VALUES (@cycle_sno, 'REJECTED', @approved_by, @comments);

            UPDATE dbo.service_po_cycle SET status = 'REJECTED', current_approver_id = NULL WHERE cycle_sno = @cycle_sno;

            DROP TABLE #po_approval_stages;
            COMMIT TRANSACTION;
            SELECT 'REJECTED' AS result, @cycle_sno AS cycle_sno, @approved_by AS rejected_by, GETDATE() AS rejected_on;
            RETURN;
        END

        DECLARE @next_current_approver VARCHAR(30);
        SELECT @next_current_approver = next_stage.approver_ecno
        FROM (
            SELECT approver_ecno, LEAD(approver_ecno, 1, NULL) OVER (ORDER BY seq_no) AS next_approver_ecno
            FROM #po_approval_stages
        ) current_stage
        LEFT JOIN #po_approval_stages next_stage ON next_stage.approver_ecno = current_stage.next_approver_ecno
        WHERE current_stage.approver_ecno = @approved_by;

        INSERT INTO dbo.service_po_cycle_history (cycle_sno, action_type, status_by, comment)
        VALUES (@cycle_sno, 'APPROVED', @approved_by, @comments);

        UPDATE dbo.service_po_cycle SET current_approver_id = @next_current_approver WHERE cycle_sno = @cycle_sno;

        DECLARE @out_po_basic_sno INT = NULL, @out_po_no VARCHAR(50) = NULL, @po_details_json NVARCHAR(MAX) = NULL;

        IF @next_current_approver IS NULL
        BEGIN
            -- ── Final stage: raise ONE PO PER SUPPLIER in the cycle's split (sql/88) ──
            DECLARE @agreement_sno INT, @pr_basic_sno INT, @qty DECIMAL(18,4),
                    @discount_pct DECIMAL(5,2), @gst_pct DECIMAL(5,2),
                    @com_sno INT, @div_sno INT, @brn_sno INT, @dept_sno INT,
                    @service_sno INT, @service_name NVARCHAR(150), @rate_uom_sno INT, @agreement_no VARCHAR(30),
                    @service_type_sno INT, @period_end DATE;
            -- sql/177: the agreement's advance goes onto every PO raised for it; with several suppliers each PO carries its share
            -- (the last supplier takes the rounding remainder, so the shares always add back to the agreement's advance).
            DECLARE @adv_type VARCHAR(20), @adv_amount DECIMAL(18,2), @adv_assigned DECIMAL(18,2) = 0, @cv_adv DECIMAL(18,2), @last_cv_sno INT;

            SELECT @agreement_sno = spc.agreement_sno, @pr_basic_sno = spc.pr_basic_sno, @qty = spc.qty,
                   @discount_pct = ISNULL(spc.discount_pct, 0), @gst_pct = ISNULL(spc.gst_pct, 0),
                   @com_sno = spc.com_sno, @div_sno = spc.div_sno, @brn_sno = spc.brn_sno, @dept_sno = spc.dept_sno
            FROM dbo.service_po_cycle spc
            WHERE spc.cycle_sno = @cycle_sno;

            SELECT @service_sno = sa.service_sno, @rate_uom_sno = sa.rate_uom_sno,
                   @agreement_no = sa.agreement_no, @period_end = sa.period_end_date,
                   @service_name = sm.service_name, @service_type_sno = sm.service_type_sno,
                   @adv_type = sa.advance_type, @adv_amount = sa.advance_amount
            FROM dbo.service_agreement sa
            JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
            WHERE sa.agreement_sno = @agreement_sno;

            -- Defensive: a cycle with no split rows (none should exist after sql/88's
            -- backfill) falls back to the agreement's primary supplier at 100%.
            IF NOT EXISTS (SELECT 1 FROM dbo.service_po_cycle_vendor WHERE cycle_sno = @cycle_sno)
                INSERT INTO dbo.service_po_cycle_vendor (cycle_sno, vendor_sno, share_pct, rate_amount, net_cost)
                SELECT spc.cycle_sno, sa.vendor_sno, 100, spc.rate_amount, spc.net_cost
                FROM dbo.service_po_cycle spc
                JOIN dbo.service_agreement sa ON sa.agreement_sno = spc.agreement_sno
                WHERE spc.cycle_sno = @cycle_sno;

            DECLARE @supplier_count INT = (SELECT COUNT(*) FROM dbo.service_po_cycle_vendor WHERE cycle_sno = @cycle_sno);
            DECLARE @po_list VARCHAR(500) = '';
            DECLARE @cv_sno INT, @cv_vendor INT, @cv_rate DECIMAL(18,2), @cv_net DECIMAL(18,2), @cv_pct DECIMAL(9,6);
            DECLARE @new_po_sno INT, @new_po_no VARCHAR(50), @po_seq INT;
            DECLARE @po_year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));

            DECLARE po_cur CURSOR LOCAL FAST_FORWARD FOR
                SELECT cycle_vendor_sno, vendor_sno, rate_amount, net_cost, share_pct
                FROM dbo.service_po_cycle_vendor
                WHERE cycle_sno = @cycle_sno
                ORDER BY cycle_vendor_sno;

            SELECT @last_cv_sno = MAX(cycle_vendor_sno) FROM dbo.service_po_cycle_vendor WHERE cycle_sno = @cycle_sno;

            OPEN po_cur;
            FETCH NEXT FROM po_cur INTO @cv_sno, @cv_vendor, @cv_rate, @cv_net, @cv_pct;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                SELECT @po_seq = ISNULL(MAX(TRY_CAST(RIGHT(po_df_no, 4) AS INT)), 0) + 1
                FROM dbo.po_request_info WITH (UPDLOCK, HOLDLOCK)
                WHERE po_df_no LIKE 'SVO-' + @po_year + '-%';
                SET @new_po_no = 'SVO-' + @po_year + '-' + RIGHT('0000' + CAST(@po_seq AS VARCHAR(4)), 4);

                SET @cv_adv = CASE WHEN @adv_type IS NULL OR @adv_amount IS NULL THEN NULL
                                   WHEN @cv_sno = @last_cv_sno THEN @adv_amount - @adv_assigned
                                   ELSE ROUND(@adv_amount * @cv_pct / 100.0, 2) END;
                IF @cv_adv IS NOT NULL AND @cv_adv <= 0 SET @cv_adv = NULL;
                SET @adv_assigned = @adv_assigned + ISNULL(@cv_adv, 0);

                INSERT INTO dbo.po_request_info (
                    vendor_sno, brn_sno, dept_sno, com_sno, div_sno, budget_sno, budget_code, pr_basic_sno,
                    po_date, required_date, purpose, terms_conditions, delivery_address,
                    is_active, workflow_types_id, current_approver_id, status, po_df_no, service_type_sno,
                    advance_type, advance_amount
                )
                VALUES (
                    @cv_vendor, @brn_sno, @dept_sno, @com_sno, @div_sno, NULL, NULL, @pr_basic_sno,
                    CAST(GETDATE() AS DATE), @period_end,
                    N'Recurring service PO — Agreement ' + @agreement_no + N' (' + @service_name + N')'
                        + CASE WHEN @supplier_count > 1
                               THEN N' — ' + CONVERT(NVARCHAR(12), CAST(@cv_pct AS DECIMAL(9,2))) + N'% share'
                               ELSE N'' END,
                    dbo.fn_nt_DefaultTermsText(@com_sno, @div_sno, @brn_sno, @dept_sno), NULL,
                    'Y', NULL, NULL, 'A', @new_po_no, @service_type_sno,
                    CASE WHEN @cv_adv IS NULL THEN NULL ELSE @adv_type END, @cv_adv
                );
                SET @new_po_sno = SCOPE_IDENTITY();

                INSERT INTO dbo.po_item_details (
                    po_basic_sno, pr_item_sno, service_sno, prod_name, specification,
                    qty, unit, unit_name, agreed_unit_price, total_cost, discount_pct, tax_pct, net_cost,
                    remarks, po_section, created_by, created_date, is_active
                )
                SELECT
                    @new_po_sno, NULL, @service_sno, sm.service_name, '',
                    @qty, @rate_uom_sno, um.uom_name, @cv_rate, @cv_rate * @qty, @discount_pct, @gst_pct, @cv_net,
                    NULL, 'SERVICE', @approved_by, GETDATE(), '1'
                FROM dbo.service_master sm
                LEFT JOIN dbo.uom_master um ON um.uom_sno = @rate_uom_sno
                WHERE sm.service_sno = @service_sno;

                INSERT INTO dbo.po_history_data (po_basic_sno, action_type, status_by, comment, is_active)
                VALUES (@new_po_sno, 'APPROVED_ISSUED', @approved_by, N'Issued after Service PO cycle approval (Agreement ' + @agreement_no + N').', 'Y');

                UPDATE dbo.service_po_cycle_vendor SET po_basic_sno = @new_po_sno WHERE cycle_vendor_sno = @cv_sno;

                -- The first PO is the "primary" one kept on the cycle / recurring log
                IF @out_po_basic_sno IS NULL
                BEGIN
                    SET @out_po_basic_sno = @new_po_sno;
                    SET @out_po_no = @new_po_no;
                END
                SET @po_list = @po_list + CASE WHEN @po_list = '' THEN '' ELSE ',' END + CAST(@new_po_sno AS VARCHAR(20));

                FETCH NEXT FROM po_cur INTO @cv_sno, @cv_vendor, @cv_rate, @cv_net, @cv_pct;
            END
            CLOSE po_cur;
            DEALLOCATE po_cur;

            UPDATE dbo.service_po_cycle SET status = 'GENERATED', po_basic_sno = @out_po_basic_sno WHERE cycle_sno = @cycle_sno;

            UPDATE dbo.service_agreement_recurring_pr_log
            SET po_basic_sno = @out_po_basic_sno, po_no = @out_po_no
            WHERE agreement_sno = @agreement_sno AND pr_basic_sno = @pr_basic_sno;

            -- One PDF-ready object per PO raised this cycle (usually one, or one
            -- per supplier on a split cycle) — same po_header/vendor/po_items
            -- shape sp_nt_ApproveSupplierQuotation returns, so the frontend can
            -- reuse the regular Purchase Order's PDF renderer unchanged.
            SET @po_details_json = (
                SELECT
                    po.po_basic_sno,
                    JSON_QUERY((
                        SELECT po.po_basic_sno, po.po_df_no,
                               CONVERT(VARCHAR(23), po.po_date, 126) AS po_date,
                               po.terms_conditions, po.advance_type, po.advance_amount,
                               vadr.com_sno, vadr.com_name, ISNULL(vadr.logo, '') AS com_logo,
                               vadr.company_address, vadr.branch_address,
                               vadr.brn_name, vadr.dept_name
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    )) AS po_header,
                    JSON_QUERY((
                        SELECT k.kyc_basic_info_sno AS vendor_sno, k.company_name AS vendor_name,
                               k.kyc_address AS vendor_address, k.gst_no
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    )) AS vendor,
                    JSON_QUERY((
                        SELECT pid.prod_name, pid.specification, pid.qty, pid.unit AS uom_sno,
                               um.uom_name, pid.agreed_unit_price, pid.discount_pct, pid.tax_pct,
                               pid.total_cost, pid.net_cost
                        FROM dbo.po_item_details pid
                        LEFT JOIN dbo.uom_master um ON um.uom_sno = pid.unit
                        WHERE pid.po_basic_sno = po.po_basic_sno AND pid.is_active = 1
                        FOR JSON PATH
                    )) AS po_items
                FROM dbo.po_request_info po
                INNER JOIN dbo.vw_ActiveDeptRecords vadr
                    ON vadr.brn_sno = po.brn_sno AND vadr.dept_sno = po.dept_sno
                LEFT JOIN dbo.vw_get_all_kyc_info k ON k.kyc_basic_info_sno = po.vendor_sno
                WHERE po.po_basic_sno IN (SELECT TRY_CAST(value AS INT) FROM STRING_SPLIT(@po_list, ','))
                FOR JSON PATH
            );
        END

        DROP TABLE #po_approval_stages;
        COMMIT TRANSACTION;

        SELECT
            'SUCCESS' AS result, @cycle_sno AS cycle_sno, @approved_by AS approved_by, GETDATE() AS approved_on,
            ISNULL(@next_current_approver, 'FINAL_STAGE') AS next_approver,
            @out_po_basic_sno AS po_basic_sno, @out_po_no AS po_no,
            @po_list AS po_basic_snos, @supplier_count AS po_count,
            @po_details_json AS po_details;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF OBJECT_ID('tempdb..#po_approval_stages') IS NOT NULL DROP TABLE #po_approval_stages;
        SELECT 'ERROR' AS result, ERROR_NUMBER() AS error_number, ERROR_MESSAGE() AS error_message;
    END CATCH
END;
GO

-- ── sp_nt_GetPODetailForSupplier ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPODetailForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @kyc_basic_info_sno INT = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');
    DECLARE @po_basic_sno       INT = JSON_VALUE(@jsonInput, '$.po_basic_sno');

    SELECT
        p.po_basic_sno,
        p.po_df_no                              AS po_no,
        CONVERT(VARCHAR(10), p.po_date, 120)     AS po_date,
        CONVERT(VARCHAR(10), p.required_date,120) AS required_date,
        COALESCE(NULLIF(LTRIM(RTRIM(p.delivery_address)), ''),
                 NULLIF(LTRIM(RTRIM(addr.branch_address)), ''),
                 NULLIF(LTRIM(RTRIM(addr.company_address)), '')) AS delivery_address,
        p.terms_conditions,
        p.purpose,
        p.advance_type,
        p.advance_amount,
        p.status,
        p.supplier_ack_status,
        CONVERT(VARCHAR(30), p.supplier_ack_date, 120) AS supplier_ack_date,
        p.po_pdf_url,
        c.com_name                              AS com_name,
        k.company_name                          AS vendor_name,
        (
            SELECT
                i.po_item_sno,
                i.prod_sno,
                COALESCE(NULLIF(LTRIM(RTRIM(i.prod_name)), ''), pm.prod_name, svcm1.service_name) AS prod_name,
                i.specification,
                i.qty                                                          AS ordered_qty,
                COALESCE(NULLIF(LTRIM(RTRIM(i.unit_name)), ''), um.uom_name)   AS unit_name,
                i.agreed_unit_price                                            AS unit_price,
                ISNULL(i.discount_pct, 0)                                      AS discount_pct,
                ISNULL(i.tax_pct, 0)                                           AS tax_pct,
                amt.taxable_amount,
                amt.tax_amount,
                amt.taxable_amount + amt.tax_amount                            AS total_amount
            FROM dbo.po_item_details i
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = i.prod_sno
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = i.service_sno
            LEFT JOIN dbo.uom_master     um ON um.uom_sno  = i.unit
            CROSS APPLY (
                SELECT CAST(ROUND(ISNULL(i.qty, 0) * ISNULL(i.agreed_unit_price, 0) * (1 - ISNULL(i.discount_pct, 0) / 100.0), 2) AS DECIMAL(18,2)) AS taxable_amount
            ) b
            CROSS APPLY (
                SELECT b.taxable_amount,
                       CAST(ROUND(b.taxable_amount * ISNULL(i.tax_pct, 0) / 100.0, 2) AS DECIMAL(18,2)) AS tax_amount
            ) amt
            WHERE i.po_basic_sno = p.po_basic_sno
              AND i.is_active IN ('Y','1')
            ORDER BY i.po_item_sno
            FOR JSON PATH
        )                                        AS items
    FROM dbo.po_request_info p
    LEFT JOIN dbo.company_master c   ON c.com_sno  = p.com_sno
    LEFT JOIN dbo.kyc_basic_info k   ON k.kyc_basic_info_sno = p.vendor_sno
    OUTER APPLY (
        SELECT TOP 1 v.branch_address, v.company_address
        FROM dbo.vw_ActiveDeptRecords v
        WHERE v.brn_sno = p.brn_sno AND v.dept_sno = p.dept_sno
    ) addr
    WHERE p.is_active IN ('Y','1')
      AND p.status = 'A'
      AND p.po_basic_sno = @po_basic_sno
      AND p.vendor_sno = @kyc_basic_info_sno;
END;
GO

-- ── sp_nt_GetPOsForSupplier ──
-- sql/89: the supplier portal's "Purchase Orders" page showed wrong amounts, blank item names, and could list unapproved POs.
--
-- 1) WRONG AMOUNTS. sp_nt_GetPODetailForSupplier returned po_item_details.net_cost as the line "Amount" (and the page summed it into
--    "Order value" / "Grand total"). That column is not one thing: on regular PO lines it holds the GST AMOUNT (500 x Rs 700 at 12% GST
--    -> net_cost 42,000, total_cost 392,000), on Service PO lines it holds the total incl. GST (35,000 + 12% -> net_cost 39,200,
--    total_cost 35,000). On Dev that made 59 of 159 active lines show the tax instead of the amount. total_cost is not reliable either
--    (15 lines). So the amounts are now COMPUTED from the line's own components, the same for every PO:
--        taxable = qty x unit price x (1 - discount%)      gst = taxable x GST%      total = taxable + gst     (each rounded to paise)
--    On Dev this equals a stored incl-GST column on all 159 lines. The item keys the page already reads (ordered_qty, unit_price,
--    total_amount, ...) keep their names - total_amount is now the line total incl. GST - and discount_pct / tax_pct / taxable_amount /
--    tax_amount are added so the page can show how the amount is made up.
--
-- 2) BLANK NAMES. po_item_details.prod_name / unit_name are NULL on 60 of 109 regular lines (the PO was saved with the product id only).
--    The detail now falls back to product_master / uom_master, exactly as the GRN and gate-entry procedures already do.
--
-- 3) UNAPPROVED POs. The list showed every active PO of the supplier whatever its status, so a PO still waiting for approval
--    (status 'P', e.g. a Service PO in workflow) was shown as "issued" and could be accepted. The list, the detail and Accept now
--    require status 'A' (approved). The list also accepts is_active 'Y' or '1' like the detail already did.
--
-- Re-runnable.  Rollback: sql/backups/supplier_po_page_2026-11-05_ROLLBACK.sql (the three procedures exactly as they were).

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPOsForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @kyc_basic_info_sno INT = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');

    SELECT
        p.po_basic_sno,
        p.po_df_no                              AS po_no,
        CONVERT(VARCHAR(10), p.po_date, 120)     AS po_date,
        CONVERT(VARCHAR(10), p.required_date,120) AS required_date,
        p.delivery_address,
        p.status,
        p.advance_type,
        p.advance_amount,
        p.supplier_ack_status,
        CONVERT(VARCHAR(30), p.supplier_ack_date, 120) AS supplier_ack_date,
        c.com_name                              AS com_name,
        (
            SELECT COUNT(*)
            FROM dbo.nt_dispatch_slip d
            WHERE d.po_basic_sno = p.po_basic_sno
        )                                        AS dispatch_count
    FROM dbo.po_request_info p
    LEFT JOIN dbo.company_master c ON c.com_sno = p.com_sno
    WHERE p.is_active IN ('Y','1')
      AND p.status = 'A'                        -- approved POs only: a PO still in approval is not "issued" to the supplier yet
      AND p.vendor_sno = @kyc_basic_info_sno
    ORDER BY p.po_basic_sno DESC;
END;
GO

-- ── sp_nt_GetPendingServiceGrnPOs ──
-- ── 2. generated Service POs still waiting for a GRN ────────────────────────
-- @jsonInput: { hierarchy: [{com_sno,div_sno,brn_sno}] }  (absent = no filter; the API always sends it, [] = nothing)
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPendingServiceGrnPOs
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @h NVARCHAR(MAX) = CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_QUERY(@jsonInput, '$.hierarchy') END;

    ;WITH cpo AS (
        SELECT c.cycle_sno, v.po_basic_sno, v.vendor_sno
        FROM dbo.service_po_cycle c
        JOIN dbo.service_po_cycle_vendor v ON v.cycle_sno = c.cycle_sno AND v.po_basic_sno IS NOT NULL
        WHERE c.status = 'GENERATED'
        UNION ALL
        SELECT c.cycle_sno, c.po_basic_sno, CAST(NULL AS INT)
        FROM dbo.service_po_cycle c
        WHERE c.status = 'GENERATED' AND c.po_basic_sno IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM dbo.service_po_cycle_vendor v WHERE v.cycle_sno = c.cycle_sno AND v.po_basic_sno = c.po_basic_sno)
    )
    SELECT po.po_basic_sno, po.po_df_no AS po_no, po.po_date, po.com_sno, po.div_sno, po.brn_sno, po.dept_sno, d.dept_name,
           cpo.cycle_sno, sa.agreement_sno, sa.agreement_no, sm.service_name, st.service_type_code,
           COALESCE(cpo.vendor_sno, po.vendor_sno, sa.vendor_sno) AS vendor_sno, k.company_name AS vendor_name,
           ISNULL(it.net_cost, 0) AS net_cost, po.advance_type, po.advance_amount,
           (SELECT COUNT(*) FROM dbo.service_po_invoice i WHERE i.is_active = 'Y' AND (i.po_basic_sno = po.po_basic_sno OR (i.po_basic_sno IS NULL AND i.cycle_sno = cpo.cycle_sno))) AS invoice_count
    FROM cpo
    JOIN dbo.po_request_info po ON po.po_basic_sno = cpo.po_basic_sno
    JOIN dbo.service_po_cycle c ON c.cycle_sno = cpo.cycle_sno
    JOIN dbo.service_agreement sa ON sa.agreement_sno = c.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.dept_master d ON d.dept_sno = po.dept_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = COALESCE(cpo.vendor_sno, po.vendor_sno, sa.vendor_sno)
    OUTER APPLY (SELECT SUM(ISNULL(pid.net_cost, 0)) AS net_cost FROM dbo.po_item_details pid WHERE pid.po_basic_sno = po.po_basic_sno AND pid.is_active IN ('1', 'Y')) it
    WHERE NOT EXISTS (SELECT 1 FROM dbo.service_grn g WHERE g.po_basic_sno = po.po_basic_sno AND g.status IN ('Pending Approval', 'Approved'))
      AND (@h IS NULL OR EXISTS (SELECT 1 FROM OPENJSON(@h) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') x
                                 WHERE x.com_sno = po.com_sno
                                   AND (x.div_sno IS NULL OR x.div_sno = po.div_sno)
                                   AND (x.brn_sno IS NULL OR x.brn_sno = po.brn_sno)))
    ORDER BY po.po_basic_sno DESC;
END
GO

-- ── sp_nt_GetServiceGrns ──
-- ── 5. the GRN list ─────────────────────────────────────────────────────────
-- @jsonInput: { hierarchy:[...], ecno }   Shows every GRN in the user's org scope, plus any waiting on this ecno.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServiceGrns
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @h NVARCHAR(MAX) = CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_QUERY(@jsonInput, '$.hierarchy') END,
            @ecno VARCHAR(30) = CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_VALUE(@jsonInput, '$.ecno') END;

    SELECT g.grn_sno, g.grn_no, g.po_basic_sno, po.po_df_no AS po_no, g.com_sno, g.div_sno, g.brn_sno, g.dept_sno, d.dept_name,
           g.agreement_sno, sa.agreement_no, sm.service_name, st.service_type_code,
           g.vendor_sno, k.company_name AS vendor_name, ISNULL(it.net_cost, 0) AS net_cost, po.advance_type, po.advance_amount,
           g.received_date, g.remarks, g.status, g.current_approver_id, g.entered_by, g.approved_by, g.approved_at, g.created_at,
           CAST(CASE WHEN g.status = 'Pending Approval' AND g.current_approver_id = @ecno THEN 1 ELSE 0 END AS BIT) AS can_act,
           lastc.comment AS last_comment, lastc.status_by AS last_comment_by,
           (SELECT COUNT(*) FROM dbo.service_po_invoice i WHERE i.is_active = 'Y' AND (i.po_basic_sno = g.po_basic_sno OR (i.po_basic_sno IS NULL AND i.cycle_sno = g.cycle_sno))) AS invoice_count,
           (SELECT COUNT(*) FROM dbo.service_po_invoice i WHERE i.is_active = 'Y' AND i.payable_invoice_sno IS NOT NULL AND (i.po_basic_sno = g.po_basic_sno OR (i.po_basic_sno IS NULL AND i.cycle_sno = g.cycle_sno))) AS payable_count
    FROM dbo.service_grn g
    JOIN dbo.po_request_info po ON po.po_basic_sno = g.po_basic_sno
    JOIN dbo.service_agreement sa ON sa.agreement_sno = g.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.dept_master d ON d.dept_sno = g.dept_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = g.vendor_sno
    OUTER APPLY (SELECT SUM(ISNULL(pid.net_cost, 0)) AS net_cost FROM dbo.po_item_details pid WHERE pid.po_basic_sno = g.po_basic_sno AND pid.is_active IN ('1', 'Y')) it
    OUTER APPLY (SELECT TOP 1 hh.comment, hh.status_by FROM dbo.service_grn_history hh WHERE hh.grn_sno = g.grn_sno AND hh.action_type IN ('APPROVED', 'REJECTED') AND hh.comment IS NOT NULL ORDER BY hh.history_sno DESC) lastc
    WHERE (@h IS NULL OR (g.current_approver_id = @ecno AND g.status = 'Pending Approval')
           OR EXISTS (SELECT 1 FROM OPENJSON(@h) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') x
                      WHERE x.com_sno = g.com_sno
                        AND (x.div_sno IS NULL OR x.div_sno = g.div_sno)
                        AND (x.brn_sno IS NULL OR x.brn_sno = g.brn_sno)))
    ORDER BY CASE WHEN g.status = 'Pending Approval' THEN 0 ELSE 1 END, g.grn_sno DESC;
END
GO
