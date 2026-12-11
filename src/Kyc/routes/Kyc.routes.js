import express from "express";
import KycController from "../controllers/Kyc.controller.js";
import { ftpUploader, upload } from "../../Utils/ImagesUpload/ImgUpload.js";
import KYCControllers from "../controllers/Kyc.controller.js";
import { cacheMiddleware } from "../../Middleware/redisCache.js";
import { attachHierarchyScope } from "../../Middleware/hierarchyScope.js";
import { StaffOnboardingRouter } from "../../SupplierOnboarding/SupplierOnboarding.routes.js";
import VerifyController from "../../KycVerification/KycVerification.controller.js";
import KycResubmitController from "../../KycResubmit/KycResubmit.controller.js";
import KycApproverEditController, { parseUpload as parseApproverEditUpload } from "../../KycApproverEdit/KycApproverEdit.controller.js";

const Kycrouter = express.Router();

Kycrouter.post("/create_kyc_records", upload.any(), KycController.createKYCRecord);

// A KYC registered through a company's onboarding link is listed only to users who may see that company (sql/164), so every list
// and every by-id read below carries the caller's own scope. That makes the result per-user: NOT cached (it was one shared key).
Kycrouter.get('/get_all_kycs', attachHierarchyScope, KYCControllers.getAllKYCRecords)
Kycrouter.get('/get_kyc_org_mappings/:kycId', attachHierarchyScope, KYCControllers.getKYCOrgMappings)
// Supplier Status screen — deliberately NOT cached: an approval that just happened must show at once.
Kycrouter.get('/supplier_status', attachHierarchyScope, KYCControllers.getSupplierStatusList)
Kycrouter.get('/supplier_status/:source/:id', attachHierarchyScope, KYCControllers.getSupplierStatusTimeline)
Kycrouter.get('/supplier_details/:source/:id', attachHierarchyScope, KYCControllers.getSupplierFullDetails)
// Supplier onboarding links: choose the companies, send the supplier a private link (sql/164) - /api/kyc/onboarding/*
Kycrouter.use('/onboarding', StaffOnboardingRouter)
// Kycrouter.get('/get_kyc_approvals', cacheMiddleware("kyc:list", 120), KYCControllers.getKycApproval)

Kycrouter.get('/get_pending_approvals', attachHierarchyScope, KYCControllers.getPendingApprovals)
Kycrouter.post('/approve_kyc', KYCControllers.approveKyc)
// The approver whose workflow stage has "Can Edit Data" = Yes changes the KYC waiting on them (sql/187); the approval continues
// at the same stage and the change is stored in approval_edit_history. Not cached.
Kycrouter.get('/approver_edit/form/:kycId', KycApproverEditController.form)
Kycrouter.post('/approver_edit', parseApproverEditUpload, KycApproverEditController.save)
// Rejected KYC: send the supplier a new private correction link / see the state of the last one (sql/155). Not cached.
Kycrouter.post('/resubmit/send', KycResubmitController.send)
Kycrouter.get('/resubmit/status/:kycId', KycResubmitController.status)
// A supplier's change to its own KYC (made on the /Supplier portal) waits here for the approval stages (grn sql/93).
// Not cached: a decision just taken must show at once.
Kycrouter.get('/change_requests', KYCControllers.getKycChangeRequests)
Kycrouter.post('/change_requests/act', KYCControllers.actKycChangeRequest)

Kycrouter.get('/fetch_vendor_datas', cacheMiddleware("kyc:vendors", 120), KYCControllers.fetchVendorDatas)
// GST / PAN / Udyam / bank lookups go through Cashfree (replaces the old SOAP GST service).
Kycrouter.post('/Get_GSTN_Details', VerifyController.verifyGstin)
Kycrouter.post('/verify_pan', VerifyController.verifyPan)
Kycrouter.post('/verify_msme', VerifyController.verifyUdyam)
Kycrouter.post('/verify_bank_account', VerifyController.verifyBank)
Kycrouter.post('/verify_ifsc', VerifyController.verifyIfsc)
Kycrouter.post('/check_duplicate', VerifyController.checkDuplicate)
Kycrouter.get('/verification_data/:kycId', attachHierarchyScope, KYCControllers.getVerificationData)

export default Kycrouter;

