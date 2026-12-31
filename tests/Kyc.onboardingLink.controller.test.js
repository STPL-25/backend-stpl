// KYCControllers + the supplier onboarding link (sql/164):
//   * a PUBLIC KYC submit needs a usable link, and the companies come from the link - never from the form;
//   * the staff route can never set the link/companies either;
//   * the KYC lists and by-id reads carry the caller's company access.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";

const KYCServices = {
  createKYCRecord: jest.fn(),
  getAllKycRecord: jest.fn(),
  getSupplierStatusList: jest.fn(),
  getSupplierStatusTimeline: jest.fn(),
  getSupplierFullDetails: jest.fn(),
  getKYCOrgMappings: jest.fn(),
  assertKycVisible: jest.fn(),
};
const Onboarding = { assertUsable: jest.fn() };
const ftpUploader = { uploadFileIfExists: jest.fn() };
const VerificationService = { checkDuplicate: jest.fn(), linkToKyc: jest.fn(), latestCertificateUrl: jest.fn(), getByKyc: jest.fn() };

jest.unstable_mockModule("../src/Kyc/services/Kyc.service.js", () => ({ default: KYCServices }));
jest.unstable_mockModule("../src/SupplierOnboarding/SupplierOnboarding.service.js", () => ({ default: Onboarding }));
jest.unstable_mockModule("../src/Utils/Notify/notifyClient.js", () => ({ createInAppNotification: jest.fn(), notifySupplier: jest.fn(), notifyDecision: jest.fn(), sendWhatsAppTemplate: jest.fn() }));
jest.unstable_mockModule("../src/Middleware/redisCache.js", () => ({ invalidateCache: jest.fn(async () => {}), cacheMiddleware: () => (_r, _s, n) => n() }));
jest.unstable_mockModule("../src/Middleware/payloadCrypto.js", () => ({ decryptFormPayload: () => {} }));
jest.unstable_mockModule("../src/Utils/ImagesUpload/ImgUpload.js", () => ({ ftpUploader, upload: {} }));
jest.unstable_mockModule("../src/KycVerification/KycVerification.service.js", () => ({ default: VerificationService }));
jest.unstable_mockModule("../src/Masters/Services/CommonMasterServices.js", () => ({ default: {} }));
jest.unstable_mockModule("../src/Kyc/validation/kycValidation.js", () => ({ validateKycCreate: () => ({ valid: true, errors: [] }) }));

const { default: KYCControllers } = await import("../src/Kyc/controllers/Kyc.controller.js");

const mockRes = () => {
  const res = {};
  res.status = jest.fn(() => res);
  res.json = jest.fn(() => res);
  return res;
};
const emit = jest.fn();
const submit = (body, extra = {}) => ({ body, files: [], redisClient: null, io: { to: () => ({ emit }) }, ...extra });
const GARSONS_LINK = { linkSno: 11, companies: [{ com_sno: 2, com_name: "GARSONS (P) LTD" }] };

beforeEach(() => {
  jest.clearAllMocks();
  Object.values(KYCServices).forEach((f) => f.mockReset());
  Onboarding.assertUsable.mockReset();
  VerificationService.checkDuplicate.mockReset().mockResolvedValue({ exists: false });
  VerificationService.linkToKyc.mockReset().mockResolvedValue();
  VerificationService.latestCertificateUrl.mockReset().mockResolvedValue("");
  KYCServices.createKYCRecord.mockResolvedValue({ kyc_basic_info_sno: 77 });
  jest.spyOn(console, "log").mockImplementation(() => {});
  jest.spyOn(console, "error").mockImplementation(() => {});
});

