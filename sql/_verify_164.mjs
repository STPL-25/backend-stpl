// Verifies sql/164 (supplier onboarding links + company-scoped supplier lists).
// The migration is applied INSIDE every transaction below and every transaction is ALWAYS rolled back - nothing is left behind.
//   node sql/_verify_164.mjs            (run from the backend-stpl directory)  -> verify (migration applied inside each tx)
//   node sql/_verify_164.mjs apply      -> COMMITS the migration (only with the user's OK, after the verification passed)
//   node sql/_verify_164.mjs post       -> re-runs the checks against the already-migrated Dev DB
import fs from "node:fs/promises";
import sql from "mssql";
import { configDotenv } from "dotenv";
configDotenv({ quiet: true });
const TARGET = process.env.VERIFY_DB || process.env.DATABASE;
if (TARGET !== "Non_trade_Dev") { console.error("Refusing: not Non_trade_Dev (", TARGET, ")"); process.exit(1); }
const MODE = process.argv[2] || "verify";
const cfg = { user: process.env.DB_USER, password: process.env.DB_USER_PASSWORD, server: process.env.SERVER, database: TARGET,
  port: parseInt(process.env.DB_PORT) || 1433, options: { trustServerCertificate: true }, requestTimeout: 120000, connectionTimeout: 30000, pool: { max: 1, min: 0 } };
const pool = await new sql.ConnectionPool(cfg).connect();
console.log("DB =", TARGET, "| mode =", MODE);
const split = (s) => s.split(/^\s*GO\s*$/gim).map((b) => b.trim()).filter((b) => b && !b.split("\n").every((l) => !l.trim() || l.trim().startsWith("--")));
const batches = split(await fs.readFile(new URL("./164_supplier_onboarding_link.sql", import.meta.url), "utf8"));
const scalar = async (s) => Object.values((await pool.request().query(s)).recordset[0] ?? {})[0];

if (MODE === "apply") {
  const tx = new sql.Transaction(pool); await tx.begin();
  try { for (const b of batches) await new sql.Request(tx).batch(b); await tx.commit(); console.log("COMMITTED sql/164 (", batches.length, "batches )"); }
  catch (e) { try { await tx.rollback(); } catch {} console.log("APPLY FAILED, rolled back:", e.message); process.exit(1); }
  await pool.close(); process.exit(0);
}

let failures = 0;
const check = (label, ok, extra = "") => { console.log(`${ok ? "PASS" : "FAIL"}  ${label}${extra ? "  " + extra : ""}`); if (!ok) failures++; };
const POST = MODE === "post";
const errNo = (e) => e?.number ?? e?.originalError?.info?.number ?? e?.precedingErrors?.[0]?.number;

const GARSONS = 2, SPACE = 1;
// baseline from the live DB, before anything is applied
const before = {
  kyc: await scalar(`SELECT COUNT(*) FROM dbo.kyc_basic_info`),
  statusKyc: POST ? null : (await pool.request().query(`EXEC dbo.sp_nt_GetSupplierStatusList`)).recordset.length,
  vendorsApproved: await scalar(`SELECT COUNT(*) FROM dbo.vw_get_kyc`),
  servicePicker: await scalar(`SELECT COUNT(*) FROM dbo.kyc_basic_info WHERE status='A' AND is_active='Y'`),
  screen: await scalar(`SELECT COUNT(*) FROM dbo.screens WHERE comp='SupplierOnboardingLinkPage'`),
};
console.log("baseline:", JSON.stringify(before));

const kycJson = (extra = {}) => JSON.stringify({
  company_name: "VERIFY 164 SUPPLIER", contact_name: "V", email: "verify164@example.com", mobile_number: "9999999999", business_type: "1",
  is_gst_avail: "false", is_msme_avail: "false", pan_no: "ABCDE1234F", created_by: "", supplier_cat_code: "A",
  addresses: [{ isPrimary: "true", door_no: "1", street: "s", area: "a", city: "c", taluk: "t", state: "TN", pincode: "600001" }],
  bankDetails: [{ isPrimary: "true", ac_holder_name: "V", ac_number: "123", ac_type: "1", ifsc: "SBIN0000001", bank_name: "SBI", bank_branch_name: "b", bank_address: "x" }],
  contacts: [{ isPrimary: "true", ownername: "V", ownerposition: "o", ownermobile: "9999999999", owneremail: "verify164@example.com" }],
  document: "[]", ...extra,
});

