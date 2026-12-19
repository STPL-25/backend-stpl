// 195 - four requests, patched IN PLACE (same reason as 173: Dev and Non_Trade copies of these procedures differ,
// so each live definition is read from the target database, exact fragments are replaced with an assertion on the
// match count, and the result is applied with CREATE OR ALTER).
//
//  A. GRN rate           sp_nt_CreateGRN stores the rate keyed on the GRN line in grn_item_details.received_unit_price
//                        (column already existed; inventory already costs stock from it). The rate may be LOWER than the
//                        PO rate, never higher (error 53302). An old client that sends no rate gets the PO rate.
//  B. Vendor-driven      usp_InsertVendorDrivenPurchaseRequest accepts a service line (prod_sno empty + service_sno) exactly
//     services + LR no   like the regular PR does, and a header lr_no (new pr_vendor_driven_info.lr_no, shown through
//                        vw_PR_Basic_Info). sp_nt_CreateVendorDrivenPOFromPR turns a service line into a SERVICE po line.
//  C. Quotation items    new sp_nt_AddPrLinesForQuotation: a quotation item that has no pr_item_sno but names a product or a
//                        service is added to the requisition as a new pr_item_details line ("Added at quotation") and the item
//                        gets that pr_item_sno - so every later step (compare, approval, PO) sees an ordinary requisition line.
//                        sp_nt_CreateSupplierQuotation / sp_nt_UpdateSupplierQuotation call it inside their own transaction.

const norm = (s) => s.replace(/\r\n/g, "\n");

function once(def, from, to, label, expect = 1) {
  const parts = def.split(from);
  if (parts.length - 1 !== expect) throw new Error(`patch "${label}": expected ${expect} match(es), found ${parts.length - 1}`);
  return parts.join(to);
}

export const ADD_PR_LINES_PROC = `CREATE OR ALTER PROCEDURE dbo.sp_nt_AddPrLinesForQuotation
    @pr_no      VARCHAR(50),
    @created_by NVARCHAR(50),
    @items      NVARCHAR(MAX) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @rows TABLE (idx INT PRIMARY KEY, prod_sno INT, service_sno INT, qty DECIMAL(18,4), unit INT,
                         spec VARCHAR(1000), unit_price DECIMAL(18,4));

    INSERT INTO @rows (idx, prod_sno, service_sno, qty, unit, spec, unit_price)
    SELECT TRY_CAST([key] AS INT),
           TRY_CAST(NULLIF(JSON_VALUE(value, '$.prod_sno'), '') AS INT),
           TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT),
           TRY_CAST(JSON_VALUE(value, '$.qty') AS DECIMAL(18,4)),
           TRY_CAST(NULLIF(JSON_VALUE(value, '$.unit'), '') AS INT),
           LEFT(NULLIF(JSON_VALUE(value, '$.specification'), ''), 1000),
           ISNULL(TRY_CAST(JSON_VALUE(value, '$.unit_price') AS DECIMAL(18,4)), 0)
    FROM OPENJSON(@items)
    WHERE TRY_CAST(NULLIF(JSON_VALUE(value, '$.pr_item_sno'), '') AS INT) IS NULL;

    IF NOT EXISTS (SELECT 1 FROM @rows) RETURN;   -- every item already belongs to the requisition

    DECLARE @pr_basic_sno INT;
    SELECT TOP 1 @pr_basic_sno = pr_basic_sno FROM dbo.pr_basic_info WHERE pr_no = @pr_no;
    IF @pr_basic_sno IS NULL THROW 52130, N'The requisition for this quotation was not found.', 1;

    IF EXISTS (SELECT 1 FROM @rows WHERE (prod_sno IS NULL AND service_sno IS NULL) OR ISNULL(qty, 0) <= 0 OR unit IS NULL)
        THROW 52131, N'An item added at quotation needs a product or a service, a quantity above zero and a unit.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE prod_sno IS NOT NULL AND service_sno IS NOT NULL)
        THROW 52132, N'An item added at quotation is either a product or a service, not both.', 1;

    DECLARE @idx INT, @new_sno INT;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT idx FROM @rows ORDER BY idx;
    OPEN c;
    FETCH NEXT FROM c INTO @idx;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        INSERT INTO dbo.pr_item_details
            (pr_no, pr_basic_sno, prod_sno, service_sno, qty, unit, est_cost, total_cost, remarks, specification,
             item_type, is_active, created_by, created_date)
        SELECT @pr_no, @pr_basic_sno, r.prod_sno, r.service_sno, r.qty, r.unit, r.unit_price, r.unit_price * r.qty,
               'Added at quotation', ISNULL(r.spec, ''),
               CASE WHEN r.prod_sno IS NULL THEN 'service' ELSE 'product' END, 'Y', @created_by, GETDATE()
        FROM @rows r WHERE r.idx = @idx;
        SET @new_sno = SCOPE_IDENTITY();
        SET @items = JSON_MODIFY(@items, '$[' + CAST(@idx AS VARCHAR(10)) + '].pr_item_sno', @new_sno);
        FETCH NEXT FROM c INTO @idx;
    END
    CLOSE c; DEALLOCATE c;
END`;

