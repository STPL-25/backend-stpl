import express from "express";
import { rateLimit } from "express-rate-limit";
import SupplierOnboardingController from "./SupplierOnboarding.controller.js";
import { attachHierarchyScope } from "../Middleware/hierarchyScope.js";

/**
 * Public: mounted under /api/public_kyc/onboarding (no login, no payload encryption - /api/public_kyc is already exempt in the
 * gateway and the app). The secret is the link's encrypted token; see onboardingToken.js.
 */
export const PublicOnboardingRouter = express.Router();

const openLimiter = rateLimit({
  windowMs: 10 * 60_000,
  limit: 40,
  standardHeaders: "draft-7",
  legacyHeaders: false,
  message: { success: false, error: "Too many attempts. Please wait a while and try again." },
});

// the answer names the companies of one invitation: never cache it, never leak the page address
PublicOnboardingRouter.use((req, res, next) => {
  res.set("Cache-Control", "no-store");
  res.set("Referrer-Policy", "no-referrer");
  next();
});
PublicOnboardingRouter.post("/open", openLimiter, SupplierOnboardingController.open);

/**
 * Staff: mounted under /api/kyc/onboarding, i.e. behind the verifyJWT that wraps all of /api/kyc. attachHierarchyScope puts the
 * caller's company access on req.hierarchyJson: nobody invites a supplier for, lists or cancels a link of a company they cannot see.
 */
export const StaffOnboardingRouter = express.Router();
StaffOnboardingRouter.use(attachHierarchyScope);
StaffOnboardingRouter.get("/links", SupplierOnboardingController.list);
StaffOnboardingRouter.post("/send", SupplierOnboardingController.send);
StaffOnboardingRouter.post("/resend", SupplierOnboardingController.resend);
StaffOnboardingRouter.post("/revoke", SupplierOnboardingController.revoke);