async function inTx(name, fn, expectedNo) {
  console.log(`\n── ${name}`);
  const tx = new sql.Transaction(pool); await tx.begin();
  const R = () => new sql.Request(tx);
  const call = async (sp, obj) => { const rq = R(); rq.input("jsonInput", sql.NVarChar(sql.MAX), JSON.stringify(obj)); return (await rq.execute(sp)).recordsets; };
  const exec = async (sp, inputs = {}) => { const rq = R(); for (const [k, [t, v]] of Object.entries(inputs)) rq.input(k, t, v); return (await rq.execute(sp)).recordsets; };
  try {
    if (!POST) for (const b of batches) await new sql.Request(tx).batch(b);
    await fn({ call, exec, q: async (t) => (await R().query(t)).recordset });
    if (expectedNo) check(`${name}: expected error ${expectedNo} but the call succeeded`, false);
  } catch (e) {
    if (!expectedNo) check(`${name}: unexpected error`, false, e.message);
    else { check(`${name}: refused with ${expectedNo}`, errNo(e) === expectedNo, `(got ${errNo(e)})  ${String(e.message).slice(0, 110)}`); }
  } finally { try { await tx.rollback(); } catch {} }
}
const newLink = async (call, extra = {}) => (await call("dbo.sp_nt_SupplierOnboardingLinkCreate", { recipient: "supplier@example.com", companies: [GARSONS], created_by: "KTM1148", hierarchy: [{ com_sno: GARSONS }, { com_sno: SPACE }], ...extra }));

// ── objects ─────────────────────────────────────────────────────────────────────────────────────────────────────────
await inTx("1 objects, screen, quoted identifier", async ({ q }) => {
  const names = ["supplier_onboarding_link", "supplier_onboarding_link_company"];
  for (const n of names) check(`table ${n}`, (await q(`SELECT OBJECT_ID('dbo.${n}','U') id`))[0].id != null);
  for (const n of ["fn_nt_KycVisible", "sp_nt_KycVisibleCheck", "sp_nt_SupplierOnboardingLinkCreate", "sp_nt_SupplierOnboardingLinkOpen", "sp_nt_SupplierOnboardingLinkMarkSent", "sp_nt_SupplierOnboardingLinkRenew", "sp_nt_SupplierOnboardingLinkRevoke", "sp_nt_SupplierOnboardingLinkList"])
    check(`object ${n}`, (await q(`SELECT OBJECT_ID('dbo.${n}') id`))[0].id != null);
  const scr = await q(`SELECT screen_name, group_id, is_active FROM dbo.screens WHERE comp='SupplierOnboardingLinkPage'`);
  check("screen registered once, KYC group, active", scr.length === 1 && scr[0].group_id === 2 && scr[0].is_active === "Y", JSON.stringify(scr));
  const qi = await q(`SELECT OBJECTPROPERTY(OBJECT_ID('dbo.sp_InsertKYCData'),'ExecIsQuotedIdentOn') qi`);
  check("sp_InsertKYCData has QUOTED_IDENTIFIER ON (kyc_basic_info has filtered indexes)", qi[0].qi === 1, `(${qi[0].qi})`);
});

