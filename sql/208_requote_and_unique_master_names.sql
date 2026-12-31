-- Re-quote after a rejected quotation; unique Priority and Payment Mode names.
-- cd backend-stpl && node sql/run_sql.mjs sql/208_requote_and_unique_master_names.sql
-- ============================================================
-- Exclude vendor-driven PRs from the Purchase Team screen
-- Database: Non_trade_Dev (MSSQL)
--
-- sp_nt_GetApprovedPRsForPurchase (predates this repo's sql/ convention —
-- reproduced byte-for-byte from OBJECT_DEFINITION(), same convention as
-- 33_nonstaff_approver_name_display.sql / 63_vw_pr_basic_info_vendor_driven.sql)
-- lists every status='A' PR that has no supplier_quotation_history row yet,
-- with no request_mode filter at all. Vendor-driven PRs never go through
-- the quotation flow, so they never get a supplier_quotation_history row —
-- they were showing up in the Purchase Team screen permanently, even after
-- their PO was already auto-created and emailed to the vendor
-- (sp_nt_CreateVendorDrivenPOFromPR / PR.controller.js#approvePr). Vendor-
-- driven PRs have their own dedicated queue (sp_nt_GetVendorDrivenApprovedPRs)
-- and don't belong here at all, at any stage — a straight request_mode
-- exclusion, not a "has a PO yet" check.
--
-- Only additive change: pbf.request_mode is now selected through the CTE,
-- and the final WHERE excludes it. Every other line is unchanged from the
-- live definition.
-- ============================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedPRsForPurchase
    @HierarchyJson NVARCHAR(MAX) = NULL
AS
BEGIN TRY

    WITH pr_with_groups AS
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
            vve.ename                     AS created_by_name,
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
            pbf.request_mode,
            g.grp                         AS [group],
            CASE
                WHEN g.grp IS NOT NULL AND g.group_count > 1
                    THEN pbf.pr_no + '/' + CAST(g.grp AS VARCHAR(10))
                ELSE pbf.pr_no
            END                            AS pr_no,
            pbf.workflow_types_id,
            pbf.current_approver_id,
            pbf.status,
            pbf.pr_no                     AS base_pr_no,  -- Keep base pr_no for joining

            (
                SELECT
                    pid.pr_item_sno,
                    pid.pr_basic_sno,
                    pid.prod_sno,
                    pid.service_sno,
                    pid.item_type,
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
                    pid.created_by,
                    pid.created_date,
                    pid.modified_by,
                    pid.modified_date,
                    pid.is_active,
                    pid.[group],
                    pid.pr_no
                FROM pr_item_details pid
                INNER JOIN uom_master uom
                    ON uom.uom_sno = pid.unit
                LEFT JOIN dbo.product_master pm ON pm.prod_sno = pid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = pid.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
                WHERE pid.pr_basic_sno = pbf.pr_basic_sno
                  AND pid.is_active = 'Y'
                  AND (pid.[group] = g.grp OR (pid.[group] IS NULL AND g.grp IS NULL))
                FOR JSON PATH
            ) AS pr_item_details,

            (
                SELECT ws.stage_order_json
                FROM workflow_stage ws
                WHERE ws.workflow_types_id = pbf.workflow_types_id
                  AND ws.is_active = 'Y'
            ) AS stage_order_json,

            (
                SELECT
                    phd.status_by,
                    vve.ename,
                    phd.status_date,
                    phd.commends,
                    phd.pr_edit_data
                FROM pr_history_data phd
                INNER JOIN vw_verified_employees vve
                    ON phd.status_by = vve.ecno
                WHERE phd.pr_basic_sno = pbf.pr_basic_sno
                FOR JSON PATH
            ) AS pr_history_data,

            g.group_count

        FROM pr_basic_info pbf
        INNER JOIN workflow_types wt
            ON pbf.workflow_types_id = wt.workflow_types_id
        INNER JOIN vw_ActiveDeptRecords vadr
            ON pbf.brn_sno = vadr.brn_sno
           AND pbf.dept_sno = vadr.dept_sno
        INNER JOIN vw_verified_employees vve
            ON pbf.created_by = vve.ecno
        OUTER APPLY
        (
            SELECT
                pid.[group]        AS grp,
                COUNT(*) OVER ()   AS group_count
            FROM pr_item_details pid
            WHERE pid.pr_basic_sno = pbf.pr_basic_sno
              AND pid.is_active = 'Y'
            GROUP BY pid.[group]
        ) g
    )

    SELECT
        pr_basic_sno,
        brn_sno,
        brn_name,
        brn_prefix,
        dept_name,
        div_prefix,
        div_name,
        div_sno,
        com_name,
        com_sno,
        created_by_name,
        dept_sno,
        reg_date,
        required_date,
        priority_sno,
        purpose,
        is_active,
        created_by,
        created_date,
        modified_by,
        modified_date,
        [group],
        pr_no,
        workflow_types_id,
        current_approver_id,
        status,
        pr_item_details,
        stage_order_json,
        pr_history_data,
        CASE
            WHEN (SELECT COUNT(sqi.pr_no)
                  FROM supplier_quotation_info sqi
                  WHERE sqi.pr_no = p.pr_no) > 0
                THEN CAST(1 AS BIT)
            ELSE CAST(0 AS BIT)
        END AS isQuotationSubmitted
    FROM pr_with_groups p
    WHERE status = 'A'
      AND (p.request_mode IS NULL OR p.request_mode <> 'VENDOR_DRIVEN')
      AND NOT EXISTS
      (
          SELECT 1
          FROM supplier_quotation_history sqh
          -- sql/208: a rejected quotation does not count, so the PR comes back to be quoted again
          JOIN supplier_quotation_info sqs ON sqs.sq_basic_sno = sqh.sq_basic_sno AND sqs.status <> 'R'
          WHERE sqh.pr_no = p.pr_no
            AND sqh.is_active = 1
      )
      AND (
          @HierarchyJson IS NULL
          OR EXISTS
          (
              SELECT 1
              FROM OPENJSON(@HierarchyJson)
              WITH (
                  com_sno INT '$.com_sno',
                  div_sno INT '$.div_sno',
                  brn_sno INT '$.brn_sno'
              ) h
              WHERE h.com_sno = p.com_sno
                AND (h.div_sno IS NULL OR h.div_sno = p.div_sno)
                AND (h.brn_sno IS NULL OR h.brn_sno = p.brn_sno)
          )
      );

