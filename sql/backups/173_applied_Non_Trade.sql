-- Migration 173 as applied to Non_Trade (patched in place from the live definitions; see 173_services_on_pr_patches.mjs)
GO
-- usp_InsertPurchaseRequest
SET QUOTED_IDENTIFIER ON
GO
-- ── usp_InsertPurchaseRequest: route Regular PRs through the mapping ──────
CREATE OR ALTER   PROCEDURE [dbo].[usp_InsertPurchaseRequest]
    @jsonInput NVARCHAR(MAX),
    @pr_no     VARCHAR(20) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @com_sno            INT,
                @div_sno            INT,
                @brn_sno            INT,
                @dept_sno           INT,
                @reg_date           DATE,
                @required_date      DATE,
                @priority_sno       INT,
                @purpose            NVARCHAR(500),
                @current_year       VARCHAR(10),
                @pr_prefix          VARCHAR(20),
                @sequence_number    INT,
                @pr_basic_sno       INT,
                @created_by         VARCHAR(20),
                @workflow_types_id  INT,
                @first_approver     VARCHAR(20),
                @workflow_id        INT,
                @items_inserted     INT,
                @requisition_type   VARCHAR(30),
                @category           VARCHAR(20),
                @source_invoice_sno INT;

        SET @current_year = dbo.fn_GetFinancialYear(GETDATE());
        SET @pr_prefix    = 'PR' + @current_year ;

        SELECT @sequence_number = ISNULL(MAX(
            CASE
                WHEN pr_no LIKE @pr_prefix + '%'
                THEN TRY_CAST(
                         SUBSTRING(pr_no, LEN(@pr_prefix) + 1, LEN(pr_no))
                     AS INT)
                ELSE 0
            END
        ), 0) + 1
        FROM [Non_Trade].[dbo].[pr_basic_info] WITH (UPDLOCK, HOLDLOCK)
        WHERE pr_no LIKE @pr_prefix + '%';

        SET @pr_no = @pr_prefix + RIGHT('0000' + CAST(@sequence_number AS VARCHAR(4)), 4);

        SELECT
            @com_sno            = JSON_VALUE(@jsonInput, '$.basicInfo.com_sno'),
            @div_sno            = JSON_VALUE(@jsonInput, '$.basicInfo.div_sno'),
            @brn_sno            = JSON_VALUE(@jsonInput, '$.basicInfo.brn_sno'),
            @dept_sno           = JSON_VALUE(@jsonInput, '$.basicInfo.dept_sno'),
            @reg_date           = JSON_VALUE(@jsonInput, '$.basicInfo.req_date'),
            @required_date      = JSON_VALUE(@jsonInput, '$.basicInfo.required_date'),
            @priority_sno       = JSON_VALUE(@jsonInput, '$.basicInfo.priority_sno'),
            @purpose            = NULLIF(JSON_VALUE(@jsonInput, '$.basicInfo.purpose'), ''),
            @requisition_type   = NULLIF(JSON_VALUE(@jsonInput, '$.basicInfo.requisition_type'), ''),
            @source_invoice_sno = TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.source_invoice_sno') AS INT),
            @created_by         = JSON_VALUE(@jsonInput, '$.ecno');

        SET @category = CASE @requisition_type
            WHEN 'civil_works'     THEN 'CIVIL'
            WHEN 'electrical_works' THEN 'ELECTRICAL'
            WHEN 'transportation'  THEN 'TRANSPORTATION'
            WHEN 'routine'         THEN 'ROUTINE'
            ELSE NULL
        END;

        IF @com_sno IS NULL
            THROW 50010, 'Company (com_sno) is required.', 1;

        IF @div_sno IS NULL
            THROW 50011, 'Division (div_sno) is required.', 1;

        IF @brn_sno IS NULL
            THROW 50001, 'Branch (brn_sno) is required.', 1;

        IF @reg_date IS NULL
            THROW 50002, 'Request date (req_date) is required.', 1;

        IF @required_date IS NULL
            THROW 50003, 'Required date is required.', 1;

        IF @created_by IS NULL
            THROW 50004, 'Created by is required.', 1;

        -- Validate items array has at least one valid PRODUCT line
        -- (prod_sno + unit_sno). Service lines removed along with the
        -- Service Agreement feature.
        IF NOT EXISTS (
            SELECT 1
            FROM OPENJSON(@jsonInput, '$.items')
            WHERE ((JSON_VALUE(value, '$.prod_sno') IS NOT NULL
               AND JSON_VALUE(value, '$.prod_sno') != ''
               AND TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NOT NULL)
               OR (TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL
               AND TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT) IS NOT NULL))
              AND JSON_VALUE(value, '$.unit_sno')  IS NOT NULL
              AND JSON_VALUE(value, '$.unit_sno')  != ''
        )
            THROW 50005, 'At least one valid item (product or service, with a unit) is required.', 1;

      SELECT
    @workflow_id       = wt.workflow_id,
    @workflow_types_id = wt.workflow_types_id
FROM workflow_types wt
INNER JOIN approval_workflow_master awm
    ON awm.workflow_id = wt.workflow_id
