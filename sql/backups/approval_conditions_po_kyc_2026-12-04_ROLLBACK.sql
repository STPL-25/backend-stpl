-- ROLLBACK of 182_approval_conditions_po_kyc_and_buckets.sql (Non_trade_Dev): restores the five procedures exactly as they were
-- (verbatim from the live definitions taken 2026-12-04 before the migration), drops the two context functions and switches the
-- Purchase Order / KYC condition fields off. Stages that already carry a condition in a workflow keep the JSON but are ignored again
-- (the old procedures advance to the next stage). Re-runnable.
SET NOCOUNT ON;
GO

-- 160: Quotation approval (sp_nt_ApproveSupplierQuotation) - build the PO from the QUOTATION's own organisation.
--
-- Bug (2026-11-11, KTM1006 approving PR26270099, quotations 7077/7078): "Unable to resolve PO prefix
-- (company/division/branch)." The proc loaded company/division from the PR (pr.com_sno/pr.div_sno) but branch/department
-- from the quotation (sq.brn_sno/sq.dept_sno). Since the buyer may raise a quotation under a different billing scope than
-- the PR (PR = 1/16/8/18 It-Hardware, quotation = 1/1/1/1), that mix was 1/16/1/1 - a combination that does not exist in
-- vw_ActiveDeptRecords - so the prefix came back NULL and the final approval died. Quotations whose PR and billing scope
-- match (e.g. 40/41/42) were unaffected.
--
-- Fix: company/division now come from the quotation (sq.com_sno/sq.div_sno), falling back to the PR's when the quotation
-- has none (old rows). Applied in the two places that mix them: the @com_sno/@div_sno load (drives the PO-number prefix)
-- and the po_request_info INSERT (po.com_sno/po.div_sno + the default-terms lookup), so the PO header, its number and its
-- terms all describe the same organisation. Nothing else in the proc changed. Re-runnable (CREATE OR ALTER).
-- Previous live definition: sql/backups/approve_quotation_org_2026-11-11/live_sp_nt_ApproveSupplierQuotation.sql
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproveSupplierQuotation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        ------------------------------------------------------------------
        -- 1. Validate input
        ------------------------------------------------------------------
        IF ISJSON(@jsonInput) = 0
        BEGIN
            RAISERROR('Invalid JSON format for @jsonInput', 16, 1);
            RETURN;
        END

        DECLARE @sq_basic_sno    INT            = TRY_CAST(JSON_VALUE(@jsonInput, '$.sq_basic_sno') AS INT),
                @pr_no           VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.pr_no'))), ''),
                @comments        VARCHAR(1000)  = JSON_VALUE(@jsonInput, '$.comments'),
                @approval_stages NVARCHAR(MAX)  = JSON_QUERY(@jsonInput, '$.approval_stages'),
                @approved_by     VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.approved_by'))), ''),
                @transfer_to     VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.transfer_to_ecno'))), ''),
                @action          VARCHAR(30)    = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action'))));

        IF @sq_basic_sno IS NULL
        BEGIN
            RAISERROR('sq_basic_sno is required.', 16, 1);
            RETURN;
        END

        IF @action IS NULL OR @action NOT IN ('approve', 'reject', 'forward', 'backward')
        BEGIN
            RAISERROR('Invalid action. Use approve | reject | forward | backward.', 16, 1);
            RETURN;
        END

        IF @approved_by IS NULL
        BEGIN
            RAISERROR('approved_by (approver EC number) is required.', 16, 1);
            RETURN;
        END

        IF @action IN ('forward', 'backward')
           AND @transfer_to IS NULL
        BEGIN
            RAISERROR('transfer_to_ecno is required for forward/backward.', 16, 1);
            RETURN;
        END

        IF @approval_stages IS NULL OR ISJSON(@approval_stages) = 0
        BEGIN
            RAISERROR('Invalid or missing approval_stages.', 16, 1);
            RETURN;
        END

        ------------------------------------------------------------------
        -- 2. Load quotation header
        ------------------------------------------------------------------
        DECLARE @pr_basic_sno      INT,
                @vendor_sno        INT,
                @com_sno           INT,
                @div_sno           INT,
                @brn_sno           INT,
                @dept_sno          INT,
                @workflow_types_id INT,
                @cur_transfer_from VARCHAR(30),
                @sq_pr_no          VARCHAR(30);

        SELECT
            @pr_basic_sno      = sq.pr_basic_sno,
            @vendor_sno        = sq.vendor_sno,
            @com_sno           = COALESCE(sq.com_sno, pr.com_sno),   -- the quotation's OWN scope (billing org), PR's only as fallback
            @div_sno           = COALESCE(sq.div_sno, pr.div_sno),
            @brn_sno           = sq.brn_sno,
            @dept_sno          = sq.dept_sno,
            @workflow_types_id = sq.workflow_types_id,
            @cur_transfer_from = sq.transferred_from,
            @sq_pr_no          = sq.pr_no
        FROM supplier_quotation_info sq
        INNER JOIN pr_basic_info pr ON pr.pr_basic_sno = sq.pr_basic_sno
        WHERE sq.sq_basic_sno = @sq_basic_sno
          AND sq.is_active = 1;

        IF @pr_basic_sno IS NULL
        BEGIN
            RAISERROR('Invalid sq_basic_sno or inactive quotation.', 16, 1);
            RETURN;
        END

        IF @pr_no IS NULL
    SET @pr_no = @sq_pr_no;

        ------------------------------------------------------------------
        -- 3. Materialize approval stages into temp table
        ------------------------------------------------------------------
        CREATE TABLE #approval_stages (
            seq_no             INT,
            approver_ecno      VARCHAR(30),
          stage              VARCHAR(100),
            required_approvals VARCHAR(10),
            is_mandatory       CHAR(1),
            escalation_hours   VARCHAR(10),
            approver_condition VARCHAR(200),
            next_approver_ecno VARCHAR(30),
            can_forward        CHAR(1),
            can_backward       CHAR(1),
            can_edit_data      CHAR(1)
        );

        INSERT INTO #approval_stages (
            seq_no, approver_ecno, stage, required_approvals, is_mandatory,
            escalation_hours, approver_condition, next_approver_ecno,
            can_forward, can_backward, can_edit_data
        )
        SELECT
            CAST(oj.[key] AS INT),
            JSON_VALUE(oj.[value], '$.approver_ecno'),
            JSON_VALUE(oj.[value], '$.stage'),
            JSON_VALUE(oj.[value], '$.required_approvals'),
            JSON_VALUE(oj.[value], '$.is_mandatory'),
            JSON_VALUE(oj.[value], '$.escalation_hours'),
            JSON_VALUE(oj.[value], '$.approver_condition'),
            JSON_VALUE(oj.[value], '$.next_approver_ecno'),
            JSON_VALUE(oj.[value], '$.can_forward'),
            JSON_VALUE(oj.[value], '$.can_backward'),
            JSON_VALUE(oj.[value], '$.can_edit_data')
        FROM OPENJSON(@approval_stages) AS oj;

        DECLARE @stage_ecno VARCHAR(30) =
            CASE
                WHEN EXISTS (SELECT 1 FROM #approval_stages WHERE approver_ecno = @approved_by)
                    THEN @approved_by
                ELSE @cur_transfer_from
            END;

        IF @action IN ('approve', 'forward', 'backward')
           AND NOT EXISTS (SELECT 1 FROM #approval_stages WHERE approver_ecno = @stage_ecno)
        BEGIN
            RAISERROR('Current approver is not part of the approval workflow.', 16, 1);
            RETURN;
        END

        BEGIN TRANSACTION;

        ------------------------------------------------------------------
        -- 4A. REJECT
        -- Reject process for all quotations under same PR
        ------------------------------------------------------------------
        IF @action = 'reject'
        BEGIN
            INSERT INTO supplier_quotation_history (
                sq_basic_sno, sq_edit_data, is_active, workflow_types_id,
                approver_ecno, status, status_by, transferred_from,
                transferred_to, comment, action_type, pr_basic_sno,
                selected_by, pr_no
            )
            SELECT
                sq.sq_basic_sno, NULL, 1, sq.workflow_types_id,
                @approved_by, 'R', @approved_by, sq.transferred_from,
                sq.transferred_to, @comments, 'REJECTED', sq.pr_basic_sno,
                NULL, sq.pr_no
            FROM supplier_quotation_info sq
            WHERE sq.pr_no = @pr_no
              AND sq.is_active = 1;

            UPDATE supplier_quotation_info
            SET status           = 'R',
                approver_ecno    = NULL,
                transferred_from = NULL,
                transferred_to   = NULL,
                modifed_by       = @approved_by,
                modifed_date     = GETDATE()
            WHERE pr_no = @pr_no
              AND is_active = 1;

            COMMIT TRANSACTION;
            DROP TABLE #approval_stages;

            SELECT 'REJECTED'    AS result,
                   @sq_basic_sno AS sq_basic_sno,
                   @pr_no        AS pr_no,
                   @approved_by  AS rejected_by,
                   GETDATE()     AS rejected_on,
                   @comments     AS rejection_reason;
            RETURN;
        END

        ------------------------------------------------------------------
        -- 4B. FORWARD / BACKWARD
        -- Update workflow columns for all quotations under same PR
        -- Keep status as process flag only; do not touch is_selected
        ------------------------------------------------------------------
      IF @action IN ('forward', 'backward')
        BEGIN
            DECLARE @can CHAR(1);

            SELECT @can =
                CASE
                    WHEN @action = 'forward' THEN can_forward
                    ELSE can_backward
                END
            FROM #approval_stages
            WHERE approver_ecno = @stage_ecno;

            IF ISNULL(@can, 'N') <> 'Y'
            BEGIN
                ROLLBACK TRANSACTION;
                DROP TABLE #approval_stages;
                RAISERROR('Current approver is not allowed to %s.', 16, 1, @action);
                RETURN;
            END

            INSERT INTO supplier_quotation_history (
                sq_basic_sno, sq_edit_data, is_active, workflow_types_id,
                approver_ecno, status, status_by, transferred_from,
                transferred_to, comment, action_type, pr_basic_sno,
                selected_by, pr_no
            )
            SELECT
                sq.sq_basic_sno, NULL, 1, sq.workflow_types_id,
                @transfer_to, sq.status, @approved_by, @approved_by,
                @transfer_to, @comments, UPPER(@action), sq.pr_basic_sno,
                sq.is_selected, sq.pr_no
            FROM supplier_quotation_info sq
            WHERE sq.pr_no = @pr_no
              AND sq.is_active = 1;

            UPDATE supplier_quotation_info
            SET approver_ecno    = @transfer_to,
                transferred_from = @approved_by,
                transferred_to   = @transfer_to,
                modifed_by       = @approved_by,
                modifed_date     = GETDATE()
            WHERE pr_no = @pr_no
              AND is_active = 1;

            COMMIT TRANSACTION;
            DROP TABLE #approval_stages;

            SELECT UPPER(@action) AS result,
                   @sq_basic_sno  AS sq_basic_sno,
                   @pr_no         AS pr_no,
                   @approved_by   AS transferred_from,
                   @transfer_to   AS transferred_to,
                   GETDATE()      AS transferred_on;
            RETURN;
        END

        ------------------------------------------------------------------
        -- 4C. APPROVE — resolve next stage
        -- Update workflow columns for all quotations under same PR
        -- Keep final status/is_selected only for chosen quotation at final stage
        ------------------------------------------------------------------
        DECLARE @next_approver  VARCHAR(30),
                @next_condition VARCHAR(200);

        ;WITH stage_cte AS
        (
            SELECT
                seq_no,
                approver_ecno,
                LEAD(approver_ecno) OVER (ORDER BY seq_no) AS next_ecno
            FROM #approval_stages
        )
        SELECT
            @next_approver  = s2.approver_ecno,
            @next_condition = s2.approver_condition
        FROM stage_cte s1
        LEFT JOIN #approval_stages s2
               ON s2.approver_ecno = s1.next_ecno
        WHERE s1.approver_ecno = @stage_ecno;

        INSERT INTO supplier_quotation_history (
            sq_basic_sno, sq_edit_data, is_active, workflow_types_id,
            approver_ecno, status, status_by, transferred_from,
            transferred_to, comment, action_type, pr_basic_sno,
            selected_by, pr_no
        )
        VALUES (
            @sq_basic_sno, NULL, 1, @workflow_types_id,
            @approved_by,
            CASE WHEN @next_approver IS NULL THEN 'A' ELSE 'P' END,
            @approved_by, NULL,
            NULL,
            @comments,
            CASE WHEN @next_approver IS NULL THEN 'FINAL_APPROVED' ELSE 'APPROVED' END,
            @pr_basic_sno,
            CASE WHEN @next_approver IS NULL THEN @approved_by ELSE NULL END,
            @pr_no
        );

        ------------------------------------------------------------------
        -- Intermediate approval: move all quotations in same PR
    -- to next approver, but do not finalize selection/status
        ------------------------------------------------------------------
        IF @next_approver IS NOT NULL
        BEGIN
            UPDATE supplier_quotation_info
            SET approver_ecno    = @next_approver,
                transferred_from = NULL,
                transferred_to   = NULL,
                modifed_by       = @approved_by,
                modifed_date     = GETDATE()
            WHERE pr_no = @pr_no
              AND is_active = 1;

            COMMIT TRANSACTION;
            DROP TABLE #approval_stages;

            SELECT 'APPROVED'      AS result,
                   @sq_basic_sno   AS sq_basic_sno,
                   @pr_no          AS pr_no,
                   @approved_by    AS approved_by,
                   GETDATE()       AS approved_on,
                   @next_approver  AS next_approver,
                   @next_condition AS next_condition,
                   'N'             AS is_final;
            RETURN;
        END

        --================================================================
        -- 5. FINAL STAGE → selected quotation only gets approved/selected
        -- other quotations only workflow columns reset; status/is_selected
        -- remain independent
        --================================================================

        UPDATE supplier_quotation_info
        SET status           = 'A',
            is_selected      = 1,
            approver_ecno    = NULL,
            transferred_from = NULL,
            transferred_to   = NULL,
            modifed_by       = @approved_by,
            modifed_date     = GETDATE()
        WHERE sq_basic_sno = @sq_basic_sno
          AND is_active = 1;

        UPDATE supplier_quotation_info
        SET is_selected      = 0,
            approver_ecno    = NULL,
            transferred_from = NULL,
            transferred_to   = NULL,
            modifed_by       = @approved_by,
            modifed_date     = GETDATE()
        WHERE pr_no = @pr_no
          AND sq_basic_sno <> @sq_basic_sno
          AND is_active = 1;

        ------------------------------------------------------------------
        -- 5a. Insert PO header — OR reuse an existing active PO for the
        -- same (pr_basic_sno, vendor_sno) pair (Part B grouping rule: a
        -- Service PO for this vendor+PR may already exist, e.g. the
        -- Electrical worked example's combined PO). Symmetric to the
        -- merge-check in sp_nt_CreateServicePO.
        ------------------------------------------------------------------
        DECLARE @po_basic_sno INT;
        DECLARE @po_df_no VARCHAR(50);
        DECLARE @is_new_po BIT = 0;

        SELECT @po_basic_sno = po_basic_sno, @po_df_no = po_df_no
        FROM po_request_info
        WHERE pr_basic_sno = @pr_basic_sno
          AND vendor_sno = @vendor_sno
          AND is_active = 'Y';

        IF @po_basic_sno IS NULL
        BEGIN
            SET @is_new_po = 1;

            INSERT INTO po_request_info (
                vendor_sno, brn_sno, dept_sno, com_sno, div_sno,
                pr_basic_sno, po_date,
                terms_conditions,
      is_active, workflow_types_id, status,
                po_df_no,
                split_pr_no
            )
            SELECT
                sq.vendor_sno,
                sq.brn_sno,
                sq.dept_sno,
                COALESCE(sq.com_sno, pr.com_sno),
                COALESCE(sq.div_sno, pr.div_sno),
                sq.pr_basic_sno,
                GETDATE(),
                COALESCE(dbo.fn_nt_DefaultTermsText(COALESCE(sq.com_sno, pr.com_sno), COALESCE(sq.div_sno, pr.div_sno), sq.brn_sno, sq.dept_sno), sq.payment_terms),
                'Y',
                sq.workflow_types_id,
                'A',
                NULL,
                @pr_no
            FROM supplier_quotation_info sq
            INNER JOIN pr_basic_info pr ON pr.pr_basic_sno = sq.pr_basic_sno
            WHERE sq.sq_basic_sno = @sq_basic_sno;

            SET @po_basic_sno = SCOPE_IDENTITY();

            ------------------------------------------------------------------
            -- 5b. Generate formatted PO number: com_prefix+div_prefix+brn_prefix+seq
            ------------------------------------------------------------------
            DECLARE @po_prefix VARCHAR(30),
                    @next_seq  INT;

            SELECT @po_prefix = ISNULL(vadr.com_prefix, '')
                              + ISNULL(vadr.div_prefix, '')
                              + ISNULL(vadr.brn_prefix, '')
            FROM vw_ActiveDeptRecords vadr
            WHERE vadr.com_sno  = @com_sno
              AND vadr.div_sno  = @div_sno
              AND vadr.brn_sno  = @brn_sno
              AND vadr.dept_sno = @dept_sno;

            IF @po_prefix IS NULL OR @po_prefix = ''
            BEGIN
                ROLLBACK TRANSACTION;
                DROP TABLE #approval_stages;
                RAISERROR('Unable to resolve PO prefix (company/division/branch).', 16, 1);
                RETURN;
            END

            -- Find last sequence for this prefix; lock to avoid duplicates under concurrency
            SELECT @next_seq = ISNULL(MAX(
                       TRY_CAST(SUBSTRING(po_df_no, LEN(@po_prefix) + 1, 20) AS INT)
                   ), 0) + 1
            FROM po_request_info WITH (UPDLOCK, HOLDLOCK)
            WHERE po_df_no LIKE @po_prefix + '%'
              AND TRY_CAST(SUBSTRING(po_df_no, LEN(@po_prefix) + 1, 20) AS INT) IS NOT NULL;

            SET @po_df_no = @po_prefix + RIGHT('000' + CAST(@next_seq AS VARCHAR(10)), 3);

            UPDATE po_request_info
            SET po_df_no = @po_df_no
            WHERE po_basic_sno = @po_basic_sno;
        END

        ------------------------------------------------------------------
        -- 5c. Insert PO line items (po_section='MATERIAL' — a combined PO
        -- may also carry SERVICE-section lines inserted separately by
        -- sp_nt_CreateServicePO, either before or after this runs)
        ------------------------------------------------------------------
       INSERT INTO po_item_details (
    po_basic_sno, pr_item_sno, prod_sno, service_sno, specification,
    qty, unit, agreed_unit_price, discount_pct, tax_pct,
    total_cost, net_cost, remarks, po_section,
    created_by, created_date, is_active, split_pr_no
)
SELECT
    @po_basic_sno,
    sid.pr_item_sno,
    sid.prod_sno,
    svl.service_sno,
    sid.specification,
    sid.qty,
    sid.unit,
    sid.unit_price,
    sid.discount_pct,
    sid.tax_pct,
    sid.total_amount,              -- total_cost
    calc.net_cost,                 -- net_cost
    sid.remarks,
    CASE WHEN svl.service_sno IS NOT NULL AND sid.prod_sno IS NULL THEN 'SERVICE' ELSE 'MATERIAL' END,
    @approved_by,
    GETDATE(),
    1,
    @pr_no
FROM supplier_quotation_items sid
LEFT JOIN dbo.pr_item_details svl ON svl.pr_item_sno = sid.pr_item_sno AND svl.service_sno IS NOT NULL
CROSS APPLY (
    SELECT
      ((sid.qty * sid.unit_price - (sid.qty * sid.unit_price * ISNULL(sid.discount_pct,0) / 100.0))
            * ISNULL(sid.tax_pct,0) / 100.0) AS net_cost
) calc
WHERE sid.sq_basic_sno = @sq_basic_sno
  AND sid.is_active = 1;

        ------------------------------------------------------------------
        -- 5d. PO creation history
        ------------------------------------------------------------------
        INSERT INTO supplier_quotation_history (
            sq_basic_sno, sq_edit_data, is_active, workflow_types_id,
            approver_ecno, status, status_by, transferred_from,
            transferred_to, comment, action_type, pr_basic_sno,
            selected_by, pr_no
        )
        VALUES (
            @sq_basic_sno, NULL, 1, @workflow_types_id,
            @approved_by, 'A', @approved_by, NULL,
            NULL,
            'PO ' + @po_df_no + CASE WHEN @is_new_po = 1
                THEN ' auto-generated on final quotation approval'
                ELSE ' — MATERIAL lines appended to the existing PO already shared with this vendor on this PR'
                END,
            'PO_CREATED',
            @pr_basic_sno,
            @approved_by,
            @pr_no
        );

        COMMIT TRANSACTION;
        DROP TABLE #approval_stages;

        ------------------------------------------------------------------
        -- 6. Final response
        ------------------------------------------------------------------
        DECLARE @po_header_json NVARCHAR(MAX),
                @vendor_json    NVARCHAR(MAX),
                @po_items_json  NVARCHAR(MAX),
                @approver_name  NVARCHAR(200);

        SELECT @po_header_json = (
            SELECT
                po.po_basic_sno,
                po.po_df_no,
                po.split_pr_no                              AS po_pr_no,
                CONVERT(VARCHAR(23), po.po_date, 126)       AS po_date,
                po.status                                   AS po_status,
                po.terms_conditions,
                vadr.com_sno,
                vadr.com_name,
                ISNULL(vadr.logo, '')                       AS com_logo,
                vadr.company_address,
                vadr.branch_address,
                (SELECT bm.brn_mobile FROM dbo.branch_master bm WHERE bm.brn_sno = po.brn_sno) AS brn_mobile,
                (SELECT bm.brn_email  FROM dbo.branch_master bm WHERE bm.brn_sno = po.brn_sno) AS brn_email,
                vadr.div_sno,
                vadr.div_name,
                vadr.div_prefix,
                vadr.brn_name,
                vadr.brn_prefix,
                vadr.dept_name,
                pr.pr_basic_sno                             AS source_pr_basic_sno,
                pr.pr_no                                    AS source_pr_no,
                CONVERT(VARCHAR(23), pr.reg_date, 126)      AS pr_reg_date,
                CONVERT(VARCHAR(23), pr.required_date, 126) AS pr_required_date,
                pr.purpose                                  AS pr_purpose,
                pr.priority_sno
            FROM po_request_info po
            INNER JOIN vw_ActiveDeptRecords vadr
                ON vadr.brn_sno = po.brn_sno
               AND vadr.dept_sno = po.dept_sno
            INNER JOIN pr_basic_info pr
                ON pr.pr_basic_sno = po.pr_basic_sno
            WHERE po.po_basic_sno = @po_basic_sno
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );

        SELECT @vendor_json = (
            SELECT
               vgaki.kyc_basic_info_sno AS vendor_sno,
                vgaki.company_name       AS vendor_name,
                vgaki.supp_code          AS vendor_code,
                vgaki.contact_person,
                vgaki.mobile_number      AS vendor_mobile,
                vgaki.email              AS vendor_email,
                vgaki.kyc_address        AS vendor_address,
                vgaki.gst_no,
                vgaki.pan_no,
                vgaki.business_type
            FROM vw_get_all_kyc_info vgaki
            WHERE vgaki.kyc_basic_info_sno = @vendor_sno
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );

        -- v2: LEFT JOIN product_master/uom_master/pr_item_details (were
        -- INNER — would silently exclude SERVICE-section lines already on a
        -- combined PO, since those rows have prod_sno=NULL) + LEFT JOIN
        -- po_section, so the response shows every line on
        -- the PO, both sections combined.
        SELECT @po_items_json = (
            SELECT
                pid.po_item_sno,
                pid.po_basic_sno,
                @po_df_no                                    AS po_df_no,
                pid.split_pr_no                              AS pr_no,
                pid.pr_item_sno,
                pid.po_section,
                pid.prod_sno,
                COALESCE(pm.prod_name, svcm1.service_name) AS prod_name,
                COALESCE(pm.prod_code, svcm1.service_code) AS prod_code,
                pm.prod_notes,
                pid.service_sno,
                pid.specification,
                pid.qty,
                pid.unit                                     AS uom_sno,
                uom.uom_name,
                uom.uom_code,
                pid.agreed_unit_price,
                pid.discount_pct,
                pid.tax_pct,
                pid.total_cost,
                pid.net_cost,
                pid.remarks,
                prid.est_cost                                AS pr_est_cost,
                prid.total_cost                              AS pr_total_cost,
                prid.qty                                     AS pr_qty,
                pid.created_by,
                CONVERT(VARCHAR(23), pid.created_date, 126)  AS created_date,
                pid.is_active
            FROM po_item_details pid
            LEFT JOIN product_master pm     ON pm.prod_sno = pid.prod_sno
            LEFT JOIN service_master svcm1  ON svcm1.service_sno = pid.service_sno
            LEFT JOIN uom_master uom        ON uom.uom_sno = pid.unit
            LEFT JOIN pr_item_details prid  ON prid.pr_item_sno = pid.pr_item_sno
            WHERE pid.po_basic_sno = @po_basic_sno
              AND pid.is_active = 1
            ORDER BY pid.po_item_sno
            FOR JSON PATH
        );

        SELECT @approver_name = vve.ename
        FROM vw_verified_employees vve
        WHERE vve.ecno = @approved_by;

        IF @approver_name IS NULL
            SELECT @approver_name = nsl.full_name
            FROM dbo.nt_nonstaff_login nsl
            WHERE nsl.login_id = @approved_by;

        SELECT
            'FINAL_APPROVED'                     AS result,
            'Y'                                  AS is_final,
            @sq_basic_sno                        AS sq_basic_sno,
            @pr_no                               AS pr_no,
            @approved_by                         AS final_approved_by,
            @approver_name  AS final_approved_by_name,
            CONVERT(VARCHAR(23), GETDATE(), 126) AS final_approved_on,
            @is_new_po                           AS is_new_po,
            JSON_QUERY(@po_header_json)          AS po_header,
    JSON_QUERY(@vendor_json)             AS vendor,
            JSON_QUERY(@po_items_json)           AS po_items;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        IF OBJECT_ID('tempdb..#approval_stages') IS NOT NULL
            DROP TABLE #approval_stages;

        SELECT
            'ERROR'            AS result,
            ERROR_NUMBER()     AS error_number,
            ERROR_MESSAGE()    AS error_message,
            ERROR_LINE()       AS error_line,
            ERROR_PROCEDURE()  AS error_procedure;
    END CATCH
END;
GO

  
CREATE OR ALTER PROCEDURE dbo.sp_approve_kyc_datas  
    @jsonInput NVARCHAR(MAX)  
AS  
BEGIN  
    SET NOCOUNT ON;  
  
    BEGIN TRY  
  
  select @jsonInput
        -- ─── Validate JSON ───────────────────────────────────────────  
        IF ISJSON(@jsonInput) = 0  
        BEGIN  
            RAISERROR('Invalid JSON format for @jsonInput', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Extract Input Fields ────────────────────────────────────  
        DECLARE @kyc_basic_info_sno   INT           = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno'),  
                @ecno                 VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.ecno'),  
                @action               VARCHAR(30)   = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action')))),  
                @edit_data            NVARCHAR(MAX) = JSON_VALUE(@jsonInput, '$.edit_data'),  
                @approval_stages      NVARCHAR(MAX),  
                @workflow_types_id    INT;  
  
  
                select @jsonInput   
        -- ─── Validate: action ────────────────────────────────────────  
        IF @action IS NULL OR @action NOT IN ('approve', 'reject')  
        BEGIN  
            RAISERROR('Invalid action. Must be ''approve'' or ''reject''.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Validate: kyc_basic_info_sno ───────────────────────────  
        IF @kyc_basic_info_sno IS NULL  
        BEGIN  
            RAISERROR('kyc_basic_info_sno is required.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Validate: ecno ─────────────────────────────────────────  
        IF @ecno IS NULL OR LTRIM(RTRIM(@ecno)) = ''  
        BEGIN  
            RAISERROR('ecno (approver employee code) is required.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Get workflow_types_id from pending KYC record ──────────  
        SELECT @workflow_types_id = workflow_types_id  
        FROM kyc_basic_info  
        WHERE kyc_basic_info_sno = @kyc_basic_info_sno  
          AND status = 'P';  
  
        IF @workflow_types_id IS NULL  
        BEGIN  
            RAISERROR('KYC record not found or is not in Pending (P) status.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Get stage_order_json from workflow view ─────────────────  
        SELECT @approval_stages = JSON_VALUE(s.value, '$.stage_order_json')  
        FROM vw_workflow_stages AS ws  
        CROSS APPLY OPENJSON(ws.stages_json) AS s  
        WHERE ws.workflow_types_id = @workflow_types_id  
          AND s.[key] = '0';  
  
        IF @approval_stages IS NULL  
        BEGIN  
            RAISERROR('No approval stages found for this workflow.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Build Temp Table for Approval Stages ───────────────────  
        CREATE TABLE #approval_stages (  
            seq_no               INT,  
            approver_ecno        VARCHAR(30),  
            stage                VARCHAR(100),  
            required_approvals   VARCHAR(10),  
            is_mandatory         CHAR(1),  
            escalation_hours     VARCHAR(10),  
            approver_condition   VARCHAR(200),  
            next_approver_ecno   VARCHAR(30),  
            can_forward          CHAR(1),  
            can_backward         CHAR(1),  
            can_edit_data        CHAR(1)  
        );  
  
        INSERT INTO #approval_stages (  
            seq_no, approver_ecno, stage, required_approvals, is_mandatory,  
            escalation_hours, approver_condition, next_approver_ecno,  
            can_forward, can_backward, can_edit_data  
        )  
        SELECT  
            CAST(ojBase.[key] AS INT) + 1,  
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
  
        -- ─── Resolve Current Approver Stage ─────────────────────────  
        DECLARE @current_seq_no      INT,  
                @next_approver_ecno  VARCHAR(30),  
                @max_seq_no          INT,  
                @new_supp_code       VARCHAR(50),  
                @next_seq            INT;  
  
        SELECT @current_seq_no     = seq_no,  
               @next_approver_ecno = next_approver_ecno  
        FROM #approval_stages  
        WHERE approver_ecno = @ecno;  
  
        IF @current_seq_no IS NULL  
        BEGIN  
            RAISERROR('Current user is not a valid approver for this KYC workflow.', 16, 1);  
            RETURN;  
        END  
  
        SELECT @max_seq_no = MAX(seq_no) FROM #approval_stages;  
  
        -- ─── Resolve Next Approver (before branch logic) ────────────  
        -- If next_approver_ecno not set in config, derive from next seq row  
        IF @next_approver_ecno IS NULL OR LTRIM(RTRIM(@next_approver_ecno)) = ''  
        BEGIN  
            SELECT @next_approver_ecno = approver_ecno  
            FROM #approval_stages  
            WHERE seq_no = @current_seq_no + 1;  
            -- If still NULL → this is the final stage  
        END  
  
        -- ════════════════════════════════════════════════════════════  
        -- APPROVE BRANCH  
        -- ════════════════════════════════════════════════════════════  
        IF @action = 'approve'  
        BEGIN  
            -- 1. Insert approval history (always, for every stage)  
            INSERT INTO kyc_history (  
                kyc_basic_info_sno,  
                kyc_edit_data,  
                is_active,  
                approver_ecno,  
                status,  
                status_by,  
                status_date  
            )  
            VALUES (  
                @kyc_basic_info_sno,  
                NULL,  
                'Y',  
                @ecno,  
                'A',  
                @ecno,  
                GETDATE()  
            );  
  
            -- 2. Check: Final stage OR no next approver → Fully Approved  
            IF @current_seq_no = @max_seq_no  
               OR @next_approver_ecno IS NULL  
               OR LTRIM(RTRIM(@next_approver_ecno)) = ''  
            BEGIN  
                -- Generate sequential supplier code: SUPP-YYYY-01, 02, 03...  
                SELECT @next_seq = ISNULL(  
                    MAX(  
                        TRY_CAST(  
                            SUBSTRING(  
                                supp_code,  
                                LEN('SUPP' + CAST(YEAR(GETDATE()) AS VARCHAR(4)) ) + 1,  
                                LEN(supp_code)  
                            ) AS INT  
                        )  
                    ), 0  
                ) + 1  
                FROM kyc_basic_info  
                WHERE supp_code LIKE 'SUPP' + CAST(YEAR(GETDATE()) AS VARCHAR(4))   
                  AND status = 'A';  
  
                SET @new_supp_code = dbo.fn_generate_supp_code(@kyc_basic_info_sno)
  
                UPDATE kyc_basic_info  
                SET status        = 'A',  
                    supp_code     = @new_supp_code,  
                    approver_ecno = @ecno,  
                    modified_by   = @ecno,  
                    modified_date = GETDATE()  
                WHERE kyc_basic_info_sno = @kyc_basic_info_sno;  
  
                SELECT 'SUCCESS'                                       AS result,  
                       'KYC fully approved. Supplier code generated.'  AS message,  
                       @new_supp_code                                  AS supp_code;  
            END  
  
            -- 3. Not final stage → advance to next approver, keep status = 'P'  
            ELSE  
            BEGIN  
                UPDATE kyc_basic_info  
                SET approver_ecno = @next_approver_ecno,  
                    status        = 'P',  
                    modified_by   = @ecno,  
                    modified_date = GETDATE()  
                WHERE kyc_basic_info_sno = @kyc_basic_info_sno;  
  
                SELECT 'SUCCESS'                                     AS result,  
                       'Stage approved. Forwarded to next approver.' AS message,  
                       @next_approver_ecno                           AS next_approver_ecno;  
            END  
        END  
  
        -- ════════════════════════════════════════════════════════════  
        -- REJECT BRANCH  
        -- ════════════════════════════════════════════════════════════  
        ELSE IF @action = 'reject'  
        BEGIN  
            DECLARE @current_edit_data NVARCHAR(MAX);  
  
            -- 1. Snapshot current KYC data as JSON for history  
            SELECT @current_edit_data = (  
                SELECT  
                    kbi.div_sno,  
                    kbi.approver_ecno,  
                    kbi.brn_sno,  
                    kbi.dept_sno,  
                    kbi.com_sno,  
                    kbi.company_name,  
                    kbi.contact_person,  
                    kbi.email,  
                    kbi.mobile_number,  
                    kbi.business_type,  
                    kbi.is_gst_avail,  
                    kbi.gst_no,  
                    kbi.is_msme_avail,  
                    kbi.msme_no,  
                    kbi.pan_no,  
                    kbi.is_active,  
                    kbi.status,  
                    kbi.supp_code,  
                    kbi.old_supp_code,  
                    kbi.reference_no,  
                    kbi.instance_id,  
                    kbi.workflow_types_id  
                FROM kyc_basic_info kbi  
                WHERE kbi.kyc_basic_info_sno = @kyc_basic_info_sno  
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER  
            );  
  
            -- 2. Insert rejection record into history  
            INSERT INTO kyc_history (  
                kyc_basic_info_sno,  
                kyc_edit_data,  
                is_active,  
                approver_ecno,  
                status,  
                status_by,  
                status_date  
            )  
            VALUES (  
                @kyc_basic_info_sno,  
                @current_edit_data,  
                'Y',  
                @ecno,  
                'R',  
                @ecno,  
                GETDATE()  
            );  
  
            -- 3. Update KYC record status to Rejected  
            UPDATE kyc_basic_info  
            SET status        = 'R',  
                modified_by   = @ecno,  
                modified_date = GETDATE()  
            WHERE kyc_basic_info_sno = @kyc_basic_info_sno;  
  
            SELECT 'SUCCESS'       AS result,  
                   'KYC rejected.' AS message,  
                   'R'             AS status;  
        END  
  
        -- ─── Cleanup ─────────────────────────────────────────────────  
        DROP TABLE #approval_stages;  
  
    END TRY  
    BEGIN CATCH  
        IF OBJECT_ID('tempdb..#approval_stages') IS NOT NULL  
            DROP TABLE #approval_stages;  
  
        SELECT  
            'ERROR'           AS result,  
            ERROR_NUMBER()    AS error_number,  
            ERROR_MESSAGE()   AS error_message,  
            ERROR_LINE()      AS error_line,  
            ERROR_PROCEDURE() AS error_procedure;  
    END CATCH  
  
END;
GO

-- ── 7. Approval queue: also list PRs the caller is the ALTERNATE for, once overdue ─────
-- Same as before (current approver + hierarchy scope) plus: my_role / cycle_no /
-- awaiting_requester / stage_pending_since. The requester of a PR that was sent
-- back to them already matches current_approver_id.
CREATE OR ALTER PROCEDURE dbo.sp_get_pr_details_for_approval
    @Ecno           VARCHAR(20),
    @HierarchyJson  NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY

        SELECT
            vw.*,
            CASE WHEN vw.current_approver_id = @Ecno THEN 'PRIMARY' ELSE 'ALTERNATE' END AS my_role,
            ai.cycle_no             AS approval_cycle_no,
            ai.awaiting_requester   AS awaiting_requester,
            ai.current_since        AS stage_pending_since
        FROM dbo.vw_PR_Basic_Info vw
        LEFT JOIN dbo.approval_instance ai
               ON ai.entity_type = 'PurchaseRequisition' AND ai.entity_ref_id = vw.pr_basic_sno
        WHERE vw.status = 'P'
          AND (
                vw.current_approver_id = @Ecno
                OR EXISTS (
                    SELECT 1
                    FROM dbo.approval_instance a2
                    CROSS APPLY OPENJSON(a2.stages_json) st
                    WHERE a2.entity_type = 'PurchaseRequisition'
                      AND a2.entity_ref_id = vw.pr_basic_sno
                      AND a2.status = 'P' AND a2.awaiting_requester = 0
                      AND st.[key] = CAST(a2.current_seq AS NVARCHAR(10))
                      AND EXISTS (SELECT 1 FROM OPENJSON(st.value, '$.alternates') a WHERE a.value COLLATE DATABASE_DEFAULT = @Ecno)
                      AND DATEDIFF(MINUTE, a2.current_since, GETDATE())
                          >= ISNULL(TRY_CAST(JSON_VALUE(st.value, '$.escalation_hours') AS INT), 24) * 60
                )
              )
          AND (
                @HierarchyJson IS NULL
                OR EXISTS (
                    SELECT 1
                    FROM OPENJSON(@HierarchyJson)
                    WITH (
                        com_sno INT '$.com_sno',
                        div_sno INT '$.div_sno',
                        brn_sno INT '$.brn_sno'
                    ) h
                    WHERE h.com_sno = vw.com_sno
                      AND (h.div_sno IS NULL OR h.div_sno = vw.div_sno)
                      AND (h.brn_sno IS NULL OR h.brn_sno = vw.brn_sno)
                )
              )

    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO

-- 145: PO approval screen needs the quotation's freight / other charges (and their GST %) to show them and
-- include them in the total. sp_nt_GetQuotationsForApproval never returned them, so the screen's total
-- silently left them out. Only change vs sql/144: four extra columns in the per-quotation JSON. Re-runnable.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetQuotationsForApproval
    @Ecno VARCHAR(20),
    @HierarchyJson NVARCHAR(MAX) = NULL
AS
BEGIN TRY
    SET NOCOUNT ON;

    ;WITH pr_groups AS
    (
        SELECT
            pbf.pr_basic_sno,
            pbf.brn_sno,
            vadr.brn_name,
            vadr.brn_prefix,
            vadr.dept_name,
            vadr.div_prefix,
            vadr.div_name,
            vadr.div_sno,
            vadr.com_name,
            vadr.com_sno,
            vadr.company_address,
            vadr.branch_address,
            vve.ename AS pr_created_by_name,
            pbf.dept_sno,
            pbf.reg_date,
            pbf.required_date,
            pbf.priority_sno,
            pbf.purpose,
            pbf.is_active,
            pbf.created_by,
            pbf.created_date,
            pbf.modified_by,
            pbf.modified_date,
            pbf.workflow_types_id AS pr_workflow_types_id,
            pbf.current_approver_id AS pr_current_approver_id,
            pbf.status AS pr_status,
            pbf.pr_no AS base_pr_no,
            g.grp,
            gc.group_count,
            -- ✅ DISPLAY value: suffix /group only when there is more than one bucket
            CASE
                WHEN g.grp IS NOT NULL AND gc.group_count > 1
                    THEN pbf.pr_no + '/' + CAST(g.grp AS VARCHAR(10))
                ELSE pbf.pr_no
            END AS split_pr_no
        FROM pr_basic_info pbf
        INNER JOIN vw_ActiveDeptRecords vadr
            ON pbf.brn_sno = vadr.brn_sno
           AND pbf.dept_sno = vadr.dept_sno
        INNER JOIN vw_verified_employees vve
            ON pbf.created_by = vve.ecno
        OUTER APPLY
        (
            SELECT DISTINCT pid.[group] AS grp
            FROM pr_item_details pid
            WHERE pid.pr_basic_sno = pbf.pr_basic_sno
              AND pid.is_active = 'Y'
        ) g

        OUTER APPLY
        (
            -- ✅ FIX: COUNT(DISTINCT [group]) ignores NULLs, so a PR with
            --        ungrouped items (group = NULL) + one numbered group (group = 1)
            --        was counted as 1 instead of 2, which made the CASE above
            --        skip the "/group" suffix. We add 1 if any NULL-group item exists.
            SELECT
                COUNT(DISTINCT pid2.[group])
                + MAX(CASE WHEN pid2.[group] IS NULL THEN 1 ELSE 0 END) AS group_count
            FROM pr_item_details pid2
            WHERE pid2.pr_basic_sno = pbf.pr_basic_sno
              AND pid2.is_active = 'Y'
        ) gc
        WHERE pbf.is_active = 'Y'
          AND pbf.status = 'A'
    ),

    -- ✅ Pre-filter only PRs that have quotations pending for this approver.
    --    Quotations are stored against the BASE pr_no, so we match on base_pr_no.
    --    (If your quotations are stored as 'PR.../group', change to pg.split_pr_no.)
    eligible_prs AS
    (
        SELECT DISTINCT pg.pr_basic_sno, pg.grp
        FROM pr_groups pg
        INNER JOIN supplier_quotation_info sq
            ON sq.pr_no = pg.split_pr_no
           AND sq.pr_no = pg.split_pr_no          -- ⬅ join key (was split_pr_no)
        WHERE sq.is_active = 1
          AND sq.status IN ('P')
        AND sq.approver_ecno = @Ecno
    )

    SELECT
        -- ── PR Header ────────────────────────────────────────────
        pg.pr_basic_sno,
        pg.split_pr_no          AS pr_no,          -- ✅ now returns PR26270001/1 for grouped rows
        pg.base_pr_no,
        pg.grp                  AS [group],

        pg.brn_sno,
        pg.brn_name,
        pg.brn_prefix,
        pg.dept_name,
        pg.div_prefix,
        pg.div_name,
        pg.div_sno,
        pg.com_name,
        pg.com_sno,
        pg.company_address,
        pg.branch_address,
        pg.dept_sno,

        pg.reg_date,
        pg.required_date,
        pg.priority_sno,
        pg.purpose,

        pg.pr_created_by_name,
        pg.created_by           AS pr_created_by,
        pg.created_date         AS pr_created_date,

        -- ── PR Items (original) ───────────────────────────────────
        JSON_QUERY(
        (
            SELECT
                pid.pr_item_sno,
                pid.pr_basic_sno,
                pid.prod_sno,
                COALESCE(pm.prod_name, svcm1.service_name) AS prod_name,
                COALESCE(pm.prod_code, svcm1.service_code) AS prod_code,
                pm.prod_notes,
                pid.specification,
                pid.qty,
                pid.unit,
                uom.uom_name,
                uom.uom_code,
                pid.est_cost,
                pid.total_cost,
                pid.remarks,
                pid.[group],
                CASE
                    WHEN pid.[group] IS NOT NULL AND pg.group_count > 1
                        THEN pg.base_pr_no + '/' + CAST(pid.[group] AS VARCHAR(10))
                    ELSE pg.base_pr_no
                END AS pr_no
            FROM pr_item_details pid
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = pid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = pid.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
            INNER JOIN uom_master uom      ON uom.uom_sno  = pid.unit
            WHERE pid.pr_basic_sno = pg.pr_basic_sno
              AND pid.is_active = 'Y'
              AND (
                    (pid.[group] = pg.grp)
                    OR (pid.[group] IS NULL AND pg.grp IS NULL)
                  )
            FOR JSON PATH
        )) AS original_pr_item_details,

        -- ── ✅ All Quotations for this PR as a JSON array ─────────
        JSON_QUERY(
        (
            SELECT
                sq.sq_basic_sno,
                sq.vendor_sno,
                vgaki.company_name,
                vgaki.contact_person,
                vgaki.email,
                vgaki.mobile_number,
                vgaki.business_type,
                vgaki.gst_no,
                vgaki.pan_no,
                vgaki.supp_code,
                vgaki.kyc_address,
                sq.quotation_ref_no,
                sq.quotation_date,
                sq.valid_upto,
                sq.currency_code,
                sq.payment_terms,
                sq.delivery_days,
                sq.remarks,

                CAST(CASE WHEN ISNULL(sq.is_selected, 0) = 1 THEN 1 ELSE 0 END AS BIT) AS is_selected,

                sq.is_active,
                sq.workflow_types_id,
                sq.status,
                sq.created_by,
                sq.created_date,
                sq.modifed_by,
                sq.modifed_date,
                sq.sq_quotation_file,
                sq.transferred_from,
                sq.transferred_to,
                sq.approver_ecno,
                sq.buyback_available,
                sq.buyback_value,
                sq.advance_payment_required,
                sq.advance_payment_pct,
                sq.freight_charges,
                sq.freight_gst_pct,
                sq.freight_type,
                sq.other_charges,
                sq.other_charges_gst_pct,
                sq.sq_adv_sno,

                COALESCE(appr.ename, apprns.full_name)  AS approver_name,
                sqcr.ename  AS quotation_created_by_name,

                -- Quotation Items
                JSON_QUERY(
                (
                    SELECT
                        sid.sq_item_sno,
                        sid.sq_basic_sno,
                        sid.pr_item_sno,
                        sid.prod_sno,
                        COALESCE(pm2.prod_name, svcm2.service_name) AS prod_name,
                        COALESCE(pm2.prod_code, svcm2.service_code) AS prod_code,
                       sid.specification,
                        sid.qty,
                        sid.unit,
                        uom2.uom_name,
                        uom2.uom_code,
                        sid.unit_price,
                        sid.discount_pct,
                        sid.tax_pct,
                        sid.total_amount,
                        sid.delivery_days,                            sid.remarks,
                        JSON_QUERY(sid.additional_json) AS additional,
                        pid2.est_cost   AS pr_est_cost,
                        pid2.total_cost AS pr_total_cost,
                        pid2.qty        AS pr_qty
                    FROM supplier_quotation_items sid
                    LEFT JOIN dbo.product_master pm2 ON pm2.prod_sno = sid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp2 ON svcp2.pr_item_sno = sid.pr_item_sno AND svcp2.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm2 ON svcm2.service_sno = svcp2.service_sno
                    INNER JOIN uom_master uom2     ON uom2.uom_sno  = sid.unit
              INNER  JOIN pr_item_details pid2 ON pid2.pr_item_sno = sid.pr_item_sno
                    WHERE
                    sid.sq_basic_sno = sq.sq_basic_sno
                      AND sid.is_active = 1
                    FOR JSON PATH
                )) AS quotation_item_details,

                -- Advance Details
                JSON_QUERY(
                (
                    SELECT
                        sad.sq_adv_sno,
                        sad.sq_basic_sno,
                        sad.quotation_ref_no,
                        sad.payment_terms,
                        sad.advance_payment_pct,
                        sad.gst_applicable,
                        sad.gst_pct,
                        sad.reason,
                        sad.note,
                        sad.adv_issue_stages,
                        sad.is_active,
                        sad.created_by,
                        sad.created_date
                    FROM supplier_advance sad
                    WHERE sad.sq_basic_sno = sq.sq_basic_sno
                      AND sad.is_active = 'Y'
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                )) AS advance_details,

                -- Quotation History
                JSON_QUERY(
                (
                    SELECT
                        sh.sq_history_sno,
     sh.sq_basic_sno,
                        sh.status,
                        sh.status_by,
                        COALESCE(ve.ename, vens.full_name)  AS status_by_name,
                        sh.comment,
                        sh.action_type,
                        sh.pr_basic_sno,
                        sh.selected_by,
                        sh.pr_no,
                        sh.transferred_from,
                        sh.transferred_to,
                        sh.sq_edit_data
                    FROM supplier_quotation_history sh
                    LEFT JOIN vw_verified_employees ve ON ve.ecno = sh.status_by
                    LEFT JOIN dbo.nt_nonstaff_login vens ON vens.login_id = sh.status_by
                    WHERE sh.sq_basic_sno = sq.sq_basic_sno
                      AND sh.is_active = 1
                    FOR JSON PATH
                )) AS quotation_history,

                -- Workflow Stage
                (
                    SELECT  ws.stage_order_json
                    FROM workflow_stage ws
                    WHERE ws.workflow_types_id = sq.workflow_types_id
                      AND ws.is_active = 'Y'
                ) AS stage_order_json

            FROM supplier_quotation_info sq
            INNER  JOIN kyc_basic_info vm          ON vm.kyc_basic_info_sno = sq.vendor_sno
            LEFT   JOIN vw_verified_employees appr ON appr.ecno = sq.approver_ecno
            LEFT   JOIN dbo.nt_nonstaff_login apprns ON apprns.login_id = sq.approver_ecno
            INNER  JOIN vw_verified_employees sqcr ON sqcr.ecno = sq.created_by
            INNER JOIN vw_get_all_kyc_info vgaki  ON vgaki.kyc_basic_info_sno = sq.vendor_sno

            WHERE sq.pr_basic_sno = pg.pr_basic_sno
              AND sq.pr_no        = pg.split_pr_no   --
              AND sq.is_active    = 1
              AND sq.status      IN ('P')
              AND sq.approver_ecno = @Ecno
            ORDER BY
                CAST(CASE WHEN ISNULL(sq.is_selected, 0) = 1 THEN 1 ELSE 0 END AS BIT) DESC,
                sq.sq_basic_sno
            FOR JSON PATH   -- ✅ produces: [{ quotation1 }, { quotation2 }, ...]
        )) AS quotations

    FROM pr_groups pg
    INNER JOIN eligible_prs ep
        ON ep.pr_basic_sno = pg.pr_basic_sno
       AND (ep.grp = pg.grp OR (ep.grp IS NULL AND pg.grp IS NULL))
    WHERE (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                WHERE h.com_sno = pg.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = pg.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = pg.brn_sno)
          )
      )
    ORDER BY
        pg.pr_basic_sno,
        pg.grp;

END TRY
BEGIN CATCH
    DECLARE @ErrorMessage  NVARCHAR(4000) = ERROR_MESSAGE(),
            @ErrorSeverity INT            = ERROR_SEVERITY(),
            @ErrorState    INT            = ERROR_STATE();

    RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
END CATCH;
GO

-- ------------------------------------------------------------
-- sp_get_kyc_approval: as sql/110 + active bank rows only + what the approver needs to know about a resubmission.
-- ------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.sp_get_kyc_approval
    @Ecno VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        IF NULLIF(LTRIM(RTRIM(@Ecno)), '') IS NULL
            THROW 50001, 'Ecno cannot be null or empty.', 1;

        SELECT v.*,
               CAST(NULL AS NVARCHAR(200)) AS business_type_name,
               rs.resubmit_count, rs.resubmitted_date, rs.resubmit_note, rs.last_reject_reason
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
        WHERE v.approver_ecno = @Ecno
          AND v.status = 'P';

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

IF OBJECT_ID('dbo.fn_po_quotation_approval_context', 'IF') IS NOT NULL DROP FUNCTION dbo.fn_po_quotation_approval_context;
IF OBJECT_ID('dbo.fn_kyc_approval_context', 'IF') IS NOT NULL DROP FUNCTION dbo.fn_kyc_approval_context;
UPDATE dbo.approval_condition_field SET is_active = 'N' WHERE entity_type IN ('PurchaseOrder', 'KYC');
GO
