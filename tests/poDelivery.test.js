import { jest } from "@jest/globals";

const sendPOGeneratedEmail = jest.fn();
const sendPOGeneratedWhatsApp = jest.fn();
jest.unstable_mockModule("../src/Utils/Notify/notifyClient.js", () => ({ sendPOGeneratedEmail, sendPOGeneratedWhatsApp }));
const { resolvePoDelivery, sendPoToSupplier } = await import("../src/Utils/Notify/poDelivery.js");

const base = { email: "kyc@acme.example", mobile_number: "9876543210" };
const payloads = { email: { poNo: "P1" }, whatsapp: { poNo: "P1" } };
beforeEach(() => { jest.clearAllMocks(); sendPOGeneratedEmail.mockResolvedValue({ sent: true }); sendPOGeneratedWhatsApp.mockResolvedValue({ sent: true }); });

describe("PO delivery follows the supplier's KYC choice", () => {
  it("no choice = e-mail to the KYC address (the old behaviour)", async () => {
    const r = await sendPoToSupplier({ contact: base, ...payloads });
    expect(sendPOGeneratedEmail).toHaveBeenCalledWith(expect.objectContaining({ to: "kyc@acme.example" }));
    expect(sendPOGeneratedWhatsApp).not.toHaveBeenCalled();
    expect(r).toMatchObject({ channel: "EMAIL", sent: true });
  });
  it("e-mail uses the PO e-mail when one was given", async () => {
    await sendPoToSupplier({ contact: { ...base, po_channel: "EMAIL", po_email: "orders@acme.example" }, ...payloads });
    expect(sendPOGeneratedEmail).toHaveBeenCalledWith(expect.objectContaining({ to: "orders@acme.example" }));
  });
  it("WhatsApp goes only by WhatsApp, to the PO mobile else the KYC mobile", async () => {
    await sendPoToSupplier({ contact: { ...base, po_channel: "WHATSAPP", po_mobile: "9123456780" }, ...payloads });
    expect(sendPOGeneratedWhatsApp).toHaveBeenCalledWith(expect.objectContaining({ to: "9123456780" }));
    await sendPoToSupplier({ contact: { ...base, po_channel: "WHATSAPP" }, ...payloads });
    expect(sendPOGeneratedWhatsApp).toHaveBeenLastCalledWith(expect.objectContaining({ to: "9876543210" }));
    expect(sendPOGeneratedEmail).not.toHaveBeenCalled();
  });
  it("SMS is stored but not sendable yet: e-mail is used and the result says so", async () => {
    const r = await sendPoToSupplier({ contact: { ...base, po_channel: "SMS" }, ...payloads });
    expect(resolvePoDelivery({ ...base, po_channel: "SMS" })).toMatchObject({ requested: "SMS", channel: "EMAIL" });
    expect(r).toMatchObject({ channel: "EMAIL", requested: "SMS", sent: true });
    expect(r.reason).toMatch(/SMS is not set up/);
  });
  it("a failed or impossible send reports why and never throws", async () => {
    sendPOGeneratedWhatsApp.mockResolvedValue({ sent: false, reason: "gateway down" });
    expect(await sendPoToSupplier({ contact: { ...base, po_channel: "WHATSAPP" }, ...payloads })).toMatchObject({ sent: false, reason: "gateway down" });
    expect(await sendPoToSupplier({ contact: { po_channel: "WHATSAPP" }, ...payloads })).toMatchObject({ sent: false, reason: expect.stringMatching(/mobile/) });
    sendPOGeneratedEmail.mockRejectedValue(new Error("boom"));
    expect(await sendPoToSupplier({ contact: base, ...payloads })).toMatchObject({ sent: false, reason: "boom" });
  });
});