WHERE wt.brn_sno  = @brn_sno
  AND wt.dept_sno = @dept_sno
  AND wt.com_sno  = @com_sno
  AND wt.div_sno  = @div_sno
  AND awm.entity_type  = dbo.fn_resolve_approval_entity('PurchaseRequisition', 'NORMAL')
  AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y');
        SELECT @workflow_types_id = workflow_types_id
        FROM workflow_types
       WHERE brn_sno  = @brn_sno
          AND dept_sno = @dept_sno
          AND com_sno=@com_sno
          AND div_sno=@div_sno
          AND workflow_id=@workflow_id
          AND is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = workflow_types.workflow_types_id AND act_ws.is_active = 'Y');

        IF @workflow_types_id IS NULL
            THROW 50006, 'No workflow configuration found for this branch and department.', 1;

        SELECT @first_approver = JSON_VALUE(s2.value, '$.approver_ecno')
        FROM vw_workflow_stages AS ws
        CROSS APPLY OPENJSON(ws.stages_json) AS s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) AS s2
        WHERE ws.workflow_types_id = @workflow_types_id
          AND s.[key]  = '0'
          AND s2.[key] = '0';

        IF @first_approver IS NULL
            THROW 50007, 'No approver found for the first stage of the workflow.', 1;

        INSERT INTO [Non_Trade].[dbo].[pr_basic_info]
        (
            [pr_no],               [com_sno],            [div_sno],
            [brn_sno],             [dept_sno],           [reg_date],
            [required_date],       [priority_sno],       [purpose],
            [is_active],           [created_by],         [created_date],
            [workflow_types_id],   [current_approver_id],[status],
            [category],            [source_invoice_sno]
        )
        VALUES
        (
            @pr_no,                @com_sno,             @div_sno,
            @brn_sno,              @dept_sno,            @reg_date,
            @required_date,        @priority_sno,        @purpose,
            'Y',                   @created_by,          GETDATE(),
            @workflow_types_id,    @first_approver,      'P',
            @category,             @source_invoice_sno
        );

        SET @pr_basic_sno = SCOPE_IDENTITY();

        -- ── Insert PR Item Details (product lines only — service_sno/
        -- agreement_sno no longer populated; those columns remain on the
        -- table but are permanently NULL for new rows going forward) ──────
        INSERT INTO [Non_Trade].[dbo].[pr_item_details]
        (
            [pr_no],        [pr_basic_sno],  [prod_sno],
            [qty],          [unit],          [est_cost],
            [total_cost],   [remarks],       [specification],
            [pr_prod_file], [item_type], [service_sno],
            [is_active],
            [created_by],   [created_date]
        )
        SELECT
            @pr_no,
            @pr_basic_sno,
            TRY_CAST(NULLIF(JSON_VALUE(value, '$.prod_sno'), '') AS INT),
            ISNULL(NULLIF(JSON_VALUE(value, '$.qty'), ''), '0'),
            NULLIF(JSON_VALUE(value, '$.unit_sno'), ''),
            ISNULL(NULLIF(JSON_VALUE(value, '$.est_cost'), ''), 0),
            ISNULL(NULLIF(JSON_VALUE(value, '$.total_cost'), ''), 0),
            ISNULL(NULLIF(JSON_VALUE(value, '$.remarks'),        ''), ''),
            ISNULL(NULLIF(JSON_VALUE(value, '$.service_desc'),   ''), ''),
            NULLIF(JSON_VALUE(value, '$.item_attachment'),       ''),
            CASE WHEN TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL THEN 'service'
                 ELSE ISNULL(NULLIF(JSON_VALUE(value, '$.item_type'), ''), 'product') END,
            CASE WHEN TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL
                 THEN TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT) END,
            'Y',
            @created_by,
            GETDATE()
        FROM OPENJSON(@jsonInput, '$.items')
        WHERE ((JSON_VALUE(value, '$.prod_sno') IS NOT NULL
               AND JSON_VALUE(value, '$.prod_sno') != ''
               AND TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NOT NULL)
               OR (TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL
               AND TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT) IS NOT NULL))
              AND JSON_VALUE(value, '$.unit_sno')  IS NOT NULL
              AND JSON_VALUE(value, '$.unit_sno')  != '';

        SET @items_inserted = @@ROWCOUNT;

        IF @items_inserted = 0
            THROW 50008, 'No items were inserted. Check that items array is valid and non-empty.', 1;

        COMMIT TRANSACTION;

        SELECT
            'PR Data Saved Successfully. PR No: ' + @pr_no AS Message,
            'Success'                                       AS Status,
            @items_inserted                                 AS ItemsInserted;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        DECLARE @ErrorMessage  NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @ErrorSeverity INT    = ERROR_SEVERITY();
        DECLARE @ErrorState    INT            = ERROR_STATE();

        RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
    END CATCH
END;
GO
-- vw_PR_Basic_Info
SET QUOTED_IDENTIFIER ON
GO
-- Approval-queue view: add the header-level attachment (additive column,
-- everything else unchanged from 74_vendor_driven_extension_tables.sql).
CREATE OR ALTER   VIEW dbo.vw_PR_Basic_Info
AS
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
    COALESCE(vve.ename, nsl_c.full_name) AS created_by_name,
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
    pbf.category,
    pbf.source_invoice_sno,

    -- Vendor-Driven fields (additive) — NULL/'NORMAL' for every ordinary PR.
    pbf.request_mode,
    pvd.vendor_sno,
    vk.company_name              AS vendor_name,
    pvd.payment_cycle_days,
    pvd.attachment               AS vendor_driven_attachment,

    -- group number of this split row (NULL when the PR has no items)
    g.grp                       AS [group],

    -- append /group ONLY when the PR is actually split into >1 group
    CASE
       WHEN g.grp IS NOT NULL AND g.group_count > 1
            THEN pbf.pr_no + '/' + CAST(g.grp AS VARCHAR(10))
        ELSE pbf.pr_no
    END                         AS pr_no,

    pbf.workflow_types_id,
    pbf.current_approver_id,
    pbf.status,

    -- PR Item Details as JSON array (only items of THIS group)
    (
        SELECT
            pid.pr_item_sno,
            pid.pr_basic_sno,
            pid.item_type,
            pid.prod_sno,
            COALESCE(pm.prod_name, sm.service_name) AS prod_name,
            COALESCE(pm.prod_code, sm.service_code) AS prod_code,
            pm.prod_notes,
            pid.service_sno,
            sm.service_name,
            sm.service_code,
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
            pid.pr_no,
            pvid.item_rate                AS rate,
            pvid.gst_pct,
            pvid.discount_pct,
            pvid.taxable_amount,
            pvid.gst_amount,
            pid.pr_prod_file              AS item_attachment
        FROM pr_item_details pid
        LEFT JOIN dbo.pr_vendor_driven_item_details pvid
            ON pvid.pr_item_sno = pid.pr_item_sno
        LEFT JOIN uom_master uom
            ON uom.uom_sno = pid.unit
        LEFT JOIN product_master pm
            ON pid.prod_sno = pm.prod_sno
        LEFT JOIN service_master sm
            ON pid.service_sno = sm.service_sno
        WHERE pid.pr_basic_sno = pbf.pr_basic_sno
          AND pid.is_active = 'Y'
          AND (pid.[group] = g.grp OR (pid.[group] IS NULL AND g.grp IS NULL))
        FOR JSON PATH
    ) AS pr_item_details,

    -- Workflow stage JSON
    (
        SELECT
            ws.stage_order_json
        FROM workflow_stage ws
        WHERE ws.workflow_types_id = pbf.workflow_types_id
          AND ws.is_active = 'Y'
    ) AS stage_order_json,

    (
        SELECT
            phd.status_by, COALESCE(vve.ename, nsl.full_name) AS ename, phd.status_date, phd.commends, phd.pr_edit_data
        FROM pr_history_data phd
        LEFT JOIN vw_verified_employees vve
            ON phd.status_by = vve.ecno
        LEFT JOIN dbo.nt_nonstaff_login nsl
            ON phd.status_by = nsl.login_id
        WHERE phd.pr_basic_sno = pbf.pr_basic_sno
        FOR JSON PATH
    ) AS pr_history_data

FROM pr_basic_info pbf
INNER JOIN workflow_types wt
    ON pbf.workflow_types_id = wt.workflow_types_id
INNER JOIN vw_ActiveDeptRecords vadr
    ON pbf.brn_sno   = vadr.brn_sno
   AND pbf.dept_sno  = vadr.dept_sno
