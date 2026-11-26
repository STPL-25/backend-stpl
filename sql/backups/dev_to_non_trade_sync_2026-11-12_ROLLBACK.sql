-- ROLLBACK for the 2026-11-12 Dev -> Non_Trade structure sync (run against Non_Trade, top to bottom).
-- 1) restores the previous text of every CHANGED module, 2) drops every NEW module, 3) undoes constraint/column changes, 4) drops the new tables.
-- Steps 3-4 destroy any data written to the new columns/tables since the sync. ALTER COLUMN back to varchar can lose non-Latin text.
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetAccountLedgerOptions];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentBankRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RemoveDeadPushSubscription];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetAccountHeadRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPushSubscriptions];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeletePushSubscription];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SavePushSubscription];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPayableBillsNet];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeleteBankFileFormatColumnRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SetInvoiceHoldOverride];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdateBankFileFormatColumnRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bMissingIn2B];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateBankFileFormatColumnRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bSkipRow];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetBankFileFormatColumnRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bConfirmSupplier];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeleteBankFileFormatRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bCandidates];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdateBankFileFormatRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bGetRows];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateBankFileFormatRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bListUploads];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetBankFileFormatRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bSummary];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bImport];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bMatch];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ReclassIneligibleITC];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Ping];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_FailPaymentIdempotencyKey];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CompletePaymentIdempotencyKey];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ClaimPaymentIdempotencyKey];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CheckPaymentSchemaReady];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bEditRow];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentBatchPayees];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetGstHeldByInvoice];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApplyGst2bCheck];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetSupplierPortalDetails];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdateSupplierQuotation];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPayableBillOrgs];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_MarkAlternateApproverNoticeSent];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetBankFileLayout];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ClaimAlternateApproverNotices];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetProductPackUnits];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetStatutoryBatches];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetUnitConversionInfo];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SetStatutoryBatchFile];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetGrnInvoiceDetails];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateStatutoryBatch];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPoVendorSno];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CancelStatutoryPayable];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetVendorPrimaryBank];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_EnsurePaymentApprovalInstance];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_AddStatutoryPayable];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SavePoPdfUrl];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetTdsRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetStatutoryPayables];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPoTermsConditions];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPortalPayments];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SyncStatutoryTds];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetQuotationSelectionState];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RecordPortalPayment];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpsertStatutoryPayee];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPrWorkflowDepartments];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ReleasePaymentNet];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetStatutoryPayees];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetKycOrgMappings];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentAdjustments];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_InsertKycOrgMapping];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ValidateKycOrgMapping];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetKycSupplierContact];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetDepartmentsByHierarchy];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetBranchesByCompanyDivision];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RecordSupplierAdvance];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetDivisionsByCompany];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetUnpaidGst];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetCompaniesList];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_Gstr2bScopeOf];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ReleaseGstAfter2b];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetCompanyBasicDetails];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SyncGrnInvoicesToPayables];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetBasicDetailsEmployee];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_MarkSupplierEventsDelivered];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RecordStatutoryOnlinePayment];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPendingSupplierEvents];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetServiceGrns];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentBatches];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApproveServiceGrn];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SetPaymentBatchFile];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateServiceGrn];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CalcTDS];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreatePaymentBatch];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPendingServiceGrnPOs];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpsertTdsSection];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentActivity];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentEntries];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CancelPayment];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApprovePayment];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SubmitPaymentForApproval];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ReversePaymentReservation];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeleteStockTypeRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdateStockTypeRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateStockTypeRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_KycResubmitSave];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetStockTypeRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_KycResubmitOpen];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_KycResubmitCheck];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_KycResubmitFindLink];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_KycResubmitLinkStatus];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_KycResubmitMarkEmail];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CheckPoWorkflow];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_KycResubmitIssue];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetInvoiceGST];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_BookInvoiceGST];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UserHasScreenPermission];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RemoveSupplierNoteLedger];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_FireNotificationSchedule];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetSupplierNoteLedgers];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetDueNotificationSchedules];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_AddSupplierNoteLedger];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeleteNotificationSchedule];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SetNotificationScheduleActive];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetSubcategoryAccountMap];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SaveNotificationSchedule];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetAccountHeads];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetScheduleLookups];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetJournals];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ListNotificationSchedules];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SetSubcategoryAccountHead];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_PostGRNJournal];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetVendorBillConsolidations];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateVendorBillConsolidation];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SkipStatutoryAgreementCycle];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_EnterStatutoryAgreementAmount];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SyncStatutoryAgreementDues];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPoInvoiceLedger];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApplySpecialAgreementToPR];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetSpecialAgreementOptionsForPR];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetSpecialAgreementRate];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetSpecialAgreements];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_approve_special_agreement];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeclineRfq];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdateSpecialAgreement];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentGroupMap];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SubmitRfqResponse];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateSpecialAgreement];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreatePaymentGroup];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetServiceAgreementStatutoryDues];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetRfqDetailForSupplier];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ValidateSpecialAgreementItems];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentsForSupplier];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SaveServiceAgreementStatutoryDue];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetRfqsForSupplier];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SyncPoAdvancePayments];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_TakeRfqResponse];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CloseRfq];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RequestRfqRevision];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetRfqResponseVersions];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_KycChangeAct];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetRfqsForPR];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetKycChangeApprovals];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SetRfqEmailStatus];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_WithdrawKycChange];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetRfqEmailPayload];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetGRNApprovals];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApplyKycChange];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateRfq];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApproveGRN];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetRfqSupplierContacts];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SubmitGRNForApproval];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetTdsRateLog];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetCreditNotesByGRN];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DecideGRNExcess];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetGRNExcessRequests];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GRN_RaiseAutoNotes];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeleteTdsSectionRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetCreditNoteDetailForSupplier];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_AssertWorkflowScopeFree];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetGRNUomList];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdateTdsSectionRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetCreditNotesForSupplier];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateTdsSectionRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentInvoiceFigures];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetTdsSectionRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RevisePayment];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetTdsSections];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ClaimAssetTagsForPrint];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetBusinessDashboard];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_MarkAssetTagsPrinted];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetGRNAssetTags];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetOrgAccessDashboard];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GenerateGRNAssetTags];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SupplierModifyKyc];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetGRNsForAssetTags];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetSupplierOwnKyc];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ChangeFailedPaymentMode];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentBankFailures];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApplyPaymentReverseFile];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SyncServicePoInvoicesToPayables];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetGrnPendingPayments];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentSenders];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeleteAccountHeadRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeletePaymentBankRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdateAccountHeadRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdatePaymentBankRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateAccountHeadRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreatePaymentBankRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdateSupplierPortalDetails];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RecordPushResult];
GO
DROP FUNCTION IF EXISTS dbo.[fn_payment_approval_context];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_NameScore];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_NormName];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_NormInvoiceNo];
GO
DROP FUNCTION IF EXISTS dbo.[fn_approval_stages_swap];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_PaymentNotesForBills];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_PaymentNoteScope];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_PaymentLines];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_SupplierNoteKeys];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_ScheduleAudience];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_PaymentAdvancesForBills];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_BillPayable];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_KycSnapshot];
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
  
  
CREATE OR ALTER view vw_get_all_kyc_info    
AS    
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
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- Claims reassignment notices that still have to be delivered (PENDING / FAILED) and returns them with
-- display names and the screen the NEW approver's bell should open.
CREATE OR ALTER PROCEDURE dbo.sp_nt_ClaimApproverChangeNotices
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @claimed TABLE (notice_sno INT PRIMARY KEY);

    UPDATE dbo.approver_reassignment_log
    SET status = 'CLAIMED', modified_at = GETDATE()
    OUTPUT inserted.notice_sno INTO @claimed
    WHERE status IN ('PENDING', 'FAILED');

    SELECT l.notice_sno, l.entity_type, l.entity_id, l.label, l.recipient_ecno, l.recipient_role,
           l.old_ecno, l.new_ecno,
           COALESCE(oe.ename, ons.full_name, l.old_ecno) AS old_name,
           COALESCE(ne.ename, nns.full_name, l.new_ecno) AS new_name,
           CASE l.entity_type
                WHEN 'PurchaseRequisition' THEN 'PRApprovalScreen'
                WHEN 'PurchaseOrder'       THEN 'POApprovalScreen'
                WHEN 'Quotation'           THEN 'POApprovalScreen'
                WHEN 'KYC'                 THEN 'KYCApprovalScreen'
                WHEN 'ServiceAgreement'    THEN 'ServiceAgreementApprovalScreen'
                WHEN 'ServicePO'           THEN 'ServicePoApprovalScreen'
                WHEN 'BankPaymentVoucher'  THEN 'LoanVoucherApprovalScreen'
           END AS screen
    FROM @claimed c
    JOIN dbo.approver_reassignment_log l ON l.notice_sno = c.notice_sno
    LEFT JOIN dbo.vw_verified_employees oe ON oe.ecno = l.old_ecno
    LEFT JOIN dbo.nt_nonstaff_login ons ON ons.login_id = l.old_ecno
    LEFT JOIN dbo.vw_verified_employees ne ON ne.ecno = l.new_ecno
    LEFT JOIN dbo.nt_nonstaff_login nns ON nns.login_id = l.new_ecno
    ORDER BY l.notice_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_SaveWorkflowType
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    IF ISJSON(@jsonInput) = 0
    BEGIN
        THROW 50001, N'Invalid JSON payload provided.', 1;
        RETURN;
    END;

    DECLARE @workflow_id                INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.workflow_id') AS INT),
            @workflow_types_name        NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.workflow_types_name'),
            @workflow_types_description NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.workflow_types_description'),
            @com_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno')  AS INT),
            @div_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno')  AS INT),
            @brn_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno')  AS INT),
            @dept_sno                   INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT),
            @is_active                  CHAR(1)       = ISNULL(JSON_VALUE(@jsonInput, '$.is_active'), 'Y'),
            @created_by                 VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.created_by');

    IF @workflow_id IS NULL OR @workflow_types_name IS NULL
    BEGIN
        THROW 50002, N'workflow_id and workflow_types_name are required.', 1;
        RETURN;
    END;

    DECLARE @workflow_name NVARCHAR(50);
    SELECT @workflow_name = LEFT(workflow_name, 50)
    FROM dbo.approval_workflow_master
    WHERE workflow_id = @workflow_id;

    IF @workflow_name IS NULL
    BEGIN
        THROW 50003, N'Workflow not found.', 1;
        RETURN;
    END;

    -- Reactivate rather than duplicate when this exact branch × department
    -- combination was deleted earlier.
    DECLARE @workflow_types_id INT;

    SELECT TOP 1 @workflow_types_id = workflow_types_id
    FROM dbo.workflow_types
    WHERE workflow_id = @workflow_id
      AND is_active = 'N'
      AND ISNULL(brn_sno, -1)  = ISNULL(@brn_sno, -1)
      AND ISNULL(dept_sno, -1) = ISNULL(@dept_sno, -1);

    IF @workflow_types_id IS NOT NULL
    BEGIN
        UPDATE dbo.workflow_types
        SET workflow_types_name        = @workflow_types_name,
            workflow_types_description = @workflow_types_description,
            workflow_name               = @workflow_name,
            com_sno                     = @com_sno,
            div_sno                     = @div_sno,
            is_active                   = @is_active,
            modified_by                 = @created_by,
            modified_at                 = GETDATE()
        WHERE workflow_types_id = @workflow_types_id;
    END
    ELSE
    BEGIN
        INSERT INTO dbo.workflow_types (
            workflow_types_name, workflow_types_description, workflow_id, workflow_name,
            is_active,           brn_sno,                     dept_sno,
            com_sno,             div_sno,                     created_by
        )
        VALUES (
            @workflow_types_name, @workflow_types_description, @workflow_id, @workflow_name,
            @is_active,           @brn_sno,                     @dept_sno,
            @com_sno,             @div_sno,                     @created_by
        );

        SET @workflow_types_id = SCOPE_IDENTITY();
    END;

    SELECT @workflow_types_id AS workflow_types_id,
           @workflow_id       AS workflow_id,
           N'SUCCESS'         AS status,
           N'Workflow type saved successfully.' AS message;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateWorkflowType
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    IF ISJSON(@jsonInput) = 0
    BEGIN
        THROW 50001, N'Invalid JSON payload provided.', 1;
        RETURN;
    END;

    DECLARE @workflow_types_id          INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.workflow_types_id') AS INT),
            @workflow_types_name        NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.workflow_types_name'),
            @workflow_types_description NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.workflow_types_description'),
            @com_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno')  AS INT),
            @div_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno')  AS INT),
            @brn_sno                    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno')  AS INT),
            @dept_sno                   INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT),
            @is_active                  CHAR(1)       = JSON_VALUE(@jsonInput, '$.is_active'),
            @modified_by                VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.modified_by');

    IF @workflow_types_id IS NULL
    BEGIN
        THROW 50002, N'workflow_types_id is required.', 1;
        RETURN;
    END;

    IF NOT EXISTS (SELECT 1 FROM dbo.workflow_types WHERE workflow_types_id = @workflow_types_id)
    BEGIN
        THROW 50003, N'Workflow type not found.', 1;
        RETURN;
    END;

    DECLARE @before NVARCHAR(MAX) = (
        SELECT workflow_types_name, workflow_types_description, com_sno, div_sno, brn_sno, dept_sno, is_active
        FROM dbo.workflow_types
        WHERE workflow_types_id = @workflow_types_id
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );

    UPDATE dbo.workflow_types
    SET workflow_types_name        = ISNULL(@workflow_types_name, workflow_types_name),
        workflow_types_description = ISNULL(@workflow_types_description, workflow_types_description),
        com_sno                    = ISNULL(@com_sno,   com_sno),
        div_sno                    = ISNULL(@div_sno,   div_sno),
        brn_sno                    = ISNULL(@brn_sno,   brn_sno),
        dept_sno                   = ISNULL(@dept_sno,  dept_sno),
        is_active                  = ISNULL(@is_active, is_active),
        modified_data              = @before,
        modified_by                = @modified_by,
        modified_at                = GETDATE()
    WHERE workflow_types_id = @workflow_types_id;

    SELECT workflow_types_id,
           workflow_id,
           workflow_types_name,
           workflow_types_description,
           com_sno, div_sno, brn_sno, dept_sno,
           is_active,
           N'SUCCESS' AS status,
           N'Workflow type updated successfully.' AS message
    FROM dbo.workflow_types
    WHERE workflow_types_id = @workflow_types_id;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_SaveFullWorkflow
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    ----------------------------------------------------------------
    -- 1. Validate JSON
    ----------------------------------------------------------------
    IF ISJSON(@jsonInput) = 0
    BEGIN
        THROW 50001, N'Invalid JSON payload provided.', 1;
        RETURN;
    END;

    ----------------------------------------------------------------
    -- 2. Extract header fields
    ----------------------------------------------------------------
    DECLARE
        @workflow_name  NVARCHAR(200) = JSON_VALUE(@jsonInput, '$.workflow_name'),
        @entity_type    NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.entity_type'),
        @description    NVARCHAR(MAX) = JSON_VALUE(@jsonInput, '$.description'),
        @is_active      CHAR(1)       = ISNULL(JSON_VALUE(@jsonInput, '$.is_active'), 'Y'),
        @created_by     NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.created_by');

    ----------------------------------------------------------------
    -- 3. Required-field guard
    ----------------------------------------------------------------
    IF @workflow_name IS NULL OR @entity_type IS NULL
    BEGIN
        THROW 50002, N'workflow_name and entity_type are required fields.', 1;
        RETURN;
    END;

    ----------------------------------------------------------------
    -- 4. Auto-generate workflow_code (concurrency-safe)
    ----------------------------------------------------------------
    DECLARE
        @workflow_code  NVARCHAR(100),
        @code_prefix    NVARCHAR(50),
        @next_seq       INT;

    SET @code_prefix = N'WF_' + UPPER(@entity_type) + N'_';

    MERGE dbo.workflow_code_sequence WITH (HOLDLOCK) AS target
    USING (SELECT UPPER(@entity_type) AS entity_type) AS source
        ON target.entity_type = source.entity_type
    WHEN MATCHED THEN
        UPDATE SET last_seq = last_seq + 1
    WHEN NOT MATCHED THEN
        INSERT (entity_type, last_seq) VALUES (source.entity_type, 1);

    SELECT @next_seq = last_seq
    FROM   dbo.workflow_code_sequence
    WHERE  entity_type = UPPER(@entity_type);

    SET @workflow_code = @code_prefix + RIGHT('000' + CAST(@next_seq AS NVARCHAR(10)), 3);

    ----------------------------------------------------------------
    -- 5. Parse workflow_types array
    ----------------------------------------------------------------
    DECLARE @types NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.workflow_types');

    IF @types IS NULL OR (SELECT COUNT(*) FROM OPENJSON(@types)) = 0
    BEGIN
        THROW 50004, N'workflow_types array is empty or missing.', 1;
        RETURN;
    END;

    ----------------------------------------------------------------
    -- 6. Stage workflow_types rows into temp table
    ----------------------------------------------------------------
    IF OBJECT_ID('tempdb..#WFTypes') IS NOT NULL
        DROP TABLE #WFTypes;

    CREATE TABLE #WFTypes (
        row_num                    INT IDENTITY(1,1) PRIMARY KEY,
        arr_key                    INT,
        workflow_types_name        NVARCHAR(200),
        workflow_types_description NVARCHAR(500),
        brn_sno                    INT,
        dept_sno                   INT,
        com_sno                    INT,
        div_sno                    INT,
        is_active                  CHAR(1),
        stage_order_json           NVARCHAR(MAX),
        wt_id                      INT NULL
    );

    INSERT INTO #WFTypes (
        arr_key,
        workflow_types_name,
        workflow_types_description,
        brn_sno,
        dept_sno,
        com_sno,
        div_sno,
        is_active,
        stage_order_json
    )
    SELECT
        CAST(wt.[key] AS INT)                                  AS arr_key,
        JSON_VALUE(wt.value, '$.workflow_types_name')          AS workflow_types_name,
        JSON_VALUE(wt.value, '$.workflow_types_description')   AS workflow_types_description,
        CAST(JSON_VALUE(wt.value, '$.brn_sno')  AS INT)        AS brn_sno,
        CAST(JSON_VALUE(wt.value, '$.dept_sno') AS INT)        AS dept_sno,
        CAST(JSON_VALUE(wt.value, '$.com_sno')  AS INT)        AS com_sno,
        CAST(JSON_VALUE(wt.value, '$.div_sno')  AS INT)        AS div_sno,
        ISNULL(JSON_VALUE(wt.value, '$.is_active'), 'Y')       AS is_active,
        JSON_VALUE(wt.value, '$.stage_order_json')             AS stage_order_json
    FROM OPENJSON(@types) AS wt;

    ----------------------------------------------------------------
    -- 7. Main transaction
    ----------------------------------------------------------------
    DECLARE @workflow_id INT;

    BEGIN TRY
        BEGIN TRANSACTION;

        ------------------------------------------------------------
        -- 7.1 Insert workflow master
        ------------------------------------------------------------
        INSERT INTO dbo.approval_workflow_master (
            workflow_name, workflow_code, entity_type,
            description,   is_active,     created_by
        )
        VALUES (
            @workflow_name, @workflow_code, @entity_type,
            @description,   @is_active,     @created_by
        );

        SET @workflow_id = SCOPE_IDENTITY();

        ------------------------------------------------------------
        -- 7.2 Insert workflow_types rows, one at a time
        ------------------------------------------------------------
        DECLARE
            @cur_row         INT = 1,
            @total_rows      INT = (SELECT COUNT(*) FROM #WFTypes),
            @wt_id           INT,
            @wt_name         NVARCHAR(200),
            @wt_description  NVARCHAR(500),
            @wt_brn          INT,
            @wt_dept         INT,
            @wt_com          INT,
            @wt_div          INT,
            @wt_active       CHAR(1),
            @wt_stage_json   NVARCHAR(MAX);

        WHILE @cur_row <= @total_rows
        BEGIN
            SELECT
                @wt_name        = workflow_types_name,
                @wt_description = workflow_types_description,
                @wt_brn         = brn_sno,
                @wt_dept        = dept_sno,
                @wt_com         = com_sno,
                @wt_div         = div_sno,
                @wt_active      = is_active,
                @wt_stage_json  = stage_order_json
            FROM #WFTypes
            WHERE row_num = @cur_row;

            -- Insert into workflow_types
            INSERT INTO dbo.workflow_types (
                workflow_types_name, workflow_types_description, workflow_id, workflow_name,
                is_active,           brn_sno,                    dept_sno,    com_sno,
                div_sno,             created_by
            )
            VALUES (
                @wt_name,   @wt_description, @workflow_id, @workflow_name,
                @wt_active, @wt_brn,         @wt_dept,     @wt_com,
                @wt_div,    @created_by
            );

            SET @wt_id = SCOPE_IDENTITY();

            UPDATE #WFTypes
            SET    wt_id = @wt_id
            WHERE  row_num = @cur_row;

            -- Insert into workflow_stage
            INSERT INTO dbo.workflow_stage (
                workflow_types_id, stage_order_json, is_active, created_by
            )
            VALUES (
                @wt_id, @wt_stage_json, 'Y', @created_by
            );

            SET @cur_row = @cur_row + 1;
        END;

        DROP TABLE #WFTypes;

        COMMIT TRANSACTION;

        ------------------------------------------------------------
        -- 8. Success response
        ------------------------------------------------------------
        SELECT
            @workflow_id    AS workflow_id,
            @workflow_code  AS workflow_code,
            @workflow_name  AS workflow_name,
            N'SUCCESS'      AS status,
            N'Workflow saved successfully.' AS message;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        IF OBJECT_ID('tempdb..#WFTypes') IS NOT NULL
            DROP TABLE #WFTypes;

        DECLARE
            @ErrMsg   NVARCHAR(4000) = ERROR_MESSAGE(),
            @ErrSev   INT            = ERROR_SEVERITY(),
            @ErrState INT            = ERROR_STATE(),
            @ErrLine  INT            = ERROR_LINE();

        SELECT
            NULL     AS workflow_id,
            NULL     AS workflow_code,
            N'ERROR' AS status,
            @ErrMsg  AS message,
            @ErrLine AS error_line;

        THROW;
    END CATCH;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE [dbo].[sp_product_sub_catagory]
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        SELECT sc.[subcat_sno]
              ,sc.[subcat_name]
              ,sc.[subcat_description]
              ,sc.[subcat_notes]
              ,sc.[subcat_stock_type]
              ,sc.[cat_sno]
              ,cm.[cat_name]
        FROM [Non_Trade].[dbo].[subcategory_master] sc
        INNER JOIN [Non_Trade].[dbo].[category_master] cm ON cm.cat_sno = sc.cat_sno
        WHERE sc.subcat_active = 'Y'
        ORDER BY sc.subcat_sno;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- sp_nt_CreateGRN's final SELECT — add com/div/brn so the grn:created
-- broadcast can be org-scoped.
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateGRN
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @gate_entry_sno INT           = JSON_VALUE(@jsonInput, '$.gate_entry_sno');
    DECLARE @po_basic_sno   INT           = JSON_VALUE(@jsonInput, '$.po_basic_sno');
    DECLARE @vendor_sno     INT           = JSON_VALUE(@jsonInput, '$.vendor_sno');
    DECLARE @received_date  DATE          = JSON_VALUE(@jsonInput, '$.received_date');
    DECLARE @doc_ref_no     VARCHAR(100)  = JSON_VALUE(@jsonInput, '$.doc_ref_no');
    DECLARE @vehicle_no     VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.vehicle_no');
    DECLARE @challan_no     VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.challan_no');
    DECLARE @remarks        VARCHAR(100)  = JSON_VALUE(@jsonInput, '$.remarks');
    DECLARE @created_by     VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.created_by');
    DECLARE @items          NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.items');

    IF @gate_entry_sno IS NULL OR @po_basic_sno IS NULL OR @received_date IS NULL
    BEGIN
        RAISERROR('gate_entry_sno, po_basic_sno and received_date are required.', 16, 1);
        RETURN;
    END

    IF @items IS NULL OR NOT EXISTS (SELECT 1 FROM OPENJSON(@items))
    BEGIN
        RAISERROR('At least one item is required.', 16, 1);
        RETURN;
    END

    DECLARE @grn_basic_sno INT;
    DECLARE @com_sno INT, @div_sno INT, @brn_sno INT, @dept_sno INT;

    SELECT
        @com_sno  = com_sno,
        @div_sno  = div_sno,
        @brn_sno  = brn_sno,
        @dept_sno = dept_sno
    FROM dbo.po_request_info
    WHERE po_basic_sno = @po_basic_sno;

    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @grn_no INT;
        SELECT @grn_no = ISNULL(MAX(grn_no), 0) + 1 FROM dbo.grn_basic_info;

        INSERT INTO dbo.grn_basic_info (
            grn_no, com_sno, div_sno, brn_sno, dept_sno,
            gate_entry_sno, po_basic_sno, vendor_sno,
            received_date, doc_ref_no, vehicle_no, challan_no, remarks,
            is_active, status, created_by, created_date
        )
        VALUES (
            @grn_no, @com_sno, @div_sno, @brn_sno, @dept_sno,
            @gate_entry_sno, @po_basic_sno, @vendor_sno,
            @received_date, @doc_ref_no, @vehicle_no, @challan_no, @remarks,
            'Y', 'Received', @created_by, GETDATE()
        );

        SET @grn_basic_sno = SCOPE_IDENTITY();

        INSERT INTO dbo.grn_item_details (
            grn_basic_sno, po_item_sno, prod_sno, prod_name, specification,
            po_qty, received_qty, diff_qty, rejected_qty, unit_name,
            condition, hsn_code, remarks,
            warehouse_location_sno, warehouse_location_name,
            created_by, created_date, is_active
        )
        SELECT
            @grn_basic_sno,
            j.po_item_sno,
            j.prod_sno,
            j.prod_name,
            j.specification,
            j.ordered_qty,
            j.received_qty,
            (ISNULL(j.received_qty, 0) - ISNULL(j.ordered_qty, 0)),
            ISNULL(j.rejected_qty, 0),
            j.unit_name,
            ISNULL(j.condition, 'Good'),
            NULLIF(LTRIM(RTRIM(j.hsn_code)), ''),
            j.remarks,
            j.warehouse_location_sno,
            wl.location_name,
            @created_by,
            GETDATE(),
            'Y'
        FROM OPENJSON(@items)
        WITH (
            po_item_sno            INT           '$.po_item_sno',
            prod_sno                INT           '$.prod_sno',
            prod_name               VARCHAR(255)  '$.prod_name',
            specification           VARCHAR(500)  '$.specification',
            ordered_qty             DECIMAL(18,2) '$.ordered_qty',
            received_qty            DECIMAL(18,2) '$.received_qty',
            rejected_qty            DECIMAL(18,2) '$.rejected_qty',
            unit_name               VARCHAR(50)   '$.unit_name',
            condition               VARCHAR(20)   '$.condition',
            hsn_code                VARCHAR(10)   '$.hsn_code',
            remarks                 VARCHAR(500)  '$.remarks',
            warehouse_location_sno  INT           '$.warehouse_location_sno'
        ) j
        LEFT JOIN dbo.warehouse_location_master wl
            ON wl.location_sno = j.warehouse_location_sno;

        INSERT INTO dbo.grn_history_data (
            event_type, po_basic_sno, po_item_sno, grn_basic_sno, gate_entry_sno,
            qty, pending_qty_after, to_status, status_by, remarks
        )
        SELECT
            'Item Received',
            @po_basic_sno,
            j.po_item_sno,
            @grn_basic_sno,
            @gate_entry_sno,
            j.received_qty,
            (ISNULL(j.ordered_qty, 0) - ISNULL(j.received_qty, 0)),
            'Received',
            @created_by,
            j.remarks
        FROM OPENJSON(@items)
        WITH (
            po_item_sno   INT           '$.po_item_sno',
            ordered_qty   DECIMAL(18,2) '$.ordered_qty',
            received_qty  DECIMAL(18,2) '$.received_qty',
            remarks       VARCHAR(500)  '$.remarks'
        ) j;

        INSERT INTO dbo.grn_history_data (
            event_type, po_basic_sno, grn_basic_sno, gate_entry_sno,
            to_status, status_by, remarks
        )
        VALUES (
            'GRN Created', @po_basic_sno, @grn_basic_sno, @gate_entry_sno,
            'Received', @created_by, @remarks
        );

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT
        b.grn_basic_sno,
        'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-'
            + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
        b.gate_entry_sno,
        b.po_basic_sno,
        b.vendor_sno,
        CONVERT(VARCHAR(10), b.received_date, 120) AS received_date,
        b.doc_ref_no,
        b.vehicle_no,
        b.challan_no,
        b.remarks,
        b.status,
        b.com_sno, b.div_sno, b.brn_sno, b.dept_sno,
        CONVERT(VARCHAR(30), b.created_date, 120) AS created_at
    FROM dbo.grn_basic_info b
    WHERE b.grn_basic_sno = @grn_basic_sno;
END;
GO
SET QUOTED_IDENTIFIER OFF;
SET ANSI_NULLS ON;
GO


-- ============================================================================
-- ProductSubCategoryMaster (subcategory_master: subcat_sno PK, subcat_active)
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateSubCategoryRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 50000, N'Invalid JSON payload provided.', 1;

    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (cat_sno INT '$.cat_sno', subcat_name NVARCHAR(50) '$.subcat_name')
        WHERE cat_sno IS NULL OR subcat_name IS NULL OR LTRIM(RTRIM(subcat_name)) = ''
    )
        THROW 50002, N'cat_sno and subcat_name are required for every row.', 1;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json)
        WITH (subcat_stock_type VARCHAR(20) '$.subcat_stock_type')
        WHERE ISNULL(NULLIF(subcat_stock_type, ''), 'Regular') NOT IN ('Regular', 'Non-Regular', 'Perishable')
    )
        THROW 50005, N'subcat_stock_type must be Regular, Non-Regular or Perishable.', 1;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json)
        WITH (subcat_stock_type VARCHAR(20) '$.subcat_stock_type', perishable_days INT '$.perishable_days')
        WHERE ISNULL(NULLIF(subcat_stock_type, ''), 'Regular') = 'Perishable' AND (perishable_days IS NULL OR perishable_days <= 0)
    )
        THROW 50006, N'perishable_days is required and must be greater than zero when subcat_stock_type is Perishable.', 1;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (cat_sno INT '$.cat_sno') j
        LEFT JOIN dbo.category_master cm ON cm.cat_sno = j.cat_sno AND cm.cat_active = 'Y'
        WHERE cm.cat_sno IS NULL
    )
        THROW 50003, N'Category not found.', 1;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (cat_sno INT '$.cat_sno', subcat_name NVARCHAR(50) '$.subcat_name') j
        JOIN dbo.subcategory_master m ON m.cat_sno = j.cat_sno AND m.subcat_name = j.subcat_name AND m.subcat_active = 'Y'
    )
        THROW 50004, N'A sub category with this name already exists under the selected category.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Inserted TABLE (subcat_sno INT);

        INSERT INTO dbo.subcategory_master (cat_sno, subcat_name, subcat_description, subcat_notes, subcat_stock_type, perishable_days, subcat_active, subcat_created_date, subcat_created_by)
        OUTPUT INSERTED.subcat_sno INTO @Inserted
        SELECT
            cat_sno, subcat_name, subcat_description, subcat_notes,
            ISNULL(NULLIF(subcat_stock_type, ''), 'Regular'),
            CASE WHEN ISNULL(NULLIF(subcat_stock_type, ''), 'Regular') = 'Perishable' THEN perishable_days ELSE NULL END,
            'Y', GETDATE(), created_by
        FROM OPENJSON(@json)
        WITH (
            cat_sno            INT           '$.cat_sno',
            subcat_name        NVARCHAR(50)  '$.subcat_name',
            subcat_description NVARCHAR(100) '$.subcat_description',
            subcat_notes       NVARCHAR(500) '$.subcat_notes',
            subcat_stock_type  VARCHAR(20)   '$.subcat_stock_type',
            perishable_days    INT           '$.perishable_days',
            created_by         VARCHAR(20)   '$.created_by'
        );

        COMMIT TRANSACTION;

        SELECT t.* FROM dbo.subcategory_master t JOIN @Inserted i ON i.subcat_sno = t.subcat_sno;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END

GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_GetGRNsByPO ────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNsByPO
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_basic_sno INT = JSON_VALUE(@jsonInput, '$.po_basic_sno');
    DECLARE @HierarchyJson NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy');

    SELECT
        b.grn_basic_sno,
        'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
        b.gate_entry_sno,
        ge.gate_entry_no,
        b.po_basic_sno,
        p.po_df_no                                  AS po_no,
        b.vendor_sno,
        k.company_name                              AS vendor_name,
        CONVERT(VARCHAR(10), b.received_date, 120)   AS received_date,
        b.doc_ref_no,
        b.vehicle_no,
        b.challan_no,
        b.remarks,
        b.status,
        b.com_sno, b.div_sno, b.brn_sno, b.dept_sno,
        b.created_by                                 AS received_by,
        b.created_by                                 AS received_by_name,
        CONVERT(VARCHAR(30), b.created_date, 120)     AS created_at,
        (
            SELECT
                gi.grn_item_sno,
                gi.po_item_sno,
                gi.prod_sno,
                gi.prod_name,
                gi.specification,
                gi.po_qty                            AS ordered_qty,
                gi.received_qty,
                gi.rejected_qty,
                gi.unit_name,
                gi.condition,
                gi.hsn_code,
                gi.remarks,
                gi.warehouse_location_sno,
                gi.warehouse_location_name
            FROM dbo.grn_item_details gi
            WHERE gi.grn_basic_sno = b.grn_basic_sno
              AND gi.is_active = 'Y'
            FOR JSON PATH
        ) AS items
    FROM dbo.grn_basic_info b
    LEFT JOIN dbo.nt_gate_entry ge
        ON ge.gate_entry_sno = b.gate_entry_sno
    LEFT JOIN dbo.po_request_info p
        ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k
        ON k.kyc_basic_info_sno = b.vendor_sno
    WHERE b.po_basic_sno = @po_basic_sno
      AND b.is_active = 'Y'
      AND (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                WHERE h.com_sno = b.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = b.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = b.brn_sno)
          )
      )
    ORDER BY b.grn_basic_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- sp_nt_CreateSupplierQuotation: PO routed through the mapping
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateSupplierQuotation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF ISJSON(@jsonInput) <> 1
        BEGIN
            RAISERROR('Invalid JSON input.', 16, 1);
            RETURN;
        END;

        DECLARE @sq_basic_sno INT;
        DECLARE @sq_adv_sno   INT = NULL;

        DECLARE
            @pr_basic_sno             INT,
            @pr_no                    VARCHAR(50),
            @vendor_sno               INT,
            @quotation_ref_no         NVARCHAR(100),
            @quotation_date           DATE,
            @valid_upto               DATE,
            @currency_code            NVARCHAR(20),
            @payment_terms            NVARCHAR(500),
            @delivery_days            INT,
            @remarks                  NVARCHAR(1000),
            @created_by               NVARCHAR(50),
            @workflow_types_id        INT,
            @status                   NVARCHAR(50),
            @is_selected              BIT,
            @is_active                BIT,
            @com_sno                  INT,
            @div_sno                  INT,
            @brn_sno                  INT,
            @dept_sno                 INT,
            @first_approver           VARCHAR(20),
            @workflow_id              INT,
            @sq_quotation_file        NVARCHAR(500),
            @freight_charges          DECIMAL(18,2),
            @other_charges            DECIMAL(18,2),
            @is_msme                  CHAR(1),
            @msme_type                VARCHAR(20),
            @is_intrastate            BIT,

            -- New quotation info fields
            @buyback_available         BIT,
            @buyback_value            DECIMAL(18,3),
            @advance_payment_required  BIT,
            @advance_payment_pct      DECIMAL(10,3),

            -- Advance table fields
            @adv_gst_applicable       CHAR(1),
            @adv_gst_pct              DECIMAL(10,3),
            @adv_reason               VARCHAR(200),
            @adv_note                 VARCHAR(200),
            @adv_issue_stages         NVARCHAR(MAX);

        SELECT
            @pr_basic_sno             = TRY_CAST(JSON_VALUE(@jsonInput, '$.pr_basic_sno') AS INT),
            @pr_no                    = JSON_VALUE(@jsonInput, '$.pr_no'),
            @vendor_sno               = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @quotation_ref_no         = JSON_VALUE(@jsonInput, '$.quotation_ref_no'),
            @quotation_date           = TRY_CAST(JSON_VALUE(@jsonInput, '$.quotation_date') AS DATE),
            @valid_upto               = TRY_CAST(JSON_VALUE(@jsonInput, '$.valid_upto') AS DATE),
            @currency_code            = JSON_VALUE(@jsonInput, '$.currency_code'),
            @payment_terms            = JSON_VALUE(@jsonInput, '$.payment_terms'),
            @delivery_days            = TRY_CAST(JSON_VALUE(@jsonInput, '$.delivery_days') AS INT),
            @remarks                  = JSON_VALUE(@jsonInput, '$.remarks'),
            @created_by               = JSON_VALUE(@jsonInput, '$.created_by'),
            @status                   = ISNULL(JSON_VALUE(@jsonInput, '$.status'), 'P'),
            @is_selected              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.is_selected') AS BIT), 0),
            @is_active                = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.is_active') AS BIT), 1),
            @com_sno                  = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT),
            @div_sno                  = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT),
            @brn_sno                  = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT),
            @dept_sno                 = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT),
            @sq_quotation_file        = JSON_VALUE(@jsonInput, '$.sq_quotation_file'),
            @freight_charges          = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.freight_charges') AS DECIMAL(18,2)), 0),
            @other_charges            = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.other_charges') AS DECIMAL(18,2)), 0),
            @is_msme                  = CASE WHEN JSON_VALUE(@jsonInput, '$.is_msme') IN ('Y','true','1') THEN 'Y' WHEN JSON_VALUE(@jsonInput, '$.is_msme') IS NULL THEN NULL ELSE 'N' END,
            @msme_type                = NULLIF(JSON_VALUE(@jsonInput, '$.msme_type'), ''),
            @is_intrastate            = TRY_CAST(CASE JSON_VALUE(@jsonInput, '$.is_intrastate') WHEN 'Y' THEN '1' WHEN 'N' THEN '0' ELSE JSON_VALUE(@jsonInput, '$.is_intrastate') END AS BIT),

            @buyback_available        = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.buyback_available') AS BIT), 0),
            @buyback_value            = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.buyback_value') AS DECIMAL(18,3)), 0),
            @advance_payment_required = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_required') AS BIT), 0),
            @advance_payment_pct      = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_pct') AS DECIMAL(10,3)), 0),

            @adv_gst_pct              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_data.gst_pct') AS DECIMAL(10,3)), 0),
            @adv_reason               = JSON_VALUE(@jsonInput, '$.advance_payment_data.reason'),
            @adv_note                 = JSON_VALUE(@jsonInput, '$.advance_payment_data.note'),
            @adv_issue_stages         = JSON_QUERY(@jsonInput, '$.advance_payment_data.stages');

        SET @adv_gst_applicable =
            CASE
                WHEN ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_payment_data.gst_applicable') AS BIT), 0) = 1 THEN 'Y'
                ELSE 'N'
            END;

        -- MSME flag/type and intrastate-vs-interstate are NOT entered: taken from the supplier KYC and the
        -- billing company's GST (see sp_nt_GetQuotationSupplyInfo), overriding anything the client sent.
        SELECT @is_msme = si.is_msme, @msme_type = si.msme_type, @is_intrastate = si.is_intrastate
        FROM dbo.fn_nt_QuotationSupplyInfo(@vendor_sno, @com_sno) si;
        IF @freight_charges < 0 OR @other_charges < 0
            RAISERROR('Freight / other charges cannot be negative.', 16, 1);

        IF @pr_basic_sno IS NULL
            RAISERROR('pr_basic_sno is required.', 16, 1);

        IF @vendor_sno IS NULL
            RAISERROR('vendor_sno is required.', 16, 1);

        IF @quotation_date IS NULL
            RAISERROR('quotation_date is required.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM OPENJSON(@jsonInput, '$.items'))
            RAISERROR('At least one item is required.', 16, 1);

        SELECT
            @workflow_id       = wt.workflow_id,
            @workflow_types_id = wt.workflow_types_id
        FROM workflow_types wt
        INNER JOIN approval_workflow_master awm
            ON awm.workflow_id = wt.workflow_id
        WHERE wt.brn_sno      = @brn_sno
          AND wt.dept_sno     = @dept_sno
          AND wt.com_sno      = @com_sno
          AND wt.div_sno      = @div_sno
          AND awm.entity_type = dbo.fn_resolve_approval_entity('PurchaseOrder', 'STANDARD')
          AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y');

        IF @workflow_types_id IS NULL
            THROW 52112, N'No active approval workflow is configured for this branch and department.', 1;

        SELECT @first_approver = JSON_VALUE(s2.value, '$.approver_ecno')
        FROM vw_workflow_stages AS ws
        CROSS APPLY OPENJSON(ws.stages_json) AS s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) AS s2
        WHERE ws.workflow_types_id = @workflow_types_id
          AND s.[key]  = '0'
          AND s2.[key] = '0';

        INSERT INTO dbo.supplier_quotation_info
        (
            pr_basic_sno,
            vendor_sno,
            quotation_ref_no,
            quotation_date,
            valid_upto,
            currency_code,
            payment_terms,
            delivery_days,
            remarks,
            buyback_available,
            buyback_value,
            advance_payment_required,
            advance_payment_pct,
            sq_adv_sno,
            is_selected,
            is_active,
            workflow_types_id,
            status,
            created_by,
            created_date,
            modifed_by,
            modifed_date,
            sq_quotation_file,
            pr_no,
            com_sno,
            div_sno,
            brn_sno,
            dept_sno,
            approver_ecno,
            freight_charges,
            other_charges,
            is_msme,
            msme_type,
            is_intrastate
        )
        VALUES
        (
            @pr_basic_sno,
            @vendor_sno,
            @quotation_ref_no,
            @quotation_date,
            @valid_upto,
            @currency_code,
            @payment_terms,
            @delivery_days,
            @remarks,
            @buyback_available,
            @buyback_value,
            @advance_payment_required,
            @advance_payment_pct,
            NULL,
            @is_selected,
            @is_active,
            @workflow_types_id,
            @status,
            @created_by,
            GETDATE(),
            NULL,
            NULL,
            @sq_quotation_file,
            @pr_no,
            @com_sno,
            @div_sno,
            @brn_sno,
            @dept_sno,
            @first_approver,
            @freight_charges,
            @other_charges,
            @is_msme,
            @msme_type,
            @is_intrastate
        );

        SET @sq_basic_sno = SCOPE_IDENTITY();

        INSERT INTO dbo.supplier_quotation_items
        (
            sq_basic_sno,
            pr_item_sno,
            prod_sno,
            specification,
            qty,
            unit,
            unit_price,
            discount_pct,
            tax_pct,
            total_amount,
            delivery_days,
            remarks,
            is_active
        )
        SELECT
            @sq_basic_sno,
            pr_item_sno,
            prod_sno,
            specification,
            qty,
            unit,
            unit_price,
            discount_pct,
            tax_pct,
            total_amount,
            delivery_days,
            remarks,
            ISNULL(is_active, 1)
        FROM OPENJSON(@jsonInput, '$.items')
        WITH
        (
            pr_item_sno   INT             '$.pr_item_sno',
            prod_sno      INT             '$.prod_sno',
            specification NVARCHAR(1000)  '$.specification',
            qty           DECIMAL(18,4)   '$.qty',
            unit          INT             '$.unit',
            unit_price    DECIMAL(18,4)   '$.unit_price',
            discount_pct  DECIMAL(18,4)   '$.discount_pct',
            tax_pct       DECIMAL(18,4)   '$.tax_pct',
            total_amount  DECIMAL(18,4)   '$.total_amount',
            delivery_days INT             '$.delivery_days',
            remarks       NVARCHAR(1000)  '$.remarks',
            is_active     BIT             '$.is_active'
        );

        IF @advance_payment_required = 1
           AND JSON_QUERY(@jsonInput, '$.advance_payment_data') IS NOT NULL
        BEGIN
            INSERT INTO dbo.supplier_advance
            (
                sq_basic_sno,
                quotation_ref_no,
                payment_terms,
                advance_payment_pct,
                gst_applicable,
                gst_pct,
                reason,
                note,
                adv_issue_stages,
                is_active,
                created_by,
                created_date
            )
            VALUES
            (
                @sq_basic_sno,
                @quotation_ref_no,
                @payment_terms,
                @advance_payment_pct,
                @adv_gst_applicable,
                @adv_gst_pct,
                @adv_reason,
                @adv_note,
                @adv_issue_stages,
                'Y',
                @created_by,
                CAST(GETDATE() AS DATE)
            );

            SET @sq_adv_sno = SCOPE_IDENTITY();

            UPDATE dbo.supplier_quotation_info
            SET sq_adv_sno = @sq_adv_sno
            WHERE sq_basic_sno = @sq_basic_sno;
        END;

        COMMIT TRAN;

        SELECT
            1 AS success,
            'Supplier quotation created successfully' AS message,
            @sq_basic_sno AS sq_basic_sno,
            @sq_adv_sno AS sq_adv_sno;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;

        SELECT
            0 AS success,
            ERROR_MESSAGE() AS message,
            ERROR_NUMBER() AS error_number,
            ERROR_LINE() AS error_line;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_GetSupplierQuotations]  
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
                pm.prod_name,  
                sqi.specification,  
                sqi.qty        AS unit,  
                sqi.unit_price,  
                sqi.discount_pct,  
                sqi.tax_pct,  
                sqi.total_amount,  
                sqi.delivery_days,  
                sqi.remarks,  
                sqi.is_active  
            FROM supplier_quotation_items sqi  
            INNER JOIN product_master pm  
                ON sqi.prod_sno = pm.prod_sno  
            WHERE sqi.sq_basic_sno = sq.sq_basic_sno  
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
            FOR JSON PATH
        ) AS supplier_advance
    FROM supplier_quotation_info sq  
    WHERE  
        sq.is_active   = 1  
        AND sq.pr_basic_sno = @pr_basic_sno  
        AND sq.pr_no        = @pr_no;  
