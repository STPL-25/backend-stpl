import SignUpControllers from "../Controllers/SignUpControllers.js";
import verifyJWT from "../../AuthMiddleware/JwtAuth.js";
import { authLimiter, signUpLimiter } from "../../Middleware/rateLimiter.js";
import { PERMISSION, requireAnyScreen, requireScreen } from "../../Middleware/requireScreen.js";
import express from "express";

const signUpRouter = express.Router();

signUpRouter.post("/sign_up",              signUpLimiter, SignUpControllers.createUser);
signUpRouter.post("/log_user",             authLimiter, SignUpControllers.logUser);
signUpRouter.get("/get_all_users_sign_up", verifyJWT, requireAnyScreen([
  ["RoleApproval", PERMISSION.VIEW], ["UserHomeOrgPage", PERMISSION.VIEW],
]), SignUpControllers.getAllUsers);

signUpRouter.get("/home_org", verifyJWT, requireScreen("UserHomeOrgPage", PERMISSION.VIEW), SignUpControllers.getHomeOrgList);
signUpRouter.put("/home_org", verifyJWT, requireScreen("UserHomeOrgPage", PERMISSION.EDIT), SignUpControllers.setHomeOrg);
signUpRouter.put("/official_mail", verifyJWT, requireScreen("UserHomeOrgPage", PERMISSION.EDIT), SignUpControllers.setOfficialMail);

// Session management
signUpRouter.post("/logout", SignUpControllers.logoutUser);
signUpRouter.get("/me",      verifyJWT, SignUpControllers.getMe);

export default signUpRouter;
