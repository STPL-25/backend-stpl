-- Rollback for backend-stpl sql/158 + grn-service sql/97 + payment-service sql/02 (inline queries -> procedures).
-- Only drops the new procedures; no table or data is touched. Restore the previous Node code (inline request.query calls) first,
-- or the services will call procedures that no longer exist.
-- Run on Non_trade_Dev:  cd backend-stpl && node sql/run_sql.mjs sql/backups/inline_queries_to_procedures_2026-11-10/ROLLBACK.sql

-- backend-stpl 158
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetBasicDetailsEmployee;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetCompanyBasicDetails;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetCompaniesList;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetDivisionsByCompany;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetBranchesByCompanyDivision;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetDepartmentsByHierarchy;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetKycSupplierContact;
DROP PROCEDURE IF EXISTS dbo.sp_nt_ValidateKycOrgMapping;
DROP PROCEDURE IF EXISTS dbo.sp_nt_InsertKycOrgMapping;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetKycOrgMappings;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetPrWorkflowDepartments;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetQuotationSelectionState;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetPoTermsConditions;
DROP PROCEDURE IF EXISTS dbo.sp_nt_SavePoPdfUrl;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetVendorPrimaryBank;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetPoVendorSno;
GO
-- grn-service 97
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetGrnInvoiceDetails;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetUnitConversionInfo;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetProductPackUnits;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetBankFileLayout;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetPayableBillOrgs;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetSupplierPortalDetails;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetGstHeldByInvoice;
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetPaymentBatchPayees;
DROP PROCEDURE IF EXISTS dbo.sp_nt_CheckPaymentSchemaReady;
GO
-- payment-service 02
DROP PROCEDURE IF EXISTS dbo.sp_nt_ClaimPaymentIdempotencyKey;
DROP PROCEDURE IF EXISTS dbo.sp_nt_CompletePaymentIdempotencyKey;
DROP PROCEDURE IF EXISTS dbo.sp_nt_FailPaymentIdempotencyKey;
DROP PROCEDURE IF EXISTS dbo.sp_nt_Ping;
GO
