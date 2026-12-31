import rateLimit, { ipKeyGenerator } from "express-rate-limit";

const loginId = (req) => String(req.body?.ecno ?? req.body?.login_id ?? "").trim().toLowerCase().slice(0, 50);

/**
 * Strict limiter for the login endpoints: 10 failed attempts per login ID and address per 15 minutes.
 * Not per address alone: the whole office shares one, and one person's mistakes must not lock everybody out.
 */
export const authLimiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: 10,
  keyGenerator: (req) => `${ipKeyGenerator(req.ip)}|${loginId(req)}`,
  standardHeaders: true,
  legacyHeaders: false,
  message: {
    success: false,
    message: "Too many login attempts. Please try again after 15 minutes.",
    error: "Too many login attempts. Please try again after 15 minutes.",
  },
  skipSuccessfulRequests: true,
});

/** Creating accounts: 20 per address per hour. */
export const signUpLimiter = rateLimit({
  windowMs: 60 * 60 * 1000,
  max: 20,
  standardHeaders: true,
  legacyHeaders: false,
  message: {
    success: false,
    message: "Too many accounts created from here. Please try again later.",
    error: "Too many accounts created from here. Please try again later.",
  },
});

/**
 * General API limiter for regular endpoints.
 * 200 requests per IP per minute — suitable for high-traffic ERP.
 */
export const apiLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 200,
  standardHeaders: true,
  legacyHeaders: false,
  message: {
    success: false,
    message: "Too many requests. Please slow down.",
  },
});

/**
 * Per signed-in user, not per IP: behind the gateway and the office NAT many people share one address.
 * verifyJWT runs it once the token is verified. API_RATE_LIMIT_PER_MINUTE changes the allowance (default 600).
 * The count is kept in this process's memory, separately in each service.
 */
export const userLimiter = rateLimit({
  windowMs: 60 * 1000,
  limit: () => Number(process.env.API_RATE_LIMIT_PER_MINUTE) || 600,
  keyGenerator: (req) => (req.user_ecno ? `user:${req.user_ecno}` : ipKeyGenerator(req.ip)),
  standardHeaders: true,
  legacyHeaders: false,
  message: {
    success: false,
    message: "Too many requests. Please wait a minute and try again.",
  },
});
