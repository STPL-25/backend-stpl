-- Rollback of sql/187 (Non_trade_Dev): restores the previous sp_get_kyc_approval and drops the new objects.
-- approval_edit_history rows written by the edit procedure stay (the table belongs to sql/185).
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
IF OBJECT_ID('dbo.sp_nt_ApproverEditKyc', 'P') IS NOT NULL DROP PROCEDURE dbo.sp_nt_ApproverEditKyc;
GO
IF OBJECT_ID('dbo.sp_nt_ApproverEditKycOpen', 'P') IS NOT NULL DROP PROCEDURE dbo.sp_nt_ApproverEditKycOpen;
GO
IF OBJECT_ID('dbo.fn_nt_KycEditGate', 'IF') IS NOT NULL DROP FUNCTION dbo.fn_nt_KycEditGate;
GO
