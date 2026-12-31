/**
 * "Keep me signed in".
 *
 * The session store is in memory, so a backend restart drops every session. A remembered login therefore also
 * gets its own signed HttpOnly cookie, from which the session is rebuilt whenever it is missing.
 */
import jwt from "jsonwebtoken";
import { createJWTToken } from "./TokenAuth.js";

export const REMEMBER_MS = 30 * 24 * 60 * 60 * 1000; // 30 days, counted from the last time the app was opened
const COOKIE_NAME = "rememberMe";

const cookieOptions = () => ({
  httpOnly: true,
  secure: process.env.NODE_ENV === "production",
  sameSite: process.env.NODE_ENV === "production" ? "none" : "lax",
});

/** The user held by a valid remember cookie, or null. */
export function rememberedUser(req) {
  const token = req.cookies?.[COOKIE_NAME];
  if (!token) return null;
  try {
    const payload = jwt.verify(token, process.env.JWT_SECRET, { algorithms: ["HS256"] });
    return payload.remember ? payload.user : null;
  } catch {
    return null;
  }
}

/** Puts a remembered login into the session and (re)issues its cookie, so the 30 days start again. */
export function remember(req, res, user) {
  fillSession(req, user, true);
  const token = jwt.sign({ user, remember: true }, process.env.JWT_SECRET, {
    algorithm: "HS256",
    expiresIn: REMEMBER_MS / 1000,
  });
  res.cookie(COOKIE_NAME, token, { ...cookieOptions(), maxAge: REMEMBER_MS });
}

export function forget(res) {
  res.clearCookie(COOKIE_NAME, cookieOptions());
}

function fillSession(req, user, keep) {
  req.session.jwt = createJWTToken(user, keep ? REMEMBER_MS / 1000 : undefined);
  req.session.lastActivity = Date.now();
  if (keep) {
    req.session.remember = true;
    req.session.cookie.maxAge = REMEMBER_MS;
  }
}

/** Login: always a new session ID (session fixation), then remembered or not as the user chose. */
export async function startSession(req, res, user, keep) {
  await new Promise((resolve, reject) => req.session.regenerate((err) => (err ? reject(err) : resolve())));
  if (keep) {
    remember(req, res, user);
  } else {
    forget(res);
    fillSession(req, user, false);
  }
  await new Promise((resolve, reject) => req.session.save((err) => (err ? reject(err) : resolve())));
}

/** Rebuilds a lost session from the remember cookie. Needs cookie-parser and the session middleware before it. */
export function restoreRemembered(req, _res, next) {
  // The gateway's session lookup answers from the cookie itself, so it does not leave a new session behind each time.
  if (req.session && !req.session.jwt && req.path !== "/internal/session-jwt") {
    const user = rememberedUser(req);
    if (user) fillSession(req, user, true);
  }
  next();
}
