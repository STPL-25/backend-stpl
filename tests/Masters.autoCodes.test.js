import { describe, it, expect } from "@jest/globals";
import {
  AUTO_CODE_MASTERS,
  codeBaseFromName,
  nextNameCode,
  nextSeqCode,
  assignAutoCodes,
  runExclusive,
} from "../src/Masters/validation/autoCodes.js";
import { validateMasterCreate } from "../src/Masters/validation/masterValidation.js";

describe("codeBaseFromName", () => {
  it("uses initials for several words and the first letters for one", () => {
    expect(codeBaseFromName("Sri Kumaran Textiles", 3)).toBe("SKT");
    expect(codeBaseFromName("Spacetex", 3)).toBe("SPA");
    expect(codeBaseFromName("Raw Materials", 3)).toBe("RM");
    expect(codeBaseFromName("  --  ", 3)).toBe("");
  });
});

describe("nextNameCode", () => {
  it("adds a number when the code is taken, case-insensitively", () => {
    expect(nextNameCode("Spacetex", new Set(), { len: 3, maxLen: 5 })).toBe("SPA");
    expect(nextNameCode("Spacetex", new Set(["SPA"]), { len: 3, maxLen: 5 })).toBe("SPA2");
    expect(nextNameCode("Spacetex", new Set(["SPA", "SPA2"]), { len: 3, maxLen: 5 })).toBe("SPA3");
  });
  it("never exceeds the column width", () => {
    const taken = new Set(["ABCD", "ABCD2", "ABC3"]);
    const code = nextNameCode("Abcd", taken, { len: 4, maxLen: 5 });
    expect(code.length).toBeLessThanOrEqual(5);
    expect(taken.has(code)).toBe(false);
  });
});

describe("nextSeqCode", () => {
  const cfg = { head: "DEPT", digits: 3, maxLen: 50 };
  it("starts at 001 and continues after the highest used number", () => {
    expect(nextSeqCode([], cfg)).toBe("DEPT001");
    expect(nextSeqCode(["DEPT001", "dept007", "HR", "DEPT002"], cfg)).toBe("DEPT008");
  });
  it("fits a CHAR(5) column for UOM", () => {
    expect(nextSeqCode([], AUTO_CODE_MASTERS.UomMaster)).toBe("UM001");
    expect(nextSeqCode(["UM999"], AUTO_CODE_MASTERS.UomMaster)).toBe("");
  });
});

describe("assignAutoCodes", () => {
  it("replaces whatever the client sent and keeps rows of one import distinct", () => {
    const rows = [
      { div_name: "Spacetex", div_prefix: "HAND" },
      { div_name: "Spacetex Exports" },
      { div_name: "Spacetex" },
    ];
    expect(assignAutoCodes("DivisionMaster", rows, ["SPA "])).toBeNull();
    expect(rows.map((r) => r.div_prefix)).toEqual(["SPA2", "SE", "SPA3"]);
  });
  it("numbers sequential codes one after another", () => {
    const rows = [{ dept_name: "HR" }, { dept_name: "Stores" }];
    assignAutoCodes("DeptMaster", rows, ["DEPT004"]);
    expect(rows.map((r) => r.dept_code)).toEqual(["DEPT005", "DEPT006"]);
  });
  it("leaves other masters alone and reports a name with no letters", () => {
    const row = { hsn_code: "1234" };
    expect(assignAutoCodes("HsnMaster", row, [])).toBeNull();
    expect(row).toEqual({ hsn_code: "1234" });
    expect(assignAutoCodes("DivisionMaster", { div_name: "***" }, [])).toMatch(/div_prefix/);
  });
});

describe("required-field check", () => {
  it("no longer asks the client for a generated code", () => {
    const { valid, errors } = validateMasterCreate("DeptMaster", { com_sno: 1, div_sno: 1, brn_sno: 1, dept_name: "HR" });
    expect(errors).toEqual([]);
    expect(valid).toBe(true);
    expect(validateMasterCreate("DivisionMaster", { div_name: "A", div_type: "X", com_sno: 1 }).valid).toBe(true);
  });
});

describe("runExclusive", () => {
  it("runs tasks of one key one at a time, even when one fails", async () => {
    const order = [];
    const slow = runExclusive("k", async () => { order.push("a-start"); await new Promise((r) => setTimeout(r, 20)); order.push("a-end"); throw new Error("boom"); });
    const next = runExclusive("k", async () => { order.push("b"); return 2; });
    await expect(slow).rejects.toThrow("boom");
    await expect(next).resolves.toBe(2);
    expect(order).toEqual(["a-start", "a-end", "b"]);
  });
});