END;
GO
SET QUOTED_IDENTIFIER OFF;
SET ANSI_NULLS ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateSubCategoryRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.subcat_sno') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.subcategory_master WHERE subcat_sno = @id)
    BEGIN
        RAISERROR('Sub category not found.', 16, 1);
        RETURN;
    END

    DECLARE @stock_type VARCHAR(20) = ISNULL(JSON_VALUE(@jsonInput, '$.subcat_stock_type'), (SELECT subcat_stock_type FROM dbo.subcategory_master WHERE subcat_sno = @id));
    DECLARE @perishable_days INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.perishable_days') AS INT);

    UPDATE dbo.subcategory_master
    SET cat_sno             = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.cat_sno') AS INT), cat_sno),
        subcat_name         = ISNULL(JSON_VALUE(@jsonInput, '$.subcat_name'), subcat_name),
        subcat_description  = ISNULL(JSON_VALUE(@jsonInput, '$.subcat_description'), subcat_description),
        subcat_notes        = ISNULL(JSON_VALUE(@jsonInput, '$.subcat_notes'), subcat_notes),
        subcat_stock_type   = @stock_type,
        perishable_days     = CASE WHEN @stock_type = 'Perishable' THEN ISNULL(@perishable_days, perishable_days) ELSE NULL END,
        subcat_modified_date = GETDATE(),
        subcat_modified_by   = JSON_VALUE(@jsonInput, '$.modified_by')
    WHERE subcat_sno = @id;

    SELECT * FROM dbo.subcategory_master WHERE subcat_sno = @id;
END

GO
SET QUOTED_IDENTIFIER OFF;
SET ANSI_NULLS ON;
GO


-- ============================================================================
-- ProductMaster (product_master: prod_sno PK, prod_active). Create SP
-- (sp_nt_CreateProductRecord) is already bulk-safe and untouched â€” only
-- Update/Delete are new. Category/product-code regeneration on category
-- change is intentionally out of scope; Update only touches the columns the
-- Edit form actually exposes.
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateProductRecord
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.prod_sno') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.product_master WHERE prod_sno = @id)
    BEGIN
        RAISERROR('Product not found.', 16, 1);
        RETURN;
    END

    UPDATE dbo.product_master
    SET cat_sno              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.cat_sno') AS INT), cat_sno),
        subcat_sno           = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.subcat_sno') AS INT), subcat_sno),
        prod_name            = ISNULL(JSON_VALUE(@jsonInput, '$.prod_name'), prod_name),
        prod_description     = ISNULL(JSON_VALUE(@jsonInput, '$.prod_description'), prod_description),
        prod_hsn_code        = ISNULL(JSON_VALUE(@jsonInput, '$.hsn_code'), prod_hsn_code),
        uom_sno              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.uom_sno') AS INT), uom_sno),
        prod_uom_con_factor  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.prod_uom_con_factor') AS DECIMAL(18,6)), prod_uom_con_factor),
        prod_uom_con_uom_sno = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.prod_uom_con_uom_sno') AS INT), prod_uom_con_uom_sno),
        prod_modified_date   = GETDATE(),
        prod_modified_by     = JSON_VALUE(@jsonInput, '$.modified_by')
    WHERE prod_sno = @id;

    SELECT * FROM dbo.product_master WHERE prod_sno = @id;
END

GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_CreateServiceAgreement: route by agreement type ─────────────────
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

        -- The first supplier in the split is the primary (service_agreement.vendor_sno).
        IF @vendors_json IS NOT NULL AND ISJSON(@vendors_json) = 1
            SET @vendor_sno = ISNULL(TRY_CAST(JSON_VALUE(@vendors_json, '$[0].vendor_sno') AS INT), @vendor_sno);

        IF @com_sno IS NULL OR @div_sno IS NULL OR @brn_sno IS NULL OR @dept_sno IS NULL
            OR @service_sno IS NULL OR @vendor_sno IS NULL OR @created_by IS NULL
            THROW 58101, 'com_sno, div_sno, brn_sno, dept_sno, service_sno, at least one supplier and created_by are required.', 1;

        IF @qty IS NULL OR @qty <= 0
            THROW 58102, 'qty must be a positive quantity.', 1;

        IF @rate_amount IS NULL OR @rate_amount <= 0
            THROW 58103, 'rate_amount must be a positive amount (an approximate value is fine for an Unfixed or Statutory agreement).', 1;

        IF @period_start_date IS NULL OR @period_end_date IS NULL OR @period_end_date <= @period_start_date
            THROW 58104, 'period_start_date and period_end_date are required, and the period must end after it starts.', 1;

        IF @agreement_doc_url IS NULL OR LTRIM(RTRIM(@agreement_doc_url)) = ''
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

        DECLARE @service_type_code VARCHAR(30);
        SELECT @service_type_code = st.service_type_code
        FROM dbo.service_master sm
        JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
        WHERE sm.service_sno = @service_sno AND sm.is_active = 'Y';

        IF @service_type_code IS NULL OR @service_type_code NOT IN ('FIXED_RECURRING', 'VARIABLE_RECURRING', 'STATUTORY')
            THROW 58109, 'service_sno must reference an active Fixed, Unfixed or Statutory service.', 1;

        IF @service_type_code = 'FIXED_RECURRING'
            SET @ceiling_amount = NULL;
        ELSE IF @ceiling_amount IS NOT NULL AND @ceiling_amount <= 0
            THROW 58112, 'ceiling_amount must be a positive amount when provided.', 1;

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
            workflow_types_id, current_approver_id, status, is_active, created_by
        )
        VALUES (
            @agreement_no, @com_sno, @div_sno, @brn_sno, @dept_sno, @service_sno, @vendor_sno,
            @qty, @rate_amount, @rate_uom_sno, @recurrence_cadence_sno, @po_generation_day, @notify_days_before,
            @period_start_date, @period_end_date, @agreement_doc_url, @remarks, @terms_conditions, @ceiling_amount,
            @workflow_types_id, @first_approver, 'P', 'Y', @created_by
        );

        DECLARE @agreement_sno INT = SCOPE_IDENTITY();

        DECLARE @total_per_cycle DECIMAL(18,2) = ROUND(@rate_amount * @qty, 2), @primary_vendor INT;
        EXEC dbo.sp_nt_SaveServiceAgreementSuppliers
            @agreement_sno = @agreement_sno, @vendors_json = @vendors_json, @fallback_vendor_sno = @vendor_sno,
            @total_amount = @total_per_cycle, @out_primary_vendor_sno = @primary_vendor OUTPUT;
        IF @primary_vendor IS NOT NULL AND @primary_vendor <> @vendor_sno
            UPDATE dbo.service_agreement SET vendor_sno = @primary_vendor WHERE agreement_sno = @agreement_sno;

        EXEC dbo.sp_nt_SaveServiceAgreementStatutory
            @agreement_sno = @agreement_sno, @service_type_code = @service_type_code, @statutory_json = @statutory_json;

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
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_UpdateServiceAgreement: route by agreement type ─────────────────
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

        IF @vendors_json IS NOT NULL AND ISJSON(@vendors_json) = 1
            SET @vendor_sno = ISNULL(TRY_CAST(JSON_VALUE(@vendors_json, '$[0].vendor_sno') AS INT), @vendor_sno);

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

        IF @com_sno IS NULL OR @div_sno IS NULL OR @brn_sno IS NULL OR @dept_sno IS NULL OR @service_sno IS NULL OR @vendor_sno IS NULL
            THROW 58123, 'com_sno, div_sno, brn_sno, dept_sno, service_sno and at least one supplier are required.', 1;
        IF @qty IS NULL OR @qty <= 0
            THROW 58124, 'qty must be a positive quantity.', 1;
        IF @rate_amount IS NULL OR @rate_amount <= 0
            THROW 58125, 'rate_amount must be a positive amount.', 1;
        IF @period_start_date IS NULL OR @period_end_date IS NULL OR @period_end_date <= @period_start_date
            THROW 58126, 'period_start_date and period_end_date are required, and the period must end after it starts.', 1;
        IF @agreement_doc_url IS NULL OR LTRIM(RTRIM(@agreement_doc_url)) = ''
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

        DECLARE @service_type_code VARCHAR(30);
        SELECT @service_type_code = st.service_type_code
        FROM dbo.service_master sm
        JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
        WHERE sm.service_sno = @service_sno AND sm.is_active = 'Y';
        IF @service_type_code IS NULL OR @service_type_code NOT IN ('FIXED_RECURRING', 'VARIABLE_RECURRING', 'STATUTORY')
            THROW 58135, 'service_sno must reference an active Fixed, Unfixed or Statutory service.', 1;
        IF @service_type_code = 'FIXED_RECURRING'
            SET @ceiling_amount = NULL;
        ELSE IF @ceiling_amount IS NOT NULL AND @ceiling_amount <= 0
            THROW 58132, 'ceiling_amount must be a positive amount when provided.', 1;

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
            ceiling_amount = @ceiling_amount,
            workflow_types_id = @workflow_types_id, current_approver_id = @first_approver,
            status = 'P', modified_by = @edited_by, modified_at = GETDATE()
        WHERE agreement_sno = @agreement_sno;

        DECLARE @total_per_cycle DECIMAL(18,2) = ROUND(@rate_amount * @qty, 2), @primary_vendor INT;
        EXEC dbo.sp_nt_SaveServiceAgreementSuppliers
            @agreement_sno = @agreement_sno, @vendors_json = @vendors_json, @fallback_vendor_sno = @vendor_sno,
            @total_amount = @total_per_cycle, @out_primary_vendor_sno = @primary_vendor OUTPUT;
        IF @primary_vendor IS NOT NULL AND @primary_vendor <> @vendor_sno
            UPDATE dbo.service_agreement SET vendor_sno = @primary_vendor WHERE agreement_sno = @agreement_sno;

        EXEC dbo.sp_nt_SaveServiceAgreementStatutory
            @agreement_sno = @agreement_sno, @service_type_code = @service_type_code, @statutory_json = @statutory_json;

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
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- 110: sp_get_kyc_approval - fix truncation of #kyc.kyc_bank_info (widen to NVARCHAR(MAX)). Re-runnable.

