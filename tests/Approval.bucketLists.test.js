// Service Agreement / Service PO / Special Agreement (sql/181) and Purchase Requisition / Purchase Order / KYC (sql/182) approver lists -
// the Pending / Approved / Rejected view.
// The stored procedures hold the real rules (covered by a transactional dry run); these tests pin the HTTP + service layer around
// them: ?view=all is what switches the list from "waiting on me" to "everything I am involved in", the caller's company scope is
// always sent with it, and the old call is unchanged.
import { describe, it, expect, jest, beforeEach } from "@jest/globals";
import ServiceAgreementController from "../src/ServiceAgreement/controllers/ServiceAgreement.controller.js";
import ServiceAgreementService from "../src/ServiceAgreement/services/ServiceAgreement.service.js";
import ServicePoController from "../src/ServicePo/controllers/ServicePo.controller.js";
import ServicePoService from "../src/ServicePo/services/ServicePo.service.js";
import SpecialAgreementController from "../src/SpecialAgreement/controllers/SpecialAgreement.controller.js";
import SpecialAgreementService from "../src/SpecialAgreement/services/SpecialAgreement.service.js";
import PRController from "../src/PR/controllers/PR.controller.js";
import PRService from "../src/PR/services/PR.service.js";
import POController from "../src/PO/controllers/PO.controller.js";
import POService from "../src/PO/services/PO.service.js";
import KYCControllers from "../src/Kyc/controllers/Kyc.controller.js";
import KYCServices from "../src/Kyc/services/Kyc.service.js";
import { mockRes } from "./setup.js";

const HIER = [{ com_sno: 1, div_sno: 1, brn_sno: 1 }];
const req = (query = {}, extra = {}) => ({ user_ecno: "KTM1148", query, hierarchyJson: HIER, ...extra });

