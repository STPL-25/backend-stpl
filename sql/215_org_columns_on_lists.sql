-- sql/215: organisation ids on the lists that lacked them, for the Company / Division / Branch filter.
-- Generated from the Non_trade_Dev definitions; only result columns are added.

-- Each bill also carries the company / division / branch it will be paid under: the invoice's own, else its PO's (the same rule
-- sp_nt_ReleasePaymentNet uses to file the payment). {bill_snos:[..]} limits it to the bills on screen; omitted = every active bill.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPayableBillOrgs
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @filter BIT = CASE WHEN @jsonInput IS NOT NULL AND JSON_QUERY(@jsonInput, '$.bill_snos') IS NOT NULL THEN 1 ELSE 0 END;

    SELECT iad.invoice_alloc_sno AS bill_sno,
           IIF(i.com_sno IS NULL, p.com_sno, i.com_sno) AS com_sno,
           IIF(i.com_sno IS NULL, p.div_sno, i.div_sno) AS div_sno,
           IIF(i.com_sno IS NULL, p.brn_sno, i.brn_sno) AS brn_sno,
           IIF(i.com_sno IS NULL, p.dept_sno, i.dept_sno) AS dept_sno,   -- sql/215: org filter
           c.com_name
    FROM dbo.invoice_allocation_details iad
    JOIN dbo.invoice_info i ON i.invoice_sno = iad.invoice_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = i.po_basic_sno
    LEFT JOIN dbo.company_master c ON c.com_sno = IIF(i.com_sno IS NULL, p.com_sno, i.com_sno)
    WHERE iad.is_active = 'Y'
      AND (@filter = 0 OR iad.invoice_alloc_sno IN (SELECT TRY_CAST([value] AS INT) FROM OPENJSON(@jsonInput, '$.bill_snos')));
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetAllGateEntries
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @status VARCHAR(20) = NULL;
    DECLARE @pending_only BIT = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @status = JSON_VALUE(@jsonInput, '$.status');
        SET @pending_only = TRY_CAST(JSON_VALUE(@jsonInput, '$.pending_only') AS BIT);
    END

    SELECT
        g.gate_entry_sno,
        g.gate_entry_no,
        g.po_basic_sno,
        p.po_df_no                             AS po_no,
        (SELECT STRING_AGG(mc.po_df_no, ', ') WITHIN GROUP (ORDER BY mc.po_basic_sno) FROM dbo.po_request_info mc WHERE mc.merged_into_po_sno = g.po_basic_sno) AS merged_po_nos,
        k.company_name                         AS vendor_name,
        g.invoice_no,
        CONVERT(VARCHAR(10), g.invoice_date, 120)  AS invoice_date,
        g.received_qty,
        CONVERT(VARCHAR(10), g.received_date, 120) AS received_date,
        g.bundles,
        g.transport_name,
        g.lr_no,
        g.receiver_ecno,
        g.photo_url,
        g.status,
        g.created_by                           AS created_by_name,
        CONVERT(VARCHAR(30), g.created_at, 120) AS created_at,
        p.com_sno, p.div_sno, p.brn_sno, p.dept_sno            -- sql/215: org filter
    FROM dbo.nt_gate_entry g
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = g.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k  ON k.kyc_basic_info_sno = p.vendor_sno
    WHERE (@status IS NULL OR g.status = @status)
      AND (ISNULL(@pending_only, 0) = 0 OR g.status <> 'GRN Done')
    ORDER BY g.gate_entry_sno DESC;
END;
GO

