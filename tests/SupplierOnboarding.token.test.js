// onboardingToken.js - the encrypted token inside a supplier onboarding link (sql/164).
import { describe, it, expect, beforeEach } from "@jest/globals";
import crypto from "node:crypto";
import { sealOnboardingToken, openOnboardingToken, OnboardingTokenError, resetOnboardingKeyCache } from "../src/SupplierOnboarding/onboardingToken.js";

const IN_A_WEEK = new Date(Date.now() + 7 * 864e5);

beforeEach(() => {
  process.env.SUPPLIER_ONBOARDING_LINK_SECRET = "test-secret-one";
  delete process.env.JWT_SECRET;
  resetOnboardingKeyCache();
});

describe("seal / open", () => {
  it("round-trips the link number, the companies and the expiry", () => {
    const token = sealOnboardingToken({ linkSno: 42, companies: [2, 1], expiresAt: IN_A_WEEK });
    const opened = openOnboardingToken(token);
    expect(opened.linkSno).toBe(42);
    expect(opened.companies).toEqual([1, 2]); // sorted, so the order a buyer ticked them in does not matter
    expect(Math.abs(opened.expiresAt - IN_A_WEEK)).toBeLessThan(1000);
  });

  it("collapses duplicate companies", () => {
    const opened = openOnboardingToken(sealOnboardingToken({ linkSno: 1, companies: [2, 2, 2], expiresAt: IN_A_WEEK }));
    expect(opened.companies).toEqual([2]);
  });

  it("is URL-safe and shows neither the companies nor the link number", () => {
    const token = sealOnboardingToken({ linkSno: 123456, companies: [2], expiresAt: IN_A_WEEK });
    expect(token).toMatch(/^[A-Za-z0-9_-]+$/);
    expect(token.length).toBeLessThan(200);
    const plain = Buffer.from(token, "base64url").toString("latin1");
    expect(plain).not.toContain("123456");
    expect(plain).not.toContain('"c"');
    expect(plain).not.toContain("GARSONS");
  });

  it("makes a different token every time (random IV) that opens to the same thing", () => {
    const a = sealOnboardingToken({ linkSno: 5, companies: [2], expiresAt: IN_A_WEEK });
    const b = sealOnboardingToken({ linkSno: 5, companies: [2], expiresAt: IN_A_WEEK });
    expect(a).not.toBe(b);
    expect(openOnboardingToken(a).linkSno).toBe(openOnboardingToken(b).linkSno);
  });
});

