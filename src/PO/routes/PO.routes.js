import express from "express";
import POController from "../controllers/PO.controller.js";
import { cacheMiddleware } from "../../Middleware/redisCache.js";
import { attachHierarchyScope } from "../../Middleware/hierarchyScope.js";
import { upload } from "../../Utils/ImagesUpload/ImgUpload.js";

const POrouter = express.Router();

POrouter.get("/getPoRecords", attachHierarchyScope, POController.getPoRecords);
POrouter.post("/approvePo", POController.approvePo);
// Approver edit (stage "Can Edit Data" = Yes): change the quotation under approval, stored in approval_edit_history (sql/186)
POrouter.post("/approverEditQuotation", upload.any(), POController.approverEditQuotation);

export default POrouter;
