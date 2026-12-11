// 173 - Services in the PR "Product" field, carried through RFQ -> quotation -> PO.
//
// WHY A PATCH MODULE AND NOT A PLAIN .sql FILE
//   These 15 objects are live in two databases (Non_trade_Dev and Non_Trade = production) whose copies differ
//   slightly (e.g. Non_Trade's sp_nt_ApproveSupplierQuotation carries a 2026-10-13 hotfix that Dev lacks). A
//   `CREATE OR ALTER` of one database's text onto the other would silently revert that hotfix. So each object is
//   patched IN PLACE: the live definition is read from the target database, the exact fragments below are replaced
//   (every replacement asserts it matched exactly the expected number of times) and the result is applied with
//   CREATE OR ALTER. `_apply_173.mjs` does the apply; it also writes the resulting SQL and a rollback script.
//
// THE MODEL (nothing new is stored except what already exists)
//   A service line on a PR is   pr_item_details: prod_sno = NULL, service_sno = <service_master id>, item_type = 'service'.
//   Everything downstream (rfq_item, rfq_response_item, supplier_quotation_items) already keeps `pr_item_sno` and a
//   NULLABLE `prod_sno`, so a service line travels with prod_sno = NULL and its service is looked up through
//   pr_item_sno. Every screen's JSON keeps the same shape: where a product name/code was returned, a service line now
//   returns the SERVICE name/code in the same `prod_name` / `prod_code` column, so no screen needs a new column.
//   On the PO, a service line becomes po_item_details(prod_sno NULL, service_sno, po_section='SERVICE') - the
//   convention the Service-PO code already uses.
//
// NOT covered (still product-only, by design of this change): Gate Entry / GRN / inventory / invoice matching.

const norm = (s) => s.replace(/\r\n/g, "\n");

/** Replace `re` in `def`, asserting the number of matches. */
function sub(def, re, replacement, expect, label) {
  const flags = re.flags.includes("g") ? re.flags : re.flags + "g";
  const rx = new RegExp(re.source, flags);
  const n = (def.match(rx) || []).length;
  if (n !== expect) throw new Error(`patch "${label}": expected ${expect} match(es), found ${n}`);
  return def.replace(rx, typeof replacement === "function" ? replacement : () => replacement);
}

const ID = String.raw`(?:dbo\.)?`;

/**
 * Rewrites plain select-list items `ALIAS.col` (followed by a comma or the end of the line) that sit in def[from, to)
 * into `replacement`. An occurrence already inside a function call such as COALESCE(...) is left alone; a sub-select
 * `(SELECT ...` does not count as a function call.
 */
function renameSelectItem(def, alias, col, replacement, from, to) {
  const rx = new RegExp(String.raw`\b${alias}\.${col}(?=\s*,|[ \t]*\n)`, "g");
  let out = "", last = 0, m;
  while ((m = rx.exec(def)) !== null) {
    if (m.index < from || m.index >= to) continue;
    const lineStart = def.lastIndexOf("\n", m.index) + 1;
    const prefix = def.slice(lineStart, m.index);
    const stack = [];
    for (let i = 0; i < prefix.length; i++) {
      if (prefix[i] === "(") stack.push(i);
      else if (prefix[i] === ")") stack.pop();
    }
    if (stack.length && !/^\s*SELECT\b/i.test(prefix.slice(stack[stack.length - 1] + 1))) continue;
    out += def.slice(last, m.index) + replacement;
    last = m.index + m[0].length;
  }
  return out + def.slice(last);
}

/**
 * Turns `INNER|LEFT JOIN [dbo.]product_master PM ON PM.prod_sno = ROW.prod_sno` into a LEFT JOIN followed by the
 * service lookup through ROW.pr_item_sno, and makes the select-list `PM.prod_name` / `PM.prod_code` that PRECEDE that
 * join (back to `state.from`, the end of the previously patched join) fall back to the service's name / code.
 * `n` keeps the helper aliases unique when one procedure needs the pattern more than once.
 */