describe("a token that is not ours is refused", () => {
  const good = () => sealOnboardingToken({ linkSno: 9, companies: [2], expiresAt: IN_A_WEEK });

  it.each([
    ["nothing", undefined],
    ["a number", 12345],
    ["an empty string", ""],
    ["a short string", "abc"],
    ["spaces", "a b c d e f g h i j k l m n o p q r s t u v w x y z A B C D E F"],
    ["a huge string", "A".repeat(5000)],
    ["a URL-unsafe character", `${"A".repeat(60)}+/=`],
  ])("%s", (_name, value) => {
    expect(() => openOnboardingToken(value)).toThrow(OnboardingTokenError);
  });

  it("any single changed character (the AES-GCM tag catches an edit anywhere)", () => {
    const token = good();
    // not the LAST character: its low bits are base64 padding, so two different final characters can decode to the same bytes
    for (const i of [0, 5, 12, 20, 30, token.length - 2]) {
      const swapped = token[i] === "A" ? "B" : "A";
      const edited = token.slice(0, i) + swapped + token.slice(i + 1);
      expect(() => openOnboardingToken(edited)).toThrow(OnboardingTokenError);
    }
  });

  it("a truncated or extended token", () => {
    const token = good();
    expect(() => openOnboardingToken(token.slice(0, -4))).toThrow(OnboardingTokenError);
    expect(() => openOnboardingToken(token + "AAAA")).toThrow(OnboardingTokenError);
  });

  it("a token made with another secret", () => {
    const token = good();
    process.env.SUPPLIER_ONBOARDING_LINK_SECRET = "a-different-secret";
    resetOnboardingKeyCache();
    expect(() => openOnboardingToken(token)).toThrow(OnboardingTokenError);
  });

  it("a validly encrypted payload of the wrong shape or version", () => {
    // same key derivation as the module, so the ciphertext is genuine and only the content is wrong
    const key = Buffer.from(crypto.hkdfSync("sha256", process.env.SUPPLIER_ONBOARDING_LINK_SECRET, "supplier-onboarding-link", "aes-256-gcm key v1", 32));
    const forge = (payload) => {
      const iv = crypto.randomBytes(12);
      const c = crypto.createCipheriv("aes-256-gcm", key, iv, { authTagLength: 16 });
      c.setAAD(Buffer.from("supplier-onboarding-link/v1"));
      const body = Buffer.concat([c.update(JSON.stringify(payload)), c.final()]);
      return Buffer.concat([iv, c.getAuthTag(), body]).toString("base64url");
    };
    expect(openOnboardingToken(forge({ v: 1, l: 3, c: [2], x: 1893456000 })).linkSno).toBe(3); // control: the forge helper is faithful
    expect(() => openOnboardingToken(forge({ v: 2, l: 3, c: [2], x: 1893456000 }))).toThrow(OnboardingTokenError);
    expect(() => openOnboardingToken(forge({ v: 1, l: "3", c: [2], x: 1893456000 }))).toThrow(OnboardingTokenError);
    expect(() => openOnboardingToken(forge({ v: 1, l: 3, c: ["2"], x: 1893456000 }))).toThrow(OnboardingTokenError);
    expect(() => openOnboardingToken(forge({ v: 1, l: 3, c: [2] }))).toThrow(OnboardingTokenError);
    expect(() => openOnboardingToken(forge("nope"))).toThrow(OnboardingTokenError);
  });

  it("a token whose AAD label differs (cannot be replayed from another feature)", () => {
    const key = Buffer.from(crypto.hkdfSync("sha256", process.env.SUPPLIER_ONBOARDING_LINK_SECRET, "supplier-onboarding-link", "aes-256-gcm key v1", 32));
    const iv = crypto.randomBytes(12);
    const c = crypto.createCipheriv("aes-256-gcm", key, iv, { authTagLength: 16 });
    c.setAAD(Buffer.from("some-other-feature"));
    const body = Buffer.concat([c.update(JSON.stringify({ v: 1, l: 3, c: [2], x: 1893456000 })), c.final()]);
    const token = Buffer.concat([iv, c.getAuthTag(), body]).toString("base64url");
    expect(() => openOnboardingToken(token)).toThrow(OnboardingTokenError);
  });
});

describe("the secret", () => {
  it("falls back to JWT_SECRET when no link secret is set", () => {
    delete process.env.SUPPLIER_ONBOARDING_LINK_SECRET;
    process.env.JWT_SECRET = "jwt-secret";
    resetOnboardingKeyCache();
    const token = sealOnboardingToken({ linkSno: 1, companies: [1], expiresAt: IN_A_WEEK });
    expect(openOnboardingToken(token).linkSno).toBe(1);
  });

  it("a missing secret is a server fault, NOT an 'invalid link'", () => {
    delete process.env.SUPPLIER_ONBOARDING_LINK_SECRET;
    delete process.env.JWT_SECRET;
    resetOnboardingKeyCache();
    expect(() => sealOnboardingToken({ linkSno: 1, companies: [1], expiresAt: IN_A_WEEK })).toThrow(/must be set/);
    const token = "A".repeat(80);
    let error;
    try { openOnboardingToken(token); } catch (e) { error = e; }
    expect(error).toBeDefined();
    expect(error).not.toBeInstanceOf(OnboardingTokenError);
    expect(error.message).toMatch(/must be set/);
  });
});

describe("seal refuses nonsense", () => {
  it.each([
    [{ linkSno: 0, companies: [1], expiresAt: IN_A_WEEK }],
    [{ linkSno: 1.5, companies: [1], expiresAt: IN_A_WEEK }],
    [{ linkSno: 1, companies: [1], expiresAt: "not a date" }],
  ])("%j", (args) => {
    expect(() => sealOnboardingToken(args)).toThrow();
  });
});
