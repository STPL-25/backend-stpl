import { jest } from "@jest/globals";

const info = {
  dispatch_type: "S", po_no: "SVO-2026-0001", po_date: "2026-12-26", required_date: "2027-01-05", qty: 1, rate_amount: 1000,
  service_name: "Rent", vendor_name: "Acme", vendor_email: "a@acme.example", agreement_no: "AG-1", agreement_sno: 1,
};
const header = { po_no: "SVO-2026-0001", po_date: "2026-12-26", com_name: "Test Company", vendor_name: "Acme (Traders)", terms_conditions: "1. Pay.\n2. Deliver." };
const items = [{ item_name: "Rent", qty: 1, unit_name: "Month", unit_price: 1000, tax_pct: 18, total_cost: 1000, net_cost: 1180 }];

const repo = {
  getServicePoDispatchInfo: jest.fn(),
  getServicePoPdfData: jest.fn(),
  getPoVendorSno: jest.fn(),
  getVendorContact: jest.fn(),
  logPOSentToSupplier: jest.fn(),
};
const sendPoToSupplier = jest.fn();
const storePOPdf = jest.fn();
const recordPoSend = jest.fn();

jest.unstable_mockModule("../src/ServiceAgreement/repository/ServiceAgreement.repository.js", () => ({
  default: class { constructor() { return repo; } },
}));
jest.unstable_mockModule("../src/PurchaseTeam/services/PurchaseTeam.service.js", () => ({ default: { storePOPdf, recordPoSend } }));
jest.unstable_mockModule("../src/Utils/Notify/notifyClient.js", () => ({
  createInAppNotification: jest.fn().mockResolvedValue({ sent: true }),
  notifySupplier: jest.fn().mockResolvedValue({ sent: true }),
}));
jest.unstable_mockModule("../src/Utils/Notify/poDelivery.js", () => ({ sendPoToSupplier }));
jest.unstable_mockModule("../src/Utils/ImagesUpload/fileAccess.js", () => ({ signFileUrl: (url) => url && `${url}?sig=x` }));

const { buildServicePoPdf } = await import("../src/ServiceAgreement/services/servicePoPdf.js");
const { dispatchServicePo } = await import("../src/ServiceAgreement/services/ServicePoDispatch.service.js");

beforeEach(() => {
  jest.clearAllMocks();
  repo.getServicePoDispatchInfo.mockResolvedValue(info);
  repo.getServicePoPdfData.mockResolvedValue({ header, items });
  repo.getPoVendorSno.mockResolvedValue(5);
  repo.getVendorContact.mockResolvedValue({ po_channel: "WHATSAPP", mobile_number: "9876543210" });
  sendPoToSupplier.mockResolvedValue({ sent: true });
  storePOPdf.mockResolvedValue("https://app.example/dwl/po.pdf");
});

describe("Service PO PDF", () => {
  it("is a PDF whose cross-reference offsets point at its objects", () => {
    const { buffer, totalAmount } = buildServicePoPdf(header, items);
    const pdf = buffer.toString("latin1");
    expect(pdf.startsWith("%PDF-1.4")).toBe(true);
    expect(totalAmount).toBe(1180);
    const xref = Number(pdf.match(/startxref\n(\d+)/)[1]);
    expect(pdf.slice(xref, xref + 4)).toBe("xref");
    [...pdf.slice(xref).matchAll(/^(\d{10}) 00000 n /gm)].forEach((m, i) =>
      expect(pdf.slice(Number(m[1])).startsWith(`${i + 1} 0 obj`)).toBe(true));
    expect(pdf).toContain("(Acme \\(Traders\\))");
  });

  it("runs onto more pages when the lines do not fit one", () => {
    const { buffer } = buildServicePoPdf(header, Array(80).fill(items[0]));
    expect(Number(buffer.toString("latin1").match(/\/Count (\d+)/)[1])).toBeGreaterThan(1);
  });

  it("goes to WhatsApp as a signed link and to e-mail as an attachment, with the total including GST", async () => {
    await dispatchServicePo(9);
    const sent = sendPoToSupplier.mock.calls[0][0];
    expect(sent.whatsapp).toMatchObject({ pdfUrl: "https://app.example/dwl/po.pdf?sig=x", pdfFilename: "SVO-2026-0001.pdf", totalAmount: "1180.00" });
    expect(Buffer.isBuffer(sent.email.pdfBuffer)).toBe(true);
    expect(storePOPdf).toHaveBeenCalledWith(expect.objectContaining({ po_basic_sno: 9, po_no: "SVO-2026-0001" }));
  });

  it("logs where the PO went, with the stored (unsigned) PDF URL", async () => {
    await dispatchServicePo(9);
    expect(recordPoSend).toHaveBeenCalledWith(expect.objectContaining({ po_basic_sno: 9, po_pdf_url: "https://app.example/dwl/po.pdf" }));
  });

  it("writes no 'sent to supplier' history when the send fails", async () => {
    sendPoToSupplier.mockResolvedValue({ sent: false, channel: "WHATSAPP", reason: "no number" });
    await dispatchServicePo(9);
    expect(recordPoSend).toHaveBeenCalledWith(expect.objectContaining({ sent: false, channel: "WHATSAPP" }));
    expect(repo.logPOSentToSupplier).not.toHaveBeenCalled();
  });

  it("still sends the PO, without a PDF, when the PDF cannot be made", async () => {
    repo.getServicePoPdfData.mockRejectedValue(new Error("no such procedure"));
    jest.spyOn(console, "error").mockImplementation(() => {});
    await dispatchServicePo(9);
    const sent = sendPoToSupplier.mock.calls[0][0];
    expect(sent.whatsapp.pdfUrl).toBeUndefined();
    expect(sent.whatsapp.totalAmount).toBe("1000.00");
    expect(repo.logPOSentToSupplier).toHaveBeenCalled();
  });
});
