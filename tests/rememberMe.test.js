import { jest } from "@jest/globals";
import express from "express";
import session from "express-session";
import cookieParser from "cookie-parser";
import request from "supertest";

process.env.JWT_SECRET = "test-secret";
process.env.CRYPTO_SECRET = "test-crypto-secret";

const { startSession, restoreRemembered } = await import("../src/AuthMiddleware/rememberMe.js");
const { default: verifyJWT } = await import("../src/AuthMiddleware/JwtAuth.js");

const DAY = 24 * 60 * 60 * 1000;
const user = [{ ecno: "E1" }];

// A new app has an empty session store, the same as the backend after a restart.
function buildApp() {
  const app = express();
  app.use(express.json());
  app.use(cookieParser());
  app.use(session({ secret: "s", resave: false, saveUninitialized: false, rolling: true, name: "sessionId", cookie: { maxAge: 2 * 60 * 60 * 1000 } }));
  app.use(restoreRemembered);
  app.post("/login", async (req, res) => {
    await startSession(req, res, user, req.body.remember_me === true);
    res.json({ ok: true });
  });
  app.get("/me", verifyJWT, (req, res) => res.json({ ecno: req.user_ecno }));
  return app;
}

const login = async (app, remember_me) =>
  (await request(app).post("/login").send({ remember_me })).headers["set-cookie"].map((c) => c.split(";")[0]).filter((c) => !c.endsWith("="));

afterEach(() => jest.restoreAllMocks());

const later = (ms) => {
  const at = Date.now() + ms;
  jest.spyOn(Date, "now").mockReturnValue(at);
};

test("a ticked login is still signed in after days of no use", async () => {
  const app = buildApp();
  const cookies = await login(app, true);
  later(3 * DAY);
  const res = await request(app).get("/me").set("Cookie", cookies);
  expect(res.status).toBe(200);
});

test("a ticked login survives a backend restart", async () => {
  const cookies = await login(buildApp(), true);
  const res = await request(buildApp()).get("/me").set("Cookie", cookies);
  expect(res.status).toBe(200);
});

test("an unticked login still times out after 2 idle hours and does not survive a restart", async () => {
  const app = buildApp();
  const cookies = await login(app, false);
  expect((await request(buildApp()).get("/me").set("Cookie", cookies)).status).toBe(401);
  later(3 * 60 * 60 * 1000);
  expect((await request(app).get("/me").set("Cookie", cookies)).status).toBe(401);
});

test("the session ID no longer changes mid-use, so parallel requests are not signed out", async () => {
  const app = buildApp();
  const cookies = await login(app, false);
  later(90 * 60 * 1000);
  const results = await Promise.all([1, 2, 3].map(() => request(app).get("/me").set("Cookie", cookies)));
  expect(results.map((r) => r.status)).toEqual([200, 200, 200]);
});