function withServiceFallback(def, { pm, row, n, label }, state = { from: 0 }) {
  const joinRe = new RegExp(
    String.raw`(?:INNER|LEFT)\s+JOIN\s+${ID}product_master\s+${pm}\s+ON\s+(?:${pm}\.prod_sno\s*=\s*${row}\.prod_sno|${row}\.prod_sno\s*=\s*${pm}\.prod_sno)`, "gi");
  const found = [...def.matchAll(joinRe)];
  if (found.length !== 1) throw new Error(`patch "${label}": expected 1 product_master join for ${pm}/${row}, found ${found.length}`);
  const sp = `svcp${n}`, sm = `svcm${n}`;
  // rename first (it only touches text before the join, so the join keeps its position... but lengths change)
  let joinAt = found[0].index;
  const before = def.length;
  def = renameSelectItem(def, pm, "prod_name", `COALESCE(${pm}.prod_name, ${sm}.service_name) AS prod_name`, state.from, joinAt);
  joinAt += def.length - before;
  const before2 = def.length;
  def = renameSelectItem(def, pm, "prod_code", `COALESCE(${pm}.prod_code, ${sm}.service_code) AS prod_code`, state.from, joinAt);
  joinAt += def.length - before2;
  const block =
    `LEFT JOIN dbo.product_master ${pm} ON ${pm}.prod_sno = ${row}.prod_sno\n` +
    `            LEFT JOIN dbo.pr_item_details ${sp} ON ${sp}.pr_item_sno = ${row}.pr_item_sno AND ${sp}.service_sno IS NOT NULL\n` +
    `            LEFT JOIN dbo.service_master ${sm} ON ${sm}.service_sno = ${sp}.service_sno`;
  joinRe.lastIndex = joinAt;
  const again = joinRe.exec(def);
  if (!again || again.index !== joinAt) throw new Error(`patch "${label}": lost the join position after renaming`);
  def = def.slice(0, joinAt) + block + def.slice(joinAt + again[0].length);
  state.from = joinAt + block.length;
  return def;
}

// A PR line is valid when it is a product line (numeric prod_sno + unit) OR a service line (service_sno + unit).
const LINE_OK_PRODUCT = `(JSON_VALUE(value, '$.prod_sno') IS NOT NULL
               AND JSON_VALUE(value, '$.prod_sno') != ''
               AND TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NOT NULL)`;
const LINE_OK_SERVICE = `(TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL
               AND TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT) IS NOT NULL)`;

