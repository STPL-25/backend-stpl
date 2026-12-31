import express from "express";
import NonStaffUserController from "../controllers/NonStaffUser.controller.js";
import verifyJWT from "../../AuthMiddleware/JwtAuth.js";
import { PERMISSION, requireAnyScreen, requireScreen } from "../../Middleware/requireScreen.js";
import { authLimiter } from "../../Middleware/rateLimiter.js";

const NonStaffUserRouter = express.Router();

// Staff-only — admin create/list (Non-Staff User Management screen)
NonStaffUserRouter.post("/create", verifyJWT, requireScreen("NonStaffUserManagement", PERMISSION.CREATE), NonStaffUserController.createUser);
// Listed on the user, role and approval workflow screens.
NonStaffUserRouter.get("/list", verifyJWT, requireAnyScreen([
  ["NonStaffUserManagement", PERMISSION.VIEW], ["RoleApproval", PERMISSION.VIEW], ["ApprovalWorkflowPage", PERMISSION.VIEW],
]), NonStaffUserController.listUsers);

// Public — signs in via the same session cookie as staff (see controller)
NonStaffUserRouter.post("/login", authLimiter, NonStaffUserController.login);

// Session-authenticated (verifyJWT) — same mechanism as staff
NonStaffUserRouter.post("/reset-password", verifyJWT, NonStaffUserController.resetPassword);
NonStaffUserRouter.get("/me", verifyJWT, NonStaffUserController.me);

export default NonStaffUserRouter;