END TRY
BEGIN CATCH
    DECLARE @ErrorMessage2  NVARCHAR(4000) = ERROR_MESSAGE(),
            @ErrorSeverity2 INT            = ERROR_SEVERITY(),
            @ErrorState2    INT            = ERROR_STATE();

    RAISERROR(@ErrorMessage2, @ErrorSeverity2, @ErrorState2);
END CATCH;
GO
-- ============================================================================
-- PriorityMaster (priority_master: priority_sno PK, is_active)
-- Create was already bulk-safe (no root-level pre-check) â€” only needs to
-- return real rows instead of the Status/Message wrapper.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_CreatePriorityRecords]
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 50000, N'Invalid JSON payload provided.', 1;

    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (priority_name VARCHAR(50) '$.priority_name')
        WHERE priority_name IS NULL OR LTRIM(RTRIM(priority_name)) = ''
    )
        THROW 50001, N'priority_name is required for every row.', 1;

    -- sql/208: the name must be new, both against saved rows and within this batch.
    IF EXISTS (SELECT 1 FROM OPENJSON(@json) WITH (priority_name VARCHAR(50) '$.priority_name') j
               JOIN dbo.priority_master m ON LTRIM(RTRIM(m.priority_name)) = LTRIM(RTRIM(j.priority_name)) AND ISNULL(m.is_active, 'Y') NOT IN ('N', '0'))
       OR EXISTS (SELECT 1 FROM OPENJSON(@json) WITH (priority_name VARCHAR(50) '$.priority_name')
                  GROUP BY LTRIM(RTRIM(priority_name)) HAVING COUNT(*) > 1)
        THROW 59010, N'A priority with this name already exists.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Inserted TABLE (priority_sno INT);

        INSERT INTO dbo.priority_master (priority_name, priority_desc, is_active)
        OUTPUT INSERTED.priority_sno INTO @Inserted
        SELECT LTRIM(RTRIM(priority_name)), LTRIM(RTRIM(priority_desc)), 'Y'
        FROM OPENJSON(@json)
        WITH (
            priority_name VARCHAR(50) '$.priority_name',
            priority_desc VARCHAR(50) '$.priority_desc'
        );

        COMMIT TRANSACTION;

        SELECT t.* FROM dbo.priority_master t JOIN @Inserted i ON i.priority_sno = t.priority_sno;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdatePriorityRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.priority_sno') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.priority_master WHERE priority_sno = @id)
    BEGIN
        RAISERROR('Priority not found.', 16, 1);
        RETURN;
    END

    -- sql/208: renaming onto another row's name is refused.
    IF EXISTS (SELECT 1 FROM dbo.priority_master m
               WHERE m.priority_sno <> @id AND ISNULL(m.is_active, 'Y') NOT IN ('N', '0')
                 AND LTRIM(RTRIM(m.priority_name)) = LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.priority_name')))
                 AND m.priority_name <> (SELECT priority_name FROM dbo.priority_master WHERE priority_sno = @id))
    BEGIN
        RAISERROR('A priority with this name already exists.', 16, 1);
        RETURN;
    END

    UPDATE dbo.priority_master
    SET priority_name = ISNULL(JSON_VALUE(@jsonInput, '$.priority_name'), priority_name),
        priority_desc = ISNULL(JSON_VALUE(@jsonInput, '$.priority_desc'), priority_desc)
    WHERE priority_sno = @id;

    SELECT * FROM dbo.priority_master WHERE priority_sno = @id;