LEFT JOIN vw_verified_employees vve
    ON pbf.created_by = vve.ecno
LEFT JOIN dbo.nt_nonstaff_login nsl_c
    ON nsl_c.login_id = pbf.created_by
LEFT JOIN dbo.pr_vendor_driven_info pvd
    ON pvd.pr_basic_sno = pbf.pr_basic_sno
LEFT JOIN dbo.kyc_basic_info vk
    ON vk.kyc_basic_info_sno = pvd.vendor_sno
OUTER APPLY (
    -- one row per distinct group in this PR; group_count = number of groups
    SELECT
        pid.[group]      AS grp,
        COUNT(*) OVER () AS group_count
    FROM pr_item_details pid
    WHERE pid.pr_basic_sno = pbf.pr_basic_sno
      AND pid.is_active = 'Y'
    GROUP BY pid.[group]
) g
-- creator must exist as staff (HR) OR as a non-staff login (same rule as before, non-staff now counted)
WHERE vve.ecno IS NOT NULL OR nsl_c.login_id IS NOT NULL;
GO
-- sp_get_pr_details
SET QUOTED_IDENTIFIER ON
GO
  
CREATE OR ALTER  PROCEDURE [dbo].[sp_get_pr_details]       
AS      
BEGIN      
    SET NOCOUNT ON;      
          
    BEGIN TRY      
     SELECT 
    pbf.pr_no,
    pbf.reg_date,
    pbf.required_date,
    pbf.purpose,
    pbf.created_by,
    bm.brn_name,
    dm.dept_name,
    prm.priority_name,
    vve.BRANCH,
    vve.dept,
    vve.ename,

    (
        SELECT 
            pid.prod_sno,
            pid.qty,
            pid.est_cost,
            pid.total_cost,
            bm2.brn_name,
            dm2.dept_name,
            prm2.priority_name,
            COALESCE(pm.prod_name, svcm1.service_name) AS prod_name,
            um.uom_name,
            um.uom_code
        FROM pr_item_details pid
        LEFT JOIN dbo.product_master pm ON pm.prod_sno = pid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = pid.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
        INNER JOIN uom_master um 
            ON um.uom_sno = pid.unit
        INNER JOIN pr_basic_info pbf2 
            ON pbf2.pr_basic_sno = pid.pr_basic_sno
        INNER JOIN branch_master bm2 
            ON bm2.brn_sno = pbf2.brn_sno
        INNER JOIN dept_master dm2 
            ON dm2.dept_sno = pbf2.dept_sno
        INNER JOIN priority_master prm2 
            ON prm2.priority_sno = pbf2.priority_sno
        WHERE pid.pr_basic_sno = pbf.pr_basic_sno
        FOR JSON PATH
    ) AS items

FROM pr_basic_info pbf
INNER JOIN branch_master bm 
    ON pbf.brn_sno = bm.brn_sno
INNER JOIN dept_master dm 
    ON pbf.dept_sno = dm.dept_sno
INNER JOIN priority_master prm 
    ON prm.priority_sno = pbf.priority_sno
INNER JOIN vw_verified_employees vve 
    ON vve.ecno = pbf.created_by

WHERE pbf.is_active = 'Y'


  
    END TRY      
    BEGIN CATCH      
        DECLARE @ErrorMessage NVARCHAR(4000) = ERROR_MESSAGE();      
        DECLARE @ErrorNumber INT = ERROR_NUMBER();      
        DECLARE @ErrorSeverity INT = ERROR_SEVERITY();                   
        THROW;      
    END CATCH      
END 
GO
-- sp_nt_GetApprovedPRsForPurchase
SET QUOTED_IDENTIFIER ON
GO
-- ============================================================
-- Exclude vendor-driven PRs from the Purchase Team screen
-- Database: Non_Trade (MSSQL)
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

CREATE OR ALTER     PROCEDURE dbo.sp_nt_GetApprovedPRsForPurchase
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
-- sp_nt_CreateRfq
SET QUOTED_IDENTIFIER ON
GO
-- Creates an RFQ with its lines and one rfq_supplier row per invited supplier. E-mailing is done by the caller
-- (sp_nt_GetRfqEmailPayload gives it everything it needs; sp_nt_SetRfqEmailStatus records the outcome).
CREATE OR ALTER   PROCEDURE dbo.sp_nt_CreateRfq
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF ISJSON(@jsonInput) <> 1 THROW 53100, N'Invalid JSON input.', 1;

    DECLARE @pr_basic_sno INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.pr_basic_sno') AS INT),
            @pr_no        VARCHAR(50)   = NULLIF(JSON_VALUE(@jsonInput, '$.pr_no'), ''),
            @split_group  INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.split_group') AS INT),
            @com_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT),
            @div_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT),
            @brn_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT),
            @dept_sno     INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT),
            @due          DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.response_due_date') AS DATE),
            @notes        NVARCHAR(1000) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.notes'))), ''),
            @created_by   VARCHAR(20)   = NULLIF(JSON_VALUE(@jsonInput, '$.created_by'), ''),
            @rfq_sno      INT;

    IF @pr_basic_sno IS NULL THROW 53101, N'pr_basic_sno is required.', 1;
    IF @created_by IS NULL   THROW 53102, N'created_by is required.', 1;
    IF @due IS NULL          THROW 53103, N'Response due date is required.', 1;
    IF @due < CAST(GETDATE() AS DATE) THROW 53104, N'Response due date cannot be in the past.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.pr_basic_info WHERE pr_basic_sno = @pr_basic_sno) THROW 53105, N'Purchase requisition not found.', 1;

    DECLARE @vendors TABLE (vendor_sno INT PRIMARY KEY);
    INSERT INTO @vendors (vendor_sno)
    SELECT DISTINCT TRY_CAST([value] AS INT) FROM OPENJSON(@jsonInput, '$.vendor_snos') WHERE TRY_CAST([value] AS INT) IS NOT NULL;
    IF NOT EXISTS (SELECT 1 FROM @vendors) THROW 53106, N'Select at least one supplier.', 1;
    IF EXISTS (SELECT 1 FROM @vendors v WHERE NOT EXISTS (
            SELECT 1 FROM dbo.kyc_basic_info k WHERE k.kyc_basic_info_sno = v.vendor_sno AND k.status = 'A' AND ISNULL(k.is_active, 'Y') = 'Y'))
        THROW 53107, N'One or more of the selected suppliers is not an approved supplier.', 1;

    DECLARE @items TABLE (pr_item_sno INT, prod_sno INT, specification NVARCHAR(1000), qty DECIMAL(18,4), unit INT);
    INSERT INTO @items (pr_item_sno, prod_sno, specification, qty, unit)
    SELECT pr_item_sno, prod_sno, specification, qty, unit
    FROM OPENJSON(@jsonInput, '$.items')
    WITH (pr_item_sno INT '$.pr_item_sno', prod_sno INT '$.prod_sno', specification NVARCHAR(1000) '$.specification',
          qty DECIMAL(18,4) '$.qty', unit INT '$.unit');
    IF NOT EXISTS (SELECT 1 FROM @items) THROW 53108, N'Select at least one item to request a quotation for.', 1;
    IF EXISTS (SELECT 1 FROM @items i WHERE i.qty IS NULL OR i.qty <= 0
                  OR (i.prod_sno IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.pr_item_details p WHERE p.pr_item_sno = i.pr_item_sno AND p.service_sno IS NOT NULL)))
        THROW 53109, N'Every item needs a product or service and a quantity above zero.', 1;

    BEGIN TRAN;

    INSERT INTO dbo.rfq_info (pr_basic_sno, pr_no, split_group, com_sno, div_sno, brn_sno, dept_sno, response_due_date, notes, status, created_by)
    VALUES (@pr_basic_sno, @pr_no, @split_group, @com_sno, @div_sno, @brn_sno, @dept_sno, @due, @notes, 'O', @created_by);
    SET @rfq_sno = SCOPE_IDENTITY();

    UPDATE dbo.rfq_info SET rfq_no = 'RFQ-' + RIGHT('00000' + CAST(@rfq_sno AS VARCHAR(10)), 5) WHERE rfq_sno = @rfq_sno;

    INSERT INTO dbo.rfq_item (rfq_sno, pr_item_sno, prod_sno, specification, qty, unit)
    SELECT @rfq_sno, pr_item_sno, prod_sno, LEFT(specification, 200), qty, unit FROM @items;

    INSERT INTO dbo.rfq_supplier (rfq_sno, vendor_sno, status)
    SELECT @rfq_sno, vendor_sno, 'PENDING' FROM @vendors;

    INSERT INTO dbo.rfq_supplier_log (rfq_sno, rfq_supplier_sno, event_type, event_by, event_note)
    SELECT @rfq_sno, rs.rfq_supplier_sno, 'CREATED', @created_by, N'RFQ raised'
    FROM dbo.rfq_supplier rs WHERE rs.rfq_sno = @rfq_sno;

    COMMIT;

    SELECT rfq_sno, rfq_no FROM dbo.rfq_info WHERE rfq_sno = @rfq_sno;
