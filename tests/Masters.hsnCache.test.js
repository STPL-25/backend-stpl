import { jest } from "@jest/globals";

// The database is replaced by a counter of the procedures the repository runs.
const calls = [];
const pool = {
  request: () => ({
    input() {},
    execute: async (name) => {
      calls.push(name);
      return { recordset: name === "sp_nt_GetHsnRecords" ? [{ hsn_code: "4802", hsn_description: "Paper", gst_rate: 12 }] : [] };
    },
  }),
};
jest.unstable_mockModule("../src/Dbconnections/Dbconnections.js", () => ({ initializeDatabase: async () => pool }));
const { default: CommonMasterRepo } = await import("../src/Masters/Repository/CommonMasterRepo.js");

const repo = new CommonMasterRepo();
const loads = () => calls.filter((n) => n === "sp_nt_GetHsnRecords").length;

test("search and list share one load, and an HSN create, update or delete drops it", async () => {
  const [found] = await Promise.all([repo.searchHsnOptions({ q: "paper" }), repo.searchHsnOptions({ q: "48" })]);
  expect(found.items.map((o) => o.value)).toEqual(["4802"]);
  expect(await repo.getAllCommonMasters("HsnMaster")).toHaveLength(1);
  expect(loads()).toBe(1);

  const writes = [
    () => repo.createCommonMaster("HsnMaster", {}),
    () => repo.updateCommonMaster(1, "HsnMaster", {}),
    () => repo.deleteCommonMaster(1, "HsnMaster"),
  ];
  for (const [i, write] of writes.entries()) {
    await write();
    await repo.searchHsnOptions({ q: "paper" });
    expect(loads()).toBe(i + 2);
  }
});