// ── create ──────────────────────────────────────────────────────────────────────────────────────────────────────────
await inTx("2 create: a link for Garsons", async ({ call, q }) => {
  const [l, c] = await newLink(call, { supplier_name: "Acme", note: "n", valid_days: 5 });
  check("one link row, EMAIL, 5 days", l.length === 1 && l[0].channel === "EMAIL" && Math.abs((new Date(l[0].expires_at) - Date.now()) / 864e5 - 5) < 0.5, JSON.stringify(l[0]));
  check("company name resolved", c.length === 1 && c[0].com_sno === GARSONS && /GARSONS/i.test(c[0].com_name), JSON.stringify(c));
  const n = (await q(`SELECT COUNT(*) n FROM dbo.supplier_onboarding_link_company WHERE link_sno=${l[0].link_sno}`))[0].n;
  check("company row stored", n === 1);
});
await inTx("2b create: two companies, duplicates collapsed", async ({ call }) => {
  const [, c] = await newLink(call, { companies: [GARSONS, SPACE, GARSONS] });
  check("two distinct companies", c.length === 2, JSON.stringify(c.map((x) => x.com_sno)));
});
await inTx("2c valid_days is clamped (0 -> 1, 99 -> 30)", async ({ call }) => {
  const [a] = await newLink(call, { valid_days: 0 });
  const [b] = await newLink(call, { valid_days: 99 });
  const d = (x) => (new Date(x[0].expires_at) - Date.now()) / 864e5;
  check("0 days -> about 1", Math.abs(d(a) - 1) < 0.5, d(a).toFixed(2));
  check("99 days -> about 30", Math.abs(d(b) - 30) < 0.5, d(b).toFixed(2));
});
await inTx("3 create: no company", (h) => newLink(h.call, { companies: [] }), 58754);
await inTx("3b create: unknown company", (h) => newLink(h.call, { companies: [987654], hierarchy: [{ com_sno: 987654 }] }), 58755);
await inTx("3c create: company outside the caller's access", (h) => newLink(h.call, { companies: [GARSONS], hierarchy: [{ com_sno: SPACE }] }), 58756);
await inTx("3d create: empty access list blocks everything", (h) => newLink(h.call, { hierarchy: [] }), 58756);
await inTx("3e create: no recipient", (h) => newLink(h.call, { recipient: "  " }), 58752);
await inTx("3f create: bad channel", (h) => newLink(h.call, { channel: "PIGEON" }), 58751);
await inTx("3g create: no sender", (h) => newLink(h.call, { created_by: "" }), 58753);
await inTx("3h create: without hierarchy (internal) is not scope-checked", async ({ call }) => {
  const rs = await call("dbo.sp_nt_SupplierOnboardingLinkCreate", { recipient: "a@b.co", companies: [GARSONS], created_by: "X" });
  check("created", rs[0].length === 1);
});

// ── open / renew / revoke ───────────────────────────────────────────────────────────────────────────────────────────
await inTx("4 open: states", async ({ call, exec, q }) => {
  const [[l]] = await newLink(call);
  const open = async (mark = 0) => exec("dbo.sp_nt_SupplierOnboardingLinkOpen", { link_sno: [sql.Int, l.link_sno], mark_opened: [sql.Bit, mark] });
  let [h, c] = await open(1);
  check("ACTIVE with its company", h[0].state === "ACTIVE" && c.length === 1 && c[0].com_sno === GARSONS);
  await open(1);
  const o = (await q(`SELECT open_count, opened_date FROM dbo.supplier_onboarding_link WHERE link_sno=${l.link_sno}`))[0];
  check("open counted twice, first-open date kept", o.open_count === 2 && o.opened_date != null);
  await q(`UPDATE dbo.supplier_onboarding_link SET expires_at = DATEADD(MINUTE,-1,GETDATE()) WHERE link_sno=${l.link_sno}`);
  [h] = await open(1);
  check("EXPIRED once past its date", h[0].state === "EXPIRED");
  const o2 = (await q(`SELECT open_count FROM dbo.supplier_onboarding_link WHERE link_sno=${l.link_sno}`))[0].open_count;
  check("an expired link is not counted as opened", o2 === 2, `(${o2})`);
  const rs = await exec("dbo.sp_nt_SupplierOnboardingLinkRenew", { link_sno: [sql.Int, l.link_sno], valid_days: [sql.Int, 3] });
  check("renew makes it ACTIVE again", rs[0][0].state === "ACTIVE", JSON.stringify(rs[0][0]));
  const rev = await exec("dbo.sp_nt_SupplierOnboardingLinkRevoke", { link_sno: [sql.Int, l.link_sno], revoked_by: [sql.VarChar(50), "KTM1148"] });
  check("revoke -> REVOKED", rev[0][0].state === "REVOKED");
  [h] = await open(0);
  check("REVOKED shows as such", h[0].state === "REVOKED");
  [h] = await exec("dbo.sp_nt_SupplierOnboardingLinkOpen", { link_sno: [sql.Int, 99999999] });
  check("unknown link = no row", h.length === 0);
});
await inTx("4b renew a revoked link is refused", async ({ call, exec }) => {
  const [[l]] = await newLink(call);
  await exec("dbo.sp_nt_SupplierOnboardingLinkRevoke", { link_sno: [sql.Int, l.link_sno], revoked_by: [sql.VarChar(50), "X"] });
  await exec("dbo.sp_nt_SupplierOnboardingLinkRenew", { link_sno: [sql.Int, l.link_sno], valid_days: [sql.Int, 3] });
}, 58762);
await inTx("4c revoke twice is refused", async ({ call, exec }) => {
  const [[l]] = await newLink(call);
  const r = () => exec("dbo.sp_nt_SupplierOnboardingLinkRevoke", { link_sno: [sql.Int, l.link_sno], revoked_by: [sql.VarChar(50), "X"] });
  await r(); await r();
}, 58762);
await inTx("4d mark sent", async ({ call, exec, q }) => {
  const [[l]] = await newLink(call);
  await exec("dbo.sp_nt_SupplierOnboardingLinkMarkSent", { link_sno: [sql.Int, l.link_sno], sent: [sql.Bit, 1], note: [sql.NVarChar(300), null] });
  await exec("dbo.sp_nt_SupplierOnboardingLinkMarkSent", { link_sno: [sql.Int, l.link_sno], sent: [sql.Bit, 0], note: [sql.NVarChar(300), "smtp down"] });
  const r = (await q(`SELECT sent_status, sent_note, send_count, sent_date FROM dbo.supplier_onboarding_link WHERE link_sno=${l.link_sno}`))[0];
  check("last result N with the reason, one successful send counted, first send date kept", r.sent_status === "N" && r.sent_note === "smtp down" && r.send_count === 1 && r.sent_date != null, JSON.stringify(r));
});