END
GO
-- sp_nt_GetRfqsForPR
SET QUOTED_IDENTIFIER ON
GO
-- The RFQs of one PR (optionally narrowed to one Purchase entry by pr_no) with their suppliers and latest responses.
CREATE OR ALTER   PROCEDURE dbo.sp_nt_GetRfqsForPR
    @pr_basic_sno INT,
    @pr_no        VARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT r.rfq_sno, r.rfq_no, r.pr_basic_sno, r.pr_no, r.split_group, CONVERT(VARCHAR(10), r.response_due_date, 23) AS response_due_date, r.notes, r.status,
           r.created_by, CONVERT(VARCHAR(19), r.created_at, 120) AS created_at, r.close_reason, com.com_name,
           (SELECT ri.rfq_item_sno, ri.pr_item_sno, ri.prod_sno, COALESCE(pm.prod_name, svcm1.service_name) AS prod_name, ri.specification, ri.qty, ri.unit, um.uom_name AS unit_name
              FROM dbo.rfq_item ri
              LEFT JOIN dbo.product_master pm ON pm.prod_sno = ri.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = ri.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
              LEFT JOIN dbo.uom_master um ON um.uom_sno = ri.unit
             WHERE ri.rfq_sno = r.rfq_sno AND ri.is_active = 'Y'
             ORDER BY ri.rfq_item_sno
             FOR JSON PATH) AS items,
           (SELECT rs.rfq_supplier_sno, rs.vendor_sno, k.company_name, k.supp_code, rs.status,
                   rs.email_to, rs.email_sent, CONVERT(VARCHAR(19), rs.email_sent_at, 120) AS email_sent_at, rs.email_error, rs.email_count,
                   CONVERT(VARCHAR(19), rs.first_viewed_at, 120) AS first_viewed_at,
                   rs.response_count, rs.current_response_sno, rs.revision_note, CONVERT(VARCHAR(19), rs.revision_requested_at, 120) AS revision_requested_at, rs.decline_reason,
                   CONVERT(VARCHAR(10), ISNULL(rs.response_due_date, r.response_due_date), 23) AS due_date,
                   rs.taken_response_sno, rs.taken_sq_basic_sno, CONVERT(VARCHAR(19), rs.taken_at, 120) AS taken_at,
                   cur.version_no AS current_version, CONVERT(VARCHAR(19), cur.submitted_at, 120) AS last_submitted_at, cur.grand_total,
                   cur.quotation_ref_no, CONVERT(VARCHAR(10), cur.valid_upto, 23) AS valid_upto, cur.delivery_days, cur.payment_terms,
                   CAST(CASE WHEN l.supplier_login_sno IS NOT NULL AND l.is_active = 'Y' THEN 1 ELSE 0 END AS BIT) AS has_login
              FROM dbo.rfq_supplier rs
              JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = rs.vendor_sno
              LEFT JOIN dbo.rfq_response cur ON cur.rfq_response_sno = rs.current_response_sno
              LEFT JOIN dbo.nt_supplier_login l ON l.kyc_basic_info_sno = rs.vendor_sno
             WHERE rs.rfq_sno = r.rfq_sno
             ORDER BY k.company_name
             FOR JSON PATH) AS suppliers
    FROM dbo.rfq_info r
    LEFT JOIN dbo.company_master com ON com.com_sno = r.com_sno
    WHERE r.pr_basic_sno = @pr_basic_sno
      AND (@pr_no IS NULL OR r.pr_no = @pr_no)
      AND r.is_active = 'Y'
    ORDER BY r.rfq_sno DESC;