CREATE OR ALTER PROCEDURE dbo.sp_get_kyc_approval
    @Ecno VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        IF NULLIF(LTRIM(RTRIM(@Ecno)), '') IS NULL
            THROW 50001, 'Ecno cannot be null or empty.', 1;

        SELECT v.*,
               CAST(NULL AS NVARCHAR(200)) AS business_type_name
        INTO #kyc
        FROM dbo.vw_get_all_kyc_info v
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
                WHERE kbi.kyc_basic_info_sno = k.kyc_basic_info_sno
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
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_GetGRNItemsForInventorySync — add received_date + received_unit_price ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNItemsForInventorySync
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @grn_basic_sno INT = JSON_VALUE(@jsonInput, '$.grn_basic_sno');

    SELECT
        gi.grn_item_sno, gi.grn_basic_sno, gi.po_item_sno, gi.prod_sno, gi.prod_name,
        gi.unit_name, gi.received_qty, gi.rejected_qty, gi.warehouse_location_sno,
        gi.inventory_sync_status, gi.received_unit_price,
        gb.com_sno, gb.div_sno, gb.brn_sno, gb.dept_sno, gb.created_by,
        gb.received_date,
        'GRN-' + CAST(YEAR(gb.created_date) AS VARCHAR(4)) + '-'
            + RIGHT('000000' + CAST(gb.grn_no AS VARCHAR(6)), 6) AS grn_no
    FROM dbo.grn_item_details gi
    JOIN dbo.grn_basic_info gb ON gb.grn_basic_sno = gi.grn_basic_sno
    WHERE gi.grn_basic_sno = @grn_basic_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetAgreementsDueForNotification
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @today DATE = CAST(GETDATE() AS DATE);
    DECLARE @due TABLE (agreement_sno INT, due_date DATE);

    INSERT INTO @due (agreement_sno, due_date)
    SELECT sa.agreement_sno, DATEADD(DAY, sa.notify_days_before, @today)
    FROM dbo.service_agreement sa
    JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = sa.recurrence_cadence_sno
    WHERE sa.status = 'A' AND sa.is_active = 'Y' AND sa.notify_days_before > 0
      AND DATEADD(DAY, sa.notify_days_before, @today) BETWEEN sa.period_start_date AND sa.period_end_date
      AND (
            (rc.interval_unit = 'DAY' AND DATEDIFF(DAY, sa.period_start_date, DATEADD(DAY, sa.notify_days_before, @today)) % rc.interval_value = 0)
         OR (rc.interval_unit = 'MONTH' AND sa.po_generation_day IS NOT NULL
             AND DAY(DATEADD(DAY, sa.notify_days_before, @today)) = CASE WHEN sa.po_generation_day > DAY(EOMONTH(DATEADD(DAY, sa.notify_days_before, @today))) THEN DAY(EOMONTH(DATEADD(DAY, sa.notify_days_before, @today))) ELSE sa.po_generation_day END
             AND DATEDIFF(MONTH, sa.period_start_date, DATEADD(DAY, sa.notify_days_before, @today)) % rc.interval_value = 0)
         OR (rc.interval_unit = 'MONTH' AND sa.po_generation_day IS NULL
             AND DATEADD(MONTH, (DATEDIFF(MONTH, sa.period_start_date, DATEADD(DAY, sa.notify_days_before, @today)) / rc.interval_value) * rc.interval_value, sa.period_start_date) = DATEADD(DAY, sa.notify_days_before, @today))
          )
      AND NOT EXISTS (SELECT 1 FROM dbo.service_agreement_notification_log l WHERE l.agreement_sno = sa.agreement_sno AND l.billing_period_start = DATEADD(DAY, sa.notify_days_before, @today));

    DECLARE @claimed TABLE (agreement_sno INT, due_date DATE);
    DECLARE @a_sno INT, @d_date DATE;
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT agreement_sno, due_date FROM @due;
    OPEN cur;
    FETCH NEXT FROM cur INTO @a_sno, @d_date;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            INSERT INTO dbo.service_agreement_notification_log (agreement_sno, billing_period_start, status)
            VALUES (@a_sno, @d_date, 'PENDING');
            INSERT INTO @claimed (agreement_sno, due_date) VALUES (@a_sno, @d_date);
        END TRY
        BEGIN CATCH
            -- Unique-key collision: another sweep already claimed this row. Skip it.
        END CATCH
        FETCH NEXT FROM cur INTO @a_sno, @d_date;
    END
    CLOSE cur;
    DEALLOCATE cur;

    SELECT sa.agreement_sno, sa.agreement_no, sa.created_by AS notify_ecno, sm.service_name,
           sa.rate_amount, sa.po_generation_day, sa.notify_days_before, c.due_date
    FROM @claimed c
    JOIN dbo.service_agreement sa ON sa.agreement_sno = c.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNItemForInventorySync
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @grn_item_sno INT = JSON_VALUE(@jsonInput, '$.grn_item_sno');

    SELECT
        gi.grn_item_sno, gi.grn_basic_sno, gi.po_item_sno, gi.prod_sno, gi.prod_name,
        gi.unit_name, gi.received_qty, gi.rejected_qty, gi.warehouse_location_sno,
        gi.inventory_sync_status,
        gb.com_sno, gb.div_sno, gb.brn_sno, gb.dept_sno, gb.created_by,
        'GRN-' + CAST(YEAR(gb.created_date) AS VARCHAR(4)) + '-'
            + RIGHT('000000' + CAST(gb.grn_no AS VARCHAR(6)), 6) AS grn_no
    FROM dbo.grn_item_details gi
    JOIN dbo.grn_basic_info gb ON gb.grn_basic_sno = gi.grn_basic_sno
    WHERE gi.grn_item_sno = @grn_item_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_SaveServiceAgreementStatutory
    @agreement_sno INT,
    @service_type_code VARCHAR(30),
    @statutory_json NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    IF @service_type_code <> 'STATUTORY'
    BEGIN
        DELETE FROM dbo.service_agreement_statutory WHERE agreement_sno = @agreement_sno;
        RETURN;
    END

    IF @statutory_json IS NULL OR ISJSON(@statutory_json) = 0
        THROW 58160, 'Loan details (type, sanctioned amount, interest rate, disbursement date, interest payment day) are required for a Statutory agreement.', 1;

    DECLARE @facility_type   VARCHAR(15)   = UPPER(LTRIM(RTRIM(JSON_VALUE(@statutory_json, '$.facility_type')))),
            @facility_ref_no NVARCHAR(100) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@statutory_json, '$.facility_ref_no'))), ''),
            @sanctioned      DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@statutory_json, '$.sanctioned_amount') AS DECIMAL(18,2)),
            @drawing_power   DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@statutory_json, '$.drawing_power') AS DECIMAL(18,2)),
            @rate_type       VARCHAR(10)   = UPPER(ISNULL(NULLIF(LTRIM(RTRIM(JSON_VALUE(@statutory_json, '$.rate_type'))), ''), 'FIXED')),
            @benchmark       DECIMAL(7,3)  = TRY_CAST(JSON_VALUE(@statutory_json, '$.benchmark_rate_pct') AS DECIMAL(7,3)),
            @spread          DECIMAL(7,3)  = TRY_CAST(JSON_VALUE(@statutory_json, '$.spread_pct') AS DECIMAL(7,3)),
            @interest        DECIMAL(7,3)  = TRY_CAST(JSON_VALUE(@statutory_json, '$.interest_rate_pct') AS DECIMAL(7,3)),
            @benchmark_name  VARCHAR(30)   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@statutory_json, '$.benchmark_name'))), ''),
            @disbursed       DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@statutory_json, '$.disbursed_amount') AS DECIMAL(18,2)),
            @disb_date       DATE          = TRY_CAST(JSON_VALUE(@statutory_json, '$.disbursement_date') AS DATE),
            @pay_day         INT           = TRY_CAST(JSON_VALUE(@statutory_json, '$.interest_payment_day') AS INT),
            @basis           INT           = ISNULL(TRY_CAST(JSON_VALUE(@statutory_json, '$.day_count_basis') AS INT), 365);

    IF @facility_type IS NULL OR @facility_type NOT IN ('LOAN', 'REPO', 'CASH_CREDIT')
        THROW 58161, 'facility_type must be LOAN, REPO or CASH_CREDIT.', 1;
    IF @sanctioned IS NULL OR @sanctioned <= 0
        THROW 58162, 'sanctioned_amount (loan amount / limit) must be a positive amount.', 1;
    IF @rate_type NOT IN ('FIXED', 'FLOATING')
        THROW 58163, 'rate_type must be FIXED or FLOATING.', 1;

    IF @rate_type = 'FLOATING'
    BEGIN
        IF @benchmark IS NULL OR @spread IS NULL
            THROW 58164, 'A floating-rate facility needs both the benchmark (e.g. repo) rate and the spread.', 1;
        SET @interest = @benchmark + @spread;
        SET @benchmark_name = ISNULL(@benchmark_name, 'Repo');
    END
    ELSE
    BEGIN
        IF @interest IS NULL
            THROW 58165, 'interest_rate_pct is required for a fixed-rate facility.', 1;
        SET @benchmark = NULL;
        SET @spread = NULL;
        SET @benchmark_name = NULL;
    END

    IF @interest < 0 OR @interest > 100
        THROW 58166, 'The effective interest rate must be between 0 and 100 percent.', 1;

    IF @facility_type <> 'CASH_CREDIT'
        SET @drawing_power = NULL;
    ELSE IF @drawing_power IS NOT NULL AND (@drawing_power <= 0 OR @drawing_power > @sanctioned)
        THROW 58167, 'drawing_power must be positive and not more than the sanctioned limit.', 1;

    -- Loan details (sql/89)
    DECLARE @period_start DATE, @period_end DATE;
    SELECT @period_start = period_start_date, @period_end = period_end_date
    FROM dbo.service_agreement WHERE agreement_sno = @agreement_sno;

    IF @disb_date IS NULL
        THROW 58168, 'The disbursement date (when interest starts) is required.', 1;
    IF @disb_date < @period_start OR @disb_date >= @period_end
        THROW 58169, 'The disbursement date must fall within the loan term (Duration From - Duration To).', 1;
    IF @pay_day IS NULL OR @pay_day NOT BETWEEN 1 AND 31
        THROW 58171, 'The interest payment day of the month (1-31) is required.', 1;
    IF @basis NOT IN (360, 365)
        THROW 58172, 'day_count_basis must be 365 or 360.', 1;

    IF @disbursed IS NULL
        SET @disbursed = CASE WHEN @facility_type = 'CASH_CREDIT' THEN 0 ELSE @sanctioned END;
    IF @disbursed < 0 OR @disbursed > @sanctioned
        THROW 58173, 'The disbursed amount must be between 0 and the sanctioned amount.', 1;
    IF @facility_type <> 'CASH_CREDIT' AND @disbursed = 0
        THROW 58174, 'The disbursed amount must be greater than zero (only a cash-credit limit can start at nil).', 1;

    -- Once interest has been billed, the basis of that billing can't move.
    IF EXISTS (SELECT 1 FROM dbo.bank_payment_voucher WHERE agreement_sno = @agreement_sno AND status <> 'REJECTED')
       AND EXISTS (
            SELECT 1 FROM dbo.service_agreement_statutory s
            WHERE s.agreement_sno = @agreement_sno
              AND (   s.disbursement_date <> @disb_date OR ISNULL(s.disbursed_amount, -1) <> @disbursed
                   OR ISNULL(s.day_count_basis, 0) <> @basis OR s.rate_type <> @rate_type
                   OR ISNULL(s.benchmark_rate_pct, -1) <> ISNULL(@benchmark, -1)
                   OR ISNULL(s.spread_pct, -1) <> ISNULL(@spread, -1)
                   OR s.interest_rate_pct <> @interest)
       )
        THROW 58175, 'Interest vouchers already exist for this loan, so the disbursement date, disbursed amount, day-count basis and interest rate cannot be edited here. Enter a rate change under Loan Payments > Rates instead.', 1;

    UPDATE dbo.service_agreement_statutory
    SET facility_type = @facility_type, facility_ref_no = @facility_ref_no, sanctioned_amount = @sanctioned,
        drawing_power = @drawing_power, rate_type = @rate_type, benchmark_rate_pct = @benchmark,
        spread_pct = @spread, interest_rate_pct = @interest,
        benchmark_name = @benchmark_name, disbursed_amount = @disbursed, disbursement_date = @disb_date,
        interest_payment_day = @pay_day, day_count_basis = @basis, modified_at = GETDATE()
    WHERE agreement_sno = @agreement_sno;

    IF @@ROWCOUNT = 0
        INSERT INTO dbo.service_agreement_statutory (
            agreement_sno, facility_type, facility_ref_no, sanctioned_amount, drawing_power,
            rate_type, benchmark_rate_pct, spread_pct, interest_rate_pct,
            benchmark_name, disbursed_amount, disbursement_date, interest_payment_day, day_count_basis
        )
        VALUES (
            @agreement_sno, @facility_type, @facility_ref_no, @sanctioned, @drawing_power,
            @rate_type, @benchmark, @spread, @interest,
            @benchmark_name, @disbursed, @disb_date, @pay_day, @basis
        );
