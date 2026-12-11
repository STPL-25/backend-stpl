import express from "express";
import ServiceAgreementController from "../controllers/ServiceAgreement.controller.js";
import { upload } from "../../Utils/ImagesUpload/ImgUpload.js";
import { attachHierarchyScope } from "../../Middleware/hierarchyScope.js";

const ServiceAgreementRouter = express.Router();

ServiceAgreementRouter.post("/createServiceAgreement", upload.any(), ServiceAgreementController.createServiceAgreement);
ServiceAgreementRouter.post("/updateServiceAgreement", upload.any(), ServiceAgreementController.updateServiceAgreement);
ServiceAgreementRouter.post("/uploadSignedAgreement", upload.any(), ServiceAgreementController.uploadSignedAgreement);
ServiceAgreementRouter.post("/approveServiceAgreement", ServiceAgreementController.approveServiceAgreement);
ServiceAgreementRouter.get("/getServiceAgreements", ServiceAgreementController.getServiceAgreements);
ServiceAgreementRouter.get("/getServiceAgreementsForApproval", attachHierarchyScope, ServiceAgreementController.getServiceAgreementsForApproval);
ServiceAgreementRouter.get("/getServiceAgreementHistory", ServiceAgreementController.getServiceAgreementHistory);
ServiceAgreementRouter.get("/getAmcWarrantyCovers", attachHierarchyScope, ServiceAgreementController.getAmcWarrantyCovers);

export default ServiceAgreementRouter;