// ── the KYC made from a link ────────────────────────────────────────────────────────────────────────────────────────
await inTx("5 KYC from a Garsons link: companies written, link spent", async ({ call, exec, q }) => {
  const [[l]] = await newLink(call, { companies: [GARSONS] });
  const r = await call("dbo.sp_InsertKYCData", JSON.parse(kycJson({ onboarding_link_sno: l.link_sno })));
  const sno = r[0][0].kyc_basic_info_sno;
  check("KYC created", Number.isInteger(sno), String(sno));
  const cmp = await q(`SELECT com_sno, div_sno, brn_sno, dept_sno, is_primary, is_active, created_by FROM dbo.kyc_cmp_info WHERE kyc_basic_info_sno=${sno}`);
  check("exactly one company row: Garsons, whole company, primary, active", cmp.length === 1 && cmp[0].com_sno === GARSONS && cmp[0].div_sno == null && cmp[0].brn_sno == null && cmp[0].dept_sno == null && cmp[0].is_primary === "Y" && cmp[0].is_active === "Y", JSON.stringify(cmp));
  const lk = (await q(`SELECT status, kyc_basic_info_sno, used_date FROM dbo.supplier_onboarding_link WHERE link_sno=${l.link_sno}`))[0];
  check("link is USED by this KYC", lk.status === "U" && lk.kyc_basic_info_sno === sno && lk.used_date != null, JSON.stringify(lk));

  // visibility
  const vis = async (h) => (await q(`SELECT dbo.fn_nt_KycVisible(${sno}, ${h === null ? "NULL" : `N'${JSON.stringify(h)}'`}) v`))[0].v;
  check("visible to a Garsons user", (await vis([{ com_sno: GARSONS }])) === true);
  check("visible to a Garsons user limited to one division/branch/department of it", (await vis([{ com_sno: GARSONS, div_sno: 5, brn_sno: 7, dept_sno: 9 }])) === true);
  check("NOT visible to a Space Textiles user", (await vis([{ com_sno: SPACE }])) === false);
  check("NOT visible to someone with no company access ([])", (await vis([])) === false);
  check("visible to a user of both", (await vis([{ com_sno: SPACE }, { com_sno: GARSONS }])) === true);
  check("NULL = internal, unfiltered", (await vis(null)) === true);
  const vc = await exec("dbo.sp_nt_KycVisibleCheck", { kyc_basic_info_sno: [sql.Int, sno], HierarchyJson: [sql.NVarChar(sql.MAX), JSON.stringify([{ com_sno: SPACE }])] });
  check("sp_nt_KycVisibleCheck: Space Textiles user -> 0", vc[0][0].visible === false);
  const vc2 = await exec("dbo.sp_nt_KycVisibleCheck", { kyc_basic_info_sno: [sql.Int, sno], HierarchyJson: [sql.NVarChar(sql.MAX), JSON.stringify([{ com_sno: GARSONS }])] });
  check("sp_nt_KycVisibleCheck: Garsons user -> 1", vc2[0][0].visible === true);

  // lists
  const infoFor = async (h) => (await q(`EXEC dbo.sp_get_kyc_info @HierarchyJson = ${h === null ? "NULL" : `N'${JSON.stringify(h)}'`}`));
  check("KYC Data View list: Garsons user sees it", (await infoFor([{ com_sno: GARSONS }])).some((x) => x.kyc_basic_info_sno === sno));
  check("KYC Data View list: Space Textiles user does not", !(await infoFor([{ com_sno: SPACE }])).some((x) => x.kyc_basic_info_sno === sno));
  check("KYC Data View list: legacy (company-less) KYCs still listed to a Space Textiles user", (await infoFor([{ com_sno: SPACE }])).length === before.kyc, `(${(await infoFor([{ com_sno: SPACE }])).length} of ${before.kyc})`);
  check("KYC Data View list: NULL lists everything", (await infoFor(null)).length === before.kyc + 1);

  const statFor = async (h) => (await q(`EXEC dbo.sp_nt_GetSupplierStatusList @HierarchyJson = ${h === null ? "NULL" : `N'${JSON.stringify(h)}'`}`));
  check("Supplier Status: Garsons user sees it", (await statFor([{ com_sno: GARSONS }])).some((x) => x.record_id === sno));
  check("Supplier Status: Space Textiles user does not", !(await statFor([{ com_sno: SPACE }])).some((x) => x.record_id === sno));
  if (!POST) check("Supplier Status: NULL/no param returns what it did before + this one", (await statFor(null)).length === before.statusKyc + 1, `(${(await statFor(null)).length} vs ${before.statusKyc})`);

  // approved lists: approve it first
  await q(`UPDATE dbo.kyc_basic_info SET status='A', is_active='Y' WHERE kyc_basic_info_sno=${sno}`);
  const vend = async (h) => (await q(`EXEC dbo.sp_nt_GetApprovedVendors @HierarchyJson = ${h === null ? "NULL" : `N'${JSON.stringify(h)}'`}`));
  check("Quotation vendor picker: Garsons user sees it", (await vend([{ com_sno: GARSONS }])).some((x) => x.kyc_basic_info_sno === sno));
  check("Quotation vendor picker: Space Textiles user does not", !(await vend([{ com_sno: SPACE }])).some((x) => x.kyc_basic_info_sno === sno));
  check("Quotation vendor picker: no param still returns all approved", (await q(`EXEC dbo.sp_nt_GetApprovedVendors`)).length === before.vendorsApproved + 1);
  const pick = async (h) => (await q(`EXEC dbo.sp_nt_GetApprovedVendorsForServicePicker @jsonInput = ${h === undefined ? "NULL" : `N'${JSON.stringify({ hierarchy: h })}'`}`));
  check("VendorMaster picker: Garsons user sees it", (await pick([{ com_sno: GARSONS }])).some((x) => x.kyc_basic_info_sno === sno));
  check("VendorMaster picker: Space Textiles user does not", !(await pick([{ com_sno: SPACE }])).some((x) => x.kyc_basic_info_sno === sno));
  check("VendorMaster picker: no param = all", (await pick(undefined)).length === before.servicePicker + 1);
  check("VendorMaster picker: [] hides it but keeps company-less suppliers", !(await pick([])).some((x) => x.kyc_basic_info_sno === sno) && (await pick([])).length === before.servicePicker);

  // history list
  const [list] = await call("dbo.sp_nt_SupplierOnboardingLinkList", { ecno: "SOMEONE_ELSE", hierarchy: [{ com_sno: GARSONS }] });
  const row = list.find((x) => x.link_sno === l.link_sno);
  check("link history: a Garsons user sees the link, USED, with the KYC company name + companies JSON", row && row.state === "USED" && row.kyc_company_name === "VERIFY 164 SUPPLIER" && JSON.parse(row.companies)[0].com_sno === GARSONS, JSON.stringify(row)?.slice(0, 200));
  const [list2] = await call("dbo.sp_nt_SupplierOnboardingLinkList", { ecno: "SOMEONE_ELSE", hierarchy: [{ com_sno: SPACE }] });
  check("link history: a Space Textiles user does not see a Garsons link", !list2.some((x) => x.link_sno === l.link_sno));
  const [list3] = await call("dbo.sp_nt_SupplierOnboardingLinkList", { ecno: "KTM1148", hierarchy: [{ com_sno: SPACE }] });
  check("link history: the sender always sees their own link", list3.some((x) => x.link_sno === l.link_sno));
});