END;
GO
SET QUOTED_IDENTIFIER OFF;
SET ANSI_NULLS ON;
GO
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
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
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
               sa.remarks, sa.terms_conditions, sa.ceiling_amount,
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
                   FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS statutory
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
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- Vendor-driven billing/payment: join the new pr_vendor_driven_info
-- extension table for vendor_sno/payment_cycle_days instead of reading
-- them off pr_basic_info directly (see backend-stpl/sql/74_
-- vendor_driven_extension_tables.sql — payment_cycle_days moved off
-- pr_basic_info into pr_vendor_driven_info). The request_mode filter/
-- column stays against pr_basic_info — that column did not move.
-- ============================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetVendorDrivenBillableChildPOs
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @vendor_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);

    IF @vendor_sno IS NULL
        THROW 61001, 'vendor_sno is required.', 1;

    SELECT
        po.po_basic_sno,
        po.po_df_no,
        CONVERT(VARCHAR(10), po.po_date, 120) AS po_date,
        po.vendor_sno,
        k.company_name AS vendor_name,
        po.com_sno,
        po.div_sno,
        po.brn_sno,
        po.dept_sno,
        pr.pr_basic_sno,
        pr.pr_no,
        pvd.payment_cycle_days,
        ge.vendor_invoice_no,
        ge.vendor_invoice_date,
        (
            SELECT
                poi.po_item_sno,
                poi.prod_sno,
                ISNULL(poi.prod_name, pm.prod_name) AS prod_name,
                poi.qty AS requested_qty,
                poi.unit_name,
                poi.net_cost AS line_value,
                (
                    SELECT ISNULL(SUM(g.received_qty - ISNULL(g.rejected_qty, 0)), 0)
                    FROM dbo.grn_item_details g
                    WHERE g.po_item_sno = poi.po_item_sno AND g.is_active = 'Y'
                ) AS received_qty
            FROM dbo.po_item_details poi
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = poi.prod_sno
            WHERE poi.po_basic_sno = po.po_basic_sno
              AND poi.is_active IN ('1', 'Y')
            FOR JSON PATH
        ) AS items
    FROM dbo.po_request_info po
    JOIN dbo.pr_basic_info pr ON pr.pr_basic_sno = po.pr_basic_sno
    JOIN dbo.pr_vendor_driven_info pvd ON pvd.pr_basic_sno = pr.pr_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = po.vendor_sno
    OUTER APPLY (
        SELECT TOP 1 g.vendor_invoice_no, g.vendor_invoice_date
        FROM (
            SELECT ge.invoice_no AS vendor_invoice_no, ge.invoice_date AS vendor_invoice_date, ge.received_date
            FROM dbo.grn_basic_info gb
            JOIN dbo.nt_gate_entry ge ON ge.gate_entry_sno = gb.gate_entry_sno
            WHERE gb.po_basic_sno = po.po_basic_sno AND gb.is_active = 'Y'
        ) g
        ORDER BY g.received_date DESC
    ) ge
    WHERE pr.request_mode = 'VENDOR_DRIVEN'
      AND po.vendor_sno = @vendor_sno
      AND po.is_active = 'Y'
      AND po.status = 'A'
      AND EXISTS (
          SELECT 1 FROM dbo.grn_basic_info gb
          WHERE gb.po_basic_sno = po.po_basic_sno AND gb.is_active = 'Y'
      )
      AND NOT EXISTS (
          SELECT 1 FROM dbo.invoice_info inv
          WHERE inv.po_basic_sno = po.po_basic_sno AND inv.is_active = 'Y'
      )
    ORDER BY po.po_basic_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateNotification
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @notif_id VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.notif_id');
    DECLARE @ecno     VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.ecno');
    DECLARE @type     VARCHAR(20)   = ISNULL(JSON_VALUE(@jsonInput, '$.type'), 'info');
    DECLARE @title    VARCHAR(255)  = JSON_VALUE(@jsonInput, '$.title');
    DECLARE @message  VARCHAR(1000) = JSON_VALUE(@jsonInput, '$.message');
    DECLARE @data     NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.data');

    IF @notif_id IS NULL OR @ecno IS NULL OR @title IS NULL
    BEGIN
        RAISERROR('notif_id, ecno and title are required.', 16, 1);
        RETURN;
    END

    INSERT INTO dbo.nt_notifications (notif_id, ecno, type, title, message, data, is_read, created_at)
    VALUES (@notif_id, @ecno, @type, @title, @message, @data, 0, GETDATE());

    SELECT
        notif_id AS id, type, title, message, data, is_read AS [read],
        CONVERT(VARCHAR(30), created_at, 127) AS createdAt
    FROM dbo.nt_notifications
    WHERE notif_sno = SCOPE_IDENTITY();
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_ClaimApprovalNotices
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #pending (
        entity_type VARCHAR(40) COLLATE DATABASE_DEFAULT, entity_id INT, approver_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT,
        label NVARCHAR(200) COLLATE DATABASE_DEFAULT, screen VARCHAR(60) COLLATE DATABASE_DEFAULT
    );

    INSERT INTO #pending
    SELECT 'PurchaseRequisition', pr_basic_sno, current_approver_id, N'PR ' + pr_no, 'PRApprovalScreen'
    FROM dbo.pr_basic_info WHERE status = 'P' AND current_approver_id IS NOT NULL;

    INSERT INTO #pending
    SELECT 'PurchaseOrder', po_basic_sno, current_approver_id, N'PO ' + ISNULL(po_df_no, CAST(po_basic_sno AS VARCHAR(20))), 'POApprovalScreen'
    FROM dbo.po_request_info WHERE status = 'P' AND current_approver_id IS NOT NULL;

    INSERT INTO #pending
    SELECT 'Quotation', sq_basic_sno, approver_ecno, N'Quotation ' + ISNULL(quotation_ref_no, pr_no), 'POApprovalScreen'
    FROM dbo.supplier_quotation_info WHERE status = 'P' AND approver_ecno IS NOT NULL;

    INSERT INTO #pending
    SELECT 'KYC', kyc_basic_info_sno, approver_ecno, N'KYC ' + ISNULL(company_name, ''), 'KYCApprovalScreen'
    FROM dbo.kyc_basic_info WHERE status = 'P' AND approver_ecno IS NOT NULL;

    INSERT INTO #pending
    SELECT 'ServiceAgreement', agreement_sno, current_approver_id, N'Service Agreement ' + agreement_no, 'ServiceAgreementApprovalScreen'
    FROM dbo.service_agreement WHERE status = 'P' AND current_approver_id IS NOT NULL;

    INSERT INTO #pending
    SELECT 'ServicePO', c.cycle_sno, c.current_approver_id, N'Service PO ' + c.pr_no + N' (' + sa.agreement_no + N')', 'ServicePoApprovalScreen'
    FROM dbo.service_po_cycle c JOIN dbo.service_agreement sa ON sa.agreement_sno = c.agreement_sno
    WHERE c.status = 'PENDING_APPROVAL' AND c.current_approver_id IS NOT NULL;

    INSERT INTO #pending
    SELECT 'BankPaymentVoucher', voucher_sno, current_approver_id, N'Loan Voucher ' + ISNULL(voucher_no, ''), 'LoanVoucherApprovalScreen'
    FROM dbo.bank_payment_voucher WHERE status = 'PENDING' AND current_approver_id IS NOT NULL;

    CREATE TABLE #claimed (notice_sno INT PRIMARY KEY);

    UPDATE l SET status = 'PENDING', error_message = NULL, modified_at = GETDATE()
    OUTPUT inserted.notice_sno INTO #claimed (notice_sno)
    FROM dbo.approval_notice_log l
    JOIN #pending p ON p.entity_type = l.entity_type AND p.entity_id = l.entity_id AND p.approver_ecno = l.approver_ecno
    WHERE l.status = 'FAILED';

    BEGIN TRY
        INSERT INTO dbo.approval_notice_log (entity_type, entity_id, approver_ecno, status)
        OUTPUT inserted.notice_sno INTO #claimed (notice_sno)
        SELECT p.entity_type, p.entity_id, p.approver_ecno, 'PENDING'
        FROM #pending p
        WHERE NOT EXISTS (SELECT 1 FROM dbo.approval_notice_log l
                          WHERE l.entity_type = p.entity_type AND l.entity_id = p.entity_id AND l.approver_ecno = p.approver_ecno);
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() NOT IN (2601, 2627) THROW;   -- a concurrent sweep owns those rows
    END CATCH

    SELECT l.notice_sno, l.entity_type, l.entity_id, l.approver_ecno AS recipient_ecno, p.label, p.screen
    FROM #claimed c
    JOIN dbo.approval_notice_log l ON l.notice_sno = c.notice_sno
    JOIN #pending p ON p.entity_type = l.entity_type AND p.entity_id = l.entity_id AND p.approver_ecno = l.approver_ecno
    ORDER BY l.notice_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_CreateProductRecord]
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    -- ───────────────────────────────────────────
    -- 1. Basic Input Validation
    -- ───────────────────────────────────────────
    IF @jsonInput IS NULL OR LTRIM(RTRIM(@jsonInput)) = ''
    BEGIN
        SELECT 'Failed' AS Status, 'JSON input is required' AS ErrorMessage;
        RETURN;
    END

    IF ISJSON(@jsonInput) = 0
    BEGIN
        SELECT 'Failed' AS Status, 'Invalid JSON format' AS ErrorMessage;
        RETURN;
    END

    -- ───────────────────────────────────────────
    -- 2. Normalize: wrap single object into array
    --    Handles both {} and [{}] inputs transparently
    -- ───────────────────────────────────────────
    DECLARE @normalizedJson NVARCHAR(MAX);

    SET @normalizedJson = CASE
        WHEN LEFT(LTRIM(@jsonInput), 1) = '{'
        THEN '[' + @jsonInput + ']'   -- single object → wrap as array
        ELSE @jsonInput               -- already an array
    END;

    -- Re-validate after normalization
    IF ISJSON(@normalizedJson) = 0
    BEGIN
        SELECT 'Failed' AS Status, 'Invalid JSON structure after normalization' AS ErrorMessage;
        RETURN;
    END

    BEGIN TRY

        -- ───────────────────────────────────────────
        -- 3. Parse JSON Array into Temp Table ONCE
        --    WITH clause = single parse pass (faster)
        --    ROW_NUMBER() used instead of [key]
        --    ([key] not available when WITH clause is used)
        -- ───────────────────────────────────────────
        CREATE TABLE #parsed_input (
            row_index            INT,
            company_sno          INT,
            division_sno         INT,
            branch_sno           INT,
            dept_sno             INT,
            cat_sno              INT,
            subcat_sno           INT,
            prod_name            VARCHAR(255),
            prod_description     VARCHAR(MAX),
            prod_notes           VARCHAR(MAX),
            hsn_code             VARCHAR(50),
            uom_sno              INT,
            tax_sno              INT,
            prod_uom_con_factor  DECIMAL(18,6),
            prod_uom_con_uom_sno INT,
            created_by           VARCHAR(50)
        );

        INSERT INTO #parsed_input
        SELECT
            ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1  AS row_index,
            company_sno,
            division_sno,
            branch_sno,
            dept_sno,
            cat_sno,
            subcat_sno,
            LTRIM(RTRIM(prod_name))                         AS prod_name,
            LTRIM(RTRIM(ISNULL(prod_description, '')))      AS prod_description,
            LTRIM(RTRIM(ISNULL(prod_notes, '')))            AS prod_notes,
            LTRIM(RTRIM(ISNULL(hsn_code, '')))              AS hsn_code,
            uom_sno,
            tax_sno,
            prod_uom_con_factor,
            prod_uom_con_uom_sno,
            created_by
        FROM OPENJSON(@normalizedJson)
        WITH (
            company_sno          INT             '$.company_sno',
            division_sno         INT             '$.division_sno',
            branch_sno           INT             '$.branch_sno',
            dept_sno             INT             '$.dept_sno',
            cat_sno              INT             '$.cat_sno',
            subcat_sno           INT             '$.subcat_sno',
            prod_name            VARCHAR(255)    '$.prod_name',
            prod_description     VARCHAR(MAX)    '$.prod_description',
            prod_notes           VARCHAR(MAX)    '$.prod_notes',
            hsn_code             VARCHAR(50)     '$.hsn_code',
            uom_sno              INT             '$.uom_sno',
            tax_sno              INT             '$.tax_sno',
            prod_uom_con_factor  DECIMAL(18,6)   '$.prod_uom_con_factor',
            prod_uom_con_uom_sno INT             '$.prod_uom_con_uom_sno',
            created_by           VARCHAR(50)     '$.created_by'
        );

        -- ───────────────────────────────────────────
        -- 4. Row-Level Validation
        --    Collects ALL failures across ALL rows before aborting
        -- ───────────────────────────────────────────
        CREATE TABLE #validation_errors (
            row_index    INT,
            ErrorMessage VARCHAR(500)
        );

        INSERT INTO #validation_errors (row_index, ErrorMessage)
        SELECT row_index, 'cat_sno is required'
            FROM #parsed_input WHERE cat_sno IS NULL
        UNION ALL
        SELECT row_index, 'prod_name is required'
            FROM #parsed_input WHERE prod_name IS NULL OR prod_name = ''
        UNION ALL
        SELECT row_index, 'uom_sno is required'
            FROM #parsed_input WHERE uom_sno IS NULL;

        IF EXISTS (SELECT 1 FROM #validation_errors)
        BEGIN
            SELECT
                'Failed'   AS Status,
                row_index  AS RowIndex,
                ErrorMessage
            FROM #validation_errors
            ORDER BY row_index;

            DROP TABLE #parsed_input;
            DROP TABLE #validation_errors;
            RETURN;
        END

        DROP TABLE #validation_errors;

        -- ───────────────────────────────────────────
        -- 5. Validate All Categories Exist (set-based)
        -- ───────────────────────────────────────────
        IF EXISTS (
            SELECT 1
            FROM (SELECT DISTINCT cat_sno FROM #parsed_input) pi
            LEFT JOIN category_master cm ON cm.cat_sno = pi.cat_sno
            WHERE cm.cat_sno IS NULL
        )
        BEGIN
            SELECT
                'Failed'             AS Status,
                pi.cat_sno           AS InvalidCatSno,
                'Category not found' AS ErrorMessage
            FROM (SELECT DISTINCT cat_sno FROM #parsed_input) pi
            LEFT JOIN category_master cm ON cm.cat_sno = pi.cat_sno
            WHERE cm.cat_sno IS NULL;

            DROP TABLE #parsed_input;
            RETURN;
        END

        -- ───────────────────────────────────────────
        -- 5b. Validate product-specific UOM conversion factor + unit
        --     A non-base UOM with no fixed uom_master.uom_con_factor (e.g.
        --     Box, Tin) varies per product, so prod_uom_con_factor AND
        --     prod_uom_con_uom_sno must both be supplied. The chosen
        --     conversion unit must exist and belong to the SAME uom_class as
        --     the product's own uom_sno (a Tin's contents can only be
        --     expressed in a MASS unit, never a VOLUME/LENGTH one).
        -- ───────────────────────────────────────────
        IF EXISTS (
            SELECT 1
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND (pi.prod_uom_con_factor IS NULL OR pi.prod_uom_con_factor <= 0)
        )
        BEGIN
            SELECT
                'Failed'                                                    AS Status,
                pi.row_index                                                AS RowIndex,
                'prod_uom_con_factor is required for unit ' + um.uom_name +
                    ' (its conversion is not fixed and varies per product)' AS ErrorMessage
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND (pi.prod_uom_con_factor IS NULL OR pi.prod_uom_con_factor <= 0);

            DROP TABLE #parsed_input;
            RETURN;
        END

        IF EXISTS (
            SELECT 1
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND pi.prod_uom_con_uom_sno IS NULL
        )
        BEGIN
            SELECT
                'Failed'                                                    AS Status,
                pi.row_index                                                AS RowIndex,
                'prod_uom_con_uom_sno is required for unit ' + um.uom_name +
                    ' (choose the unit the quantity above is expressed in)' AS ErrorMessage
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND pi.prod_uom_con_uom_sno IS NULL;

            DROP TABLE #parsed_input;
            RETURN;
        END

        IF EXISTS (
            SELECT 1
            FROM #parsed_input pi
            JOIN uom_master um    ON um.uom_sno = pi.uom_sno
            LEFT JOIN uom_master cu ON cu.uom_sno = pi.prod_uom_con_uom_sno
            WHERE pi.prod_uom_con_uom_sno IS NOT NULL
              AND (cu.uom_sno IS NULL OR cu.uom_class <> um.uom_class)
        )
        BEGIN
            SELECT
                'Failed'                                                        AS Status,
                pi.row_index                                                    AS RowIndex,
                'prod_uom_con_uom_sno must be a valid unit of the same class (' +
                    um.uom_class + ') as ' + um.uom_name                        AS ErrorMessage
            FROM #parsed_input pi
            JOIN uom_master um    ON um.uom_sno = pi.uom_sno
            LEFT JOIN uom_master cu ON cu.uom_sno = pi.prod_uom_con_uom_sno
            WHERE pi.prod_uom_con_uom_sno IS NOT NULL
              AND (cu.uom_sno IS NULL OR cu.uom_class <> um.uom_class);

            DROP TABLE #parsed_input;
            RETURN;
        END

        -- ───────────────────────────────────────────
        -- 6. Generate Product Codes — set-based per category
        --    MAX existing seq fetched once per category (with lock)
        --    ROW_NUMBER() per cat assigns each new row its offset
        -- ───────────────────────────────────────────
        CREATE TABLE #products_with_code (
            row_index            INT,
            company_sno          INT,
            division_sno         INT,
            branch_sno           INT,
            dept_sno             INT,
            cat_sno              INT,
            subcat_sno           INT,
            prod_name            VARCHAR(255),
            prod_description     VARCHAR(MAX),
            prod_notes           VARCHAR(MAX),
            prod_code            VARCHAR(50),
            hsn_code             VARCHAR(50),
            uom_sno              INT,
            tax_sno              INT,
            prod_uom_con_factor  DECIMAL(18,6),
            prod_uom_con_uom_sno INT,
            created_by           VARCHAR(50)
        );

        ;WITH CategoryPrefix AS (
            SELECT
                cm.cat_sno,
                cm.cat_notes AS cat_prefix,
                ISNULL(MAX(
                    CASE
                        WHEN ISNUMERIC(
                            SUBSTRING(pm.prod_code, LEN(cm.cat_notes) + 1, LEN(pm.prod_code))
                        ) = 1
                        THEN CAST(
                            SUBSTRING(pm.prod_code, LEN(cm.cat_notes) + 1, LEN(pm.prod_code))
                        AS INT)
                        ELSE 0
                    END
                ), 0) AS max_seq
            FROM (SELECT DISTINCT cat_sno FROM #parsed_input) pi
            JOIN category_master cm ON cm.cat_sno = pi.cat_sno
            LEFT JOIN product_master pm WITH (UPDLOCK, ROWLOCK)
                ON  pm.cat_sno   = cm.cat_sno
                AND pm.prod_code LIKE cm.cat_notes + '%'
            GROUP BY cm.cat_sno, cm.cat_notes
        ),
        RankedRows AS (
            SELECT
                pi.*,
                cp.cat_prefix,
                cp.max_seq,
                ROW_NUMBER() OVER (
                    PARTITION BY pi.cat_sno
                    ORDER BY pi.row_index
                ) AS rn
            FROM #parsed_input pi
            JOIN CategoryPrefix cp ON cp.cat_sno = pi.cat_sno
        )
        INSERT INTO #products_with_code
        SELECT
            row_index,
            company_sno,
            division_sno,
            branch_sno,
            dept_sno,
            cat_sno,
            subcat_sno,
            prod_name,
            prod_description,
            prod_notes,
            cat_prefix + RIGHT('00000' + CAST((max_seq + rn) AS VARCHAR(5)), 5) AS prod_code,
            hsn_code,
            uom_sno,
            tax_sno,
            prod_uom_con_factor,
            prod_uom_con_uom_sno,
            created_by
        FROM RankedRows;

        DROP TABLE #parsed_input;

        -- ───────────────────────────────────────────
        -- 7. Bulk Insert with OUTPUT clause
        --    All prod_sno values captured safely — no SCOPE_IDENTITY() race
        -- ───────────────────────────────────────────
        CREATE TABLE #inserted_results (
            prod_sno  INT,
            prod_code VARCHAR(50)
        );

        BEGIN TRANSACTION;

            INSERT INTO [dbo].[product_master] (
                company_sno,
                division_sno,
                branch_sno,
                dept_sno,
                cat_sno,
                subcat_sno,
                prod_name,
                prod_description,
                prod_notes,
                prod_code,
                uom_sno,
                tax_sno,
                prod_hsn_code,
                prod_uom_con_factor,
                prod_uom_con_uom_sno,
                prod_active,
                prod_created_date,
                prod_created_by
            )
            OUTPUT
                INSERTED.prod_sno,
                INSERTED.prod_code
            INTO #inserted_results (prod_sno, prod_code)
            SELECT
                company_sno,
                division_sno,
                branch_sno,
                dept_sno,
                cat_sno,
                subcat_sno,
                prod_name,
                prod_description,
                prod_notes,
                prod_code,
                uom_sno,
                tax_sno,
                hsn_code             AS prod_hsn_code,
                prod_uom_con_factor,
                prod_uom_con_uom_sno,
                'Y'                  AS prod_active,
                GETDATE()            AS prod_created_date,
                created_by           AS prod_created_by
            FROM #products_with_code
            ORDER BY row_index;

        COMMIT TRANSACTION;

        -- ───────────────────────────────────────────
        -- 8. Return Results — joined via prod_code
        -- ───────────────────────────────────────────
        SELECT
            'Success'                       AS Status,
            'Product inserted successfully' AS Message,
            ir.prod_sno,
            ir.prod_code,
            pwc.prod_name,
            pwc.cat_sno,
            pwc.row_index                   AS InputRowIndex
        FROM #inserted_results ir
        JOIN #products_with_code pwc ON pwc.prod_code = ir.prod_code
        ORDER BY pwc.row_index;

        DROP TABLE #products_with_code;
        DROP TABLE #inserted_results;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        IF OBJECT_ID('tempdb..#parsed_input')       IS NOT NULL DROP TABLE #parsed_input;
        IF OBJECT_ID('tempdb..#validation_errors')  IS NOT NULL DROP TABLE #validation_errors;
        IF OBJECT_ID('tempdb..#products_with_code') IS NOT NULL DROP TABLE #products_with_code;
        IF OBJECT_ID('tempdb..#inserted_results')   IS NOT NULL DROP TABLE #inserted_results;

        SELECT
            'Failed'        AS Status,
            ERROR_MESSAGE() AS ErrorMessage,
            ERROR_NUMBER()  AS ErrorNumber,
            ERROR_LINE()    AS ErrorLine;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_GetProductRecords]
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- NOTE: must NOT use a bare `SELECT *` here — uom_master is joined
        -- twice (um for the purchase UOM, cuom for the conversion unit), and
        -- node-mssql silently collapses same-named duplicate columns
        -- (uom_name, uom_code, uom_class, ...) into arrays rather than erroring,
        -- which would corrupt every existing consumer expecting a plain string.
        -- pm.*/cm.*/scm.*/um.* reproduces exactly what the old bare `SELECT *`
        -- returned (same 4 tables, no cuom.* mixed in); only the two aliased
        -- cuom columns are new.
        SELECT pm.*, cm.*, scm.*, um.*,
               cuom.uom_name AS con_uom_name,
               cuom.uom_code AS con_uom_code
        FROM product_master pm
        INNER JOIN category_master cm ON pm.cat_sno = cm.cat_sno
        INNER JOIN subcategory_master scm ON scm.subcat_sno = pm.subcat_sno
        INNER JOIN uom_master um ON um.uom_sno = pm.uom_sno
        LEFT JOIN uom_master cuom ON cuom.uom_sno = pm.prod_uom_con_uom_sno
        WHERE prod_active = 'Y'
        ORDER BY prod_sno;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- Supplier Status / KYC Approval: "view + download everything entered".
-- Database: Non_Trade (MSSQL)
--
-- One read-only SP returning every address / bank account / contact / document
-- and the verification results for a supplier, for the detail dialogs and the
-- Excel / PDF downloads. Additive only - no existing object is touched.
--
--   @source     'KYC' (kyc_basic_info)
--   @record_id  kyc_basic_info_sno
--
-- Result sets: RS1 basic, RS2 addresses, RS3 banks, RS4 contacts,
--              RS5 documents, RS6 verification results.
-- Deactivated rows (is_active = 'N') are left out.
-- Re-runnable (CREATE OR ALTER).
-- ============================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSupplierFullDetails
    @source    VARCHAR(12),
    @record_id INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT 'KYC' AS source, k.kyc_basic_info_sno AS record_id,
           COALESCE(NULLIF(LTRIM(RTRIM(k.company_name)), ''), k.legal_name, k.trade_name) AS company_name,
           k.legal_name, k.trade_name, k.supp_code, k.status,
           CASE WHEN k.vendor_category = 'SERVICE' THEN 'Service Vendor' ELSE 'Supplier' END AS category,
           k.contact_person, k.email, k.mobile_number,
           COALESCE(bt.business_types_name, NULLIF(LTRIM(RTRIM(k.business_type)), '')) AS business_type_name,
           k.is_gst_avail, k.gst_no, k.gst_status, k.gst_blk_status, k.date_of_reg,
           k.is_msme_avail, k.msme_no, k.pan_no, k.created_by, k.created_date,
           k.pay_via_portal, k.payment_portal_name, k.payment_portal_url, k.payment_instructions
    FROM dbo.kyc_basic_info k
    LEFT JOIN dbo.business_types bt ON bt.business_types_id = TRY_CONVERT(INT, k.business_type)
    WHERE k.kyc_basic_info_sno = @record_id;

    SELECT a.address_type, a.door_no, a.street, a.area, a.city, a.taluk, a.state, a.state_code,
           a.pincode, a.location_link, a.is_primary
    FROM dbo.kyc_address_info a
    WHERE a.kyc_basic_info_sno = @record_id AND ISNULL(a.is_active, 'Y') <> 'N'
    ORDER BY CASE WHEN a.address_type = 'PRIMARY' OR a.is_primary = 'Y' THEN 0 ELSE 1 END, a.kyc_address_sno;

    SELECT b.ac_holder_name, b.ac_number, b.ac_type,
           COALESCE(bat.account_type_name, NULLIF(LTRIM(RTRIM(b.ac_type)), '')) AS ac_type_name,
           b.ifsc, b.bank_name, b.bank_branch_name, b.bank_address, b.is_primary
    FROM dbo.kyc_bank_info b
    LEFT JOIN dbo.bank_account_type_master bat ON bat.bank_account_type_sno = TRY_CONVERT(INT, b.ac_type)
    WHERE b.kyc_basic_info_sno = @record_id AND ISNULL(b.is_active, 'Y') <> 'N'
    ORDER BY CASE WHEN b.is_primary = 'Y' THEN 0 ELSE 1 END, b.kyc_address_sno;

    SELECT c.contact_type, c.contact_name, c.contact_position, c.contact_mobile, c.contact_email
    FROM dbo.kyc_contact_info c
    WHERE c.kyc_basic_info_sno = @record_id AND ISNULL(c.is_active, 'Y') <> 'N'
    ORDER BY CASE WHEN c.contact_type = 'PRIMARY' THEN 0 ELSE 1 END, c.kyc_contact_sno;

    SELECT d.document_type, d.document_name, d.document_path, d.uploaded_date
    FROM dbo.kyc_document_info d
    WHERE d.kyc_basic_info_sno = @record_id AND ISNULL(d.is_active, 'Y') <> 'N'
    ORDER BY d.kyc_document_sno;

    SELECT r.verify_type, r.identifier, r.is_valid, r.pan_status, r.gst_status, r.gst_taxpayer_type,
           r.gst_last_update_date, r.nature_of_business_activities, r.msme_type, r.major_activity,
           r.udyam_registered_date, r.created_at
    FROM dbo.kyc_verification_response r
    WHERE r.kyc_basic_info_sno = @record_id
    ORDER BY r.id;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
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
    WHERE p.is_active = 'Y'
      AND p.vendor_sno = @kyc_basic_info_sno
    ORDER BY p.po_basic_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_AcceptPO
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @kyc_basic_info_sno INT = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');
    DECLARE @po_basic_sno       INT = JSON_VALUE(@jsonInput, '$.po_basic_sno');

    IF NOT EXISTS (
        SELECT 1 FROM dbo.po_request_info
        WHERE po_basic_sno = @po_basic_sno AND vendor_sno = @kyc_basic_info_sno AND is_active = 'Y'
    )
    BEGIN
        RAISERROR('PO not found for this supplier.', 16, 1);
        RETURN;
    END

    UPDATE dbo.po_request_info
    SET supplier_ack_status = 'Accepted',
        supplier_ack_date = GETDATE()
    WHERE po_basic_sno = @po_basic_sno;

    INSERT INTO dbo.po_history_data (po_basic_sno, action_type, status_by, comment, is_active)
    VALUES (@po_basic_sno, 'SUPPLIER_ACK', CAST(@kyc_basic_info_sno AS VARCHAR(50)), 'PO accepted by supplier', 'Y');

    SELECT po_basic_sno, supplier_ack_status,
           CONVERT(VARCHAR(30), supplier_ack_date, 120) AS supplier_ack_date
    FROM dbo.po_request_info
    WHERE po_basic_sno = @po_basic_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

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
                i.prod_name,
                i.specification,
                i.qty            AS ordered_qty,
                i.unit_name      AS unit_name,
                i.agreed_unit_price AS unit_price,
                i.net_cost       AS total_amount
            FROM dbo.po_item_details i
            WHERE i.po_basic_sno = p.po_basic_sno
              AND i.is_active IN ('Y','1')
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
      AND p.po_basic_sno = @po_basic_sno
      AND p.vendor_sno = @kyc_basic_info_sno;