describe.each([
  ["Service Agreement", ServiceAgreementController, "getServiceAgreementsForApproval", ServiceAgreementService],
  ["Service PO", ServicePoController, "getServicePoCyclesForApproval", ServicePoService],
  ["Special Agreement", SpecialAgreementController, "listForApproval", SpecialAgreementService],
])("%s approver list - controller", (_name, Controller, method, Service) => {
  const spyName = method === "listForApproval" ? "listForApproval" : method;
  let svc;
  beforeEach(() => {
    jest.restoreAllMocks();
    svc = jest.spyOn(Service, spyName).mockResolvedValue([{ bucket: "P", awaiting_me: true }]);
  });

  it("without a view it still asks for what is waiting on the user (no scope sent)", async () => {
    const res = mockRes();
    await Controller[method](req(), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", undefined);
    expect(res.json).toHaveBeenCalledWith({ success: true, data: [{ bucket: "P", awaiting_me: true }] });
  });

  it("?view=all asks for everything the user is involved in, with their company scope", async () => {
    const res = mockRes();
    await Controller[method](req({ view: "all" }), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", { view: "all", hierarchy: HIER });
  });

  it("?view=all with no scope resolved sends an EMPTY scope (never null: fail-closed)", async () => {
    const res = mockRes();
    await Controller[method](req({ view: "all" }, { hierarchyJson: undefined }), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", { view: "all", hierarchy: [] });
  });

  it("any other view value is ignored", async () => {
    const res = mockRes();
    await Controller[method](req({ view: "everything" }), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", undefined);
  });

  it("is unauthorized without a session user", async () => {
    const res = mockRes();
    await Controller[method](req({ view: "all" }, { user_ecno: undefined }), res);
    expect(res.status).toHaveBeenCalledWith(401);
    expect(svc).not.toHaveBeenCalled();
  });
});

describe("Special Agreement approver list - service", () => {
  let list;
  beforeEach(() => {
    jest.restoreAllMocks();
    list = jest.spyOn(SpecialAgreementService.repo, "list").mockResolvedValue([{ special_agreement_sno: 3, items_json: "[]", history_json: null, bucket: "A" }]);
  });

  it("the old call asks the procedure for the approver's pending list", async () => {
    await SpecialAgreementService.listForApproval("KTM1148");
    expect(list).toHaveBeenCalledWith({ approver_ecno: "KTM1148" });
  });

  it("view = all sends the user, their scope and a limit - and no approver filter", async () => {
    const rows = await SpecialAgreementService.listForApproval("KTM1148", { view: "all", hierarchy: HIER });
    expect(list).toHaveBeenCalledWith({ view: "all", ecno: "KTM1148", hierarchy: HIER, limit: 300 });
    expect(rows[0]).toMatchObject({ special_agreement_sno: 3, bucket: "A", items: [], history: [] });
  });
});

describe("Service Agreement / Service PO approver list - service", () => {
  beforeEach(() => jest.restoreAllMocks());

  it("Service Agreement: the scope reaches the repository", async () => {
    const repo = jest.spyOn(ServiceAgreementService.repo, "getServiceAgreementsForApproval").mockResolvedValue([]);
    await ServiceAgreementService.getServiceAgreementsForApproval("KTM1148", { view: "all", hierarchy: HIER });
    expect(repo).toHaveBeenCalledWith("KTM1148", { view: "all", hierarchy: HIER });
  });

  it("Service PO: the scope reaches the repository", async () => {
    const repo = jest.spyOn(ServicePoService.repo, "getServicePoCyclesForApproval").mockResolvedValue([]);
    await ServicePoService.getServicePoCyclesForApproval("KTM1148", { view: "all", hierarchy: HIER });
    expect(repo).toHaveBeenCalledWith("KTM1148", { view: "all", hierarchy: HIER });
  });
});

// ── sql/182: Purchase Requisition, Purchase Order, KYC ───────────────────────
// PR and PO take the scope as the 2nd argument (as they always did) and the view as an options object; KYC takes one scope object.
describe.each([
  ["Purchase Requisition", PRController, "getPrRecords", PRService, "getPrRecords"],
  ["Purchase Order", POController, "getPoRecords", POService, "getPoRecords"],
])("%s approver list - controller", (_name, Controller, method, Service, serviceMethod) => {
  let svc;
  beforeEach(() => {
    jest.restoreAllMocks();
    jest.spyOn(console, "log").mockImplementation(() => {});
    svc = jest.spyOn(Service, serviceMethod).mockResolvedValue([{ bucket: "P", awaiting_me: true }]);
  });

  it("without a view it still asks for what is waiting on the user", async () => {
    const res = mockRes();
    await Controller[method](req(), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", HIER, undefined);
    expect(res.json).toHaveBeenCalledWith({ success: true, data: [{ bucket: "P", awaiting_me: true }] });
  });

  it("?view=all asks for everything the user is involved in, still with their company scope", async () => {
    const res = mockRes();
    await Controller[method](req({ view: "all" }), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", HIER, { view: "all" });
  });

  it("any other view value is ignored", async () => {
    const res = mockRes();
    await Controller[method](req({ view: "everything" }), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", HIER, undefined);
  });
});

describe("Purchase Requisition / Purchase Order approver list - service", () => {
  beforeEach(() => jest.restoreAllMocks());

  it("PR: the view reaches the repository next to the scope", async () => {
    const repo = jest.spyOn(PRService.PRRepository, "getPrRecords").mockResolvedValue([]);
    await PRService.getPrRecords("KTM1148", HIER, { view: "all" });
    expect(repo).toHaveBeenCalledWith("KTM1148", HIER, { view: "all" });
  });

  it("PO: the view reaches the repository next to the scope", async () => {
    const repo = jest.spyOn(POService.PORepository, "getPoRecords").mockResolvedValue([]);
    await POService.getPoRecords("KTM1148", HIER, { view: "all" });
    expect(repo).toHaveBeenCalledWith("KTM1148", HIER, { view: "all" });
  });
});

describe("KYC approver list", () => {
  let svc;
  beforeEach(() => {
    jest.restoreAllMocks();
    jest.spyOn(console, "log").mockImplementation(() => {});
    svc = jest.spyOn(KYCServices, "getPendingApprovals").mockResolvedValue([{ bucket: "A" }]);
  });

  it("without a view it still asks for what is waiting on the user (no scope sent)", async () => {
    const res = mockRes();
    await KYCControllers.getPendingApprovals(req(), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", undefined);
    expect(res.json).toHaveBeenCalledWith({ success: true, data: [{ bucket: "A" }], count: 1 });
  });

  it("?view=all asks for everything the user is involved in, with their company scope", async () => {
    const res = mockRes();
    await KYCControllers.getPendingApprovals(req({ view: "all" }), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", { view: "all", hierarchy: HIER });
  });

  it("?view=all with no scope resolved sends an EMPTY scope (never null: fail-closed)", async () => {
    const res = mockRes();
    await KYCControllers.getPendingApprovals(req({ view: "all" }, { hierarchyJson: undefined }), res);
    expect(svc).toHaveBeenCalledWith("KTM1148", { view: "all", hierarchy: [] });
  });

  it("the service hands the scope to the repository", async () => {
    jest.restoreAllMocks();
    const repo = jest.spyOn(KYCServices.kycRepository, "getPendingApprovals").mockResolvedValue([]);
    await KYCServices.getPendingApprovals("KTM1148", { view: "all", hierarchy: HIER });
    expect(repo).toHaveBeenCalledWith("KTM1148", { view: "all", hierarchy: HIER });
  });
});