-- ── sp_nt_GetServicePoCyclesForApproval ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServicePoCyclesForApproval
    @Ecno VARCHAR(50),
    @View VARCHAR(10) = NULL,          -- NULL = pending for @Ecno (as before); 'all' = every cycle @Ecno is involved in (Pending / Approved / Rejected)
    @Hierarchy NVARCHAR(MAX) = NULL,   -- [{com_sno,div_sno,brn_sno}] the caller can see (view = 'all')
    @Limit INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @all BIT = CASE WHEN LOWER(ISNULL(@View, '')) = 'all' THEN 1 ELSE 0 END;

    SELECT TOP (ISNULL(@Limit, 2147483647)) spc.cycle_sno, sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,  -- sql/215: org filter
           spc.agreement_sno, sa.agreement_no,
           sm.service_name, st.service_type_code, st.service_type_name,
           k.company_name AS vendor_name,
           (
               SELECT cv.vendor_sno, kv.company_name AS vendor_name, cv.share_pct, cv.rate_amount, cv.net_cost
               FROM dbo.service_po_cycle_vendor cv
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = cv.vendor_sno
               WHERE cv.cycle_sno = spc.cycle_sno
               ORDER BY cv.cycle_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           spc.billing_period_start, spc.qty, spc.rate_amount, spc.discount_pct, spc.gst_pct, spc.net_cost,
           sa.ceiling_amount, sa.advance_type, sa.advance_amount, spc.status, spc.current_approver_id, spc.entered_by, spc.entered_at, spc.remarks,
           CASE spc.status WHEN 'PENDING_APPROVAL' THEN 'P' WHEN 'GENERATED' THEN 'A' WHEN 'REJECTED' THEN 'R' END AS bucket,
           CAST(CASE WHEN spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
           CASE WHEN spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno THEN 'P' ELSE md.decision END AS my_bucket,
           (
               SELECT TOP 8 h.action_type, h.status_by, h.comment, h.created_at
               FROM dbo.service_po_cycle_history h
               WHERE h.cycle_sno = spc.cycle_sno
               ORDER BY h.history_sno DESC
               FOR JSON PATH
           ) AS history_json,
           stt.facility_type, stt.rate_type, stt.interest_rate_pct, stt.sanctioned_amount,
           (
               SELECT TOP 1 ws.stage_order_json
               FROM dbo.workflow_stage ws
               WHERE ws.workflow_types_id = spc.workflow_types_id AND ws.is_active = 'Y' ORDER BY ws.stage_id DESC
           ) AS stage_order_json
    FROM dbo.service_po_cycle spc
    JOIN dbo.service_agreement sa ON sa.agreement_sno = spc.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    -- sql/184: this user's latest approve / reject on the cycle
    OUTER APPLY (SELECT TOP 1 CASE h.action_type WHEN 'APPROVED' THEN 'A' ELSE 'R' END AS decision
                 FROM dbo.service_po_cycle_history h
                 WHERE h.cycle_sno = spc.cycle_sno AND h.status_by = @Ecno AND h.action_type IN ('APPROVED', 'REJECTED')
                 ORDER BY h.history_sno DESC) md
    WHERE (@all = 0 AND spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno)
       OR (@all = 1 AND @Ecno IS NOT NULL AND spc.status IN ('PENDING_APPROVAL', 'GENERATED', 'REJECTED')
           -- sql/184: waiting on @Ecno, or approved / rejected by @Ecno - nobody else's cycles
           AND ((spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno) OR md.decision IS NOT NULL))
    ORDER BY spc.cycle_sno DESC;
END;
GO

-- The Unpaid GST screen: one row per invoice with GST left unpaid (or released since).
-- @jsonInput: { status? ('Awaiting 2B'|'Released'|'Closed'), vendor_sno?, hierarchy?, limit? }.  Refreshes the register first (no payments created).
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetUnpaidGst
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @status VARCHAR(20) = NULLIF(JSON_VALUE(@jsonInput, '$.status'), ''),
            @v INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy'),
            @limit INT = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.limit') AS INT), 500);

    EXEC dbo.sp_nt_ReleaseGstAfter2b @jsonInput = N'{"release":false}';

    SELECT TOP (@limit)
           g.invoice_sno, i.invoice_no, i.vendor_invoice_no AS supplier_invoice_no, i.invoice_date, i.invoice_amount, MAX(bp.taxable_eff) AS taxable_value,
           i.vendor_sno, k.company_name AS vendor_name, k.gst_no AS supplier_gstin, po.po_df_no AS po_no,
           COALESCE(i.com_sno, po.com_sno) AS com_sno, COALESCE(i.div_sno, po.div_sno) AS div_sno,   -- sql/215: org filter
           COALESCE(i.brn_sno, po.brn_sno) AS brn_sno, COALESCE(i.dept_sno, po.dept_sno) AS dept_sno,
           g.status,
           CAST(SUM(CASE WHEN g.status = 'Awaiting 2B' THEN bp.outstanding ELSE 0 END) AS DECIMAL(18,2)) AS gst_unpaid,
           CAST(SUM(ISNULL(rel.amount, 0)) AS DECIMAL(18,2)) AS gst_released,
           CAST(SUM(bp.settled + bp.reserved) - SUM(ISNULL(rel.amount, 0)) AS DECIMAL(18,2)) AS paid_before,
           i.itc_status, i.payment_hold_override,
           CASE WHEN ISNULL(i.itc_status, '') IN ('Eligible', 'Ineligible') THEN 'In GSTR-2B'
                WHEN ISNULL(i.payment_hold_override, 'N') = 'Y' THEN 'Hold released by Accounts'
                ELSE 'Not in GSTR-2B' END AS gstr2b_status,
           MAX(r.filing_period) AS gstr2b_period,
           MIN(g.noted_at) AS noted_at, DATEDIFF(DAY, MIN(g.noted_at), GETDATE()) AS days_waiting,
           MAX(g.released_at) AS released_at, MAX(rp.payment_no) AS released_payment_no, MAX(rp.status) AS released_payment_status,
           (SELECT STRING_AGG(x.payment_no, ', ') FROM (
                SELECT DISTINCT py.payment_no FROM dbo.invoice_allocation_details a2
                JOIN dbo.payment_allocation_details pad ON pad.invoice_alloc_sno = a2.invoice_alloc_sno
                JOIN dbo.payment_info py ON py.payment_sno = pad.payment_sno AND py.status NOT IN ('Rejected', 'Cancelled')
                WHERE a2.invoice_sno = g.invoice_sno AND (g.released_payment_sno IS NULL OR py.payment_sno <> g.released_payment_sno)) x) AS earlier_payment_nos
    FROM dbo.payment_gst_pending g
    JOIN dbo.invoice_info i ON i.invoice_sno = g.invoice_sno AND i.is_active = 'Y'
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = i.vendor_sno
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = i.po_basic_sno
    LEFT JOIN dbo.gstr2b_row r ON r.row_sno = i.gstr2b_row_sno
    LEFT JOIN dbo.payment_info rp ON rp.payment_sno = g.released_payment_sno
    CROSS APPLY dbo.fn_nt_BillPayable(g.invoice_alloc_sno) bp
    OUTER APPLY (SELECT SUM(pad.amount) AS amount FROM dbo.payment_allocation_details pad
                 WHERE pad.payment_sno = g.released_payment_sno AND pad.invoice_alloc_sno = g.invoice_alloc_sno) rel
    WHERE (@status IS NULL AND g.status <> 'Closed' OR g.status = @status)
      AND (@v IS NULL OR i.vendor_sno = @v)
      AND (@hier IS NULL OR EXISTS (SELECT 1 FROM OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                                    WHERE h.com_sno = COALESCE(i.com_sno, po.com_sno) AND (h.div_sno IS NULL OR h.div_sno = COALESCE(i.div_sno, po.div_sno))
                                      AND (h.brn_sno IS NULL OR h.brn_sno = COALESCE(i.brn_sno, po.brn_sno))))
    GROUP BY g.invoice_sno, g.status, g.released_payment_sno, i.invoice_no, i.vendor_invoice_no, i.invoice_date, i.invoice_amount, i.vendor_sno, k.company_name, k.gst_no,
             po.po_df_no, i.itc_status, i.payment_hold_override,
             COALESCE(i.com_sno, po.com_sno), COALESCE(i.div_sno, po.div_sno), COALESCE(i.brn_sno, po.brn_sno), COALESCE(i.dept_sno, po.dept_sno)
    ORDER BY CASE g.status WHEN 'Awaiting 2B' THEN 0 WHEN 'Released' THEN 1 ELSE 2 END, MIN(g.noted_at), g.invoice_sno;
END
GO

-- @jsonInput: { hierarchy }
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSupplierNotes
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @H TABLE (com_sno INT, div_sno INT, brn_sno INT);
    INSERT INTO @H SELECT com_sno, div_sno, brn_sno FROM OPENJSON(@jsonInput, '$.hierarchy') WITH (com_sno INT, div_sno INT, brn_sno INT);

    ;WITH n AS (
        SELECT 'DEBIT' AS note_type, d.debit_note_sno AS note_sno, d.debit_note_no AS note_no, d.debit_note_date AS note_date,
               d.vendor_sno, d.com_sno, d.div_sno, d.brn_sno, d.total_qty, d.total_amount, d.remarks, d.vendor_invoice_no,
               d.grn_basic_sno, d.asset_request_sno, d.is_active, d.created_by, d.created_date, d.revoked_by, d.revoked_at, d.revoke_reason
        FROM dbo.debit_note_basic_info d
        UNION ALL
        SELECT 'CREDIT', c.credit_note_sno, c.credit_note_no, c.credit_note_date,
               c.vendor_sno, c.com_sno, c.div_sno, c.brn_sno, c.total_qty, c.total_amount, c.remarks, NULL,
               c.grn_basic_sno, NULL, c.is_active, c.created_by, c.created_date, c.revoked_by, c.revoked_at, c.revoke_reason
        FROM dbo.credit_note_basic_info c
    )
    SELECT n.note_type, n.note_sno, n.note_no, CONVERT(VARCHAR(10), n.note_date, 120) AS note_date,
           n.vendor_sno, k.company_name AS vendor_name, cm.com_name, b.brn_name,
           n.com_sno, n.div_sno, n.brn_sno, dv.div_name,   -- sql/215: org filter
           n.total_qty, n.total_amount, n.remarks, n.vendor_invoice_no,
           CASE WHEN g.grn_basic_sno IS NULL THEN NULL
                ELSE dbo.fn_nt_GrnLabel(g.created_date, g.grn_no) END AS grn_no,
           ar.request_no AS asset_request_no,
           CASE WHEN n.is_active <> 'Y' THEN 'Revoked' WHEN pa.payment_sno IS NOT NULL THEN 'Used' ELSE 'Open' END AS status,
           p.payment_no AS used_in_payment,
           n.created_by, CONVERT(VARCHAR(19), n.created_date, 120) AS created_at,
           n.revoked_by, CONVERT(VARCHAR(19), n.revoked_at, 120) AS revoked_at, n.revoke_reason
    FROM n
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = n.vendor_sno
    LEFT JOIN dbo.company_master cm ON cm.com_sno = n.com_sno
    LEFT JOIN dbo.branch_master b ON b.brn_sno = n.brn_sno
    LEFT JOIN dbo.division_master dv ON dv.div_sno = n.div_sno
    LEFT JOIN dbo.grn_basic_info g ON g.grn_basic_sno = n.grn_basic_sno
    LEFT JOIN dbo.nt_asset_requests ar ON ar.asset_req_sno = n.asset_request_sno
    OUTER APPLY (SELECT TOP 1 a.payment_sno FROM dbo.payment_adjustment a
                 WHERE a.adj_type = n.note_type + '_NOTE' AND a.ref_sno = n.note_sno) pa
    LEFT JOIN dbo.payment_info p ON p.payment_sno = pa.payment_sno
    WHERE EXISTS (SELECT 1 FROM @H h WHERE h.com_sno = n.com_sno
                  AND (h.div_sno IS NULL OR n.div_sno IS NULL OR h.div_sno = n.div_sno)
                  AND (h.brn_sno IS NULL OR n.brn_sno IS NULL OR h.brn_sno = n.brn_sno))
    ORDER BY n.created_date DESC, n.note_sno DESC;
END;
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGrnPendingPayments
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @vendor_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @inc BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.include_billed') IN ('1', 'true') THEN 1 ELSE 0 END;

    CREATE TABLE #r (po_basic_sno INT PRIMARY KEY, po_no VARCHAR(50), vendor_sno INT, vendor_name NVARCHAR(200),
                     grn_count INT, grn_nos NVARCHAR(400), last_received_date DATETIME,
                     ordered_qty DECIMAL(18,3), received_qty DECIMAL(18,3),
                     po_taxable DECIMAL(18,2), po_gst DECIMAL(18,2), taxable_value DECIMAL(18,2), gst_value DECIMAL(18,2),
                     debit_notes DECIMAL(18,2), credit_notes DECIMAL(18,2), advances DECIMAL(18,2), tds_estimate DECIMAL(18,2) NOT NULL DEFAULT 0);

    ;WITH pend AS (
        SELECT DISTINCT p.po_basic_sno
        FROM dbo.grn_basic_info g JOIN dbo.po_request_info p ON p.po_basic_sno = g.po_basic_sno
        WHERE p.vendor_sno IS NOT NULL AND g.is_active = 'Y' AND g.status IN ('Approved', 'Received')
          AND (@inc = 1 OR NOT EXISTS (SELECT 1 FROM dbo.invoice_info i WHERE i.po_basic_sno = p.po_basic_sno AND i.is_active = 'Y'))
          AND (@vendor_sno IS NULL OR p.vendor_sno = @vendor_sno)
    ), lines AS (   -- one row per PO line: received qty summed across its approved GRNs
        SELECT pend.po_basic_sno, pi.po_item_sno, pi.qty AS ordered_qty,
               ISNULL(SUM(gi.received_qty), 0) AS received_qty,
               ISNULL(pi.agreed_unit_price, 0) * (1 - ISNULL(pi.discount_pct, 0) / 100.0) AS net_rate,
               ISNULL(pi.tax_pct, 0) AS tax_pct
        FROM dbo.po_item_details pi
        JOIN dbo.po_request_info ipo ON ipo.po_basic_sno = pi.po_basic_sno
        JOIN pend ON pend.po_basic_sno = ISNULL(ipo.merged_into_po_sno, pi.po_basic_sno)   -- merged child lines roll up to the main PO
        LEFT JOIN dbo.grn_item_details gi ON gi.po_item_sno = pi.po_item_sno AND gi.is_active = 'Y'
             AND EXISTS (SELECT 1 FROM dbo.grn_basic_info g WHERE g.grn_basic_sno = gi.grn_basic_sno AND g.is_active = 'Y' AND g.status IN ('Approved', 'Received'))
        WHERE pi.is_active IN ('Y', '1')
        GROUP BY pend.po_basic_sno, pi.po_item_sno, pi.qty, pi.agreed_unit_price, pi.discount_pct, pi.tax_pct
    )
    INSERT INTO #r (po_basic_sno, po_no, vendor_sno, vendor_name, grn_count, grn_nos, last_received_date,
                    ordered_qty, received_qty, po_taxable, po_gst, taxable_value, gst_value, debit_notes, credit_notes, advances)
    SELECT p.po_basic_sno, p.po_df_no, p.vendor_sno, k.company_name,
           (SELECT COUNT(*) FROM dbo.grn_basic_info g WHERE g.po_basic_sno = p.po_basic_sno AND g.is_active = 'Y' AND g.status IN ('Approved', 'Received')),
           (SELECT STRING_AGG(CAST(d.grn_no AS VARCHAR(30)), ', ') WITHIN GROUP (ORDER BY d.grn_basic_sno)
              FROM (SELECT g2.grn_basic_sno, g2.grn_no FROM dbo.grn_basic_info g2
                     WHERE g2.po_basic_sno = p.po_basic_sno AND g2.is_active = 'Y' AND g2.status IN ('Approved', 'Received')) d),
           (SELECT MAX(g3.received_date) FROM dbo.grn_basic_info g3 WHERE g3.po_basic_sno = p.po_basic_sno AND g3.is_active = 'Y' AND g3.status IN ('Approved', 'Received')),
           ISNULL(SUM(l.ordered_qty), 0), ISNULL(SUM(l.received_qty), 0),
           ROUND(ISNULL(SUM(l.ordered_qty * l.net_rate), 0), 2),
           ROUND(ISNULL(SUM(l.ordered_qty * l.net_rate * l.tax_pct / 100.0), 0), 2),
           ROUND(ISNULL(SUM(l.received_qty * l.net_rate), 0), 2),
           ROUND(ISNULL(SUM(l.received_qty * l.net_rate * l.tax_pct / 100.0), 0), 2),
           ISNULL((SELECT SUM(di.amount) FROM dbo.debit_note_basic_info d JOIN dbo.debit_note_item_details di ON di.debit_note_sno = d.debit_note_sno AND di.is_active = 'Y'
                    WHERE d.po_basic_sno = p.po_basic_sno AND d.is_active = 'Y' AND ISNULL(di.reason_type, '') <> 'Shortage'
                      AND NOT EXISTS (SELECT 1 FROM dbo.payment_adjustment pa WHERE pa.adj_type = 'DEBIT_NOTE' AND pa.ref_sno = d.debit_note_sno)), 0),
           ISNULL((SELECT SUM(c.total_amount) FROM dbo.credit_note_basic_info c WHERE c.po_basic_sno = p.po_basic_sno AND c.is_active = 'Y'
                    AND NOT EXISTS (SELECT 1 FROM dbo.payment_adjustment pa WHERE pa.adj_type = 'CREDIT_NOTE' AND pa.ref_sno = c.credit_note_sno)), 0),
           ISNULL((SELECT SUM(a.amount - a.adjusted_amount) FROM dbo.nt_supplier_advance_payment a
                    WHERE a.po_basic_sno = p.po_basic_sno AND a.is_active = 'Y' AND a.amount - a.adjusted_amount > 0), 0)
    FROM pend JOIN dbo.po_request_info p ON p.po_basic_sno = pend.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = p.vendor_sno
    LEFT JOIN lines l ON l.po_basic_sno = p.po_basic_sno
    GROUP BY p.po_basic_sno, p.po_df_no, p.vendor_sno, k.company_name;

    -- goods TDS estimate per PO, using the section flagged is_goods_default in tds_section_master (no hard-coded section); a failing lookup leaves it at 0 rather than hiding the row
    DECLARE @goodsSec VARCHAR(10) = (SELECT TOP 1 section_code FROM dbo.tds_section_master WHERE is_goods_default = 'Y' AND is_active = 'Y' ORDER BY section_code);
    DECLARE @po INT, @v INT, @base DECIMAL(18,2), @t DECIMAL(18,2), @rt DECIMAL(6,3), @tx DECIMAL(18,2), @fy INT;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT po_basic_sno, vendor_sno, taxable_value FROM #r WHERE taxable_value > 0 AND @goodsSec IS NOT NULL;
    OPEN c; FETCH NEXT FROM c INTO @po, @v, @base;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            EXEC dbo.sp_nt_CalcTDS @vendor_sno = @v, @section = @goodsSec, @base = @base, @on_date = NULL,
                 @tds = @t OUTPUT, @rate = @rt OUTPUT, @taxable = @tx OUTPUT, @fy = @fy OUTPUT;
            UPDATE #r SET tds_estimate = ISNULL(@t, 0) WHERE po_basic_sno = @po;
        END TRY
        BEGIN CATCH
        END CATCH
        FETCH NEXT FROM c INTO @po, @v, @base;
    END
    CLOSE c; DEALLOCATE c;

    SELECT po_basic_sno, po_no, vendor_sno, vendor_name,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.invoice_info i WHERE i.po_basic_sno = #r.po_basic_sno AND i.is_active = 'Y') THEN 1 ELSE 0 END AS BIT) AS has_invoice,
           grn_count, grn_nos, last_received_date,
           ordered_qty, received_qty, received_qty - ordered_qty AS qty_variance,
           taxable_value, gst_value, taxable_value + gst_value AS grn_value,
           gst_value - po_gst AS gst_variance, taxable_value - po_taxable AS taxable_variance,
           debit_notes, credit_notes, advances, tds_estimate,
           taxable_value + gst_value - debit_notes + credit_notes - advances - tds_estimate AS net_payable,
    o.com_sno, o.div_sno, o.brn_sno, o.dept_sno   -- sql/215: org filter
    FROM #r
    OUTER APPLY (SELECT p.com_sno, p.div_sno, p.brn_sno, p.dept_sno FROM dbo.po_request_info p WHERE p.po_basic_sno = #r.po_basic_sno) o
    ORDER BY last_received_date, #r.po_basic_sno;
END
GO