END;

GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 5. The engine ───────────────────────────────────────────────────────────
-- @jsonInput: {"pr_no":"PR2627..","action":"approve|reject|forward|send_back|edit|resubmit",
--              "approved_by":"<session ecno>","comments":"..",
--              "target_seq":2,            -- forward (later stage) / send_back (earlier stage that acted)
--              "target":"REQUESTER",      -- send_back to the person who raised it
--              "edits":{"purpose":"..","required_date":"2026-10-01","priority_sno":1,
--                       "items":[{"pr_item_sno":12,"qty":5,"est_cost":100}]}}
-- Real errors are THROWN (the old procedure returned an 'ERROR' row that the screen
-- read as success).
CREATE OR ALTER PROCEDURE dbo.sp_nt_PrApprovalAct
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    -- No XACT_ABORT: a validation THROW must leave the caller's transaction (if any)
    -- rollback-able to our savepoint instead of dooming it.

    IF ISJSON(@jsonInput) = 0
        THROW 52001, N'Invalid JSON payload.', 1;

    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @pr_in       VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.pr_no'))), ''),
            @action      VARCHAR(20)    = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action')))),
            @by          VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.approved_by'))), ''),
            @comments    NVARCHAR(1000) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.comments'))), ''),
            @target_seq  INT            = TRY_CAST(JSON_VALUE(@jsonInput, '$.target_seq') AS INT),
            @target      VARCHAR(30)    = UPPER(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.target'))), '')),
            @edits       NVARCHAR(MAX)  = JSON_QUERY(@jsonInput, '$.edits');

    IF @pr_in IS NULL THROW 52002, N'pr_no is required.', 1;
    IF @by IS NULL    THROW 52003, N'Approver EC number is required.', 1;
    IF @action IS NULL OR @action NOT IN ('approve','reject','forward','send_back','edit','resubmit')
        THROW 52004, N'Invalid action. Use approve | reject | forward | send_back | edit | resubmit.', 1;
    IF @action IN ('reject','send_back','edit') AND @comments IS NULL
        THROW 52008, N'A comment is required for this action.', 1;

    -- The approval screen lists a split PR as "PRxxxx/2"; the row itself is the base number.
    DECLARE @pr_no VARCHAR(30) = LEFT(@pr_in, CASE WHEN CHARINDEX('/', @pr_in) > 0 THEN CHARINDEX('/', @pr_in) - 1 ELSE LEN(@pr_in) END);

    DECLARE @pr_sno INT, @pr_status CHAR(1), @created_by VARCHAR(20), @mode VARCHAR(30), @wf INT, @cur_appr VARCHAR(20);
    DECLARE @inst INT, @stages NVARCHAR(MAX), @cycle INT, @cur INT, @ret INT, @await BIT, @since DATETIME, @istatus CHAR(1);
    DECLARE @stage NVARCHAR(MAX), @stage_name NVARCHAR(100), @primary VARCHAR(30), @esc_h INT, @role VARCHAR(10);
    DECLARE @ctx NVARCHAR(MAX);
    DECLARE @next INT, @next_appr VARCHAR(30), @result VARCHAR(20), @msg NVARCHAR(2048), @now DATETIME = GETDATE();
    DECLARE @before NVARCHAR(MAX), @after NVARCHAR(MAX), @hist_floor INT;

    BEGIN TRY
        IF @own_tran = 1
        BEGIN
            BEGIN TRAN;
        END
        ELSE
        BEGIN
            SAVE TRAN pr_approval_act;
        END

        SELECT @pr_sno = pr_basic_sno, @pr_status = status, @created_by = created_by,
               @mode = request_mode, @wf = workflow_types_id, @cur_appr = current_approver_id
        FROM dbo.pr_basic_info WITH (UPDLOCK)
        WHERE pr_no = @pr_no AND is_active = 'Y';

        IF @pr_sno IS NULL THROW 52005, N'Purchase Request not found or inactive.', 1;
        IF @pr_status <> 'P' THROW 52009, N'This Purchase Request is no longer pending approval.', 1;

        -- ── the approval instance (created by the trigger; rebuilt here for PRs raised before it existed)
        SELECT @inst = instance_id, @stages = stages_json, @cycle = cycle_no, @cur = current_seq, @ret = return_to_seq,
               @await = awaiting_requester, @since = current_since, @istatus = status
        FROM dbo.approval_instance WITH (UPDLOCK, HOLDLOCK)
        WHERE entity_type = 'PurchaseRequisition' AND entity_ref_id = @pr_sno;

        IF @inst IS NULL
        BEGIN
            -- Prefer the active chain; a workflow retired after this PR was raised still keeps its configured chain
            -- for the PR already in flight. Never invent a one-stage chain: that silently skipped later approvers.
            SELECT TOP 1 @stages = stage_order_json FROM dbo.workflow_stage
            WHERE workflow_types_id = @wf AND ISJSON(stage_order_json) = 1
            ORDER BY CASE WHEN is_active = 'Y' THEN 0 ELSE 1 END, stage_id;
            IF @stages IS NULL
                THROW 52006, N'No approval stages are configured for this requisition. Ask an administrator to check its workflow.', 1;

            SELECT TOP 1 @cur = CAST(s.[key] AS INT) FROM OPENJSON(@stages) s
            WHERE JSON_VALUE(s.value, '$.approver_ecno') = @cur_appr ORDER BY CAST(s.[key] AS INT);
            IF @cur IS NULL THROW 52007, N'Could not work out the current approval stage for this requisition.', 1;

            INSERT INTO dbo.approval_instance (entity_type, entity_ref_id, workflow_types_id, stages_json, cycle_no, current_seq, status, current_since)
            VALUES ('PurchaseRequisition', @pr_sno, @wf, @stages, 1, @cur, 'P', @now);
            SELECT @inst = SCOPE_IDENTITY(), @cycle = 1, @ret = NULL, @await = 0, @since = @now, @istatus = 'P';
        END

        IF @istatus <> 'P' THROW 52009, N'This Purchase Request is no longer pending approval.', 1;

        SET @stage = (SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@cur AS NVARCHAR(10)));
        SELECT @stage_name = JSON_VALUE(@stage, '$.stage'),
               @primary    = JSON_VALUE(@stage, '$.approver_ecno'),
               @esc_h      = ISNULL(TRY_CAST(JSON_VALUE(@stage, '$.escalation_hours') AS INT), 24);

        -- Self-heal: the PR was re-assigned outside the engine (manual SQL, an older screen).
        IF @await = 0 AND ISNULL(@primary, '') <> ISNULL(@cur_appr, '')
        BEGIN
            DECLARE @healed INT;
            SELECT TOP 1 @healed = CAST(s.[key] AS INT) FROM OPENJSON(@stages) s
            WHERE JSON_VALUE(s.value, '$.approver_ecno') = @cur_appr ORDER BY CAST(s.[key] AS INT);
            IF @healed IS NULL THROW 52007, N'The approval chain and the current approver are out of step; ask an administrator to check the workflow.', 1;
            SET @cur = @healed;
            SET @stage = (SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@cur AS NVARCHAR(10)));
            SELECT @stage_name = JSON_VALUE(@stage, '$.stage'), @primary = JSON_VALUE(@stage, '$.approver_ecno'),
                   @esc_h = ISNULL(TRY_CAST(JSON_VALUE(@stage, '$.escalation_hours') AS INT), 24);
            UPDATE dbo.approval_instance SET current_seq = @cur, current_since = @now, updated_at = @now WHERE instance_id = @inst;
            SET @since = @now;
        END

        -- ── who may act now
        IF @await = 1
        BEGIN
            IF @by <> @created_by
                THROW 52020, N'This requisition was sent back to the requester and is waiting for their correction.', 1;
            IF @action NOT IN ('edit','resubmit')
                THROW 52021, N'The requester can only edit or resubmit a requisition that was sent back.', 1;
            SET @role = 'REQUESTER';
        END
        ELSE
        BEGIN
            IF @action = 'resubmit'
                THROW 52022, N'Resubmit applies only to a requisition that was sent back to the requester.', 1;

            IF @by = @primary
                SET @role = 'PRIMARY';
            ELSE IF EXISTS (SELECT 1 FROM OPENJSON(@stage, '$.alternates') a WHERE a.value COLLATE DATABASE_DEFAULT = @by)
            BEGIN
                IF DATEDIFF(MINUTE, @since, @now) >= @esc_h * 60
                    SET @role = 'ALTERNATE';
                ELSE
                BEGIN
                    SET @msg = CONCAT(N'You are the alternate approver for this stage. You can act once it has been pending for ',
                                      @esc_h, N' hours (from ', CONVERT(VARCHAR(16), DATEADD(HOUR, @esc_h, @since), 120), N').');
                    THROW 52023, @msg, 1;
                END
            END
            ELSE
            BEGIN
                SET @msg = CONCAT(N'User ', @by, N' is not the current approver (expected ', ISNULL(@primary, N'-'), N').');
                THROW 52024, @msg, 1;
            END
        END

        SELECT @ctx = context_json FROM dbo.fn_pr_approval_context(@pr_sno);

        -- ════════ APPROVE ════════
        IF @action = 'approve'
        BEGIN
            SET @next = CASE WHEN @ret IS NOT NULL THEN @ret
                             ELSE dbo.fn_approval_next_seq(@stages, @cur, @ctx) END;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'APPROVE', @cur, @next, @stage_name, @by, @role, @comments);

            IF @ret IS NULL
                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
                SELECT @inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SKIP', CAST(s.[key] AS INT), JSON_VALUE(s.value, '$.stage'), @by, 'SYSTEM',
                       N'Not required - approval condition not met'
                FROM OPENJSON(@stages) s
                WHERE CAST(s.[key] AS INT) > @cur AND (@next IS NULL OR CAST(s.[key] AS INT) < @next);

            INSERT INTO dbo.pr_history_data (pr_basic_sno, pr_edit_data, workflow_types_id, approver_ecno, status, status_by, status_date, commends, is_active, pr_no)
            VALUES (@pr_sno, NULL, NULL, @primary, 'A', @by, @now, LEFT(@comments, 250), 'Y', @pr_no);

            IF @next IS NULL
            BEGIN
                UPDATE dbo.approval_instance SET status = 'A', current_seq = NULL, return_to_seq = NULL, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = NULL, status = 'A' WHERE pr_basic_sno = @pr_sno;
                SET @next_appr = NULL;
            END
            ELSE
            BEGIN
                SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@next AS NVARCHAR(10)));
                IF @next_appr IS NULL THROW 52011, N'The next approval stage has no approver configured.', 1;
                UPDATE dbo.approval_instance SET current_seq = @next, return_to_seq = NULL, current_since = @now, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
            END
            SET @result = 'SUCCESS';
        END

        -- ════════ REJECT ════════
        ELSE IF @action = 'reject'
        BEGIN
            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'REJECT', @cur, @stage_name, @by, @role, @comments);

            INSERT INTO dbo.pr_history_data (pr_basic_sno, pr_edit_data, workflow_types_id, approver_ecno, status, status_by, status_date, commends, is_active, pr_no)
            VALUES (@pr_sno, NULL, NULL, @primary, 'R', @by, @now, LEFT(@comments, 250), 'Y', @pr_no);

            UPDATE dbo.approval_instance SET status = 'R', current_seq = NULL, return_to_seq = NULL, updated_at = @now WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET status = 'R', current_approver_id = NULL WHERE pr_basic_sno = @pr_sno;
            SET @result = 'REJECTED';
        END

        -- ════════ FORWARD (jump to a later stage, even one the rules did not require) ════════
        ELSE IF @action = 'forward'
        BEGIN
            IF ISNULL(JSON_VALUE(@stage, '$.can_forward'), 'N') <> 'Y'
                THROW 52030, N'This stage is not allowed to forward.', 1;
            IF @target_seq IS NULL OR @target_seq <= @cur
                THROW 52031, N'Choose a later stage to forward to.', 1;

            SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@target_seq AS NVARCHAR(10)));
            IF @next_appr IS NULL THROW 52032, N'That stage does not exist or has no approver.', 1;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'FORWARD', @cur, @target_seq, @stage_name, @by, @role, @next_appr, @comments);

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
            SELECT @inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SKIP', CAST(s.[key] AS INT), JSON_VALUE(s.value, '$.stage'), @by, 'SYSTEM',
                   N'Bypassed - forwarded past this stage'
            FROM OPENJSON(@stages) s
            WHERE CAST(s.[key] AS INT) > @cur AND CAST(s.[key] AS INT) < @target_seq;

            UPDATE dbo.approval_instance SET current_seq = @target_seq, return_to_seq = NULL, current_since = @now, updated_at = @now WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
            SET @next = @target_seq;
            SET @result = 'FORWARDED';
        END

        -- ════════ SEND BACK (requester, or a stage that already acted in this cycle) ════════
        ELSE IF @action = 'send_back'
        BEGIN
            IF ISNULL(JSON_VALUE(@stage, '$.can_backward'), 'N') <> 'Y'
                THROW 52040, N'This stage is not allowed to send back.', 1;

            IF @target = 'REQUESTER'
            BEGIN
                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
                VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SEND_BACK', @cur, NULL, @stage_name, @by, @role, @created_by, @comments);

                UPDATE dbo.approval_instance SET awaiting_requester = 1, return_to_seq = @cur, current_since = @now, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = @created_by WHERE pr_basic_sno = @pr_sno;
                SET @next_appr = @created_by;
            END
            ELSE
            BEGIN
                IF @target_seq IS NULL OR @target_seq >= @cur
                    THROW 52041, N'Choose the requester or an earlier approver to send this back to.', 1;
                IF NOT EXISTS (SELECT 1 FROM dbo.approval_action_log
                               WHERE instance_id = @inst AND cycle_no = @cycle AND from_seq = @target_seq AND action IN ('APPROVE','FORWARD'))
                    THROW 52042, N'You can send back only to the requester or to an approver who has already acted on this requisition.', 1;

                SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@target_seq AS NVARCHAR(10)));

                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
                VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SEND_BACK', @cur, @target_seq, @stage_name, @by, @role, @next_appr, @comments);

                UPDATE dbo.approval_instance SET current_seq = @target_seq, return_to_seq = @cur, current_since = @now, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
                SET @next = @target_seq;
            END
            SET @result = 'SENT_BACK';
        END

        -- ════════ RESUBMIT (requester, no changes) ════════
        ELSE IF @action = 'resubmit'
        BEGIN
            SET @next = ISNULL(@ret, @cur);
            SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@next AS NVARCHAR(10)));

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'RESUBMIT', NULL, @next, @stage_name, @by, @role, @next_appr, @comments);

            UPDATE dbo.approval_instance SET awaiting_requester = 0, current_seq = @next, return_to_seq = NULL, current_since = @now, updated_at = @now WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
            SET @result = 'RESUBMITTED';
        END

        -- ════════ EDIT VALUES (always restarts the approval) ════════
        ELSE IF @action = 'edit'
        BEGIN
            IF @role <> 'REQUESTER' AND ISNULL(JSON_VALUE(@stage, '$.can_edit_data'), 'N') <> 'Y'
                THROW 52050, N'This stage is not allowed to edit values.', 1;
            IF @mode = 'VENDOR_DRIVEN'
                THROW 52051, N'Editing values is not supported for vendor-driven requisitions yet.', 1;
            IF @edits IS NULL OR ISJSON(@edits) = 0
                THROW 52052, N'No edits were supplied.', 1;

            DECLARE @new_purpose VARCHAR(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@edits, '$.purpose'))), ''),
                    @new_req     DATE         = TRY_CAST(JSON_VALUE(@edits, '$.required_date') AS DATE),
                    @new_prio    INT          = TRY_CAST(JSON_VALUE(@edits, '$.priority_sno') AS INT);

            CREATE TABLE #edit_items (pr_item_sno INT PRIMARY KEY, qty DECIMAL(10,3) NULL, est_cost DECIMAL(10,3) NULL);
            INSERT INTO #edit_items (pr_item_sno, qty, est_cost)
            SELECT e.pr_item_sno, e.qty, e.est_cost
            FROM OPENJSON(@edits, '$.items') WITH (pr_item_sno INT '$.pr_item_sno', qty DECIMAL(10,3) '$.qty', est_cost DECIMAL(10,3) '$.est_cost') e
            WHERE e.pr_item_sno IS NOT NULL;

            IF EXISTS (SELECT 1 FROM #edit_items e
                       WHERE NOT EXISTS (SELECT 1 FROM dbo.pr_item_details i
                                         WHERE i.pr_item_sno = e.pr_item_sno AND i.pr_basic_sno = @pr_sno AND i.is_active = 'Y'))
                THROW 52053, N'One of the edited lines does not belong to this requisition.', 1;
            IF EXISTS (SELECT 1 FROM #edit_items WHERE qty <= 0 OR est_cost < 0)
                THROW 52054, N'Quantity must be greater than zero and cost cannot be negative.', 1;
            IF EXISTS (SELECT 1 FROM #edit_items e JOIN dbo.pr_item_details i ON i.pr_item_sno = e.pr_item_sno
                       WHERE ISNULL(e.qty, i.qty) * ISNULL(e.est_cost, i.est_cost) > 9999999)
                THROW 52055, N'A line total exceeds the allowed limit.', 1;
            IF @new_prio IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.priority_master WHERE priority_sno = @new_prio)
                THROW 52056, N'Unknown priority.', 1;

            SET @before = (SELECT
                              (SELECT purpose, required_date, priority_sno FROM dbo.pr_basic_info WHERE pr_basic_sno = @pr_sno FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS header,
                              (SELECT i.pr_item_sno, i.qty, i.est_cost, i.total_cost FROM dbo.pr_item_details i
                               WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y' FOR JSON PATH) AS items,
                              (SELECT amount FROM dbo.fn_pr_approval_context(@pr_sno)) AS amount
                           FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);

            UPDATE dbo.pr_basic_info
            SET purpose = ISNULL(@new_purpose, purpose), required_date = ISNULL(@new_req, required_date),
                priority_sno = ISNULL(@new_prio, priority_sno), modified_by = @by, modified_date = CAST(@now AS DATE)
            WHERE pr_basic_sno = @pr_sno;

            UPDATE i
            SET qty = ISNULL(e.qty, i.qty), est_cost = ISNULL(e.est_cost, i.est_cost),
                total_cost = ROUND(ISNULL(e.qty, i.qty) * ISNULL(e.est_cost, i.est_cost), 3),
                modified_by = @by, modified_date = CAST(@now AS DATE)
            FROM dbo.pr_item_details i JOIN #edit_items e ON e.pr_item_sno = i.pr_item_sno
            WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y';

            SET @after = (SELECT
                              (SELECT purpose, required_date, priority_sno FROM dbo.pr_basic_info WHERE pr_basic_sno = @pr_sno FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS header,
                              (SELECT i.pr_item_sno, i.qty, i.est_cost, i.total_cost FROM dbo.pr_item_details i
                               WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y' FOR JSON PATH) AS items,
                              (SELECT amount FROM dbo.fn_pr_approval_context(@pr_sno)) AS amount
                           FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            DROP TABLE #edit_items;

            IF @before = @after
                THROW 52057, N'Nothing was changed, so the approval was not restarted.', 1;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments, before_json, after_json)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'EDIT', @cur, @stage_name, @by, @role, @comments, @before, @after);

            -- restart: fresh cycle from stage 1 on the current workflow definition
            DECLARE @fresh NVARCHAR(MAX) = (SELECT TOP 1 stage_order_json FROM dbo.workflow_stage
                                            WHERE workflow_types_id = @wf AND is_active = 'Y' AND ISJSON(stage_order_json) = 1 ORDER BY stage_id);
            IF @fresh IS NOT NULL SET @stages = @fresh;
            SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = '0');
            IF @next_appr IS NULL THROW 52011, N'The first approval stage has no approver configured.', 1;
            SET @hist_floor = ISNULL((SELECT MAX(pr_history_sno) FROM dbo.pr_history_data WHERE pr_basic_sno = @pr_sno), 0);

            UPDATE dbo.approval_instance
            SET stages_json = @stages, cycle_no = @cycle + 1, current_seq = 0, return_to_seq = NULL, awaiting_requester = 0,
                status = 'P', current_since = @now, history_floor = @hist_floor, updated_at = @now
            WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle + 1, 'RESTART', 0, JSON_VALUE((SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = '0'), '$.stage'),
                    @by, 'SYSTEM', @next_appr, N'Approval restarted from the first stage after values were edited');
            SET @next = 0;
            SET @result = 'EDITED';
        END

        IF @own_tran = 1 COMMIT TRAN;

        SELECT @result                                AS result,
               @pr_no                                 AS pr_no,
               @by                                    AS approved_by,
               @now                                   AS approved_on,
               1                                      AS stages_processed,
               CASE WHEN @result = 'REJECTED' THEN NULL
                    ELSE ISNULL(@next_appr, 'FINAL_STAGE') END AS next_approver,
               CAST(NULL AS VARCHAR(200))             AS next_condition,
               CAST(NULL AS CHAR(1))                  AS next_can_forward,
               @pr_sno                                AS pr_basic_sno,
               @mode                                  AS request_mode,
               @next                                  AS next_seq,
               @role                                  AS acted_as;
    END TRY
    BEGIN CATCH
        IF OBJECT_ID('tempdb..#edit_items') IS NOT NULL DROP TABLE #edit_items;
        IF @own_tran = 1
        BEGIN
            IF XACT_STATE() <> 0 ROLLBACK TRAN;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRAN pr_approval_act;      -- undo only our own writes; the caller decides the rest
        END;
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_ApproveSupplierQuotation]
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

           @action VARCHAR(30)    = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action'))));   
                 DECLARE @transfer_to VARCHAR(30) =
    CASE @action
        WHEN 'forward'  THEN COALESCE(
                               NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.forward_to'))), ''),
                               NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.transfer_to_ecno'))), ''))
        WHEN 'backward' THEN COALESCE(
                               NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.backward_to'))), ''),
                               NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.transfer_to_ecno'))), ''))
    END;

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
            @com_sno           = pr.com_sno,
            @div_sno           = pr.div_sno,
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
                pr.com_sno,
                pr.div_sno,
                sq.pr_basic_sno,
                GETDATE(),
                COALESCE(dbo.fn_nt_DefaultTermsText(pr.com_sno, pr.div_sno, sq.brn_sno, sq.dept_sno), sq.payment_terms),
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
    po_basic_sno, pr_item_sno, prod_sno, specification,
    qty, unit, agreed_unit_price, discount_pct, tax_pct,
    total_cost, net_cost, remarks, po_section,
    created_by, created_date, is_active, split_pr_no
)
SELECT
    @po_basic_sno,
    sid.pr_item_sno,
    sid.prod_sno,
    sid.specification,
    sid.qty,
    sid.unit,
    sid.unit_price,
    sid.discount_pct,
    sid.tax_pct,
    sid.total_amount,              -- total_cost
    calc.net_cost,                 -- net_cost
    sid.remarks,
    'MATERIAL',
    @approved_by,
    GETDATE(),
    1,
    @pr_no
FROM supplier_quotation_items sid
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
                pm.prod_name,
                pm.prod_code,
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
SET QUOTED_IDENTIFIER OFF;
SET ANSI_NULLS ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateWorkflowMaster
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.workflow_id') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.approval_workflow_master WHERE workflow_id = @id)
    BEGIN
        RAISERROR('Workflow not found.', 16, 1);
        RETURN;
    END

    UPDATE dbo.approval_workflow_master
    SET workflow_name = ISNULL(JSON_VALUE(@jsonInput, '$.workflow_name'), workflow_name),
        workflow_code = ISNULL(JSON_VALUE(@jsonInput, '$.workflow_code'), workflow_code),
        entity_type   = ISNULL(JSON_VALUE(@jsonInput, '$.entity_type'), entity_type),
        [description] = ISNULL(JSON_VALUE(@jsonInput, '$.description'), [description]),
        modified_by   = JSON_VALUE(@jsonInput, '$.modified_by'),
        modified_at   = GETDATE()
    WHERE workflow_id = @id;

    SELECT * FROM dbo.approval_workflow_master WHERE workflow_id = @id;
END

GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- 114: PO approval queue showed every quotation's items under EACH quotation (qty doubled with 2 quotations).
-- The per-quotation item subquery had `sid.sq_basic_sno = sq.sq_basic_sno` commented out and filtered on an
-- unqualified pr_no (which resolved to the outer quotation row's pr_no), so it matched all quotations of the PR.
-- Restored the per-quotation filter. Original in sql/backups/quotation_charges_2026-10-01.
-- ── sp_nt_GetQuotationsForApproval — PO approval queue, now hierarchy-scoped ──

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
                pm.prod_name,
                pm.prod_code,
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
            INNER JOIN product_master pm   ON pm.prod_sno  = pid.prod_sno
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
                        pm2.prod_name,
                        pm2.prod_code,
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
                        pid2.est_cost   AS pr_est_cost,
                        pid2.total_cost AS pr_total_cost,
                        pid2.qty        AS pr_qty
                    FROM supplier_quotation_items sid
                    INNER JOIN product_master pm2  ON pm2.prod_sno  = sid.prod_sno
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
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 2. sp_nt_GetSupplierStatusTimeline ──────────────────────────────────────
-- @source    'KYC'
-- @record_id kyc_basic_info_sno
-- Result sets: RS1 header (0 or 1 row), RS2 approval chain, RS3 what happened.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSupplierStatusTimeline
    @source    VARCHAR(12),
    @record_id INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @workflow_types_id INT, @status CHAR(1), @approver VARCHAR(50);
    SELECT @workflow_types_id = k.workflow_types_id,
               @status = k.status, @approver = k.approver_ecno
        FROM dbo.kyc_basic_info k
        WHERE k.kyc_basic_info_sno = @record_id;

    -- Every person code we will show, resolved once.
    CREATE TABLE #codes (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY);
    INSERT INTO #codes (code)
    SELECT DISTINCT LTRIM(RTRIM(c)) FROM (
        SELECT JSON_VALUE(st.value, '$.approver_ecno') AS c
            FROM dbo.workflow_stage ws CROSS APPLY OPENJSON(ws.stage_order_json) AS st
            WHERE ws.workflow_types_id = @workflow_types_id AND ws.is_active = 'Y'
        UNION SELECT @approver
        UNION SELECT created_by FROM dbo.kyc_basic_info WHERE @source = 'KYC' AND kyc_basic_info_sno = @record_id
        UNION SELECT modified_by FROM dbo.kyc_basic_info WHERE @source = 'KYC' AND kyc_basic_info_sno = @record_id
        UNION SELECT status_by FROM dbo.kyc_history WHERE @source = 'KYC' AND kyc_basic_info_sno = @record_id
    ) x
    WHERE c IS NOT NULL AND LTRIM(RTRIM(c)) <> '';

    CREATE TABLE #people (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY, name NVARCHAR(200) COLLATE DATABASE_DEFAULT NULL);
    INSERT INTO #people (code, name)
    SELECT c.code, MAX(COALESCE(NULLIF(LTRIM(RTRIM(e.ename)), ''), ns.full_name))
    FROM #codes c
    LEFT JOIN dbo.vw_verified_employees e ON e.ecno = c.code
    LEFT JOIN dbo.nt_nonstaff_login ns   ON ns.login_id = c.code
    GROUP BY c.code;

    -- RS1: header (last_action_* = the last modification, used only when history has no row for the final decision)
        SELECT
            'KYC' AS source, k.kyc_basic_info_sno AS record_id,
            COALESCE(NULLIF(LTRIM(RTRIM(k.company_name)), ''), k.legal_name, k.trade_name) AS company_name,
            k.legal_name, k.trade_name, k.supp_code, k.status,
            CASE WHEN k.vendor_category = 'SERVICE' THEN 'Service Vendor' ELSE 'Supplier' END AS category,
            k.contact_person, k.email, k.mobile_number, k.gst_no, k.pan_no, k.msme_no,
            COALESCE(bt.business_types_name, NULLIF(LTRIM(RTRIM(k.business_type)), '')) AS business_type_name,
            k.created_by, pc.name AS created_by_name, k.created_date,
            CASE WHEN k.status = 'P' THEN k.approver_ecno END AS current_approver_id,
            CASE WHEN k.status = 'P' THEN pa.name END AS current_approver_name,
            k.modified_by AS last_action_by, pl.name AS last_action_by_name, k.modified_date AS last_action_date
        FROM dbo.kyc_basic_info k
        LEFT JOIN dbo.business_types bt ON bt.business_types_id = TRY_CONVERT(INT, k.business_type)
        LEFT JOIN #people pc ON pc.code = k.created_by
        LEFT JOIN #people pa ON pa.code = k.approver_ecno
        LEFT JOIN #people pl ON pl.code = k.modified_by
        WHERE k.kyc_basic_info_sno = @record_id;

    -- RS2: the approval chain, in order, with names
    SELECT
        CAST(st.[key] AS INT) + 1             AS stage_no,
        JSON_VALUE(st.value, '$.stage')        AS stage_name,
        JSON_VALUE(st.value, '$.approver_ecno') AS approver_ecno,
        p.name                                 AS approver_name
    FROM dbo.workflow_stage ws
    CROSS APPLY OPENJSON(ws.stage_order_json) AS st
    LEFT JOIN #people p ON p.code = JSON_VALUE(st.value, '$.approver_ecno')
    WHERE ws.workflow_types_id = @workflow_types_id AND ws.is_active = 'Y'
    ORDER BY stage_no;

    -- RS3: what actually happened, oldest first (regular KYC history carries no comments).
        SELECT
            CASE h.status WHEN 'A' THEN 'APPROVED' WHEN 'R' THEN 'REJECTED' ELSE h.status END AS event,
            h.status_by, p.name AS status_by_name, CAST(h.status_date AS DATETIME) AS event_date,
            CAST(NULL AS VARCHAR(500)) AS comment
        FROM dbo.kyc_history h
        LEFT JOIN #people p ON p.code = h.status_by
        WHERE h.kyc_basic_info_sno = @record_id AND @source = 'KYC'
        ORDER BY h.kyc_history_sno;

    DROP TABLE #people;
    DROP TABLE #codes;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER TRIGGER dbo.trg_workflow_stage_reassign_approvers
ON dbo.workflow_stage
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(stage_order_json) RETURN;

    BEGIN TRY
        CREATE TABLE #old (wf INT, pos INT, ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);
        CREATE TABLE #new (wf INT, pos INT, ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);

        INSERT INTO #old
        SELECT d.workflow_types_id, TRY_CAST(j.[key] AS INT), NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.approver_ecno'))), '')
        FROM deleted d CROSS APPLY OPENJSON(d.stage_order_json) j
        WHERE ISJSON(d.stage_order_json) = 1 AND d.is_active = 'Y';

        INSERT INTO #new
        SELECT i.workflow_types_id, TRY_CAST(j.[key] AS INT), NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.approver_ecno'))), '')
        FROM inserted i CROSS APPLY OPENJSON(i.stage_order_json) j
        WHERE ISJSON(i.stage_order_json) = 1 AND i.is_active = 'Y';

        -- approvers that left / joined (by workflow), numbered in stage order
        CREATE TABLE #removed (wf INT, n INT, ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);
        CREATE TABLE #added   (wf INT, n INT, ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);

        INSERT INTO #removed
        SELECT wf, ROW_NUMBER() OVER (PARTITION BY wf ORDER BY MIN(pos)), ecno
        FROM #old o WHERE ecno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM #new n WHERE n.wf = o.wf AND n.ecno = o.ecno)
        GROUP BY wf, ecno;

        INSERT INTO #added
        SELECT wf, ROW_NUMBER() OVER (PARTITION BY wf ORDER BY MIN(pos)), ecno
        FROM #new n WHERE ecno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM #old o WHERE o.wf = n.wf AND o.ecno = n.ecno)
        GROUP BY wf, ecno;

        CREATE TABLE #map (wf INT, old_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT, new_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);
        -- 1) same stage position: the person standing in stage N was swapped for a new person
        --    (still works when the same save also adds/removes other stages)
        INSERT INTO #map
        SELECT o.wf, o.ecno, n.ecno
        FROM #old o
        JOIN #new n ON n.wf = o.wf AND n.pos = o.pos
        WHERE o.ecno IS NOT NULL AND n.ecno IS NOT NULL AND o.ecno <> n.ecno
          AND EXISTS (SELECT 1 FROM #removed r WHERE r.wf = o.wf AND r.ecno = o.ecno)
          AND EXISTS (SELECT 1 FROM #added   a WHERE a.wf = n.wf AND a.ecno = n.ecno)
        GROUP BY o.wf, o.ecno, n.ecno;

        -- 2) stages were reordered: pair what is left in stage order, only when the counts match
        INSERT INTO #map
        SELECT r.wf, r.ecno, a.ecno
        FROM (SELECT wf, ecno, ROW_NUMBER() OVER (PARTITION BY wf ORDER BY n) k FROM #removed rr
              WHERE NOT EXISTS (SELECT 1 FROM #map m WHERE m.wf = rr.wf AND m.old_ecno = rr.ecno)) r
        JOIN (SELECT wf, ecno, ROW_NUMBER() OVER (PARTITION BY wf ORDER BY n) k FROM #added aa
              WHERE NOT EXISTS (SELECT 1 FROM #map m WHERE m.wf = aa.wf AND m.new_ecno = aa.ecno)) a ON a.wf = r.wf AND a.k = r.k
        WHERE (SELECT COUNT(*) FROM #removed x WHERE x.wf = r.wf AND NOT EXISTS (SELECT 1 FROM #map m WHERE m.wf = x.wf AND m.old_ecno = x.ecno))
            = (SELECT COUNT(*) FROM #added y WHERE y.wf = r.wf AND NOT EXISTS (SELECT 1 FROM #map m WHERE m.wf = y.wf AND m.new_ecno = y.ecno));

        IF NOT EXISTS (SELECT 1 FROM #map) RETURN;

        CREATE TABLE #moved (entity_type VARCHAR(40) COLLATE DATABASE_DEFAULT, entity_id INT, label NVARCHAR(200) COLLATE DATABASE_DEFAULT,
                             wf INT, old_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT, new_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);

        UPDATE t SET current_approver_id = m.new_ecno
        OUTPUT 'PurchaseRequisition', inserted.pr_basic_sno, N'PR ' + inserted.pr_no, m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.pr_basic_info t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.current_approver_id
        WHERE t.status = 'P';

        UPDATE t SET current_approver_id = m.new_ecno
        OUTPUT 'PurchaseOrder', inserted.po_basic_sno, N'PO ' + ISNULL(inserted.po_df_no, CAST(inserted.po_basic_sno AS VARCHAR(20))), m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.po_request_info t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.current_approver_id
        WHERE t.status = 'P';

        UPDATE t SET approver_ecno = m.new_ecno
        OUTPUT 'Quotation', inserted.sq_basic_sno, N'Quotation ' + ISNULL(inserted.quotation_ref_no, inserted.pr_no), m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.supplier_quotation_info t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.approver_ecno
        WHERE t.status = 'P';

        -- a quotation forwarded to / from the replaced approver keeps pointing at them otherwise
        UPDATE t SET transferred_to = m.new_ecno
        FROM dbo.supplier_quotation_info t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.transferred_to
        WHERE t.status = 'P' AND t.is_active = 1;
        UPDATE t SET transferred_from = m.new_ecno
        FROM dbo.supplier_quotation_info t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.transferred_from
        WHERE t.status = 'P' AND t.is_active = 1;

        UPDATE t SET approver_ecno = m.new_ecno
        OUTPUT 'KYC', inserted.kyc_basic_info_sno, N'KYC ' + ISNULL(inserted.company_name, ''), m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.kyc_basic_info t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.approver_ecno
        WHERE t.status = 'P';

        UPDATE t SET current_approver_id = m.new_ecno
        OUTPUT 'ServiceAgreement', inserted.agreement_sno, N'Service Agreement ' + inserted.agreement_no, m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.service_agreement t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.current_approver_id
        WHERE t.status = 'P';

        UPDATE c SET current_approver_id = m.new_ecno
        OUTPUT 'ServicePO', inserted.cycle_sno, N'Service PO ' + inserted.pr_no, m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.service_po_cycle c JOIN #map m ON m.wf = c.workflow_types_id AND m.old_ecno = c.current_approver_id
        WHERE c.status = 'PENDING_APPROVAL';

        UPDATE t SET current_approver_id = m.new_ecno
        OUTPUT 'BankPaymentVoucher', inserted.voucher_sno, N'Loan Voucher ' + ISNULL(inserted.voucher_no, ''), m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.bank_payment_voucher t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.current_approver_id
        WHERE t.status = 'PENDING';

        IF NOT EXISTS (SELECT 1 FROM #moved) RETURN;

        INSERT INTO dbo.approver_reassignment_log (entity_type, entity_id, label, workflow_types_id, old_ecno, new_ecno, recipient_ecno, recipient_role)
        SELECT entity_type, entity_id, label, wf, old_ecno, new_ecno, old_ecno, 'OLD' FROM #moved
        UNION ALL
        SELECT entity_type, entity_id, label, wf, old_ecno, new_ecno, new_ecno, 'NEW' FROM #moved;

        -- the new approver gets the specific "reassigned to you" message, not a second generic one
        INSERT INTO dbo.approval_notice_log (entity_type, entity_id, approver_ecno, status)
        SELECT mv.entity_type, mv.entity_id, mv.new_ecno, 'SENT'
        FROM #moved mv
        WHERE NOT EXISTS (SELECT 1 FROM dbo.approval_notice_log l
                          WHERE l.entity_type = mv.entity_type AND l.entity_id = mv.entity_id AND l.approver_ecno = mv.new_ecno);
    END TRY
    BEGIN CATCH
        -- never block saving a workflow because the follow-up reassignment failed; the stage edit itself stands
        DECLARE @msg NVARCHAR(500) = LEFT(ERROR_MESSAGE(), 500);
        IF XACT_STATE() = -1 THROW;
        PRINT N'trg_workflow_stage_reassign_approvers: ' + @msg;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF OBJECT_ID(N'dbo.FK_product_account_head') IS NOT NULL ALTER TABLE dbo.[product_master] DROP CONSTRAINT [FK_product_account_head];
GO
IF OBJECT_ID(N'dbo.FK_payment_info_batch') IS NOT NULL ALTER TABLE dbo.[payment_info] DROP CONSTRAINT [FK_payment_info_batch];
GO
IF OBJECT_ID(N'dbo.FK_subcategory_stock_type') IS NOT NULL ALTER TABLE dbo.[subcategory_master] DROP CONSTRAINT [FK_subcategory_stock_type];
GO
IF OBJECT_ID(N'dbo.FK_invoice_info_consolidation') IS NOT NULL ALTER TABLE dbo.[invoice_info] DROP CONSTRAINT [FK_invoice_info_consolidation];
GO
IF OBJECT_ID(N'dbo.FK_payment_info_group') IS NOT NULL ALTER TABLE dbo.[payment_info] DROP CONSTRAINT [FK_payment_info_group];
GO
IF OBJECT_ID(N'dbo.FK_subcategory_account_head') IS NOT NULL ALTER TABLE dbo.[subcategory_master] DROP CONSTRAINT [FK_subcategory_account_head];
GO
IF OBJECT_ID(N'dbo.FK_rfq_item_rfq') IS NOT NULL ALTER TABLE dbo.[rfq_item] DROP CONSTRAINT [FK_rfq_item_rfq];
GO
IF OBJECT_ID(N'dbo.FK_acct_head_parent') IS NOT NULL ALTER TABLE dbo.[acct_account_head] DROP CONSTRAINT [FK_acct_head_parent];
GO
IF OBJECT_ID(N'dbo.FK_payment_reverse_file_batch') IS NOT NULL ALTER TABLE dbo.[payment_reverse_file] DROP CONSTRAINT [FK_payment_reverse_file_batch];
GO
IF OBJECT_ID(N'dbo.FK_payment_bank_master_file_format') IS NOT NULL ALTER TABLE dbo.[payment_bank_master] DROP CONSTRAINT [FK_payment_bank_master_file_format];
GO
IF OBJECT_ID(N'dbo.FK_bank_file_format_column_format') IS NOT NULL ALTER TABLE dbo.[bank_file_format_column] DROP CONSTRAINT [FK_bank_file_format_column_format];
GO
IF OBJECT_ID(N'dbo.FK__gstr2b_ro__uploa__6517D6C8') IS NOT NULL ALTER TABLE dbo.[gstr2b_row] DROP CONSTRAINT [FK__gstr2b_ro__uploa__6517D6C8];
GO
IF OBJECT_ID(N'dbo.FK_payment_portal_txn_payment') IS NOT NULL ALTER TABLE dbo.[payment_portal_txn] DROP CONSTRAINT [FK_payment_portal_txn_payment];
GO
IF OBJECT_ID(N'dbo.FK__statutory__stat___5A660982') IS NOT NULL ALTER TABLE dbo.[statutory_batch_item] DROP CONSTRAINT [FK__statutory__stat___5A660982];
GO
IF OBJECT_ID(N'dbo.FK__statutory__batch__5971E549') IS NOT NULL ALTER TABLE dbo.[statutory_batch_item] DROP CONSTRAINT [FK__statutory__batch__5971E549];
GO
IF OBJECT_ID(N'dbo.FK__statutory__batch__55A15465') IS NOT NULL ALTER TABLE dbo.[statutory_payable] DROP CONSTRAINT [FK__statutory__batch__55A15465];
GO
IF OBJECT_ID(N'dbo.FK__statutory__payee__51D0C381') IS NOT NULL ALTER TABLE dbo.[statutory_payable] DROP CONSTRAINT [FK__statutory__payee__51D0C381];
GO
IF OBJECT_ID(N'dbo.FK_service_grn_history_grn') IS NOT NULL ALTER TABLE dbo.[service_grn_history] DROP CONSTRAINT [FK_service_grn_history_grn];
GO
IF OBJECT_ID(N'dbo.FK_payment_batch_item_batch') IS NOT NULL ALTER TABLE dbo.[payment_batch_item] DROP CONSTRAINT [FK_payment_batch_item_batch];
GO
IF OBJECT_ID(N'dbo.FK_kyc_resubmission_link') IS NOT NULL ALTER TABLE dbo.[kyc_resubmission] DROP CONSTRAINT [FK_kyc_resubmission_link];
GO
IF OBJECT_ID(N'dbo.FK_kyc_resubmission_kyc') IS NOT NULL ALTER TABLE dbo.[kyc_resubmission] DROP CONSTRAINT [FK_kyc_resubmission_kyc];
GO
IF OBJECT_ID(N'dbo.FK_kyc_resubmit_link_kyc') IS NOT NULL ALTER TABLE dbo.[kyc_resubmit_link] DROP CONSTRAINT [FK_kyc_resubmit_link_kyc];
GO
IF OBJECT_ID(N'dbo.FK__acct_jour__head___2FAFEA50') IS NOT NULL ALTER TABLE dbo.[acct_journal_line] DROP CONSTRAINT [FK__acct_jour__head___2FAFEA50];
GO
IF OBJECT_ID(N'dbo.FK__acct_jour__journ__2EBBC617') IS NOT NULL ALTER TABLE dbo.[acct_journal_line] DROP CONSTRAINT [FK__acct_jour__journ__2EBBC617];
GO
IF OBJECT_ID(N'dbo.FK_special_agreement_item_hdr') IS NOT NULL ALTER TABLE dbo.[special_agreement_item] DROP CONSTRAINT [FK_special_agreement_item_hdr];
GO
IF OBJECT_ID(N'dbo.FK_sa_statutory_due_agreement') IS NOT NULL ALTER TABLE dbo.[service_agreement_statutory_due] DROP CONSTRAINT [FK_sa_statutory_due_agreement];
GO
IF OBJECT_ID(N'dbo.FK_kyc_modified_approval_head') IS NOT NULL ALTER TABLE dbo.[kyc_modified_approval] DROP CONSTRAINT [FK_kyc_modified_approval_head];
GO
IF OBJECT_ID(N'dbo.FK_rfq_response_item_resp') IS NOT NULL ALTER TABLE dbo.[rfq_response_item] DROP CONSTRAINT [FK_rfq_response_item_resp];
GO
IF OBJECT_ID(N'dbo.FK_credit_note_item_details_note') IS NOT NULL ALTER TABLE dbo.[credit_note_item_details] DROP CONSTRAINT [FK_credit_note_item_details_note];
GO
IF OBJECT_ID(N'dbo.FK_credit_note_basic_info_grn') IS NOT NULL ALTER TABLE dbo.[credit_note_basic_info] DROP CONSTRAINT [FK_credit_note_basic_info_grn];
GO
IF OBJECT_ID(N'dbo.FK_rfq_response_supplier') IS NOT NULL ALTER TABLE dbo.[rfq_response] DROP CONSTRAINT [FK_rfq_response_supplier];
GO
IF OBJECT_ID(N'dbo.FK_kyc_modified_data_file_head') IS NOT NULL ALTER TABLE dbo.[kyc_modified_data_file] DROP CONSTRAINT [FK_kyc_modified_data_file_head];
GO
IF OBJECT_ID(N'dbo.FK_payment_bank_event_file') IS NOT NULL ALTER TABLE dbo.[payment_bank_event] DROP CONSTRAINT [FK_payment_bank_event_file];
GO
IF OBJECT_ID(N'dbo.FK_payment_bank_event_item') IS NOT NULL ALTER TABLE dbo.[payment_bank_event] DROP CONSTRAINT [FK_payment_bank_event_item];
GO
IF OBJECT_ID(N'dbo.FK_kyc_modified_data_kyc') IS NOT NULL ALTER TABLE dbo.[kyc_modified_data] DROP CONSTRAINT [FK_kyc_modified_data_kyc];
GO
IF OBJECT_ID(N'dbo.FK_rfq_supplier_rfq') IS NOT NULL ALTER TABLE dbo.[rfq_supplier] DROP CONSTRAINT [FK_rfq_supplier_rfq];
GO
DROP INDEX IF EXISTS [IX_nt_supplier_login_email] ON dbo.[nt_supplier_login];
GO
DROP INDEX IF EXISTS [IX_payment_info_status] ON dbo.[payment_info];
GO
DROP INDEX IF EXISTS [UX_payment_info_advance_stage] ON dbo.[payment_info];
GO
DROP INDEX IF EXISTS [IX_payment_info_group] ON dbo.[payment_info];
GO
ALTER TABLE dbo.[supplier_quotation_info] DROP CONSTRAINT IF EXISTS [CK_sqi_freight_type];
GO
ALTER TABLE dbo.[product_master] DROP COLUMN [account_head_sno];
GO
ALTER TABLE dbo.[service_po_invoice] DROP COLUMN [payable_invoice_sno];
GO
ALTER TABLE dbo.[supplier_quotation_info] DROP CONSTRAINT IF EXISTS [DF_sqi_freight_gst];
GO
ALTER TABLE dbo.[supplier_quotation_info] DROP CONSTRAINT IF EXISTS [DF_sqi_other_gst];
GO
ALTER TABLE dbo.[supplier_quotation_info] DROP CONSTRAINT IF EXISTS [DF_sqi_freight_type];
GO
ALTER TABLE dbo.[supplier_quotation_info] DROP COLUMN [freight_gst_pct], [other_charges_gst_pct], [rfq_sno], [rfq_response_sno], [freight_type];
GO
ALTER TABLE dbo.[supplier_quotation_items] DROP COLUMN [additional_json];
GO
ALTER TABLE dbo.[pr_item_details] DROP COLUMN [split_parent_item_sno], [original_qty], [special_agreement_sno];
GO
ALTER TABLE dbo.[grn_basic_info] DROP COLUMN [approved_at], [invoice_date], [invoice_amount], [invoice_doc_url], [payable_invoice_sno], [invoice_taxable_value];
GO
ALTER TABLE dbo.[grn_item_details] DROP CONSTRAINT IF EXISTS [DF_grn_item_hold_qty];
GO
ALTER TABLE dbo.[grn_item_details] DROP CONSTRAINT IF EXISTS [DF_grn_item_notes_raised];
GO
ALTER TABLE dbo.[grn_item_details] DROP COLUMN [invoice_qty], [invoice_uom], [shortage_qty], [excess_qty], [hold_qty], [excess_status], [notes_raised];
GO
ALTER TABLE dbo.[invoice_info] DROP COLUMN [supplier_gstin], [taxable_value], [cgst_amount], [sgst_amount], [igst_amount], [is_intrastate], [itc_status], [tds_section_code], [gst_journal_sno], [gst_booked_at], [price_variance_flag], [gstr2b_row_sno], [payment_hold_override], [hold_override_reason], [hold_override_by], [itc_reclass_journal_sno], [consolidation_sno], [tds_rate_override], [tds_rate_entered_by], [tds_rate_entered_at];
GO
ALTER TABLE dbo.[subcategory_master] DROP COLUMN [subcat_account_head_sno];
GO
ALTER TABLE dbo.[payment_info] DROP CONSTRAINT IF EXISTS [DF_payment_info_type];
GO
ALTER TABLE dbo.[payment_info] DROP COLUMN [gross_amount], [tds_amount], [advance_adjusted], [note_adjusted], [net_paid], [journal_sno], [workflow_types_id], [current_approver_id], [approved_at], [com_sno], [div_sno], [brn_sno], [dept_sno], [batch_sno], [processed_at], [payment_type], [po_basic_sno], [adv_stage_no], [adv_due_date], [group_sno];
GO
ALTER TABLE dbo.[service_agreement] ALTER COLUMN [vendor_sno] int NOT NULL;   -- fails if NULLs were written
GO
ALTER TABLE dbo.[nt_notifications] ALTER COLUMN [title] varchar(255) NOT NULL;   -- fails if NULLs were written
GO
ALTER TABLE dbo.[nt_notifications] ALTER COLUMN [message] varchar(1000) NULL;   -- fails if NULLs were written
GO
ALTER TABLE dbo.[nt_notification_history] ALTER COLUMN [title] varchar(255) NOT NULL;   -- fails if NULLs were written
GO
ALTER TABLE dbo.[nt_notification_history] ALTER COLUMN [message] varchar(1000) NULL;   -- fails if NULLs were written
GO
ALTER TABLE dbo.[subcategory_master] ADD CONSTRAINT [CK_subcategory_master_stock_type] CHECK ([subcat_stock_type]='Perishable' OR [subcat_stock_type]='Non-Regular' OR [subcat_stock_type]='Regular');
GO
ALTER TABLE dbo.[nt_supplier_login] ADD CONSTRAINT [UQ__nt_suppl__B3E4EDCDE86D9485] UNIQUE ([login_email]);   -- fails if two logins now share an e-mail
GO
DROP TABLE IF EXISTS dbo.[rfq_supplier];
GO
DROP TABLE IF EXISTS dbo.[nt_grn_excess_approval_config];
GO
DROP TABLE IF EXISTS dbo.[kyc_portal_detail_log];
GO
DROP TABLE IF EXISTS dbo.[rfq_item];
GO
DROP TABLE IF EXISTS dbo.[payment_reverse_file];
GO
DROP TABLE IF EXISTS dbo.[payment_bank_master];
GO
DROP TABLE IF EXISTS dbo.[nt_push_subscriptions];
GO
DROP TABLE IF EXISTS dbo.[rfq_info];
GO
DROP TABLE IF EXISTS dbo.[bank_file_format_column];
GO
DROP TABLE IF EXISTS dbo.[gstr2b_row];
GO
DROP TABLE IF EXISTS dbo.[gstr2b_upload];
GO
DROP TABLE IF EXISTS dbo.[approval_alternate_notice_log];
GO
DROP TABLE IF EXISTS dbo.[bank_file_format];
GO
DROP TABLE IF EXISTS dbo.[payment_portal_txn];
GO
DROP TABLE IF EXISTS dbo.[statutory_batch_item];
GO
DROP TABLE IF EXISTS dbo.[payment_adjustment];
GO
DROP TABLE IF EXISTS dbo.[nt_supplier_advance_payment];
GO
DROP TABLE IF EXISTS dbo.[statutory_payable];
GO
DROP TABLE IF EXISTS dbo.[payment_gst_pending];
GO
DROP TABLE IF EXISTS dbo.[nt_supplier_event_log];
GO
DROP TABLE IF EXISTS dbo.[service_grn_history];
GO
DROP TABLE IF EXISTS dbo.[statutory_batch];
GO
DROP TABLE IF EXISTS dbo.[tds_deduction];
GO
DROP TABLE IF EXISTS dbo.[payment_batch_item];
GO
DROP TABLE IF EXISTS dbo.[service_grn];
GO
DROP TABLE IF EXISTS dbo.[statutory_payee];
GO
DROP TABLE IF EXISTS dbo.[tds_section_master];
GO
DROP TABLE IF EXISTS dbo.[payment_batch];
GO
DROP TABLE IF EXISTS dbo.[stock_type_master];
GO
DROP TABLE IF EXISTS dbo.[nt_payment_run_setting];
GO
DROP TABLE IF EXISTS dbo.[acct_grni_clearing];
GO
DROP TABLE IF EXISTS dbo.[kyc_resubmission];
GO
DROP TABLE IF EXISTS dbo.[payment_allocation_archive];
GO
DROP TABLE IF EXISTS dbo.[acct_setting];
GO
DROP TABLE IF EXISTS dbo.[payment_approval_history];
GO
DROP TABLE IF EXISTS dbo.[supplier_note_ledger];
GO
DROP TABLE IF EXISTS dbo.[nt_notification_schedule_log];
GO
DROP TABLE IF EXISTS dbo.[kyc_resubmit_link];
GO
DROP TABLE IF EXISTS dbo.[acct_journal_line];
GO
DROP TABLE IF EXISTS dbo.[vendor_bill_consolidation];
GO
DROP TABLE IF EXISTS dbo.[statutory_agreement_cycle];
GO
DROP TABLE IF EXISTS dbo.[nt_notification_schedules];
GO
DROP TABLE IF EXISTS dbo.[acct_journal];
GO
DROP TABLE IF EXISTS dbo.[special_agreement_history];
GO
DROP TABLE IF EXISTS dbo.[payment_group];
GO
DROP TABLE IF EXISTS dbo.[acct_account_head];
GO
DROP TABLE IF EXISTS dbo.[service_agreement_statutory_due];
GO
DROP TABLE IF EXISTS dbo.[special_agreement_item];
GO
DROP TABLE IF EXISTS dbo.[rfq_supplier_log];
GO
DROP TABLE IF EXISTS dbo.[grn_approval_history];
GO
DROP TABLE IF EXISTS dbo.[kyc_modified_approval];
GO
DROP TABLE IF EXISTS dbo.[invoice_tds_rate_log];
GO
DROP TABLE IF EXISTS dbo.[special_agreement];
GO
DROP TABLE IF EXISTS dbo.[payment_file_creation_no];
GO
DROP TABLE IF EXISTS dbo.[rfq_response_item];
GO
DROP TABLE IF EXISTS dbo.[payment_batch_item_invoice];
GO
DROP TABLE IF EXISTS dbo.[credit_note_item_details];
GO
DROP TABLE IF EXISTS dbo.[kyc_modified_data_file];
GO
DROP TABLE IF EXISTS dbo.[rfq_response];
GO
DROP TABLE IF EXISTS dbo.[grn_asset_tags];
GO
DROP TABLE IF EXISTS dbo.[credit_note_basic_info];
GO
DROP TABLE IF EXISTS dbo.[payment_bank_event];
GO
DROP TABLE IF EXISTS dbo.[nt_grn_excess_requests];
GO
DROP TABLE IF EXISTS dbo.[kyc_modified_data];
GO