END
GO
-- ============================================================================
-- PaymentModeMaster (payment_mode_master: payment_mode_sno PK, is_active)
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreatePaymentModeRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 50000, N'Invalid JSON payload provided.', 1;

    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (payment_mode_code NVARCHAR(20) '$.payment_mode_code', payment_mode_name NVARCHAR(50) '$.payment_mode_name')
        WHERE payment_mode_code IS NULL OR LTRIM(RTRIM(payment_mode_code)) = '' OR payment_mode_name IS NULL OR LTRIM(RTRIM(payment_mode_name)) = ''
    )
        THROW 59001, N'payment_mode_code and payment_mode_name are required for every row.', 1;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (payment_mode_code NVARCHAR(20) '$.payment_mode_code') j
        JOIN dbo.payment_mode_master m ON m.payment_mode_code = UPPER(j.payment_mode_code)
    )
        THROW 59002, N'A payment mode with this code already exists.', 1;

    -- sql/208: the name must be new, both against saved rows and within this batch.
    IF EXISTS (SELECT 1 FROM OPENJSON(@json) WITH (payment_mode_name NVARCHAR(50) '$.payment_mode_name') j
               JOIN dbo.payment_mode_master m ON LTRIM(RTRIM(m.payment_mode_name)) = LTRIM(RTRIM(j.payment_mode_name)) AND ISNULL(m.is_active, 'Y') NOT IN ('N', '0'))
       OR EXISTS (SELECT 1 FROM OPENJSON(@json) WITH (payment_mode_name NVARCHAR(50) '$.payment_mode_name')
                  GROUP BY LTRIM(RTRIM(payment_mode_name)) HAVING COUNT(*) > 1)
        THROW 59010, N'A payment mode with this name already exists.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Inserted TABLE (payment_mode_sno INT);

        INSERT INTO dbo.payment_mode_master (payment_mode_code, payment_mode_name, is_active, created_by)
        OUTPUT INSERTED.payment_mode_sno INTO @Inserted
        SELECT UPPER(payment_mode_code), payment_mode_name, 'Y', created_by
        FROM OPENJSON(@json)
        WITH (
            payment_mode_code NVARCHAR(20) '$.payment_mode_code',
            payment_mode_name NVARCHAR(50) '$.payment_mode_name',
            created_by         VARCHAR(20) '$.created_by'
        );

        COMMIT TRANSACTION;

        SELECT t.* FROM dbo.payment_mode_master t JOIN @Inserted i ON i.payment_mode_sno = t.payment_mode_sno;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdatePaymentModeRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_mode_sno') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.payment_mode_master WHERE payment_mode_sno = @id)
    BEGIN
        RAISERROR('Payment mode not found.', 16, 1);
        RETURN;
    END

    -- sql/208: renaming onto another row's name is refused.
    IF EXISTS (SELECT 1 FROM dbo.payment_mode_master m
               WHERE m.payment_mode_sno <> @id AND ISNULL(m.is_active, 'Y') NOT IN ('N', '0')
                 AND LTRIM(RTRIM(m.payment_mode_name)) = LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.payment_mode_name')))
                 AND m.payment_mode_name <> (SELECT payment_mode_name FROM dbo.payment_mode_master WHERE payment_mode_sno = @id))
    BEGIN
        RAISERROR('A payment mode with this name already exists.', 16, 1);
        RETURN;
    END

    UPDATE dbo.payment_mode_master
    SET payment_mode_code = ISNULL(UPPER(JSON_VALUE(@jsonInput, '$.payment_mode_code')), payment_mode_code),
        payment_mode_name = ISNULL(JSON_VALUE(@jsonInput, '$.payment_mode_name'), payment_mode_name),
        modified_date     = GETDATE(),
        modified_by       = JSON_VALUE(@jsonInput, '$.modified_by')
    WHERE payment_mode_sno = @id;

    SELECT * FROM dbo.payment_mode_master WHERE payment_mode_sno = @id;
END
GO
