import { describe, expect, it } from "@jest/globals";
import { bankNameMismatches, namesMatch } from "../src/Kyc/validation/nameMatch.js";

describe("KYC bank holder name match", () => {
  it("ignores case, punctuation, M/S and company suffixes", () => {
    expect(namesMatch("M/S. Sri Krishna Traders Pvt. Ltd.", "SRI KRISHNA TRADERS")).toBe(true);
    expect(namesMatch("SRIKRISHNA TRADERS", "Sri Krishna Traders")).toBe(true);
  });

  it("rejects a different party or a lone shared word", () => {
    expect(namesMatch("RAMESH KUMAR", "ABC TRADERS")).toBe(false);
    expect(namesMatch("ABC", "ABC TRADERS")).toBe(false);
  });

  it("reports accounts matching none of legal / trade / company name", () => {
    const info = { legal_name: "ABC TRADERS PRIVATE LIMITED", trade_name: "ABC Stores" };
    const { bad } = bankNameMismatches(
      [{ ac_holder_name: "ABC STORES" }, { ac_holder_name: "RAMESH KUMAR" }, { ac_holder_name: "" }],
      info
    );
    expect(bad).toEqual([{ index: 1, holder: "RAMESH KUMAR" }]);
  });
});
