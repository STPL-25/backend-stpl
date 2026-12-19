// Behaviour checks for 195, all inside the caller's transaction (rolled back in dry mode).
const lit = (v) => (v == null ? "NULL" : `N'${String(v).replace(/'/g, "''")}'`);
export async function runTests({ q, run, check, expectErr, sql, tx }) {
  const exec = async (name, inputs = {}, outputs = {}) => {
    const r = new sql.Request(tx);
    for (const [k, v] of Object.entries(inputs)) r.input(k, v);
    for (const [k, t] of Object.entries(outputs)) r.output(k, t);
    return r.execute(name);
  };
  const today = new Date().toISOString().slice(0, 10);
  const plus = (d) => new Date(Date.now() + d * 864e5).toISOString().slice(0, 10);
  const scopeFor = async (entity, variant) => {
    const rows = await q(`SELECT TOP 25 wt.workflow_types_id, wt.com_sno, wt.div_sno, wt.brn_sno, wt.dept_sno
      FROM workflow_types wt JOIN approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
      WHERE awm.entity_type = dbo.fn_resolve_approval_entity('${entity}', '${variant}') AND wt.is_active='Y' AND awm.is_active='Y'
        AND EXISTS (SELECT 1 FROM dbo.workflow_stage s WHERE s.workflow_types_id = wt.workflow_types_id AND s.is_active='Y') ORDER BY wt.workflow_types_id DESC`);
    for (const s of rows) {
      const a = await q(`SELECT TOP 1 JSON_VALUE(s2.value,'$.approver_ecno') a FROM vw_workflow_stages ws CROSS APPLY OPENJSON(ws.stages_json) s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value,'$.stage_order_json')) s2 WHERE ws.workflow_types_id=${s.workflow_types_id} AND s.[key]='0' AND s2.[key]='0'`);
      if (a[0]?.a) return s;
    }
    return null;
  };
  const ecno = (await q("SELECT TOP 1 ecno FROM vw_verified_employees"))[0]?.ecno;
  const priority = (await q("SELECT TOP 1 priority_sno FROM dbo.pr_basic_info WHERE priority_sno IS NOT NULL ORDER BY pr_basic_sno DESC"))[0]?.priority_sno;
  const prod = (await q("SELECT TOP 1 prod_sno, prod_name, uom_sno FROM dbo.product_master WHERE uom_sno IS NOT NULL ORDER BY prod_sno"))[0];
  const prod2 = (await q("SELECT TOP 1 prod_sno FROM dbo.product_master WHERE uom_sno IS NOT NULL AND prod_sno <> " + prod.prod_sno + " ORDER BY prod_sno"))[0];
  const svc = (await q("SELECT TOP 1 service_sno, service_name FROM dbo.service_master WHERE is_active='Y' ORDER BY service_sno"))[0];
  const vendor = (await q("SELECT TOP 1 kyc_basic_info_sno v FROM dbo.kyc_basic_info WHERE status='A' AND ISNULL(is_active,'Y')='Y' ORDER BY kyc_basic_info_sno"))[0]?.v;
  check("test inputs found", !!(ecno && priority && prod && prod2 && svc && vendor));

  // ── B. Vendor-driven: product + service line, lr_no ───────────────────────
  const vdScope = await scopeFor("PurchaseRequisition", "VENDOR_DRIVEN");
  check("a Vendor-driven workflow scope exists", !!vdScope, JSON.stringify(vdScope));
  if (vdScope) {
    const basic = (lr) => ({ com_sno: vdScope.com_sno, div_sno: vdScope.div_sno, brn_sno: vdScope.brn_sno, dept_sno: vdScope.dept_sno,
      req_date: today, required_date: plus(3), priority_sno: priority, vendor_sno: vendor, payment_cycle_days: 15, purpose: "ZZ_195", attachment: "x.pdf", created_by: ecno, ...(lr ? { lr_no: lr } : {}) });
    const lines = [
      { prod_sno: prod.prod_sno, prod_name: prod.prod_name, unit_sno: prod.uom_sno, qty: 2, rate: 10, discount_pct: 0, gst_pct: 5 },
      { prod_sno: null, service_sno: svc.service_sno, prod_name: svc.service_name, unit_sno: prod.uom_sno, qty: 1, rate: 50, discount_pct: 0, gst_pct: 18 },
    ];
    let r = await exec("usp_InsertVendorDrivenPurchaseRequest", { jsonInput: JSON.stringify({ basicInfo: basic("LR-195"), items: lines }) }, { pr_no: sql.VarChar(20) });
    const prSno = r.recordset[0].pr_basic_sno;
    check("vendor-driven PR with a product + a service line is saved", r.recordset[0].items_inserted === 2, JSON.stringify(r.recordset[0]));
    const items = await q(`SELECT prod_sno, service_sno, item_type FROM pr_item_details WHERE pr_basic_sno=${prSno} ORDER BY pr_item_sno`);
    check("service line stores prod_sno NULL + service_sno", items[1].prod_sno == null && items[1].service_sno === svc.service_sno && items[0].service_sno == null, JSON.stringify(items));
    const info = await q(`SELECT lr_no FROM pr_vendor_driven_info WHERE pr_basic_sno=${prSno}`);
    check("lr_no stored on the vendor-driven info", info[0]?.lr_no === "LR-195", JSON.stringify(info));
    const vw = await q(`SELECT lr_no FROM vw_PR_Basic_Info WHERE pr_basic_sno=${prSno}`);
    check("vw_PR_Basic_Info returns lr_no", vw[0]?.lr_no === "LR-195", JSON.stringify(vw[0]));
    r = await exec("usp_InsertVendorDrivenPurchaseRequest", { jsonInput: JSON.stringify({ basicInfo: basic(null), items: [lines[0]] }) }, { pr_no: sql.VarChar(20) });
    const noLr = (await q(`SELECT lr_no FROM pr_vendor_driven_info WHERE pr_basic_sno=${r.recordset[0].pr_basic_sno}`))[0];
    check("lr_no is optional (old payload still saves, lr_no NULL)", noLr && noLr.lr_no == null);
    // PO from the PR carries the service line as a SERVICE section line
    await run(`UPDATE pr_basic_info SET status='A' WHERE pr_basic_sno=${prSno}`);
    try {
      const po = await exec("sp_nt_CreateVendorDrivenPOFromPR", { jsonInput: JSON.stringify({ pr_basic_sno: prSno, created_by: ecno }) });
      const poSno = po.recordset[0].po_basic_sno;
      const pl = await q(`SELECT prod_sno, service_sno, po_section, prod_name FROM po_item_details WHERE po_basic_sno=${poSno} ORDER BY po_item_sno`);
      check("PO from vendor-driven PR: product = MATERIAL, service = SERVICE with service_sno", pl.length === 2 && pl[0].po_section === "MATERIAL" && pl[1].po_section === "SERVICE" && pl[1].service_sno === svc.service_sno, JSON.stringify(pl));
    } catch (e) { check("PO from vendor-driven PR", false, e.message); }
  }

  // ── C. Quotation: items added at quotation time ───────────────────────────
  const prScope = await scopeFor("PurchaseRequisition", "NORMAL");
  const poScope = await scopeFor("PurchaseOrder", "STANDARD");
  if (prScope && poScope) {
    const pr = await exec("usp_InsertPurchaseRequest", { jsonInput: JSON.stringify({
      basicInfo: { com_sno: prScope.com_sno, div_sno: prScope.div_sno, brn_sno: prScope.brn_sno, dept_sno: prScope.dept_sno, req_date: today, required_date: plus(7), priority_sno: priority, purpose: "ZZ_195", requisition_type: "purchase" },
      ecno, items: [{ prod_sno: String(prod.prod_sno), unit_sno: String(prod.uom_sno), qty: 2, item_type: "product" }] }) }, { pr_no: sql.VarChar(20) });
    const prNo = pr.output.pr_no;
    const prSno = (await q(`SELECT pr_basic_sno FROM pr_basic_info WHERE pr_no=${lit(prNo)}`))[0].pr_basic_sno;
    const orig = (await q(`SELECT pr_item_sno, prod_sno, qty, unit FROM pr_item_details WHERE pr_basic_sno=${prSno}`))[0];
    const mk = (extra) => JSON.stringify({ pr_basic_sno: prSno, pr_no: prNo, vendor_sno: vendor, quotation_ref_no: "ZZ195", quotation_date: today, valid_upto: plus(30), created_by: ecno,
      com_sno: poScope.com_sno, div_sno: poScope.div_sno, brn_sno: poScope.brn_sno, dept_sno: poScope.dept_sno, payment_terms: "Net 30", delivery_days: 5,
      items: [{ pr_item_sno: orig.pr_item_sno, prod_sno: orig.prod_sno, qty: orig.qty, unit: orig.unit, unit_price: 100, discount_pct: 0, tax_pct: 18, total_amount: 200, delivery_days: 5 }, ...extra] });
    const extra = [
      { prod_sno: prod2.prod_sno, qty: 3, unit: prod.uom_sno, unit_price: 40, discount_pct: 0, tax_pct: 18, total_amount: 120, delivery_days: 5 },
      { service_sno: svc.service_sno, qty: 1, unit: prod.uom_sno, unit_price: 500, discount_pct: 0, tax_pct: 18, total_amount: 500, delivery_days: 5 },
    ];
    await exec("sp_nt_CreateSupplierQuotation", { jsonInput: mk(extra) });
    const sq = (await q(`SELECT TOP 1 sq_basic_sno FROM supplier_quotation_info WHERE pr_basic_sno=${prSno} ORDER BY sq_basic_sno DESC`))[0];
    check("quotation with 2 added items is created", !!sq);
    const qi = await q(`SELECT i.pr_item_sno, i.prod_sno, p.service_sno, p.item_type, p.remarks FROM supplier_quotation_items i LEFT JOIN pr_item_details p ON p.pr_item_sno=i.pr_item_sno WHERE i.sq_basic_sno=${sq.sq_basic_sno} ORDER BY i.sq_item_sno`);
    check("every quotation item now points at a requisition line", qi.length === 3 && qi.every((x) => x.pr_item_sno != null), JSON.stringify(qi));
    check("added product line: item_type product, 'Added at quotation'", qi[1]?.item_type === "product" && qi[1].remarks === "Added at quotation");
    check("added service line: item_type service + service_sno, prod_sno NULL", qi[2]?.item_type === "service" && qi[2].service_sno === svc.service_sno && qi[2].prod_sno == null);
    const prLines = (await q(`SELECT COUNT(*) n FROM pr_item_details WHERE pr_basic_sno=${prSno}`))[0].n;
    check("the requisition now has 3 lines (1 original + 2 added)", prLines === 3);
    // a plain quotation (no added items) behaves exactly as before
    await exec("sp_nt_CreateSupplierQuotation", { jsonInput: mk([]).replace('"ZZ195"', '"ZZ195B"') });
    check("a quotation without added items adds no requisition line", (await q(`SELECT COUNT(*) n FROM pr_item_details WHERE pr_basic_sno=${prSno}`))[0].n === 3);
    // edit: add one more item to the pending quotation
    try {
      const upd = JSON.parse(mk(extra.slice(0, 1)));
      upd.sq_basic_sno = sq.sq_basic_sno; upd.modified_by = ecno;
      upd.items = [...upd.items.slice(0, 1), ...qi.slice(1).map((x, i) => ({ pr_item_sno: x.pr_item_sno, prod_sno: x.prod_sno ?? undefined, qty: i ? 1 : 3, unit: prod.uom_sno, unit_price: 40, discount_pct: 0, tax_pct: 18, total_amount: 40, delivery_days: 5 })),
        { prod_sno: orig.prod_sno, qty: 1, unit: prod.uom_sno, unit_price: 9, discount_pct: 0, tax_pct: 18, total_amount: 9, delivery_days: 5 }];
      await exec("sp_nt_UpdateSupplierQuotation", { jsonInput: JSON.stringify(upd) });
      check("editing a pending quotation can add another item (requisition now 4 lines)", (await q(`SELECT COUNT(*) n FROM pr_item_details WHERE pr_basic_sno=${prSno}`))[0].n === 4);
    } catch (e) { check("edit quotation add item", false, e.message); }
  } else check("PR/PO scopes for the quotation test", false);

  // ── A. GRN rate ─────────────────────────────────────────────────────────────
  const ge = (await q(`SELECT TOP 1 g.gate_entry_sno, g.po_basic_sno, (SELECT vendor_sno FROM po_request_info r WHERE r.po_basic_sno=g.po_basic_sno) vendor_sno FROM nt_gate_entry g WHERE g.status='In'
      AND (SELECT COUNT(*) FROM po_item_details i WHERE i.po_basic_sno=g.po_basic_sno AND i.agreed_unit_price>0)>0 ORDER BY g.gate_entry_sno DESC`))[0];
  if (ge) {
    const pit = await q(`SELECT TOP 1 po_item_sno, prod_sno, qty, agreed_unit_price, unit_name FROM po_item_details WHERE po_basic_sno=${ge.po_basic_sno} AND agreed_unit_price>0 ORDER BY po_item_sno`);
    const p = pit[0];
    const grn = (rate) => JSON.stringify({ gate_entry_sno: ge.gate_entry_sno, po_basic_sno: ge.po_basic_sno, vendor_sno: ge.vendor_sno, received_date: today, doc_ref_no: "ZZ195", invoice_date: today,
      invoice_amount: 100, invoice_doc_url: "x.pdf", created_by: ecno, items: [{ po_item_sno: p.po_item_sno, prod_sno: p.prod_sno, prod_name: "x", ordered_qty: p.qty, received_qty: 1, rejected_qty: 0, unit_name: p.unit_name, condition: "Good", invoice_qty: 1, invoice_uom: p.unit_name, ...(rate == null ? {} : { unit_price: rate }) }] });
    const lower = Math.max(0, Number(p.agreed_unit_price) - 1);
    await exec("sp_nt_CreateGRN", { jsonInput: grn(lower) });
    let row = (await q(`SELECT TOP 1 received_unit_price FROM grn_item_details WHERE po_item_sno=${p.po_item_sno} ORDER BY grn_item_sno DESC`))[0];
    check("GRN stores a LOWER rate in received_unit_price", Number(row?.received_unit_price) === lower, JSON.stringify({ po: p.agreed_unit_price, row }));
    await exec("sp_nt_CreateGRN", { jsonInput: grn(null) });
    row = (await q(`SELECT TOP 1 received_unit_price FROM grn_item_details WHERE po_item_sno=${p.po_item_sno} ORDER BY grn_item_sno DESC`))[0];
    check("GRN with no rate (old client) takes the PO rate", Number(row?.received_unit_price) === Number(p.agreed_unit_price), JSON.stringify(row));
    // LAST: a rate above the PO rate is refused. The procedure's own ROLLBACK ends the outer transaction too.
    if (process.env.MODE !== "commit") {
      await expectErr("GRN rate above the PO rate is refused (53302)", () => exec("sp_nt_CreateGRN", { jsonInput: grn(Number(p.agreed_unit_price) + 5) }), /53302|cannot be higher/);
    }
  } else check("a gate entry awaiting GRN exists for the GRN test", false);
}