END
GO
-- sp_nt_GetRfqEmailPayload
SET QUOTED_IDENTIFIER ON
GO
-- Everything needed to e-mail the suppliers of an RFQ (or one supplier of it): 3 result sets
--   1. the RFQ header   2. the suppliers + where to send   3. the requested items
CREATE OR ALTER   PROCEDURE dbo.sp_nt_GetRfqEmailPayload
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @rfq_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.rfq_sno') AS INT),
            @rfq_supplier_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.rfq_supplier_sno') AS INT);

    IF @rfq_sno IS NULL AND @rfq_supplier_sno IS NOT NULL
        SELECT @rfq_sno = rfq_sno FROM dbo.rfq_supplier WHERE rfq_supplier_sno = @rfq_supplier_sno;

    SELECT r.rfq_sno, r.rfq_no, r.pr_no, CONVERT(VARCHAR(11), r.response_due_date, 106) AS response_due_date, r.notes, r.status, com.com_name
    FROM dbo.rfq_info r
    LEFT JOIN dbo.company_master com ON com.com_sno = r.com_sno
    WHERE r.rfq_sno = @rfq_sno;

    SELECT rs.rfq_supplier_sno, rs.vendor_sno, k.company_name, k.supp_code, rs.status, rs.revision_note,
           CONVERT(VARCHAR(11), ISNULL(rs.response_due_date, r.response_due_date), 106) AS due_date,
           COALESCE(NULLIF(LTRIM(RTRIM(l.login_email)), ''), NULLIF(LTRIM(RTRIM(k.email)), '')) AS email_to,
           CAST(CASE WHEN l.supplier_login_sno IS NOT NULL AND l.is_active = 'Y' THEN 1 ELSE 0 END AS BIT) AS has_login
    FROM dbo.rfq_supplier rs
    JOIN dbo.rfq_info r ON r.rfq_sno = rs.rfq_sno
    JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = rs.vendor_sno
    LEFT JOIN dbo.nt_supplier_login l ON l.kyc_basic_info_sno = rs.vendor_sno
    WHERE rs.rfq_sno = @rfq_sno AND (@rfq_supplier_sno IS NULL OR rs.rfq_supplier_sno = @rfq_supplier_sno)
    ORDER BY k.company_name;

    SELECT COALESCE(pm.prod_name, svcm1.service_name) AS prod_name, ri.specification, ri.qty, um.uom_name AS unit_name
    FROM dbo.rfq_item ri
    LEFT JOIN dbo.product_master pm ON pm.prod_sno = ri.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = ri.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
    LEFT JOIN dbo.uom_master um ON um.uom_sno = ri.unit
    WHERE ri.rfq_sno = @rfq_sno AND ri.is_active = 'Y'
    ORDER BY ri.rfq_item_sno;