await inTx("5b a second KYC from the same link is refused, and nothing is left behind", async ({ call, q }) => {
  const [[l]] = await newLink(call);
  await call("dbo.sp_InsertKYCData", JSON.parse(kycJson({ onboarding_link_sno: l.link_sno })));
  await call("dbo.sp_InsertKYCData", JSON.parse(kycJson({ onboarding_link_sno: l.link_sno, company_name: "VERIFY 164 SECOND" })));
}, 50000);
await inTx("5c an expired link cannot make a KYC", async ({ call, q }) => {
  const [[l]] = await newLink(call);
  await q(`UPDATE dbo.supplier_onboarding_link SET expires_at = DATEADD(MINUTE,-1,GETDATE()) WHERE link_sno=${l.link_sno}`);
  await call("dbo.sp_InsertKYCData", JSON.parse(kycJson({ onboarding_link_sno: l.link_sno })));
}, 50000);
await inTx("5d a revoked link cannot make a KYC", async ({ call, exec }) => {
  const [[l]] = await newLink(call);
  await exec("dbo.sp_nt_SupplierOnboardingLinkRevoke", { link_sno: [sql.Int, l.link_sno], revoked_by: [sql.VarChar(50), "X"] });
  await call("dbo.sp_InsertKYCData", JSON.parse(kycJson({ onboarding_link_sno: l.link_sno })));
}, 50000);
await inTx("5e a KYC without a link is unchanged: no company rows, visible to everyone", async ({ call, q }) => {
  const r = await call("dbo.sp_InsertKYCData", JSON.parse(kycJson()));
  const sno = r[0][0].kyc_basic_info_sno;
  const n = (await q(`SELECT COUNT(*) n FROM dbo.kyc_cmp_info WHERE kyc_basic_info_sno=${sno}`))[0].n;
  check("no kyc_cmp_info row", n === 0);
  check("visible to a user with no company access too", (await q(`SELECT dbo.fn_nt_KycVisible(${sno}, N'[]') v`))[0].v === true);
});
await inTx("5f link for two companies -> two rows, first primary", async ({ call, q }) => {
  const [[l]] = await newLink(call, { companies: [SPACE, GARSONS] });
  const r = await call("dbo.sp_InsertKYCData", JSON.parse(kycJson({ onboarding_link_sno: l.link_sno })));
  const sno = r[0][0].kyc_basic_info_sno;
  const cmp = await q(`SELECT com_sno, is_primary FROM dbo.kyc_cmp_info WHERE kyc_basic_info_sno=${sno} ORDER BY com_sno`);
  check("two company rows", cmp.length === 2, JSON.stringify(cmp));
  check("exactly one is primary", cmp.filter((c) => c.is_primary === "Y").length === 1);
  const vis = async (h) => (await q(`SELECT dbo.fn_nt_KycVisible(${sno}, N'${JSON.stringify(h)}') v`))[0].v;
  check("visible to Space Textiles and to Garsons", (await vis([{ com_sno: SPACE }])) && (await vis([{ com_sno: GARSONS }])));
  check("not visible to a third company", !(await vis([{ com_sno: 3 }])));
});

// ── what must NOT change ────────────────────────────────────────────────────────────────────────────────────────────
await inTx("6 untouched: sp_get_kyc_approval still lists by approver only (no company filter)", async ({ call, q }) => {
  const [[l]] = await newLink(call, { companies: [GARSONS] });
  const r = await call("dbo.sp_InsertKYCData", JSON.parse(kycJson({ onboarding_link_sno: l.link_sno })));
  const sno = r[0][0].kyc_basic_info_sno;
  const ap = (await q(`SELECT approver_ecno FROM dbo.kyc_basic_info WHERE kyc_basic_info_sno=${sno}`))[0].approver_ecno;
  if (!ap) { console.log("      (no first-stage approver configured on this DB - skipped)"); return; }
  const rows = await q(`EXEC dbo.sp_get_kyc_approval @Ecno = '${ap}'`);
  check("the assigned approver still sees the Garsons-only KYC", rows.some((x) => x.kyc_basic_info_sno === sno));
});

console.log(failures ? `\n${failures} CHECK(S) FAILED` : "\nALL CHECKS PASSED");
await pool.close();
process.exit(failures ? 1 : 0);