const CALL_ADD_LINES = (prNoExpr, byExpr) => `        -- Items added at quotation time (no requisition line yet) become requisition lines first.
        DECLARE @sq_items_json NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.items');
        EXEC dbo.sp_nt_AddPrLinesForQuotation @pr_no = ${prNoExpr}, @created_by = ${byExpr}, @items = @sq_items_json OUTPUT;
        SET @jsonInput = JSON_MODIFY(@jsonInput, '$.items', JSON_QUERY(@sq_items_json));

`;

export const PATCHES = {
  // ── A. GRN rate ────────────────────────────────────────────────────────────
  sp_nt_CreateGRN(def) {
    def = norm(def);
    def = once(def, "invoice_qty DECIMAL(18,2), invoice_uom VARCHAR(50), pending_before DECIMAL(18,2), hold DECIMAL(18,2)\n        );",
      "invoice_qty DECIMAL(18,2), invoice_uom VARCHAR(50), unit_price DECIMAL(18,2), pending_before DECIMAL(18,2), hold DECIMAL(18,2)\n        );", "grn @lines cols");
    def = once(def, "unit_name, condition, hsn_code, remarks, warehouse_location_sno, invoice_qty, invoice_uom)\n        SELECT",
      "unit_name, condition, hsn_code, remarks, warehouse_location_sno, invoice_qty, invoice_uom, unit_price)\n        SELECT", "grn @lines insert cols");
    def = once(def, "invoice_qty, NULLIF(LTRIM(RTRIM(invoice_uom)), '')\n        FROM OPENJSON(@items)",
      "invoice_qty, NULLIF(LTRIM(RTRIM(invoice_uom)), ''), unit_price\n        FROM OPENJSON(@items)", "grn select");
    def = once(def, "invoice_uom VARCHAR(50) '$.invoice_uom'\n        );",
      "invoice_uom VARCHAR(50) '$.invoice_uom', unit_price DECIMAL(18,2) '$.unit_price'\n        );", "grn openjson");
    // the rate check sits right after the PO-membership check
    def = once(def, "        UPDATE l SET\n            pending_before = CASE",
`        -- The GRN rate may be lowered from the PO rate, never raised above it.
        IF EXISTS (
            SELECT 1 FROM @lines l JOIN dbo.po_item_details rpi ON rpi.po_item_sno = l.po_item_sno
            WHERE l.unit_price IS NOT NULL AND rpi.agreed_unit_price IS NOT NULL AND l.unit_price > rpi.agreed_unit_price + 0.005
        )
            THROW 53302, 'The GRN rate cannot be higher than the PO rate - it can only be reduced.', 1;

        UPDATE l SET
            pending_before = CASE`, "grn rate check");
    def = once(def, "            invoice_qty, invoice_uom, shortage_qty, excess_qty, hold_qty, excess_status,\n            created_by, created_date, is_active\n        )",
      "            invoice_qty, invoice_uom, shortage_qty, excess_qty, hold_qty, excess_status,\n            received_unit_price,\n            created_by, created_date, is_active\n        )", "grn insert cols");
    def = once(def, "            CASE WHEN l.hold > 0 THEN 'Pending Approval' END,\n            @created_by, GETDATE(), 'Y'\n        FROM @lines l\n        LEFT JOIN dbo.warehouse_location_master wl ON wl.location_sno = l.warehouse_location_sno",
      "            CASE WHEN l.hold > 0 THEN 'Pending Approval' END,\n            COALESCE(l.unit_price, gpi.agreed_unit_price),\n            @created_by, GETDATE(), 'Y'\n        FROM @lines l\n        LEFT JOIN dbo.po_item_details gpi ON gpi.po_item_sno = l.po_item_sno\n        LEFT JOIN dbo.warehouse_location_master wl ON wl.location_sno = l.warehouse_location_sno", "grn insert select");
    return def;
  },

  // ── B. Vendor-driven: services + LR no ─────────────────────────────────────
  usp_InsertVendorDrivenPurchaseRequest(def) {
    def = norm(def);
    def = once(def, "        @attachment         NVARCHAR(500) = NULLIF(JSON_VALUE(@jsonInput, '$.basicInfo.attachment'), ''),",
      "        @attachment         NVARCHAR(500) = NULLIF(JSON_VALUE(@jsonInput, '$.basicInfo.attachment'), ''),\n        @lr_no              VARCHAR(50)   = LEFT(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.basicInfo.lr_no'))), ''), 50),", "vd lr_no declare");
    // a line is a product (prod_sno) or a service (service_sno)
    def = once(def, "        WHERE TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL\n           OR TRY_CAST(JSON_VALUE(value, '$.unit_sno') AS INT) IS NULL",
      "        WHERE (TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL AND TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT) IS NULL)\n           OR TRY_CAST(JSON_VALUE(value, '$.unit_sno') AS INT) IS NULL", "vd validate");
    def = once(def, "            remarks, specification, item_type, is_active,\n            created_by, created_date, item_description, item_rate, gst_pct,",
      "            remarks, specification, item_type, service_sno, is_active,\n            created_by, created_date, item_description, item_rate, gst_pct,", "vd item cols");
    def = once(def, "            NULLIF(JSON_VALUE(value, '$.specification'), ''),\n            'vendor_driven',\n            'Y',",
      "            NULLIF(JSON_VALUE(value, '$.specification'), ''),\n            'vendor_driven',\n            CASE WHEN TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL THEN TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT) END,\n            'Y',", "vd item values");
    def = once(def, "INSERT INTO dbo.pr_vendor_driven_info (pr_basic_sno, vendor_sno, payment_cycle_days, attachment, created_by, created_date)\n        VALUES (@pr_basic_sno, @vendor_sno, @payment_cycle_days, @attachment, @created_by, GETDATE());",
      "INSERT INTO dbo.pr_vendor_driven_info (pr_basic_sno, vendor_sno, payment_cycle_days, attachment, lr_no, created_by, created_date)\n        VALUES (@pr_basic_sno, @vendor_sno, @payment_cycle_days, @attachment, @lr_no, @created_by, GETDATE());", "vd info insert");
    return def;
  },

  sp_nt_CreateVendorDrivenPOFromPR(def) {
    def = norm(def);
    def = once(def, "                tax_pct, net_cost, remarks, po_section, created_by, created_date, is_active\n            )",
      "                tax_pct, net_cost, remarks, po_section, service_sno, created_by, created_date, is_active\n            )", "vdpo cols");
    def = once(def, "                'MATERIAL',\n                @created_by,",
      "                CASE WHEN pid.prod_sno IS NULL AND pid.service_sno IS NOT NULL THEN 'SERVICE' ELSE 'MATERIAL' END,\n                CASE WHEN pid.prod_sno IS NULL THEN pid.service_sno END,\n                @created_by,", "vdpo values");
    def = once(def, "COALESCE(pid.item_description, product.prod_name),",
      "COALESCE(pid.item_description, product.prod_name, vdsvc.service_name),", "vdpo name");
    def = once(def, "            LEFT JOIN dbo.product_master product ON product.prod_sno = pid.prod_sno\n",
      "            LEFT JOIN dbo.product_master product ON product.prod_sno = pid.prod_sno\n            LEFT JOIN dbo.service_master vdsvc ON vdsvc.service_sno = pid.service_sno\n", "vdpo join");
    return def;
  },

  vw_PR_Basic_Info(def) {
    def = norm(def);
    return once(def, "    pvd.payment_cycle_days,\n", "    pvd.payment_cycle_days,\n    pvd.lr_no                    AS lr_no,\n", "view lr_no");
  },

  // ── C. Quotation items ─────────────────────────────────────────────────────
  sp_nt_CreateSupplierQuotation(def) {
    def = norm(def);
    return once(def, "        INSERT INTO dbo.supplier_quotation_items\n",
      CALL_ADD_LINES("@pr_no", "@created_by") + "        INSERT INTO dbo.supplier_quotation_items\n", "sq create call");
  },
  sp_nt_UpdateSupplierQuotation(def) {
    def = norm(def);
    return once(def, "        IF NOT EXISTS (SELECT 1 FROM OPENJSON(@jsonInput, '$.items'))\n",
      CALL_ADD_LINES("@pr_no", "@modified_by") + "        IF NOT EXISTS (SELECT 1 FROM OPENJSON(@jsonInput, '$.items'))\n", "sq update call");
  },
};

// order matters: the helper first, the procs that call it after
export const PATCH_ORDER = [
  "sp_nt_CreateGRN",
  "usp_InsertVendorDrivenPurchaseRequest",
  "sp_nt_CreateVendorDrivenPOFromPR",
  "vw_PR_Basic_Info",
  "sp_nt_CreateSupplierQuotation",
  "sp_nt_UpdateSupplierQuotation",
];

export const PRE_SQL = [
  "IF COL_LENGTH('dbo.pr_vendor_driven_info', 'lr_no') IS NULL ALTER TABLE dbo.pr_vendor_driven_info ADD lr_no VARCHAR(50) NULL;",
];