END
GO
-- sp_nt_GetRfqDetailForSupplier
SET QUOTED_IDENTIFIER ON
GO
-- One RFQ for the Quotation Entry screen (opening it marks it Viewed). {kyc_basic_info_sno, rfq_supplier_sno}
-- Result sets: 1 header, 2 items (with the supplier's latest prices), 3 latest response header, 4 version history,
--              5 payment-terms choices.
CREATE OR ALTER   PROCEDURE dbo.sp_nt_GetRfqDetailForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @k INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno') AS INT),
            @rs INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.rfq_supplier_sno') AS INT),
            @rfq_sno INT, @cur_resp INT, @first_view DATETIME;

    SELECT @rfq_sno = r.rfq_sno, @cur_resp = rs.current_response_sno, @first_view = rs.first_viewed_at
    FROM dbo.rfq_supplier rs JOIN dbo.rfq_info r ON r.rfq_sno = rs.rfq_sno AND r.is_active = 'Y'
    WHERE rs.rfq_supplier_sno = @rs AND rs.vendor_sno = @k;
    IF @rfq_sno IS NULL THROW 53160, N'Quotation request not found.', 1;

    IF @first_view IS NULL
    BEGIN
        BEGIN TRAN;
        UPDATE dbo.rfq_supplier
        SET first_viewed_at = GETDATE(), status = CASE WHEN status = 'PENDING' THEN 'VIEWED' ELSE status END
        WHERE rfq_supplier_sno = @rs;
        INSERT INTO dbo.rfq_supplier_log (rfq_sno, rfq_supplier_sno, event_type, event_by, event_note)
        VALUES (@rfq_sno, @rs, 'VIEWED', CONCAT(N'supplier #', @k), N'Supplier opened the request');
        COMMIT;
    END

    -- 1. header
    SELECT rs.rfq_supplier_sno, r.rfq_no, com.com_name, r.notes, rs.status, r.status AS rfq_status,
           CONVERT(VARCHAR(10), ISNULL(rs.response_due_date, r.response_due_date), 23) AS due_date,
           rs.revision_note, rs.decline_reason, rs.response_count, cur.version_no AS current_version,
           CONVERT(VARCHAR(19), r.created_at, 120) AS requested_at,
           CAST(CASE WHEN r.status = 'O'
                      AND rs.status IN ('PENDING', 'VIEWED', 'SUBMITTED', 'REVISION_REQUESTED', 'DECLINED')
                      AND CAST(GETDATE() AS DATE) <= ISNULL(rs.response_due_date, r.response_due_date)
                     THEN 1 ELSE 0 END AS BIT) AS can_respond
    FROM dbo.rfq_supplier rs
    JOIN dbo.rfq_info r ON r.rfq_sno = rs.rfq_sno
    LEFT JOIN dbo.company_master com ON com.com_sno = r.com_sno
    LEFT JOIN dbo.rfq_response cur ON cur.rfq_response_sno = rs.current_response_sno
    WHERE rs.rfq_supplier_sno = @rs;

    -- 2. items + the prices of the latest submitted version (blank when nothing was submitted yet)
    SELECT ri.rfq_item_sno, ri.prod_sno, COALESCE(pm.prod_name, svcm1.service_name) AS prod_name, ri.specification, ri.qty, ri.unit, um.uom_name AS unit_name,
           ISNULL(cri.is_quoted, 1) AS is_quoted, ISNULL(cri.unit_price, 0) AS unit_price, ISNULL(cri.discount_pct, 0) AS discount_pct,
           ISNULL(cri.tax_pct, 0) AS tax_pct, ISNULL(cri.total_amount, 0) AS total_amount, cri.delivery_days, cri.remarks,
           cri.additional_json
    FROM dbo.rfq_item ri
    LEFT JOIN dbo.product_master pm ON pm.prod_sno = ri.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = ri.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
    LEFT JOIN dbo.uom_master um ON um.uom_sno = ri.unit
    LEFT JOIN dbo.rfq_response_item cri ON cri.rfq_response_sno = @cur_resp AND cri.rfq_item_sno = ri.rfq_item_sno
    WHERE ri.rfq_sno = @rfq_sno AND ri.is_active = 'Y'
    ORDER BY ri.rfq_item_sno;

    -- 3. latest response header (0 or 1 row) - pre-fills the form for a re-submission
    SELECT resp.rfq_response_sno, resp.version_no, resp.quotation_ref_no,
           CONVERT(VARCHAR(10), resp.quotation_date, 23) AS quotation_date, CONVERT(VARCHAR(10), resp.valid_upto, 23) AS valid_upto,
           resp.currency_code, resp.payment_terms, resp.delivery_days, resp.remarks,
           resp.freight_charges, resp.freight_gst_pct, resp.freight_type, resp.other_charges, resp.other_charges_gst_pct,
           resp.items_total, resp.grand_total, resp.quotation_file, CONVERT(VARCHAR(19), resp.submitted_at, 120) AS submitted_at
    FROM dbo.rfq_response resp WHERE resp.rfq_response_sno = @cur_resp;

    -- 4. version history
    SELECT resp.version_no, CONVERT(VARCHAR(19), resp.submitted_at, 120) AS submitted_at, resp.grand_total,
           CONVERT(VARCHAR(10), resp.valid_upto, 23) AS valid_upto, resp.change_note, resp.quotation_file
    FROM dbo.rfq_response resp WHERE resp.rfq_supplier_sno = @rs ORDER BY resp.version_no DESC;

    -- 5. payment-terms master
    SELECT payment_terms_name FROM dbo.payment_terms_master WHERE is_active = 'Y' ORDER BY payment_terms_name;
END
GO
-- sp_nt_GetRfqResponseVersions
SET QUOTED_IDENTIFIER ON
GO
-- Every submitted version of one supplier's response, newest first, each with its priced lines.
CREATE OR ALTER   PROCEDURE dbo.sp_nt_GetRfqResponseVersions
    @rfq_supplier_sno INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT resp.rfq_response_sno, resp.rfq_supplier_sno, resp.version_no, resp.is_current,
           resp.quotation_ref_no, CONVERT(VARCHAR(10), resp.quotation_date, 23) AS quotation_date, CONVERT(VARCHAR(10), resp.valid_upto, 23) AS valid_upto,
           resp.currency_code, resp.payment_terms, resp.delivery_days,
           resp.remarks, resp.change_note, resp.freight_charges, resp.freight_gst_pct, resp.freight_type, resp.other_charges, resp.other_charges_gst_pct,
           resp.items_total, resp.grand_total, resp.quotation_file, resp.submitted_by, CONVERT(VARCHAR(19), resp.submitted_at, 120) AS submitted_at,
           CAST(CASE WHEN rs.taken_response_sno = resp.rfq_response_sno THEN 1 ELSE 0 END AS BIT) AS is_taken,
           (SELECT ri.rfq_response_item_sno, ri.rfq_item_sno, ri.prod_sno, COALESCE(pm.prod_name, svcm1.service_name) AS prod_name, ri.specification, ri.qty, ri.unit, um.uom_name AS unit_name,
                   ri.is_quoted, ri.unit_price, ri.discount_pct, ri.tax_pct, ri.total_amount, ri.delivery_days, ri.remarks,
                   JSON_QUERY(ri.additional_json) AS additional
              FROM dbo.rfq_response_item ri
              LEFT JOIN dbo.product_master pm ON pm.prod_sno = ri.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = ri.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
              LEFT JOIN dbo.uom_master um ON um.uom_sno = ri.unit
             WHERE ri.rfq_response_sno = resp.rfq_response_sno
             ORDER BY ri.rfq_item_sno
             FOR JSON PATH) AS items
    FROM dbo.rfq_response resp
    JOIN dbo.rfq_supplier rs ON rs.rfq_supplier_sno = resp.rfq_supplier_sno
    WHERE resp.rfq_supplier_sno = @rfq_supplier_sno
    ORDER BY resp.version_no DESC;

    SELECT log_sno, event_type, event_by, event_note, CONVERT(VARCHAR(19), event_at, 120) AS event_at
    FROM dbo.rfq_supplier_log
    WHERE rfq_supplier_sno = @rfq_supplier_sno
    ORDER BY log_sno DESC;
END
GO
-- sp_nt_GetSupplierQuotations
SET QUOTED_IDENTIFIER ON
GO
CREATE OR ALTER   PROCEDURE [dbo].[sp_nt_GetSupplierQuotations]
    @pr_basic_sno INT,
    @pr_no        VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        sq.*,
        (
            SELECT
                sqi.sq_item_sno,
                sqi.sq_basic_sno,
                sqi.pr_item_sno,
                sqi.prod_sno,
                COALESCE(pm.prod_name, svcm1.service_name) AS prod_name,
                sqi.specification,
                sqi.qty        AS unit,
                sqi.unit       AS unit_sno,
                um.uom_name    AS unit_name,
                sqi.unit_price,
                sqi.discount_pct,
                sqi.tax_pct,
                sqi.total_amount,
                sqi.delivery_days,
                sqi.remarks,
                JSON_QUERY(sqi.additional_json) AS additional,
                sqi.is_active
            FROM supplier_quotation_items sqi
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = sqi.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = sqi.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
            LEFT JOIN uom_master um
                ON um.uom_sno = sqi.unit
            WHERE sqi.sq_basic_sno = sq.sq_basic_sno
              AND sqi.is_active = 1
            FOR JSON PATH
        ) AS sq_items,
        (
            SELECT
                sa.sq_adv_sno,
                sa.sq_basic_sno,
                sa.quotation_ref_no,
                sa.payment_terms,
                sa.advance_payment_pct,
                sa.gst_applicable,
                sa.gst_pct,
                sa.reason,
                sa.note,
                sa.adv_issue_stages,
                sa.is_active,
                sa.created_by,
                sa.created_date
            FROM dbo.supplier_advance sa
            WHERE sa.sq_basic_sno = sq.sq_basic_sno
              AND sa.is_active = 'Y'
            FOR JSON PATH
        ) AS supplier_advance
    FROM supplier_quotation_info sq
    WHERE
        sq.is_active   = 1
        AND sq.pr_basic_sno = @pr_basic_sno
        AND sq.pr_no        = @pr_no;
END;
GO
-- sp_nt_GetQuotationsForApproval
SET QUOTED_IDENTIFIER ON
GO
-- 145: PO approval screen needs the quotation's freight / other charges (and their GST %) to show them and
-- include them in the total. sp_nt_GetQuotationsForApproval never returned them, so the screen's total
-- silently left them out. Only change vs sql/144: four extra columns in the per-quotation JSON. Re-runnable.
CREATE OR ALTER   PROCEDURE dbo.sp_nt_GetQuotationsForApproval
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
-- sp_get_po_details_for_approval
SET QUOTED_IDENTIFIER ON
GO
CREATE OR ALTER   PROCEDURE dbo.sp_get_po_details_for_approval
@Ecno VARCHAR(20)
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
            CASE
                WHEN g.grp IS NOT NULL AND gc.group_count > 1
                    THEN pbf.pr_no + '/' + CAST(g.grp AS varchar(10))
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
            SELECT COUNT(DISTINCT pid2.[group]) AS group_count
            FROM pr_item_details pid2
            WHERE pid2.pr_basic_sno = pbf.pr_basic_sno
              AND pid2.is_active = 'Y'
        ) gc
        WHERE pbf.is_active = 'Y'
          AND pbf.status = 'A'
    )

    SELECT
        sq.sq_basic_sno,
        sq.pr_basic_sno,
        pg.split_pr_no AS pr_no,
        pg.base_pr_no,
        pg.grp AS [group],

        pg.brn_sno,
        pg.brn_name,
        pg.brn_prefix,
        pg.dept_name,
        pg.div_prefix,
        pg.div_name,
        pg.div_sno,
        pg.com_name,
        pg.com_sno,
        pg.dept_sno,

        pg.reg_date,
        pg.required_date,
        pg.priority_sno,
        pg.purpose,

        pg.pr_created_by_name,
        pg.created_by AS pr_created_by,
        pg.created_date AS pr_created_date,

        sq.vendor_sno,
        vm.company_name,
        sq.quotation_ref_no,
        sq.quotation_date,
        sq.valid_upto,
        sq.currency_code,
        sq.payment_terms,
        sq.delivery_days,
        sq.remarks,
        sq.is_selected,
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
        sq.sq_adv_sno,

        appr.ename AS approver_name,
        sqcr.ename AS quotation_created_by_name,

        JSON_QUERY(
        (
            SELECT
                pg.pr_basic_sno,
                pg.split_pr_no AS pr_no,
                pg.base_pr_no,
                pg.grp AS [group],
                pg.reg_date,
                pg.required_date,
                pg.priority_sno,
                pg.purpose,
                pg.brn_name,
                pg.dept_name,
                pg.div_name,
                pg.com_name
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        )) AS pr_header,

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
                        THEN pg.base_pr_no + '/' + CAST(pid.[group] AS varchar(10))
                    ELSE pg.base_pr_no
                END AS pr_no
            FROM pr_item_details pid
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = pid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = pid.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
            INNER JOIN uom_master uom
                ON uom.uom_sno = pid.unit
            WHERE pid.pr_basic_sno = pg.pr_basic_sno
              AND pid.is_active = 'Y'
              AND (
                    (pid.[group] = pg.grp)
                    OR (pid.[group] IS NULL AND pg.grp IS NULL)
                  )
            FOR JSON PATH
        )) AS original_pr_item_details,

        JSON_QUERY(
        (
            SELECT
                sid.sq_item_sno,
                sid.sq_basic_sno,
                sid.pr_item_sno,
                sid.prod_sno,
                COALESCE(pm.prod_name, svcm2.service_name) AS prod_name,
                COALESCE(pm.prod_code, svcm2.service_code) AS prod_code,
                sid.specification,
                sid.qty,
                sid.unit,
                uom.uom_name,
                uom.uom_code,
                sid.unit_price,
                sid.discount_pct,
                sid.tax_pct,
                sid.total_amount,
                sid.delivery_days,
                sid.remarks,
                pid.est_cost AS pr_est_cost,
                pid.total_cost AS pr_total_cost,
                pid.qty AS pr_qty
            FROM supplier_quotation_items sid
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = sid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp2 ON svcp2.pr_item_sno = sid.pr_item_sno AND svcp2.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm2 ON svcm2.service_sno = svcp2.service_sno
            INNER JOIN uom_master uom
                ON uom.uom_sno = sid.unit
            LEFT JOIN pr_item_details pid
                ON pid.pr_item_sno = sid.pr_item_sno
            WHERE sid.sq_basic_sno = sq.sq_basic_sno
              AND sid.is_active = 1
            FOR JSON PATH
        )) AS quotation_item_details,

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

        CASE
            WHEN EXISTS
            (
                SELECT 1
                FROM supplier_quotation_history sh
                WHERE sh.sq_basic_sno = sq.sq_basic_sno
                  AND sh.is_active = 1
            )
            THEN JSON_QUERY(
            (
                SELECT
                    sh.sq_history_sno,
                    sh.sq_basic_sno,
                    sh.status,
                    sh.status_by,
                    ve.ename AS status_by_name,
                    sh.comment,
                    sh.action_type,
                    sh.pr_basic_sno,
                    sh.selected_by,
                    sh.pr_no,
                    sh.transferred_from,
                    sh.transferred_to,
                    sh.sq_edit_data
                FROM supplier_quotation_history sh
                LEFT JOIN vw_verified_employees ve
                    ON ve.ecno = sh.status_by
                WHERE sh.sq_basic_sno = sq.sq_basic_sno
                  AND sh.is_active = 1
                FOR JSON PATH
            ))
            ELSE NULL
        END AS quotation_history,

        (
            SELECT ws.stage_order_json
            FROM workflow_stage ws
            WHERE ws.workflow_types_id = sq.workflow_types_id
              AND ws.is_active = 'Y'
        ) AS stage_order_json

    FROM supplier_quotation_info sq
    INNER JOIN pr_groups pg
        ON pg.pr_basic_sno = sq.pr_basic_sno
       AND pg.split_pr_no = sq.pr_no
    LEFT JOIN kyc_basic_info vm
        ON vm.kyc_basic_info_sno = sq.vendor_sno
    LEFT JOIN vw_verified_employees appr
        ON appr.ecno = sq.approver_ecno
    LEFT JOIN vw_verified_employees sqcr
        ON sqcr.ecno = sq.created_by
    WHERE sq.is_active = 1
      AND sq.status IN ('P','A') AND sq.approver_ecno=@Ecno
      AND EXISTS
      (
          SELECT 1
          FROM supplier_quotation_history sh
          WHERE sh.sq_basic_sno = sq.sq_basic_sno
            AND sh.is_active = 1
      )
    ORDER BY sq.pr_basic_sno, pg.grp, sq.sq_basic_sno;

