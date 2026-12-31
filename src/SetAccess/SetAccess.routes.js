import express from "express";
import { rateLimit } from "express-rate-limit";
import SetAccessService from "./SetAccess.service.js";

/**
 * The "set up your access" page - mounted under /api/public_kyc/set_access (no login, no payload encryption: the gateway and the
 * app already exempt /api/public_kyc). The secret is the link's signed token.
 */
const PublicSetAccessRouter = express.Router();

const limiter = rateLimit({
  windowMs: 10 * 60_000, limit: 30, standardHeaders: "draft-7", legacyHeaders: false,
  message: { success: false, error: "Too many attempts. Please wait a while and try again." },
});

PublicSetAccessRouter.use(limiter, (req, res, next) => {
  res.set("Cache-Control", "no-store");
  res.set("Referrer-Policy", "no-referrer");
  next();
});

const handle = (work) => async (req, res) => {
  try {
    res.json({ success: true, data: await work(req.body ?? {}) });
  } catch (error) {
    if (error?.userFacing) return res.status(error.status).json({ success: false, error: error.message });
    console.error("[set-access]", error);
    return res.status(500).json({ success: false, error: "Something went wrong on our side. Please try again in a few minutes." });
  }
};

PublicSetAccessRouter.post("/open", handle((body) => SetAccessService.open(body.token)));
PublicSetAccessRouter.post("/save", handle((body) => SetAccessService.save(body.token, body.new_password)));

export default PublicSetAccessRouter;