describe("createKYCRecord on the PUBLIC route", () => {
  it("refuses a submit with no link - nothing is uploaded or saved", async () => {
    Onboarding.assertUsable.mockRejectedValue(Object.assign(new Error("This link is not valid."), { userFacing: true, status: 410 }));
    const res = mockRes();
    await KYCControllers.createKYCRecord(submit({ company_name: "Acme" }, { publicKyc: true, files: [{ fieldname: "pan_file", originalname: "p.pdf" }] }), res);
    expect(Onboarding.assertUsable).toHaveBeenCalledWith("");
    expect(res.status).toHaveBeenCalledWith(410);
    expect(res.json).toHaveBeenCalledWith({ success: false, error: "This link is not valid.", code: "ONBOARDING_LINK" });
    expect(ftpUploader.uploadFileIfExists).not.toHaveBeenCalled();
    expect(VerificationService.checkDuplicate).not.toHaveBeenCalled();
    expect(KYCServices.createKYCRecord).not.toHaveBeenCalled();
  });

  it("takes the link number from the link it verified and drops the token", async () => {
    Onboarding.assertUsable.mockResolvedValue(GARSONS_LINK);
    const res = mockRes();
    await KYCControllers.createKYCRecord(submit({ company_name: "Acme", onboarding_token: "TOKEN-FROM-PAGE" }, { publicKyc: true }), res);
    expect(Onboarding.assertUsable).toHaveBeenCalledWith("TOKEN-FROM-PAGE");
    const saved = KYCServices.createKYCRecord.mock.calls[0][0];
    expect(saved.onboarding_link_sno).toBe(11);
    expect(saved).not.toHaveProperty("onboarding_token");
    expect(res.status).toHaveBeenCalledWith(201);
  });

  it("a link number sent by the browser never wins over the verified one", async () => {
    Onboarding.assertUsable.mockResolvedValue(GARSONS_LINK);
    await KYCControllers.createKYCRecord(submit({ company_name: "Acme", onboarding_token: "T", onboarding_link_sno: 999 }, { publicKyc: true }), mockRes());
    expect(KYCServices.createKYCRecord.mock.calls[0][0].onboarding_link_sno).toBe(11);
  });

  it("a forged link number with a bad token is refused, not passed on", async () => {
    Onboarding.assertUsable.mockRejectedValue(Object.assign(new Error("not valid"), { userFacing: true, status: 410 }));
    const res = mockRes();
    await KYCControllers.createKYCRecord(submit({ company_name: "Acme", onboarding_token: "bad", onboarding_link_sno: 999 }, { publicKyc: true }), res);
    expect(res.status).toHaveBeenCalledWith(410);
    expect(KYCServices.createKYCRecord).not.toHaveBeenCalled();
  });

  it("companies the browser claims are ignored: only the link's companies exist for the save", async () => {
    Onboarding.assertUsable.mockResolvedValue(GARSONS_LINK);
    await KYCControllers.createKYCRecord(
      submit({ company_name: "Acme", onboarding_token: "T", companyIds: [1, 2, 3], com_sno: 1, orgMappings: [{ com_sno: 1 }] }, { publicKyc: true }), mockRes());
    const saved = KYCServices.createKYCRecord.mock.calls[0][0];
    expect(saved.onboarding_link_sno).toBe(11);
    // the service writes kyc_cmp_info from the LINK; orgMappings are the staff screen's and must not be reachable from the public route
    expect(saved.orgMappings).toBeUndefined();
  });

  it("a server fault while checking the link is a 500, not 'invalid link'", async () => {
    Onboarding.assertUsable.mockRejectedValue(new Error("SUPPLIER_ONBOARDING_LINK_SECRET (or JWT_SECRET) must be set"));
    const res = mockRes();
    await KYCControllers.createKYCRecord(submit({ company_name: "Acme", onboarding_token: "T" }, { publicKyc: true }), res);
    expect(res.status).toHaveBeenCalledWith(500);
    expect(KYCServices.createKYCRecord).not.toHaveBeenCalled();
  });
});

describe("createKYCRecord on the STAFF route", () => {
  it("never accepts a link number or token from the browser, and does not ask for a link", async () => {
    const res = mockRes();
    await KYCControllers.createKYCRecord(submit({ company_name: "Acme", onboarding_link_sno: 5, onboarding_token: "T" }), res);
    expect(Onboarding.assertUsable).not.toHaveBeenCalled();
    const saved = KYCServices.createKYCRecord.mock.calls[0][0];
    expect(saved).not.toHaveProperty("onboarding_link_sno");
    expect(saved).not.toHaveProperty("onboarding_token");
    expect(res.status).toHaveBeenCalledWith(201);
  });
});

describe("company access on the lists and by-id reads", () => {
  const scope = [{ com_sno: 2 }];
  const asUser = (extra = {}) => ({ hierarchyJson: scope, params: {}, query: {}, ...extra });

  it("KYC Data View and Supplier Status pass the caller's access", async () => {
    KYCServices.getAllKycRecord.mockResolvedValue([]);
    KYCServices.getSupplierStatusList.mockResolvedValue([]);
    await KYCControllers.getAllKYCRecords(asUser(), mockRes());
    await KYCControllers.getSupplierStatusList(asUser(), mockRes());
    expect(KYCServices.getAllKycRecord).toHaveBeenCalledWith(scope);
    expect(KYCServices.getSupplierStatusList).toHaveBeenCalledWith(scope);
  });

  it("a supplier registered for another company is 404 on the timeline, the details, the verification data and the org mappings", async () => {
    KYCServices.assertKycVisible.mockRejectedValue(Object.assign(new Error("Supplier not found"), { statusCode: 404 }));
    for (const [fn, params] of [
      ["getSupplierStatusTimeline", { source: "KYC", id: "5" }],
      ["getSupplierFullDetails", { source: "KYC", id: "5" }],
      ["getVerificationData", { kycId: "5" }],
      ["getKYCOrgMappings", { kycId: "5" }],
    ]) {
      const res = mockRes();
      await KYCControllers[fn](asUser({ params }), res);
      expect(res.status).toHaveBeenCalledWith(404);
      expect(res.json).toHaveBeenCalledWith({ success: false, error: "Supplier not found" });
    }
    expect(KYCServices.getSupplierStatusTimeline).not.toHaveBeenCalled();
    expect(KYCServices.getSupplierFullDetails).not.toHaveBeenCalled();
  });

  it("checks the id against the caller's access before reading it", async () => {
    KYCServices.assertKycVisible.mockResolvedValue();
    KYCServices.getSupplierFullDetails.mockResolvedValue({ basic: { kyc_basic_info_sno: 5 } });
    const res = mockRes();
    await KYCControllers.getSupplierFullDetails(asUser({ params: { source: "KYC", id: "5" } }), res);
    expect(KYCServices.assertKycVisible).toHaveBeenCalledWith(5, scope);
    expect(res.json).toHaveBeenCalledWith({ success: true, data: { basic: { kyc_basic_info_sno: 5 } } });
  });

  it("the service-vendor KYC source has no company link yet, so it is not checked", async () => {
    KYCServices.getSupplierFullDetails.mockResolvedValue({ basic: { x: 1 } });
    await KYCControllers.getSupplierFullDetails(asUser({ params: { source: "SERVICE_KYC", id: "5" } }), mockRes());
    expect(KYCServices.assertKycVisible).not.toHaveBeenCalled();
  });
});