END TRY
BEGIN CATCH
    DECLARE @ErrorMessage NVARCHAR(4000) = ERROR_MESSAGE(),
            @ErrorSeverity INT = ERROR_SEVERITY(),
            @ErrorState INT = ERROR_STATE();

    RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
END CATCH;

GO
-- sp_nt_GetPODetailForSupplier
SET QUOTED_IDENTIFIER ON
GO
CREATE OR ALTER   PROCEDURE dbo.sp_nt_GetPODetailForSupplier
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
-- sp_nt_ApproveSupplierQuotation
SET QUOTED_IDENTIFIER ON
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
CREATE OR ALTER   PROCEDURE dbo.sp_nt_ApproveSupplierQuotation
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
                @action          VARCHAR(30)    = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action'))));

        -- kept from the Non_Trade version (2026-10-13 hotfix): the approval screen may send forward_to / backward_to
        -- instead of transfer_to_ecno. Superset of the Dev behaviour.
        DECLARE @transfer_to VARCHAR(30) = COALESCE(
            CASE @action
                WHEN 'forward'  THEN NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.forward_to'))), '')
                WHEN 'backward' THEN NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.backward_to'))), '')
            END,
            NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.transfer_to_ecno'))), ''));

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
-- sp_nt_CreatePOFromQuotation
SET QUOTED_IDENTIFIER ON
GO
CREATE OR ALTER     PROCEDURE dbo.sp_nt_CreatePOFromQuotation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @pr_basic_sno       INT            = CAST(JSON_VALUE(@jsonInput, '$.pr_basic_sno') AS INT);
        DECLARE @vendor_sno         INT            = CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
        DECLARE @com_sno            INT            = CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        DECLARE @div_sno            INT            = CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        DECLARE @brn_sno            INT            = CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        DECLARE @dept_sno           INT            = CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        DECLARE @budget_sno         INT            = CAST(JSON_VALUE(@jsonInput, '$.budget_sno') AS INT);
        DECLARE @budget_code        VARCHAR(20)    = LEFT(ISNULL(JSON_VALUE(@jsonInput, '$.budget_code'), ''), 20);
        DECLARE @priority_sno       INT            = CAST(JSON_VALUE(@jsonInput, '$.priority_sno') AS INT);
        DECLARE @po_date            DATE           = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.po_date') AS DATE), CAST(GETDATE() AS DATE));
        DECLARE @required_date      DATE           = TRY_CAST(JSON_VALUE(@jsonInput, '$.required_date') AS DATE);
        DECLARE @purpose            VARCHAR(200)   = LEFT(ISNULL(JSON_VALUE(@jsonInput, '$.purpose'), ''), 200);
        DECLARE @terms_conditions   VARCHAR(MAX)   = JSON_VALUE(@jsonInput, '$.terms_conditions');
        DECLARE @delivery_address   VARCHAR(500)   = LEFT(ISNULL(JSON_VALUE(@jsonInput, '$.delivery_address'), ''), 500);
        DECLARE @split_pr_no        NVARCHAR(30)   = JSON_VALUE(@jsonInput, '$.split_pr_no');
        DECLARE @created_by         VARCHAR(20)    = JSON_VALUE(@jsonInput, '$.created_by');

        IF @pr_basic_sno IS NULL OR @vendor_sno IS NULL
            THROW 51001, 'pr_basic_sno and vendor_sno are required.', 1;

        DECLARE @pr_no VARCHAR(30);
        SELECT @pr_no = pr_no FROM pr_basic_info WHERE pr_basic_sno = @pr_basic_sno;
        IF @pr_no IS NULL
            THROW 51002, 'pr_no not found in pr_basic_info for given pr_basic_sno.', 1;

        IF @split_pr_no IS NULL SET @split_pr_no = @pr_no;

        -- No terms supplied (or blank) -> fall back to the scope's T&C master text.
        IF NULLIF(LTRIM(RTRIM(@terms_conditions)), '') IS NULL
            SET @terms_conditions = dbo.fn_nt_DefaultTermsText(@com_sno, @div_sno, @brn_sno, @dept_sno);

        IF NOT EXISTS (SELECT 1 FROM OPENJSON(@jsonInput, '$.items'))
            THROW 51003, 'No items found in JSON.', 1;

        INSERT INTO po_request_info (
            vendor_sno, brn_sno, dept_sno, com_sno, div_sno,
            budget_sno, budget_code, pr_basic_sno,
            po_date, required_date,
            priority_sno, purpose, terms_conditions, delivery_address,
            is_active, workflow_types_id, current_approver_id,
            status, po_df_no, split_pr_no
        )
        VALUES (
            @vendor_sno, @brn_sno, @dept_sno, @com_sno, @div_sno,
            @budget_sno, @budget_code, @pr_basic_sno,
            @po_date, @required_date,
            @priority_sno, @purpose, @terms_conditions, @delivery_address,
            'Y', 0, '0',
            'A', NULL, @split_pr_no
        );

        DECLARE @po_basic_sno INT = SCOPE_IDENTITY();
        DECLARE @po_no VARCHAR(30) = 'PO-' + CAST(YEAR(@po_date) AS VARCHAR(4)) + '-' + RIGHT('0000' + CAST(@po_basic_sno AS VARCHAR(10)), 4);

        UPDATE po_request_info SET po_df_no = @po_no WHERE po_basic_sno = @po_basic_sno;

        INSERT INTO po_item_details (
            po_basic_sno, pr_item_sno, prod_sno, service_sno, po_section, prod_name,
            budget_sno, specification,
            qty, unit, unit_name,
            agreed_unit_price, total_cost,
            discount_pct, tax_pct, net_cost,
            remarks,
            created_by, created_date,
            is_active, split_pr_no
        )
        SELECT
            @po_basic_sno,
            TRY_CAST(JSON_VALUE(item.value, '$.pr_item_sno') AS INT),
            TRY_CAST(JSON_VALUE(item.value, '$.prod_sno') AS INT),
            svl.service_sno,
            CASE WHEN svl.service_sno IS NOT NULL AND TRY_CAST(JSON_VALUE(item.value, '$.prod_sno') AS INT) IS NULL THEN 'SERVICE' END,
            LEFT(JSON_VALUE(item.value, '$.prod_name'), 200),
            @budget_sno,
            LEFT(ISNULL(JSON_VALUE(item.value, '$.specification'), ''), 200),
            TRY_CAST(JSON_VALUE(item.value, '$.qty') AS DECIMAL(18,4)),
            TRY_CAST(JSON_VALUE(item.value, '$.unit') AS INT),
            LEFT(JSON_VALUE(item.value, '$.unit_name'), 200),
            TRY_CAST(JSON_VALUE(item.value, '$.unit_price') AS DECIMAL(18,4)),
            ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.qty') AS DECIMAL(18,4)), 0)
                * ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.unit_price') AS DECIMAL(18,4)), 0),
            ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.discount_pct') AS DECIMAL(18,4)), 0),
            ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.tax_pct') AS DECIMAL(18,4)), 0),
            ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.total_amount') AS DECIMAL(18,4)),
                   ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.qty') AS DECIMAL(18,4)), 0)
                       * ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.unit_price') AS DECIMAL(18,4)), 0)),
            LEFT(ISNULL(JSON_VALUE(item.value, '$.remarks'), ''), 200),
            @created_by, GETDATE(),
            'Y', @split_pr_no
        FROM OPENJSON(@jsonInput, '$.items') AS item
        LEFT JOIN dbo.pr_item_details svl
               ON svl.pr_item_sno = TRY_CAST(JSON_VALUE(item.value, '$.pr_item_sno') AS INT) AND svl.service_sno IS NOT NULL;

        COMMIT TRANSACTION;

        SELECT
            @po_basic_sno AS po_basic_sno,
            @po_no        AS po_no,
            @pr_no        AS pr_no,
            @vendor_sno   AS vendor_sno,
            'SUCCESS'     AS result;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

        SELECT
            ERROR_NUMBER()  AS ErrorNumber,
            ERROR_MESSAGE() AS ErrorMessage,
            ERROR_LINE()    AS ErrorLine,
            'FAILED'        AS result;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON
GO