export const PATCHES = {
  // ── 1. PR creation ────────────────────────────────────────────────────────────────────────────────────────────
  usp_InsertPurchaseRequest(def) {
    // header guard + the insert's WHERE use the same 4-line filter
    const filter = /WHERE\s+JSON_VALUE\(value,\s*'\$\.prod_sno'\)\s+IS NOT NULL\s+AND\s+JSON_VALUE\(value,\s*'\$\.prod_sno'\)\s*!=\s*''\s+AND\s+JSON_VALUE\(value,\s*'\$\.unit_sno'\)\s+IS NOT NULL\s+AND\s+JSON_VALUE\(value,\s*'\$\.unit_sno'\)\s*!=\s*''/i;
    def = sub(def, filter,
      `WHERE (${LINE_OK_PRODUCT}
               OR ${LINE_OK_SERVICE})
              AND JSON_VALUE(value, '$.unit_sno')  IS NOT NULL
              AND JSON_VALUE(value, '$.unit_sno')  != ''`, 2, "usp_InsertPurchaseRequest line filter");
    def = sub(def, /THROW 50005, 'At least one valid item \(prod_sno\+unit_sno\) is required\.', 1;/,
      `THROW 50005, 'At least one valid item (product or service, with a unit) is required.', 1;`, 1, "usp_InsertPurchaseRequest 50005 text");
    // column list: add service_sno after item_type
    def = sub(def, /\[pr_prod_file\],\s*\[item_type\],/, `[pr_prod_file], [item_type], [service_sno],`, 1, "usp_InsertPurchaseRequest column list");
    // values: prod_sno must not choke on a service's composite option id; item_type + service_sno
    def = sub(def, /NULLIF\(JSON_VALUE\(value,\s*'\$\.prod_sno'\),\s*''\),/,
      `TRY_CAST(NULLIF(JSON_VALUE(value, '$.prod_sno'), '') AS INT),`, 1, "usp_InsertPurchaseRequest prod_sno value");
    def = sub(def, /ISNULL\(NULLIF\(JSON_VALUE\(value,\s*'\$\.item_type'\),\s*''\),\s*'product'\),/,
      `CASE WHEN TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL THEN 'service'
                 ELSE ISNULL(NULLIF(JSON_VALUE(value, '$.item_type'), ''), 'product') END,
            CASE WHEN TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL
                 THEN TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT) END,`, 1, "usp_InsertPurchaseRequest item_type/service_sno values");
    return def;
  },

  // ── 2. PR display ─────────────────────────────────────────────────────────────────────────────────────────────
  vw_PR_Basic_Info(def) {
    // already LEFT JOINs product_master pm and service_master sm; only the two columns need the fallback
    def = renameSelectItem(def, "pm", "prod_name", "COALESCE(pm.prod_name, sm.service_name) AS prod_name", 0, def.length);
    def = renameSelectItem(def, "pm", "prod_code", "COALESCE(pm.prod_code, sm.service_code) AS prod_code", 0, def.length);
    if ((def.match(/COALESCE\(pm\.prod_name, sm\.service_name\)/g) || []).length !== 1) throw new Error("vw_PR_Basic_Info: expected exactly one prod_name select item");
    if ((def.match(/COALESCE\(pm\.prod_code, sm\.service_code\)/g) || []).length !== 1) throw new Error("vw_PR_Basic_Info: expected exactly one prod_code select item");
    return def;
  },

  sp_get_pr_details(def) {
    return withServiceFallback(def, { pm: "pm", row: "pid", n: 1, label: "sp_get_pr_details" });
  },

  // ── 3. Purchase screen list ───────────────────────────────────────────────────────────────────────────────────
  sp_nt_GetApprovedPRsForPurchase(def) {
    def = withServiceFallback(def, { pm: "pm", row: "pid", n: 1, label: "sp_nt_GetApprovedPRsForPurchase" });
    // let the screen know which lines are services (extra keys are ignored by existing code)
    def = sub(def, /pid\.prod_sno,\s*\n(\s*)COALESCE\(pm\.prod_name/, (m, ind) => `pid.prod_sno,\n${ind}pid.service_sno,\n${ind}pid.item_type,\n${ind}COALESCE(pm.prod_name`, 1, "sp_nt_GetApprovedPRsForPurchase service keys");
    return def;
  },

  // ── 4. RFQ ────────────────────────────────────────────────────────────────────────────────────────────────────
  sp_nt_CreateRfq(def) {
    return sub(def,
      /IF EXISTS \(SELECT 1 FROM @items WHERE qty IS NULL OR qty <= 0 OR prod_sno IS NULL\) THROW 53109, N'Every item needs a product and a quantity above zero\.', 1;/,
      `IF EXISTS (SELECT 1 FROM @items i WHERE i.qty IS NULL OR i.qty <= 0
                  OR (i.prod_sno IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.pr_item_details p WHERE p.pr_item_sno = i.pr_item_sno AND p.service_sno IS NOT NULL)))
        THROW 53109, N'Every item needs a product or service and a quantity above zero.', 1;`, 1, "sp_nt_CreateRfq validation");
  },
  sp_nt_GetRfqsForPR(def) {
    return withServiceFallback(def, { pm: "pm", row: "ri", n: 1, label: "sp_nt_GetRfqsForPR" });
  },
  sp_nt_GetRfqEmailPayload(def) {
    return withServiceFallback(def, { pm: "pm", row: "ri", n: 1, label: "sp_nt_GetRfqEmailPayload" });
  },
  sp_nt_GetRfqDetailForSupplier(def) {
    return withServiceFallback(def, { pm: "pm", row: "ri", n: 1, label: "sp_nt_GetRfqDetailForSupplier" });
  },
  sp_nt_GetRfqResponseVersions(def) {
    return withServiceFallback(def, { pm: "pm", row: "ri", n: 1, label: "sp_nt_GetRfqResponseVersions" });
  },

  // ── 5. Quotation ──────────────────────────────────────────────────────────────────────────────────────────────
  sp_nt_GetSupplierQuotations(def) {
    return withServiceFallback(def, { pm: "pm", row: "sqi", n: 1, label: "sp_nt_GetSupplierQuotations" });
  },
  sp_nt_GetQuotationsForApproval(def) {
    const st = { from: 0 };
    def = withServiceFallback(def, { pm: "pm", row: "pid", n: 1, label: "sp_nt_GetQuotationsForApproval (PR lines)" }, st);
    def = withServiceFallback(def, { pm: "pm2", row: "sid", n: 2, label: "sp_nt_GetQuotationsForApproval (quotation lines)" }, st);
    return def;
  },

  // ── 6. PO ─────────────────────────────────────────────────────────────────────────────────────────────────────
  sp_get_po_details_for_approval(def) {
    // two SELECTs re-use alias pm (PR lines: pid, then quotation lines: sid); each pass only rewrites its own select list
    const st = { from: 0 };
    def = withServiceFallback(def, { pm: "pm", row: "pid", n: 1, label: "sp_get_po_details_for_approval (PR lines)" }, st);
    def = withServiceFallback(def, { pm: "pm", row: "sid", n: 2, label: "sp_get_po_details_for_approval (quotation lines)" }, st);
    return def;
  },
  sp_nt_GetPODetailForSupplier(def) {
    def = sub(def, /LEFT JOIN dbo\.product_master pm ON pm\.prod_sno = i\.prod_sno/,
      `LEFT JOIN dbo.product_master pm ON pm.prod_sno = i.prod_sno
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = i.service_sno`, 1, "sp_nt_GetPODetailForSupplier join");
    return sub(def, /COALESCE\(NULLIF\(LTRIM\(RTRIM\(i\.prod_name\)\), ''\), pm\.prod_name\)/,
      `COALESCE(NULLIF(LTRIM(RTRIM(i.prod_name)), ''), pm.prod_name, svcm1.service_name)`, 1, "sp_nt_GetPODetailForSupplier name");
  },
  sp_nt_ApproveSupplierQuotation(def) {
    // 5c: the PO lines. A line whose PR line is a service becomes a SERVICE-section line carrying service_sno.
    def = sub(def, /po_basic_sno, pr_item_sno, prod_sno, specification,\s*\n\s*qty, unit, agreed_unit_price, discount_pct, tax_pct,\s*\n\s*total_cost, net_cost, remarks, po_section,/,
      `po_basic_sno, pr_item_sno, prod_sno, service_sno, specification,
    qty, unit, agreed_unit_price, discount_pct, tax_pct,
    total_cost, net_cost, remarks, po_section,`, 1, "ApproveSupplierQuotation po_item_details columns");
    def = sub(def, /@po_basic_sno,\s*\n\s*sid\.pr_item_sno,\s*\n\s*sid\.prod_sno,\s*\n\s*sid\.specification,/,
      `@po_basic_sno,
    sid.pr_item_sno,
    sid.prod_sno,
    svl.service_sno,
    sid.specification,`, 1, "ApproveSupplierQuotation po_item_details values");
    def = sub(def, /sid\.remarks,\s*\n\s*'MATERIAL',/,
      `sid.remarks,
    CASE WHEN svl.service_sno IS NOT NULL AND sid.prod_sno IS NULL THEN 'SERVICE' ELSE 'MATERIAL' END,`, 1, "ApproveSupplierQuotation po_section");
    def = sub(def, /FROM supplier_quotation_items sid\s*\n\s*CROSS APPLY \(/,
      `FROM supplier_quotation_items sid
LEFT JOIN dbo.pr_item_details svl ON svl.pr_item_sno = sid.pr_item_sno AND svl.service_sno IS NOT NULL
CROSS APPLY (`, 1, "ApproveSupplierQuotation service lookup");
    // the response JSON: show the service name where a product name would be
    def = sub(def, /LEFT JOIN product_master pm\s+ON pm\.prod_sno = pid\.prod_sno/,
      `LEFT JOIN product_master pm     ON pm.prod_sno = pid.prod_sno
            LEFT JOIN service_master svcm1  ON svcm1.service_sno = pid.service_sno`, 1, "ApproveSupplierQuotation response join");
    def = renameSelectItem(def, "pm", "prod_name", "COALESCE(pm.prod_name, svcm1.service_name) AS prod_name", 0, def.length);
    def = renameSelectItem(def, "pm", "prod_code", "COALESCE(pm.prod_code, svcm1.service_code) AS prod_code", 0, def.length);
    if ((def.match(/svcm1\.service_name\) AS prod_name/g) || []).length !== 1) throw new Error("ApproveSupplierQuotation: expected exactly one prod_name select item");
    if ((def.match(/svcm1\.service_code\) AS prod_code/g) || []).length !== 1) throw new Error("ApproveSupplierQuotation: expected exactly one prod_code select item");
    return def;
  },
  sp_nt_CreatePOFromQuotation(def) {
    def = sub(def, /po_basic_sno, pr_item_sno, prod_sno, prod_name,/, `po_basic_sno, pr_item_sno, prod_sno, service_sno, po_section, prod_name,`, 1, "CreatePOFromQuotation columns");
    def = sub(def, /TRY_CAST\(JSON_VALUE\(item\.value, '\$\.prod_sno'\) AS INT\),\s*\n/,
      `TRY_CAST(JSON_VALUE(item.value, '$.prod_sno') AS INT),
            svl.service_sno,
            CASE WHEN svl.service_sno IS NOT NULL AND TRY_CAST(JSON_VALUE(item.value, '$.prod_sno') AS INT) IS NULL THEN 'SERVICE' END,
`, 1, "CreatePOFromQuotation values");
    def = sub(def, /FROM OPENJSON\(@jsonInput, '\$\.items'\) AS item;/,
      `FROM OPENJSON(@jsonInput, '$.items') AS item
        LEFT JOIN dbo.pr_item_details svl
               ON svl.pr_item_sno = TRY_CAST(JSON_VALUE(item.value, '$.pr_item_sno') AS INT) AND svl.service_sno IS NOT NULL;`, 1, "CreatePOFromQuotation from");
    return def;
  },
};

export const PATCH_ORDER = Object.keys(PATCHES);
export const patchDefinition = (name, def) => PATCHES[name](norm(def));
