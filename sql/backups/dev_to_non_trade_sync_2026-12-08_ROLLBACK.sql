-- ROLLBACK for the 2026-12-08 Dev -> Non_Trade structure sync (run against Non_Trade, top to bottom).
-- 1) restores the previous text of every CHANGED module, 2) drops every NEW module, 3) undoes constraint/column changes, 4) drops the new tables.
-- Steps 3-4 destroy any data written to the new columns/tables since the sync. ALTER COLUMN back to varchar can lose non-Latin text.
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_KycVisibleCheck];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CanViewPRTracking];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApproverEditKyc];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApproverEditKycOpen];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPaymentAgreements];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DismissAdvanceDue];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ApproverEditQuotation];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_ReleaseAdvancePayment];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetAdvancesDue];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RaiseExcessAmendmentPO];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RefreshPoReceiptStatus];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetApprovalEditHistory];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_LogApprovalEdit];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SyncServiceAdvancePayments];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetAmcWarrantyCovers];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SyncPendingStageRules];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetBankReplyFiles];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetDecisionNotifyContext];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_FinishBankReplyFile];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SaveBankReplyFile];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_FindPaymentBatchesForBankReply];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SearchHsnOptions];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetBankReplyFilesSeen];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DeleteHsnRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPOFamily];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UpdateHsnRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetPOsForFamilyOps];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateHsnRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_DecideChildPORequest];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetHsnRecords];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_GetChildPORequests];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_RequestChildPO];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SupplierOnboardingLinkList];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_CreateChildPO];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SupplierOnboardingLinkRevoke];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_InsertChildPO];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SupplierOnboardingLinkRenew];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SplitPO];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SupplierOnboardingLinkMarkSent];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_UnmergePO];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SupplierOnboardingLinkOpen];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_MergePOs];
GO
DROP PROCEDURE IF EXISTS dbo.[sp_nt_SupplierOnboardingLinkCreate];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_KycVisible];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_KycEditGate];
GO
DROP FUNCTION IF EXISTS dbo.[fn_quotation_edit_snapshot];
GO
DROP FUNCTION IF EXISTS dbo.[fn_nt_QuotationEditGate];
GO
DROP FUNCTION IF EXISTS dbo.[fn_pr_edit_snapshot];
GO
DROP FUNCTION IF EXISTS dbo.[fn_service_grn_approval_context];
GO
DROP FUNCTION IF EXISTS dbo.[fn_kyc_approval_context];
GO
DROP FUNCTION IF EXISTS dbo.[fn_po_quotation_approval_context];
GO
DROP FUNCTION IF EXISTS dbo.[fn_special_agreement_approval_context];
GO
DROP FUNCTION IF EXISTS dbo.[fn_service_po_cycle_approval_context];
GO
DROP FUNCTION IF EXISTS dbo.[fn_service_agreement_approval_context];
GO
DROP FUNCTION IF EXISTS dbo.[fn_grn_approval_context];
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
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
        SELECT pi.po_basic_sno, pi.po_item_sno, pi.qty AS ordered_qty,
               ISNULL(SUM(gi.received_qty), 0) AS received_qty,
               ISNULL(pi.agreed_unit_price, 0) * (1 - ISNULL(pi.discount_pct, 0) / 100.0) AS net_rate,
               ISNULL(pi.tax_pct, 0) AS tax_pct
        FROM dbo.po_item_details pi
        JOIN pend ON pend.po_basic_sno = pi.po_basic_sno
        LEFT JOIN dbo.grn_item_details gi ON gi.po_item_sno = pi.po_item_sno AND gi.is_active = 'Y'
             AND EXISTS (SELECT 1 FROM dbo.grn_basic_info g WHERE g.grn_basic_sno = gi.grn_basic_sno AND g.is_active = 'Y' AND g.status IN ('Approved', 'Received'))
        WHERE pi.is_active IN ('Y', '1')
        GROUP BY pi.po_basic_sno, pi.po_item_sno, pi.qty, pi.agreed_unit_price, pi.discount_pct, pi.tax_pct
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
           taxable_value + gst_value - debit_notes + credit_notes - advances - tds_estimate AS net_payable
    FROM #r ORDER BY last_received_date, po_basic_sno;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- =============================================================================
-- 99_gate_entry_update_proc.sql
-- Database: Non_Trade (production) AND Non_trade_Dev (re-runnable: CREATE OR ALTER)
--
-- Problem
-- -------
-- Gate Entry > Edit (GateEntryPage.tsx -> PUT /api/gate_entry/updateGateEntry/:id) answered 500
--     "Database error: Could not find stored procedure 'sp_nt_UpdateGateEntry'."
-- The procedure is defined at the bottom of 03_gateentry.sql (added 2026-08-12) but that file is
-- a drop-and-recreate script for the whole gate-entry set and was never re-run after the edit
-- procedure was added, so neither Non_Trade nor Non_trade_Dev ever got it. (Create / list / status
-- procs exist because they were in the first run of 03.)
--
-- Fix
-- ---
-- Create just that one procedure, same logic as 03_gateentry.sql, with one hardening: invoice_date is
-- NOT NULL on dbo.nt_gate_entry, so it is checked up front and the user gets a readable message
-- instead of a raw "Cannot insert/update NULL" error. Nothing else is touched; no table, no data.
--
-- Rollback: backups/gate_entry_update_proc_2026-11-27_ROLLBACK.sql (drops the procedure).
-- =============================================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateGateEntry
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @gate_entry_sno INT           = JSON_VALUE(@jsonInput, '$.gate_entry_sno');
    DECLARE @invoice_no     VARCHAR(100)  = JSON_VALUE(@jsonInput, '$.invoice_no');
    DECLARE @invoice_date   DATE          = JSON_VALUE(@jsonInput, '$.invoice_date');
    DECLARE @received_qty   DECIMAL(18,2) = JSON_VALUE(@jsonInput, '$.received_qty');
    DECLARE @received_date  DATE          = JSON_VALUE(@jsonInput, '$.received_date');
    DECLARE @bundles        INT           = JSON_VALUE(@jsonInput, '$.bundles');
    DECLARE @transport_name VARCHAR(255)  = JSON_VALUE(@jsonInput, '$.transport_name');
    DECLARE @lr_no          VARCHAR(100)  = JSON_VALUE(@jsonInput, '$.lr_no');
    DECLARE @receiver_ecno  VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.receiver_ecno');
    DECLARE @photo_url      VARCHAR(500)  = JSON_VALUE(@jsonInput, '$.photo_url');
    DECLARE @updated_by     VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.updated_by');

    IF @gate_entry_sno IS NULL OR @invoice_no IS NULL OR @invoice_date IS NULL
       OR @received_qty IS NULL OR @received_date IS NULL
    BEGIN
        RAISERROR('gate_entry_sno, invoice_no, invoice_date, received_qty and received_date are required.', 16, 1);
        RETURN;
    END

    IF NOT EXISTS (SELECT 1 FROM dbo.nt_gate_entry WHERE gate_entry_sno = @gate_entry_sno)
    BEGIN
        RAISERROR('Gate entry not found.', 16, 1);
        RETURN;
    END

    -- Once a GRN has been made from the entry it is locked: editing it now would desync the GRN
    -- created from its received_qty / invoice details.
    IF EXISTS (SELECT 1 FROM dbo.nt_gate_entry WHERE gate_entry_sno = @gate_entry_sno AND status = 'GRN Done')
    BEGIN
        RAISERROR('This gate entry has already been used for a GRN and can no longer be edited.', 16, 1);
        RETURN;
    END

    UPDATE dbo.nt_gate_entry
    SET invoice_no     = @invoice_no,
        invoice_date   = @invoice_date,
        received_qty   = @received_qty,
        received_date  = @received_date,
        bundles        = @bundles,
        transport_name = @transport_name,
        lr_no          = @lr_no,
        receiver_ecno  = @receiver_ecno,
        photo_url      = ISNULL(@photo_url, photo_url),   -- omit / NULL keeps the existing photo
        updated_by     = @updated_by,
        updated_at     = GETDATE()
    WHERE gate_entry_sno = @gate_entry_sno;

    -- same row shape the controller broadcasts for a gate entry (po_basic_sno + status drive the PR-tracking push)
    SELECT
        g.gate_entry_sno,
        g.gate_entry_no,
        g.po_basic_sno,
        p.po_df_no                                 AS po_no,
        k.company_name                             AS vendor_name,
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
        g.created_by                               AS created_by_name,
        CONVERT(VARCHAR(30), g.created_at, 120)    AS created_at
    FROM dbo.nt_gate_entry g
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = g.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k  ON k.kyc_basic_info_sno = p.vendor_sno
    WHERE g.gate_entry_sno = @gate_entry_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPendingPOsForGRN
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_no NVARCHAR(50) = NULL;

    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
        SET @po_no = JSON_VALUE(@jsonInput, '$.po_no');

    SELECT
        p.po_basic_sno,
        p.po_df_no                                 AS po_no,
        p.pr_basic_sno,
        pr.pr_no                                   AS pr_no,
        p.vendor_sno,
        k.company_name                             AS vendor_name,
        c.com_name                                 AS com_name,
        CONVERT(VARCHAR(10), p.po_date, 120)       AS po_date,
        CONVERT(VARCHAR(10), p.required_date, 120) AS required_date,
        p.delivery_address,
        p.terms_conditions,
        p.purpose,
        p.com_sno,
        p.div_sno,
        dv.div_name,
        p.brn_sno,
        br.brn_name,
        p.dept_sno,
        dp.dept_name,
        p.status,
        (
            SELECT
                i.po_item_sno,
                i.prod_sno,
                ISNULL(i.prod_name, pm.prod_name)  AS prod_name,
                i.specification,
                i.qty                              AS ordered_qty,
                ISNULL(i.unit_name, um.uom_name)   AS unit_name,
                i.agreed_unit_price                AS unit_price,
                i.net_cost                         AS total_amount
            FROM dbo.po_item_details i
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = i.prod_sno
            LEFT JOIN dbo.uom_master um     ON um.uom_sno  = i.unit
            WHERE i.po_basic_sno = p.po_basic_sno
              AND i.is_active IN ('1', 'Y')
            FOR JSON PATH
        )                                           AS items
    FROM dbo.po_request_info p
    LEFT JOIN dbo.kyc_basic_info  k  ON k.kyc_basic_info_sno = p.vendor_sno
    LEFT JOIN dbo.company_master  c  ON c.com_sno            = p.com_sno
    LEFT JOIN dbo.division_master dv ON dv.div_sno           = p.div_sno
    LEFT JOIN dbo.branch_master   br ON br.brn_sno           = p.brn_sno
    LEFT JOIN dbo.dept_master     dp ON dp.dept_sno          = p.dept_sno
    LEFT JOIN dbo.pr_basic_info   pr ON pr.pr_basic_sno      = p.pr_basic_sno
    WHERE p.is_active = 'Y' AND p.status='A'
      AND (@po_no IS NULL OR p.po_df_no = @po_no)
      -- Drop POs whose items are all fully received (no pending qty left) —
      -- a fully received PO has nothing left to log at the gate.
      AND EXISTS (
          SELECT 1
          FROM dbo.po_item_details i
          LEFT JOIN (
              SELECT po_item_sno, SUM(received_qty) AS received_so_far
              FROM dbo.grn_item_details
              WHERE is_active = 'Y'
              GROUP BY po_item_sno
          ) rq ON rq.po_item_sno = i.po_item_sno
          WHERE i.po_basic_sno = p.po_basic_sno
            AND i.is_active IN ('1', 'Y')
            AND ISNULL(rq.received_so_far, 0) < i.qty
      )
    ORDER BY p.po_basic_sno DESC;
END;

GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- Masters > ProductVendorMaster dropdown: approved, active Product / Product & Service suppliers. Accepts (and ignores) the
-- { hierarchy } @jsonInput Masters sends, so the backend can call it like VendorMaster. sql/172.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedProductVendorsForPicker
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT kyc_basic_info_sno, company_name, supp_code, email, mobile_number
    FROM dbo.kyc_basic_info
    WHERE status = 'A' AND is_active = 'Y'
      AND (vendor_category IS NULL OR vendor_category IN ('PRODUCT', 'BOTH'))
    ORDER BY company_name;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGateEntriesByPO
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_basic_sno INT = JSON_VALUE(@jsonInput, '$.po_basic_sno');

    SELECT
        g.gate_entry_sno,
        g.gate_entry_no,
        g.po_basic_sno,
        p.po_df_no                             AS po_no,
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
        CONVERT(VARCHAR(30), g.created_at, 120) AS created_at
    FROM dbo.nt_gate_entry g
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = g.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k  ON k.kyc_basic_info_sno = p.vendor_sno
    WHERE g.po_basic_sno = @po_basic_sno
    ORDER BY g.gate_entry_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateGateEntry
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_basic_sno   INT           = JSON_VALUE(@jsonInput, '$.po_basic_sno');
    DECLARE @invoice_no     VARCHAR(100)  = JSON_VALUE(@jsonInput, '$.invoice_no');
    DECLARE @invoice_date   DATE          = JSON_VALUE(@jsonInput, '$.invoice_date');
    DECLARE @received_qty   DECIMAL(18,2) = JSON_VALUE(@jsonInput, '$.received_qty');
    DECLARE @received_date  DATE          = JSON_VALUE(@jsonInput, '$.received_date');
    DECLARE @bundles        INT           = JSON_VALUE(@jsonInput, '$.bundles');
    DECLARE @transport_name VARCHAR(255)  = JSON_VALUE(@jsonInput, '$.transport_name');
    DECLARE @lr_no          VARCHAR(100)  = JSON_VALUE(@jsonInput, '$.lr_no');
    DECLARE @receiver_ecno  VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.receiver_ecno');
    DECLARE @photo_url      VARCHAR(500)  = JSON_VALUE(@jsonInput, '$.photo_url');
    DECLARE @created_by     VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.created_by');

    IF @po_basic_sno IS NULL OR @invoice_no IS NULL
       OR @received_qty IS NULL OR @received_date IS NULL
    BEGIN
        RAISERROR('po_basic_sno, invoice_no, received_qty and received_date are required.', 16, 1);
        RETURN;
    END

    -- Sequential per-year gate no: GE-YYYY-NNNNNN
    DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
    DECLARE @seq  INT;

    SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(gate_entry_no, 6) AS INT)), 0) + 1
    FROM dbo.nt_gate_entry
    WHERE gate_entry_no LIKE 'GE-' + @year + '-%';

    DECLARE @gate_entry_no VARCHAR(30) =
        'GE-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

    INSERT INTO dbo.nt_gate_entry (
        gate_entry_no, po_basic_sno, invoice_no, invoice_date,
        received_qty, received_date, bundles, transport_name,
        lr_no, receiver_ecno, photo_url, status, created_by, created_at
    )
    VALUES (
        @gate_entry_no, @po_basic_sno, @invoice_no, @invoice_date,
        @received_qty, @received_date, @bundles, @transport_name,
        @lr_no, @receiver_ecno, @photo_url, 'In', @created_by, GETDATE()
    );

    SELECT
        gate_entry_sno,
        gate_entry_no,
        status
    FROM dbo.nt_gate_entry
    WHERE gate_entry_sno = SCOPE_IDENTITY();
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPOsPendingGateEntry
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_no NVARCHAR(50) = NULL;

    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
        SET @po_no = JSON_VALUE(@jsonInput, '$.po_no');

    SELECT
        p.po_basic_sno,
        p.po_df_no                              AS po_no,
        p.pr_basic_sno,
        pr.pr_no                                AS pr_no,
        p.vendor_sno,
        k.company_name                          AS vendor_name,
        c.com_name                              AS com_name,
        CONVERT(VARCHAR(10), p.po_date, 120)     AS po_date,
        CONVERT(VARCHAR(10), p.required_date,120) AS required_date,
        p.delivery_address,
        p.terms_conditions,
        p.purpose,
        p.com_sno,
        p.div_sno,
        dv.div_name,
        p.brn_sno,
        br.brn_name,
        p.dept_sno,
        dp.dept_name,
        p.status,
        (
            SELECT
                i.po_item_sno,
                i.prod_sno,
                ISNULL(i.prod_name, pm.prod_name) AS prod_name,
                i.specification,
                i.qty            AS ordered_qty,
                ISNULL(i.unit_name, um.uom_name) AS unit_name,
                i.agreed_unit_price AS unit_price,
                i.net_cost       AS total_amount
            FROM dbo.po_item_details i
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = i.prod_sno
            LEFT JOIN dbo.uom_master um     ON um.uom_sno  = i.unit
            WHERE i.po_basic_sno = p.po_basic_sno
              AND i.is_active IN ('1', 'Y')
            FOR JSON PATH
        )                                        AS items
    FROM dbo.po_request_info p
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = p.vendor_sno
    LEFT JOIN dbo.company_master c  ON c.com_sno  = p.com_sno
    LEFT JOIN dbo.division_master dv ON dv.div_sno = p.div_sno
    LEFT JOIN dbo.branch_master br   ON br.brn_sno = p.brn_sno
    LEFT JOIN dbo.dept_master dp     ON dp.dept_sno = p.dept_sno
    LEFT JOIN dbo.pr_basic_info pr   ON pr.pr_basic_sno = p.pr_basic_sno
    WHERE p.is_active = 'Y' AND p.status = 'A'
      AND (@po_no IS NULL OR p.po_df_no = @po_no)
      AND NOT EXISTS (
          SELECT 1 FROM dbo.nt_gate_entry g WHERE g.po_basic_sno = p.po_basic_sno
      )
    ORDER BY p.po_basic_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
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
        CONVERT(VARCHAR(30), g.created_at, 120) AS created_at
    FROM dbo.nt_gate_entry g
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = g.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k  ON k.kyc_basic_info_sno = p.vendor_sno
    WHERE (@status IS NULL OR g.status = @status)
      AND (ISNULL(@pending_only, 0) = 0 OR g.status <> 'GRN Done')
    ORDER BY g.gate_entry_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 8. Excess approval: list + decide ────────────────────────────────────────
-- @jsonInput: { approver_ecno?, status?, grn_basic_sno?, excess_sno? }
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNExcessRequests
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @appr VARCHAR(50) = NULLIF(JSON_VALUE(@jsonInput, '$.approver_ecno'), ''),
            @status VARCHAR(12) = NULLIF(JSON_VALUE(@jsonInput, '$.status'), ''),
            @grn INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.grn_basic_sno') AS INT),
            @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.excess_sno') AS INT);

    SELECT r.excess_sno, r.grn_basic_sno, r.grn_item_sno, r.po_basic_sno, r.po_item_sno, r.prod_sno, r.prod_name, r.unit_name,
           r.po_qty, r.po_pending_qty, r.received_qty, r.excess_qty, r.status, r.reissue_status,
           r.approver_ecno, ap.ename AS approver_name, r.requested_by, rb.ename AS requested_by_name,
           r.requested_at, r.acted_by, r.acted_at, r.remarks,
           'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
           p.po_df_no AS po_no, k.company_name AS vendor_name, gi.invoice_qty, gi.invoice_uom
    FROM dbo.nt_grn_excess_requests r
    JOIN dbo.grn_basic_info b ON b.grn_basic_sno = r.grn_basic_sno
    LEFT JOIN dbo.grn_item_details gi ON gi.grn_item_sno = r.grn_item_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = r.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = b.vendor_sno
    LEFT JOIN dbo.vw_verified_employees ap ON ap.ecno = r.approver_ecno
    LEFT JOIN dbo.vw_verified_employees rb ON rb.ecno = r.requested_by
    WHERE (@appr IS NULL OR r.approver_ecno = @appr)
      AND (@status IS NULL OR r.status = @status)
      AND (@grn IS NULL OR r.grn_basic_sno = @grn)
      AND (@id IS NULL OR r.excess_sno = @id)
    ORDER BY r.excess_sno DESC;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- @jsonInput: { excess_sno, action: 'ACCEPT'|'REJECT', remarks, acted_by }
-- Returns one row: the decision + what the service needs to post stock for an accept.
CREATE OR ALTER PROCEDURE dbo.sp_nt_DecideGRNExcess
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = JSON_VALUE(@jsonInput, '$.excess_sno'),
            @action VARCHAR(10) = UPPER(JSON_VALUE(@jsonInput, '$.action')),
            @remarks VARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks'),
            @by VARCHAR(50) = JSON_VALUE(@jsonInput, '$.acted_by');

    IF @action NOT IN ('ACCEPT', 'REJECT') THROW 53110, 'action must be ACCEPT or REJECT.', 1;

    DECLARE @grn INT, @item INT, @qty DECIMAL(18,2), @status VARCHAR(12), @appr VARCHAR(50), @po INT;
    SELECT @grn = grn_basic_sno, @item = grn_item_sno, @qty = excess_qty, @status = status, @appr = approver_ecno, @po = po_basic_sno
    FROM dbo.nt_grn_excess_requests WHERE excess_sno = @id;

    IF @grn IS NULL THROW 53111, 'Excess approval request not found.', 1;
    IF @status <> 'Pending' THROW 53112, 'This request has already been decided.', 1;
    IF @appr <> @by THROW 53113, 'You are not the approver of this request.', 1;
    IF @action = 'REJECT' AND (@remarks IS NULL OR LTRIM(RTRIM(@remarks)) = '') THROW 53114, 'Remarks are required to reject.', 1;

    DECLARE @sync VARCHAR(20) = (SELECT inventory_sync_status FROM dbo.grn_item_details WHERE grn_item_sno = @item);

    BEGIN TRANSACTION;
    BEGIN TRY
        IF @action = 'ACCEPT'
        BEGIN
            UPDATE dbo.grn_item_details SET hold_qty = 0, excess_status = 'Accepted' WHERE grn_item_sno = @item;
            UPDATE dbo.nt_grn_excess_requests SET status = 'Accepted', acted_by = @by, acted_at = GETDATE(), remarks = @remarks WHERE excess_sno = @id;
        END
        ELSE
        BEGIN
            -- the held qty goes back to the supplier: it was never accepted into the GRN
            UPDATE dbo.grn_item_details SET
                received_qty = received_qty - @qty,
                diff_qty = (received_qty - @qty) - ISNULL(po_qty, 0),
                hold_qty = 0, excess_status = 'Rejected'
            WHERE grn_item_sno = @item;
            UPDATE dbo.nt_grn_excess_requests SET status = 'Rejected', reissue_status = 'Return to Supplier',
                acted_by = @by, acted_at = GETDATE(), remarks = @remarks WHERE excess_sno = @id;
        END

        INSERT INTO dbo.grn_history_data (event_type, po_basic_sno, po_item_sno, grn_basic_sno, qty, to_status, status_by, remarks)
        SELECT CASE WHEN @action = 'ACCEPT' THEN 'Excess Accepted' ELSE 'Excess Rejected' END,
               @po, po_item_sno, @grn, @qty, CASE WHEN @action = 'ACCEPT' THEN 'Accepted' ELSE 'Return to Supplier' END, @by, @remarks
        FROM dbo.grn_item_details WHERE grn_item_sno = @item;

        DECLARE @noteJson NVARCHAR(MAX) = (SELECT @grn AS grn_basic_sno, @by AS created_by FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        EXEC dbo.sp_nt_GRN_RaiseAutoNotes @jsonInput = @noteJson;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT r.excess_sno, r.grn_basic_sno, r.grn_item_sno, r.po_basic_sno, r.prod_name, r.unit_name, r.excess_qty,
           r.status, r.reissue_status, r.requested_by, r.remarks, @sync AS inventory_sync_status,
           'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
           b.com_sno, b.div_sno, b.brn_sno, b.dept_sno, b.received_date, b.created_by,
           gi.prod_sno, gi.po_item_sno, gi.warehouse_location_sno, gi.received_unit_price
    FROM dbo.nt_grn_excess_requests r
    JOIN dbo.grn_basic_info b ON b.grn_basic_sno = r.grn_basic_sno
    JOIN dbo.grn_item_details gi ON gi.grn_item_sno = r.grn_item_sno
    WHERE r.excess_sno = @id;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPendingGateEntriesForGRN
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @gate_entry_no NVARCHAR(30) = NULL;

    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
        SET @gate_entry_no = JSON_VALUE(@jsonInput, '$.gate_entry_no');

    SELECT
        g.gate_entry_sno,
        g.gate_entry_no,
        g.invoice_no,
        CONVERT(VARCHAR(10), g.invoice_date, 120)      AS invoice_date,
        g.received_qty                                 AS gate_received_qty,
        CONVERT(VARCHAR(10), g.received_date, 120)     AS gate_received_date,
        g.status                                        AS gate_entry_status,

        p.po_basic_sno,
        p.po_df_no                                      AS po_no,
        p.pr_basic_sno,
        pr.pr_no                                        AS pr_no,
        p.vendor_sno,
        k.company_name                                  AS vendor_name,
        c.com_name                                      AS com_name,
        CONVERT(VARCHAR(10), p.po_date, 120)            AS po_date,
        CONVERT(VARCHAR(10), p.required_date, 120)      AS required_date,
        p.delivery_address,
        p.terms_conditions,
        p.purpose,
        p.com_sno,
        p.div_sno,
        dv.div_name,
        p.brn_sno,
        br.brn_name,
        p.dept_sno,
        dp.dept_name,
        p.status,

        (
            SELECT
                i.po_item_sno,
                i.prod_sno,
                ISNULL(i.prod_name, pm.prod_name)          AS prod_name,
                i.specification,
                i.qty                                      AS ordered_qty,
                ISNULL(i.unit_name, um.uom_name)            AS unit_name,
                i.agreed_unit_price                         AS unit_price,
                i.net_cost                                  AS total_amount,
                ISNULL(rq.received_so_far, 0)               AS received_qty,
                (i.qty - ISNULL(rq.received_so_far, 0))     AS pending_qty
            FROM dbo.po_item_details i
            LEFT JOIN dbo.product_master pm
                ON pm.prod_sno = i.prod_sno
            LEFT JOIN dbo.uom_master um
                ON um.uom_sno = i.unit
            LEFT JOIN (
                SELECT
                    gi.po_item_sno,
                    SUM(gi.received_qty) AS received_so_far
                FROM dbo.grn_item_details gi
                WHERE gi.is_active = 'Y'
                GROUP BY gi.po_item_sno
            ) rq
                ON rq.po_item_sno = i.po_item_sno
            WHERE i.po_basic_sno = p.po_basic_sno
                -- po_item_details.is_active has been observed as '1' rather than 'Y' in production
                AND i.is_active IN ('1', 'Y')
            FOR JSON PATH
        ) AS items

    FROM dbo.nt_gate_entry g
    JOIN dbo.po_request_info p
        ON p.po_basic_sno = g.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k
        ON k.kyc_basic_info_sno = p.vendor_sno
    LEFT JOIN dbo.company_master c
        ON c.com_sno = p.com_sno
    LEFT JOIN dbo.division_master dv
        ON dv.div_sno = p.div_sno
    LEFT JOIN dbo.branch_master br
        ON br.brn_sno = p.brn_sno
    LEFT JOIN dbo.dept_master dp
        ON dp.dept_sno = p.dept_sno
    LEFT JOIN dbo.pr_basic_info pr
        ON pr.pr_basic_sno = p.pr_basic_sno

    WHERE g.status <> 'GRN Done'
        AND (@gate_entry_no IS NULL OR g.gate_entry_no = @gate_entry_no)

    ORDER BY g.gate_entry_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── GRN: optional taxable value on the invoice ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateGRN
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @gate_entry_sno INT           = JSON_VALUE(@jsonInput, '$.gate_entry_sno');
    DECLARE @po_basic_sno   INT           = JSON_VALUE(@jsonInput, '$.po_basic_sno');
    DECLARE @vendor_sno     INT           = JSON_VALUE(@jsonInput, '$.vendor_sno');
    DECLARE @received_date  DATE          = JSON_VALUE(@jsonInput, '$.received_date');
    DECLARE @doc_ref_no     VARCHAR(100)  = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.doc_ref_no'))), '');
    DECLARE @invoice_date   DATE          = TRY_CONVERT(DATE, JSON_VALUE(@jsonInput, '$.invoice_date'));
    DECLARE @invoice_amount DECIMAL(18,2) = TRY_CONVERT(DECIMAL(18,2), JSON_VALUE(@jsonInput, '$.invoice_amount'));
    DECLARE @invoice_doc_url VARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.invoice_doc_url'))), '');
    DECLARE @invoice_taxable DECIMAL(18,2) = TRY_CONVERT(DECIMAL(18,2), NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.invoice_taxable_value'))), ''));
    DECLARE @vehicle_no     VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.vehicle_no');
    DECLARE @challan_no     VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.challan_no');
    DECLARE @remarks        VARCHAR(100)  = JSON_VALUE(@jsonInput, '$.remarks');
    DECLARE @created_by     VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.created_by');
    DECLARE @items          NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.items');

    IF @gate_entry_sno IS NULL OR @po_basic_sno IS NULL OR @received_date IS NULL
    BEGIN
        RAISERROR('gate_entry_sno, po_basic_sno and received_date are required.', 16, 1);
        RETURN;
    END

    IF @doc_ref_no IS NULL OR @invoice_date IS NULL OR @invoice_amount IS NULL OR @invoice_amount <= 0 OR @invoice_doc_url IS NULL
    BEGIN
        RAISERROR('Invoice number, invoice date, invoice amount and the invoice document are required to create a GRN.', 16, 1);
        RETURN;
    END

    IF @invoice_taxable IS NOT NULL AND (@invoice_taxable <= 0 OR @invoice_taxable > @invoice_amount)
    BEGIN
        RAISERROR('The taxable value must be more than zero and not more than the invoice amount.', 16, 1);
        RETURN;
    END

    IF @items IS NULL OR NOT EXISTS (SELECT 1 FROM OPENJSON(@items))
    BEGIN
        RAISERROR('At least one item is required.', 16, 1);
        RETURN;
    END

    DECLARE @grn_basic_sno INT;
    DECLARE @com_sno INT, @div_sno INT, @brn_sno INT, @dept_sno INT;

    SELECT @com_sno = com_sno, @div_sno = div_sno, @brn_sno = brn_sno, @dept_sno = dept_sno
    FROM dbo.po_request_info WHERE po_basic_sno = @po_basic_sno;

    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @grn_no INT;
        SELECT @grn_no = ISNULL(MAX(grn_no), 0) + 1 FROM dbo.grn_basic_info;

        INSERT INTO dbo.grn_basic_info (
            grn_no, com_sno, div_sno, brn_sno, dept_sno,
            gate_entry_sno, po_basic_sno, vendor_sno,
            received_date, doc_ref_no, invoice_date, invoice_amount, invoice_doc_url, invoice_taxable_value, vehicle_no, challan_no, remarks,
            is_active, status, created_by, created_date
        )
        VALUES (
            @grn_no, @com_sno, @div_sno, @brn_sno, @dept_sno,
            @gate_entry_sno, @po_basic_sno, @vendor_sno,
            @received_date, @doc_ref_no, @invoice_date, @invoice_amount, @invoice_doc_url, @invoice_taxable, @vehicle_no, @challan_no, @remarks,
            'Y', 'Received', @created_by, GETDATE()
        );

        SET @grn_basic_sno = SCOPE_IDENTITY();

        -- What the PO still allowed per line BEFORE this GRN (server-side, not trusted from the client).
        DECLARE @lines TABLE (
            idx INT IDENTITY(1,1), po_item_sno INT, prod_sno INT, prod_name VARCHAR(255), specification VARCHAR(500),
            ordered_qty DECIMAL(18,2), received_qty DECIMAL(18,2), rejected_qty DECIMAL(18,2), unit_name VARCHAR(50),
            condition VARCHAR(20), hsn_code VARCHAR(10), remarks VARCHAR(500), warehouse_location_sno INT,
            invoice_qty DECIMAL(18,2), invoice_uom VARCHAR(50), pending_before DECIMAL(18,2), hold DECIMAL(18,2)
        );

        INSERT INTO @lines (po_item_sno, prod_sno, prod_name, specification, ordered_qty, received_qty, rejected_qty,
                            unit_name, condition, hsn_code, remarks, warehouse_location_sno, invoice_qty, invoice_uom)
        SELECT po_item_sno, prod_sno, prod_name, specification, ordered_qty, received_qty, ISNULL(rejected_qty, 0),
               unit_name, ISNULL(condition, 'Good'), NULLIF(LTRIM(RTRIM(hsn_code)), ''), remarks, warehouse_location_sno,
               invoice_qty, NULLIF(LTRIM(RTRIM(invoice_uom)), '')
        FROM OPENJSON(@items)
        WITH (
            po_item_sno INT '$.po_item_sno', prod_sno INT '$.prod_sno', prod_name VARCHAR(255) '$.prod_name',
            specification VARCHAR(500) '$.specification', ordered_qty DECIMAL(18,2) '$.ordered_qty',
            received_qty DECIMAL(18,2) '$.received_qty', rejected_qty DECIMAL(18,2) '$.rejected_qty',
            unit_name VARCHAR(50) '$.unit_name', condition VARCHAR(20) '$.condition', hsn_code VARCHAR(10) '$.hsn_code',
            remarks VARCHAR(500) '$.remarks', warehouse_location_sno INT '$.warehouse_location_sno',
            invoice_qty DECIMAL(18,2) '$.invoice_qty', invoice_uom VARCHAR(50) '$.invoice_uom'
        );

        UPDATE l SET
            pending_before = CASE WHEN l.po_item_sno IS NULL THEN NULL
                ELSE ISNULL(pi.qty, l.ordered_qty) - ISNULL((
                        SELECT SUM(g2.received_qty) FROM dbo.grn_item_details g2
                        WHERE g2.po_item_sno = l.po_item_sno AND g2.is_active = 'Y' AND g2.grn_basic_sno <> @grn_basic_sno), 0) END
        FROM @lines l LEFT JOIN dbo.po_item_details pi ON pi.po_item_sno = l.po_item_sno;

        -- Accepted qty (received - rejected) beyond the PO's pending qty is held for approval.
        UPDATE @lines SET hold = CASE
                WHEN pending_before IS NULL THEN 0
                WHEN (received_qty - rejected_qty) > CASE WHEN pending_before < 0 THEN 0 ELSE pending_before END
                    THEN (received_qty - rejected_qty) - CASE WHEN pending_before < 0 THEN 0 ELSE pending_before END
                ELSE 0 END;

        INSERT INTO dbo.grn_item_details (
            grn_basic_sno, po_item_sno, prod_sno, prod_name, specification,
            po_qty, received_qty, diff_qty, rejected_qty, unit_name,
            condition, hsn_code, remarks,
            warehouse_location_sno, warehouse_location_name,
            invoice_qty, invoice_uom, shortage_qty, excess_qty, hold_qty, excess_status,
            created_by, created_date, is_active
        )
        SELECT
            @grn_basic_sno, l.po_item_sno, l.prod_sno, l.prod_name, l.specification,
            l.ordered_qty, l.received_qty, (ISNULL(l.received_qty, 0) - ISNULL(l.ordered_qty, 0)), l.rejected_qty, l.unit_name,
            l.condition, l.hsn_code, l.remarks,
            l.warehouse_location_sno, wl.location_name,
            l.invoice_qty, l.invoice_uom,
            CASE WHEN l.invoice_qty IS NULL OR (l.invoice_uom IS NOT NULL AND l.unit_name IS NOT NULL AND LOWER(l.invoice_uom) <> LOWER(LTRIM(RTRIM(l.unit_name)))) THEN NULL
                 WHEN l.invoice_qty > l.received_qty THEN l.invoice_qty - l.received_qty ELSE 0 END,
            CASE WHEN l.invoice_qty IS NULL OR (l.invoice_uom IS NOT NULL AND l.unit_name IS NOT NULL AND LOWER(l.invoice_uom) <> LOWER(LTRIM(RTRIM(l.unit_name)))) THEN NULL
                 WHEN l.received_qty > l.invoice_qty THEN l.received_qty - l.invoice_qty ELSE 0 END,
            l.hold,
            CASE WHEN l.hold > 0 THEN 'Pending Approval' END,
            @created_by, GETDATE(), 'Y'
        FROM @lines l
        LEFT JOIN dbo.warehouse_location_master wl ON wl.location_sno = l.warehouse_location_sno
        ORDER BY l.idx;

        -- approval requests for the held qty
        IF EXISTS (SELECT 1 FROM @lines WHERE hold > 0)
        BEGIN
            DECLARE @approver VARCHAR(50);
            SELECT TOP 1 @approver = approver_ecno FROM dbo.nt_grn_excess_approval_config WHERE is_active = 'Y' ORDER BY config_sno;
            IF @approver IS NULL
                THROW 53101, 'Received qty is above the PO qty but no excess-receipt approver is configured (nt_grn_excess_approval_config).', 1;

            INSERT INTO dbo.nt_grn_excess_requests (grn_basic_sno, grn_item_sno, po_basic_sno, po_item_sno, prod_sno, prod_name, unit_name,
                po_qty, po_pending_qty, received_qty, excess_qty, approver_ecno, requested_by)
            SELECT @grn_basic_sno, gi.grn_item_sno, @po_basic_sno, gi.po_item_sno, gi.prod_sno, gi.prod_name, gi.unit_name,
                   gi.po_qty, CASE WHEN pb.pending_before < 0 THEN 0 ELSE pb.pending_before END, gi.received_qty, gi.hold_qty, @approver, @created_by
            FROM dbo.grn_item_details gi
            OUTER APPLY (SELECT TOP 1 pending_before FROM @lines l WHERE l.po_item_sno = gi.po_item_sno) pb
            WHERE gi.grn_basic_sno = @grn_basic_sno AND gi.hold_qty > 0;
        END

        INSERT INTO dbo.grn_history_data (
            event_type, po_basic_sno, po_item_sno, grn_basic_sno, gate_entry_sno,
            qty, pending_qty_after, to_status, status_by, remarks
        )
        SELECT 'Item Received', @po_basic_sno, l.po_item_sno, @grn_basic_sno, @gate_entry_sno,
               l.received_qty, (ISNULL(l.ordered_qty, 0) - ISNULL(l.received_qty, 0)), 'Received', @created_by, l.remarks
        FROM @lines l;

        INSERT INTO dbo.grn_history_data (event_type, po_basic_sno, grn_basic_sno, gate_entry_sno, to_status, status_by, remarks)
        VALUES ('GRN Created', @po_basic_sno, @grn_basic_sno, @gate_entry_sno, 'Received', @created_by, @remarks);

        -- debit (shortage) / credit (excess) notes for every line with nothing held
        DECLARE @noteJson NVARCHAR(MAX) = (SELECT @grn_basic_sno AS grn_basic_sno, @created_by AS created_by FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        EXEC dbo.sp_nt_GRN_RaiseAutoNotes @jsonInput = @noteJson;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT
        b.grn_basic_sno,
        'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-'
            + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
        b.gate_entry_sno, b.po_basic_sno, b.vendor_sno,
        CONVERT(VARCHAR(10), b.received_date, 120) AS received_date,
        b.doc_ref_no, CONVERT(VARCHAR(10), b.invoice_date, 120) AS invoice_date, b.invoice_amount, b.invoice_doc_url,
        b.vehicle_no, b.challan_no, b.remarks, b.status,
        b.com_sno, b.div_sno, b.brn_sno, b.dept_sno,
        CONVERT(VARCHAR(30), b.created_date, 120) AS created_at
    FROM dbo.grn_basic_info b
    WHERE b.grn_basic_sno = @grn_basic_sno;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 10. sp_nt_GetGRNsByPO — exposes invoice / shortage / excess / approval fields ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNsByPO
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_basic_sno INT = JSON_VALUE(@jsonInput, '$.po_basic_sno');
    DECLARE @HierarchyJson NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy');

    SELECT
        b.grn_basic_sno,
        'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
        b.gate_entry_sno,
        ge.gate_entry_no,
        b.po_basic_sno,
        p.po_df_no                                  AS po_no,
        b.vendor_sno,
        k.company_name                              AS vendor_name,
        CONVERT(VARCHAR(10), b.received_date, 120)   AS received_date,
        b.doc_ref_no,
        b.vehicle_no,
        b.challan_no,
        b.remarks,
        b.status,
        b.com_sno, b.div_sno, b.brn_sno, b.dept_sno,
        b.created_by                                 AS received_by,
        b.created_by                                 AS received_by_name,
        CONVERT(VARCHAR(30), b.created_date, 120)     AS created_at,
        (
            SELECT
                gi.grn_item_sno,
                gi.po_item_sno,
                gi.prod_sno,
                gi.prod_name,
                gi.specification,
                gi.po_qty                            AS ordered_qty,
                gi.received_qty,
                gi.rejected_qty,
                gi.unit_name,
                gi.condition,
                gi.hsn_code,
                gi.remarks,
                gi.warehouse_location_sno,
                gi.warehouse_location_name,
                gi.invoice_qty,
                gi.invoice_uom,
                gi.shortage_qty,
                gi.excess_qty,
                gi.hold_qty,
                gi.excess_status
            FROM dbo.grn_item_details gi
            WHERE gi.grn_basic_sno = b.grn_basic_sno
              AND gi.is_active = 'Y'
            FOR JSON PATH
        ) AS items
    FROM dbo.grn_basic_info b
    LEFT JOIN dbo.nt_gate_entry ge
        ON ge.gate_entry_sno = b.gate_entry_sno
    LEFT JOIN dbo.po_request_info p
        ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k
        ON k.kyc_basic_info_sno = b.vendor_sno
    WHERE b.po_basic_sno = @po_basic_sno
      AND b.is_active = 'Y'
      AND (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                WHERE h.com_sno = b.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = b.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = b.brn_sno)
          )
      )
    ORDER BY b.grn_basic_sno DESC;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── approve / reject ────────────────────────────────────────────────────────
-- @jsonInput: { grn_basic_sno, action: 'approve'|'reject', approved_by, comments }
-- Returns result = APPROVED_NEXT | FINAL | REJECTED (+ next_approver).
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproveGRN
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @grn INT = JSON_VALUE(@jsonInput, '$.grn_basic_sno'),
            @action VARCHAR(10) = LOWER(JSON_VALUE(@jsonInput, '$.action')),
            @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.approved_by'),
            @comments NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.comments');

    IF @action NOT IN ('approve', 'reject') THROW 53210, 'action must be approve or reject.', 1;

    DECLARE @status VARCHAR(20), @cur VARCHAR(30), @wf INT, @gate INT, @po INT, @creator VARCHAR(30);
    SELECT @status = status, @cur = current_approver_id, @wf = workflow_types_id, @gate = gate_entry_sno,
           @po = po_basic_sno, @creator = created_by
    FROM dbo.grn_basic_info WHERE grn_basic_sno = @grn AND is_active = 'Y';

    IF @status IS NULL THROW 53211, 'GRN not found.', 1;
    IF @status <> 'Pending Approval' THROW 53212, 'This GRN is not awaiting approval.', 1;
    IF @cur IS NULL OR @cur <> @by THROW 53213, 'You are not the current approver of this GRN.', 1;
    IF @action = 'reject' AND (@comments IS NULL OR LTRIM(RTRIM(@comments)) = '')
        THROW 53214, 'Remarks are required to reject.', 1;

    BEGIN TRANSACTION;
    BEGIN TRY
        IF @action = 'reject'
        BEGIN
            UPDATE dbo.grn_basic_info SET status = 'Rejected', current_approver_id = NULL WHERE grn_basic_sno = @grn;
            UPDATE dbo.grn_item_details SET is_active = 'N' WHERE grn_basic_sno = @grn;
            UPDATE dbo.nt_grn_excess_requests
               SET status = 'Rejected', acted_by = @by, acted_at = GETDATE(), remarks = N'GRN rejected'
             WHERE grn_basic_sno = @grn AND status = 'Pending';
            UPDATE dbo.nt_gate_entry SET status = 'In', updated_by = @by, updated_at = GETDATE()
             WHERE gate_entry_sno = @gate AND status = 'GRN Done';
            INSERT INTO dbo.grn_approval_history (grn_basic_sno, action_type, status_by, comment)
            VALUES (@grn, 'REJECTED', @by, @comments);
            INSERT INTO dbo.grn_history_data (event_type, po_basic_sno, grn_basic_sno, gate_entry_sno, to_status, status_by, remarks)
            VALUES ('GRN Rejected', @po, @grn, @gate, 'Rejected', @by, @comments);
            COMMIT TRANSACTION;
            SELECT 'REJECTED' AS result, @grn AS grn_basic_sno, @creator AS created_by, CAST(NULL AS VARCHAR(30)) AS next_approver;
            RETURN;
        END

        -- next approver after the current one in the workflow's stage list
        DECLARE @next VARCHAR(30) = NULL;
        DECLARE @stages TABLE (seq INT, ecno VARCHAR(30));
        INSERT INTO @stages (seq, ecno)
        SELECT CAST(j.[key] AS INT), JSON_VALUE(j.[value], '$.approver_ecno')
        FROM dbo.workflow_stage ws CROSS APPLY OPENJSON(ws.stage_order_json) j
        WHERE ws.workflow_types_id = @wf AND ws.is_active = 'Y';
        DECLARE @curseq INT = (SELECT MIN(seq) FROM @stages WHERE ecno = @cur);
        SELECT TOP 1 @next = ecno FROM @stages WHERE seq > ISNULL(@curseq, 2147483647) ORDER BY seq;

        INSERT INTO dbo.grn_approval_history (grn_basic_sno, action_type, status_by, comment)
        VALUES (@grn, 'APPROVED', @by, @comments);

        IF @next IS NULL
        BEGIN
            UPDATE dbo.grn_basic_info SET status = 'Approved', current_approver_id = NULL, approved_at = GETDATE()
             WHERE grn_basic_sno = @grn;
            INSERT INTO dbo.grn_history_data (event_type, po_basic_sno, grn_basic_sno, gate_entry_sno, to_status, status_by, remarks)
            VALUES ('GRN Approved', @po, @grn, @gate, 'Approved', @by, @comments);
            COMMIT TRANSACTION;
            SELECT 'FINAL' AS result, @grn AS grn_basic_sno, @creator AS created_by, CAST(NULL AS VARCHAR(30)) AS next_approver;
        END
        ELSE
        BEGIN
            UPDATE dbo.grn_basic_info SET current_approver_id = @next WHERE grn_basic_sno = @grn;
            COMMIT TRANSACTION;
            SELECT 'APPROVED_NEXT' AS result, @grn AS grn_basic_sno, @creator AS created_by, @next AS next_approver;
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- 57_grn_approvals_full_details.sql   (Non_Trade)
-- sp_nt_GetGRNApprovals now returns the full GRN for the approval screen: PO no, supplier, gate entry,
-- uploaded invoice (no / date / amount / document), challan, vehicle, remarks, org names and the lines
-- (items JSON incl. shortage / excess). Same inputs and result sets as sql/40. Re-runnable.
-- ============================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNApprovals
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @appr VARCHAR(30) = NULLIF(JSON_VALUE(@jsonInput, '$.approver_ecno'), ''),
            @grn INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.grn_basic_sno') AS INT);

    SELECT b.grn_basic_sno,
           'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
           b.po_basic_sno, p.po_df_no AS po_no, b.vendor_sno, k.company_name AS vendor_name,
           CONVERT(VARCHAR(10), b.received_date, 120) AS received_date,
           b.status, b.current_approver_id, b.created_by, CONVERT(VARCHAR(30), b.created_date, 120) AS created_at,
           b.com_sno, b.div_sno, b.brn_sno, b.dept_sno,
           ge.gate_entry_no, b.doc_ref_no, CONVERT(VARCHAR(10), b.invoice_date, 120) AS invoice_date,
           b.invoice_amount, b.invoice_doc_url, b.vehicle_no, b.challan_no, b.remarks,
           (SELECT COUNT(*) FROM dbo.grn_item_details gi WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y') AS item_count,
           (SELECT ISNULL(SUM(gi.received_qty), 0) FROM dbo.grn_item_details gi WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y') AS total_received_qty,
           (SELECT gi.grn_item_sno, gi.prod_name, gi.specification, gi.po_qty AS ordered_qty, gi.received_qty, gi.rejected_qty,
                   gi.unit_name, gi.condition, gi.hsn_code, gi.remarks, gi.warehouse_location_name,
                   gi.invoice_qty, gi.invoice_uom, gi.shortage_qty, gi.excess_qty, gi.hold_qty, gi.excess_status
            FROM dbo.grn_item_details gi WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y'
            FOR JSON PATH) AS items
    FROM dbo.grn_basic_info b
    LEFT JOIN dbo.nt_gate_entry ge ON ge.gate_entry_sno = b.gate_entry_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = b.vendor_sno
    WHERE b.is_active = 'Y'
      AND ((@grn IS NOT NULL AND b.grn_basic_sno = @grn)
        OR (@grn IS NULL AND b.status = 'Pending Approval' AND (@appr IS NULL OR b.current_approver_id = @appr)))
    ORDER BY b.grn_basic_sno DESC;

    SELECT h.grn_basic_sno, h.action_type, h.status_by, h.comment, CONVERT(VARCHAR(30), h.created_at, 120) AS created_at
    FROM dbo.grn_approval_history h
    WHERE (@grn IS NOT NULL AND h.grn_basic_sno = @grn)
    ORDER BY h.history_sno;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_GetInventoryItems: HierarchyJson now also matches dept_sno ─────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetInventoryItems
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @category  VARCHAR(50)  = NULL;
    DECLARE @warehouse VARCHAR(100) = NULL;
    DECLARE @status    VARCHAR(20)  = NULL;
    DECLARE @com_sno   INT          = NULL;
    DECLARE @div_sno   INT          = NULL;
    DECLARE @brn_sno   INT          = NULL;
    DECLARE @dept_sno  INT          = NULL;
    DECLARE @exclude_non_regular BIT = 0;
    DECLARE @HierarchyJson NVARCHAR(MAX) = NULL;

    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @category  = JSON_VALUE(@jsonInput, '$.category');
        SET @warehouse = JSON_VALUE(@jsonInput, '$.warehouse');
        SET @status    = JSON_VALUE(@jsonInput, '$.status');
        SET @com_sno   = JSON_VALUE(@jsonInput, '$.com_sno');
        SET @div_sno   = JSON_VALUE(@jsonInput, '$.div_sno');
        SET @brn_sno   = JSON_VALUE(@jsonInput, '$.brn_sno');
        SET @dept_sno  = JSON_VALUE(@jsonInput, '$.dept_sno');
        SET @exclude_non_regular = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.exclude_non_regular') AS BIT), 0);
        SET @HierarchyJson = JSON_QUERY(@jsonInput, '$.hierarchy');
    END

    SELECT
        i.item_sno, i.item_code, i.item_name, i.category, i.sub_category, i.uom,
        i.current_stock, i.min_stock, i.max_stock, i.reorder_qty, i.warehouse,
        i.location AS location_code,
        wl.location_name,
        i.cost_price, i.selling_price, i.status, i.hsn_code, i.description, i.prod_sno,
        i.com_sno, c.com_name,
        i.div_sno, dv.div_name,
        i.brn_sno, br.brn_name,
        i.dept_sno, dp.dept_name,
        sl.min_qty       AS master_min_qty,
        sl.max_qty       AS master_max_qty,
        sl.reorder_level AS master_reorder_level,
        sl.scope_type    AS master_scope_type,
        scm.subcat_stock_type,
        scm.perishable_days,
        CONVERT(VARCHAR(10), lr.last_received_date, 120) AS last_received_date,
        CASE WHEN lr.last_received_date IS NOT NULL
             THEN DATEDIFF(DAY, lr.last_received_date, GETDATE())
             ELSE NULL END AS days_since_last_received,
        CASE WHEN scm.subcat_stock_type = 'Perishable'
                  AND scm.perishable_days IS NOT NULL
                  AND i.current_stock > 0
                  AND lr.last_received_date IS NOT NULL
                  AND DATEDIFF(DAY, lr.last_received_date, GETDATE()) > scm.perishable_days
             THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS is_expiry_stock,
        CONVERT(VARCHAR(30), i.created_at, 120) AS created_at,
        CONVERT(VARCHAR(30), i.updated_at, 120) AS updated_at
    FROM dbo.nt_inventory_items i
    LEFT JOIN dbo.company_master c   ON c.com_sno  = i.com_sno
    LEFT JOIN dbo.division_master dv ON dv.div_sno = i.div_sno
    LEFT JOIN dbo.branch_master br   ON br.brn_sno = i.brn_sno
    LEFT JOIN dbo.dept_master dp     ON dp.dept_sno = i.dept_sno
    LEFT JOIN dbo.product_master pm      ON pm.prod_sno   = i.prod_sno
    LEFT JOIN dbo.subcategory_master scm ON scm.subcat_sno = pm.subcat_sno
    LEFT JOIN dbo.warehouse_location_master wl ON wl.location_code = i.location
    OUTER APPLY (
        SELECT TOP 1
            p.min_qty, p.max_qty, p.reorder_level, p.scope_type,
            CASE
                WHEN p.scope_type = 'LOCATION' THEN 100
                WHEN p.brn_sno IS NOT NULL THEN 3
                WHEN p.div_sno IS NOT NULL THEN 2
                ELSE 1
            END AS specificity
        FROM dbo.product_stock_level_master p
        WHERE i.prod_sno IS NOT NULL
          AND p.prod_sno = i.prod_sno
          AND p.is_active = 'Y'
          AND (
                (p.scope_type = 'LOCATION' AND wl.location_sno IS NOT NULL AND p.location_sno = wl.location_sno)
             OR (p.scope_type = 'ORG' AND p.com_sno = i.com_sno
                 AND (p.div_sno IS NULL OR p.div_sno = i.div_sno)
                 AND (p.brn_sno IS NULL OR p.brn_sno = i.brn_sno))
              )
        ORDER BY specificity DESC
    ) sl
    OUTER APPLY (
        SELECT MAX(gb.received_date) AS last_received_date
        FROM dbo.grn_item_details gi
        JOIN dbo.grn_basic_info gb ON gb.grn_basic_sno = gi.grn_basic_sno
        WHERE i.prod_sno IS NOT NULL
          AND gi.prod_sno = i.prod_sno
          AND gi.is_active = 'Y'
          AND gb.is_active = 'Y'
    ) lr
    WHERE (@category  IS NULL OR i.category  = @category)
      AND (@warehouse IS NULL OR i.warehouse = @warehouse)
      AND ((@status IS NULL AND ISNULL(i.status, 'Active') <> 'Discontinued' /* sql/110: Discontinued is not stock */) OR i.status = @status)
      AND (@com_sno   IS NULL OR i.com_sno   = @com_sno)
      AND (@div_sno   IS NULL OR i.div_sno   = @div_sno)
      AND (@brn_sno   IS NULL OR i.brn_sno   = @brn_sno)
      AND (@dept_sno  IS NULL OR i.dept_sno  = @dept_sno)
      AND (@exclude_non_regular = 0 OR ISNULL(scm.subcat_stock_type, 'Regular') NOT IN ('Non-Regular', 'Perishable'))
      AND (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno') h
                WHERE h.com_sno = i.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = i.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = i.brn_sno)
                  AND (h.dept_sno IS NULL OR h.dept_sno = i.dept_sno)
          )
      )
    ORDER BY i.item_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── approved POs with an advance -> advance payments waiting in Payment Run ────
-- The advance on a quotation (supplier_advance) is only a term. When its PO is approved the advance falls due: a payment_info row
-- of type ADVANCE, already 'Approved' (the PO approval is the authority), per stage (adv_issue_stages, else one stage for the whole
-- advance). It is paid in Payment Run like any payment; on paying, sp_nt_CreatePaymentBatch records it as a supplier advance
-- (nt_supplier_advance_payment) and the PO's bill payments net it off. A stage is created once: cancelling it leaves it cancelled.
-- Only POs dated on/after ADVANCE_FROM_DATE (nt_payment_run_setting) are picked up, so old test POs do not flood the run.
CREATE OR ALTER PROCEDURE dbo.sp_nt_SyncPoAdvancePayments
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @from DATE = ISNULL((SELECT TRY_CAST(setting_value AS DATE) FROM dbo.nt_payment_run_setting WHERE setting_key = 'ADVANCE_FROM_DATE'), '20261023');

    CREATE TABLE #c (po_basic_sno INT, po_no VARCHAR(40), vendor_sno INT, com_sno INT, div_sno INT, brn_sno INT, dept_sno INT, stage_no INT, amount DECIMAL(18,2), due_date DATE);

    ;WITH po AS (
        SELECT p.po_basic_sno, p.po_df_no, p.vendor_sno, p.com_sno, p.div_sno, p.brn_sno, p.dept_sno, CAST(p.po_date AS DATE) AS po_date,
               a.advance_payment_pct, a.gst_applicable, a.gst_pct, a.adv_issue_stages,
               ISNULL((SELECT SUM(i.total_amount) FROM dbo.supplier_quotation_items i WHERE i.sq_basic_sno = q.sq_basic_sno AND i.is_active = '1'), 0)
                 + ISNULL(q.freight_charges, 0) + ISNULL(q.other_charges, 0)
                 - CASE WHEN ISNULL(q.buyback_available, 0) = 1 THEN ISNULL(q.buyback_value, 0) ELSE 0 END AS base_total
        FROM dbo.po_request_info p
        JOIN dbo.supplier_quotation_info q ON q.pr_basic_sno = p.pr_basic_sno AND q.vendor_sno = p.vendor_sno AND q.is_selected = '1' AND q.is_active = '1' AND q.advance_payment_required = 1
        JOIN dbo.supplier_advance a ON a.sq_basic_sno = q.sq_basic_sno AND a.is_active = 'Y'
        WHERE p.status = 'A' AND p.is_active = 'Y' AND p.vendor_sno IS NOT NULL AND CAST(p.po_date AS DATE) >= @from
          AND NOT EXISTS (SELECT 1 FROM dbo.invoice_info ii JOIN dbo.invoice_allocation_details iad ON iad.invoice_sno = ii.invoice_sno
                          JOIN dbo.payment_allocation_details pad ON pad.invoice_alloc_sno = iad.invoice_alloc_sno WHERE ii.po_basic_sno = p.po_basic_sno)   -- a bill of this PO is already being paid: too late for an advance
    )
    INSERT INTO #c
    SELECT po.po_basic_sno, po.po_df_no, po.vendor_sno, po.com_sno, po.div_sno, po.brn_sno, po.dept_sno,
           TRY_CAST(JSON_VALUE(s.value, '$.stage_no') AS INT), TRY_CAST(JSON_VALUE(s.value, '$.amount') AS DECIMAL(18,2)),
           DATEADD(DAY, ISNULL(TRY_CAST(JSON_VALUE(s.value, '$.due_days') AS INT), 0), po.po_date)
    FROM po CROSS APPLY OPENJSON(CASE WHEN ISJSON(po.adv_issue_stages) = 1 THEN po.adv_issue_stages ELSE '[]' END) s;

    ;WITH po AS (
        SELECT p.po_basic_sno, p.po_df_no, p.vendor_sno, p.com_sno, p.div_sno, p.brn_sno, p.dept_sno, CAST(p.po_date AS DATE) AS po_date,
               a.advance_payment_pct, a.gst_applicable, a.gst_pct, a.adv_issue_stages,
               ISNULL((SELECT SUM(i.total_amount) FROM dbo.supplier_quotation_items i WHERE i.sq_basic_sno = q.sq_basic_sno AND i.is_active = '1'), 0)
                 + ISNULL(q.freight_charges, 0) + ISNULL(q.other_charges, 0)
                 - CASE WHEN ISNULL(q.buyback_available, 0) = 1 THEN ISNULL(q.buyback_value, 0) ELSE 0 END AS base_total
        FROM dbo.po_request_info p
        JOIN dbo.supplier_quotation_info q ON q.pr_basic_sno = p.pr_basic_sno AND q.vendor_sno = p.vendor_sno AND q.is_selected = '1' AND q.is_active = '1' AND q.advance_payment_required = 1
        JOIN dbo.supplier_advance a ON a.sq_basic_sno = q.sq_basic_sno AND a.is_active = 'Y'
        WHERE p.status = 'A' AND p.is_active = 'Y' AND p.vendor_sno IS NOT NULL AND CAST(p.po_date AS DATE) >= @from
          AND NOT EXISTS (SELECT 1 FROM dbo.invoice_info ii JOIN dbo.invoice_allocation_details iad ON iad.invoice_sno = ii.invoice_sno
                          JOIN dbo.payment_allocation_details pad ON pad.invoice_alloc_sno = iad.invoice_alloc_sno WHERE ii.po_basic_sno = p.po_basic_sno)   -- a bill of this PO is already being paid: too late for an advance
    )
    INSERT INTO #c
    SELECT po.po_basic_sno, po.po_df_no, po.vendor_sno, po.com_sno, po.div_sno, po.brn_sno, po.dept_sno, 1,
           ROUND(po.base_total * po.advance_payment_pct / 100.0 * (1 + CASE WHEN po.gst_applicable = 'Y' THEN ISNULL(po.gst_pct, 0) / 100.0 ELSE 0 END), 2), po.po_date
    FROM po WHERE NOT EXISTS (SELECT 1 FROM #c c WHERE c.po_basic_sno = po.po_basic_sno);

    DELETE FROM #c WHERE stage_no IS NULL OR amount IS NULL OR amount <= 0;
    DELETE c FROM #c c WHERE EXISTS (SELECT 1 FROM dbo.payment_info x WHERE x.payment_type = 'ADVANCE' AND x.po_basic_sno = c.po_basic_sno AND x.adv_stage_no = c.stage_no);
    IF NOT EXISTS (SELECT 1 FROM #c) RETURN;

    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @lk INT;
        EXEC @lk = sp_getapplock @Resource = N'pay_advance_sync', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 5000;
        IF @lk < 0 BEGIN ROLLBACK TRANSACTION; RETURN; END

        DECLARE @po INT, @st INT, @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT, @pno VARCHAR(30), @psno INT;
        DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT po_basic_sno, stage_no FROM #c ORDER BY po_basic_sno, stage_no;
        OPEN cur; FETCH NEXT FROM cur INTO @po, @st;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.payment_info WHERE payment_type = 'ADVANCE' AND po_basic_sno = @po AND adv_stage_no = @st)
            BEGIN
                SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(payment_no, 6) AS INT)), 0) + 1 FROM dbo.payment_info WITH (UPDLOCK, HOLDLOCK) WHERE payment_no LIKE 'PAY-' + @year + '-%';
                SET @pno = 'PAY-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
                INSERT INTO dbo.payment_info (payment_no, vendor_sno, payment_date, amount, mode, status, remarks, is_active, created_by, created_date, approved_at,
                                              gross_amount, tds_amount, advance_adjusted, note_adjusted, net_paid, com_sno, div_sno, brn_sno, dept_sno,
                                              payment_type, po_basic_sno, adv_stage_no, adv_due_date)
                SELECT @pno, c.vendor_sno, c.due_date, c.amount, 'NEFT', 'Approved', LEFT('Advance for PO ' + c.po_no + CASE WHEN c.stage_no > 1 THEN ' (stage ' + CAST(c.stage_no AS VARCHAR(5)) + ')' ELSE '' END, 500),
                       'Y', 'SYSTEM', GETDATE(), GETDATE(), c.amount, 0, 0, 0, c.amount, c.com_sno, c.div_sno, c.brn_sno, c.dept_sno, 'ADVANCE', c.po_basic_sno, c.stage_no, c.due_date
                FROM #c c WHERE c.po_basic_sno = @po AND c.stage_no = @st;
                SET @psno = SCOPE_IDENTITY();
                INSERT INTO dbo.payment_approval_history (payment_sno, action_type, status_by, comment) VALUES (@psno, 'APPROVED', 'SYSTEM', N'Advance due on the approved PO - waiting in Payment Run');
            END
            FETCH NEXT FROM cur INTO @po, @st;
        END
        CLOSE cur; DEALLOCATE cur;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- Quotation vendor picker (Purchase page). Approved KYCs (vw_get_kyc), Product and Product & Service suppliers only (a
-- Service-only supplier belongs to the Services pages). sql/172. THROW in the CATCH: the old empty CATCH turned any error into
-- an empty vendor list (fixed the same way on Dev).
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedVendors
AS
BEGIN TRY
    SELECT v.*
    FROM dbo.vw_get_kyc v
    JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = v.kyc_basic_info_sno
    WHERE (k.vendor_category IS NULL OR k.vendor_category IN ('PRODUCT', 'BOTH'));
END TRY
BEGIN CATCH
    THROW;
END CATCH
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── approve / reject / forward / send back ──────────────────
CREATE OR ALTER PROCEDURE dbo.sp_approve_special_agreement
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.special_agreement_sno') AS INT),
                @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.approved_by'),
                @action VARCHAR(20) = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action')))),
                @comments NVARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.comments'))), ''),
                @send_back_to VARCHAR(30) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.send_back_to'))), '');

        IF @sno IS NULL OR @by IS NULL THROW 58330, 'special_agreement_sno and approved_by are required.', 1;
        IF @action IS NULL OR @action NOT IN ('approve', 'reject', 'forward', 'send_back')
            THROW 58331, 'Invalid action. Must be approve, reject, forward or send_back.', 1;

        DECLARE @wf INT, @ver INT;
        SELECT @wf = workflow_types_id, @ver = version_no FROM dbo.special_agreement WITH (UPDLOCK)
        WHERE special_agreement_sno = @sno AND is_active = 'Y' AND status = 'P' AND current_approver_id = @by;
        IF @ver IS NULL THROW 58332, 'This agreement is not waiting for your approval.', 1;

        -- stages come from the workflow itself, never from the client
        DECLARE @st TABLE (seq_no INT, approver_ecno VARCHAR(30), can_forward CHAR(1), can_backward CHAR(1));
        INSERT INTO @st (seq_no, approver_ecno, can_forward, can_backward)
        SELECT CAST(j.[key] AS INT), JSON_VALUE(j.value, '$.approver_ecno'), JSON_VALUE(j.value, '$.can_forward'), JSON_VALUE(j.value, '$.can_backward')
        FROM dbo.workflow_stage ws CROSS APPLY OPENJSON(ws.stage_order_json) j
        WHERE ws.workflow_types_id = @wf AND ws.is_active = 'Y';

        DECLARE @cur_seq INT = (SELECT MIN(seq_no) FROM @st WHERE approver_ecno = @by);
        IF @cur_seq IS NULL THROW 58333, 'You are not an approver in this agreement''s workflow.', 1;

        IF @action IN ('forward', 'send_back')
        BEGIN
            DECLARE @target VARCHAR(30);
            IF @action = 'forward'
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM @st WHERE seq_no = @cur_seq AND can_forward = 'Y') THROW 58334, 'Forwarding is not enabled for your approval stage.', 1;
                SELECT TOP 1 @target = approver_ecno FROM @st WHERE seq_no > @cur_seq ORDER BY seq_no;
                IF @target IS NULL THROW 58335, 'There is no later approver to forward this to.', 1;
            END
            ELSE
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM @st WHERE seq_no = @cur_seq AND can_backward = 'Y') THROW 58336, 'Sending back is not enabled for your approval stage.', 1;
                IF @send_back_to IS NULL OR NOT EXISTS (SELECT 1 FROM @st WHERE approver_ecno = @send_back_to AND seq_no < @cur_seq)
                    THROW 58337, 'Choose an earlier approver in the workflow to send this back to.', 1;
                IF @comments IS NULL THROW 58338, 'A reason is required when sending back.', 1;
                SET @target = @send_back_to;
            END
            INSERT INTO dbo.special_agreement_history (special_agreement_sno, action_type, status_by, comment, version_no)
            VALUES (@sno, CASE WHEN @action = 'forward' THEN 'FORWARDED' ELSE 'SENT_BACK' END, @by,
                    CASE WHEN @action = 'forward' THEN N'Forwarded to ' ELSE N'Sent back to ' END + @target + ISNULL(N': ' + @comments, N''), @ver);
            UPDATE dbo.special_agreement SET current_approver_id = @target WHERE special_agreement_sno = @sno;
            -- the new holder must be told even if they were notified earlier in its life
            UPDATE dbo.approval_notice_log SET status = 'FAILED', error_message = N'Re-notify after ' + @action, modified_at = GETDATE()
            WHERE entity_type = 'SpecialAgreement' AND entity_id = @sno AND approver_ecno = @target AND status = 'SENT';
            COMMIT TRANSACTION;
            SELECT CASE WHEN @action = 'forward' THEN 'FORWARDED' ELSE 'SENT_BACK' END AS result, @sno AS special_agreement_sno, @target AS next_approver;
            RETURN;
        END

        IF @action = 'reject'
        BEGIN
            IF @comments IS NULL THROW 58339, 'A reason is required when rejecting.', 1;
            INSERT INTO dbo.special_agreement_history (special_agreement_sno, action_type, status_by, comment, version_no)
            VALUES (@sno, 'REJECTED', @by, @comments, @ver);
            UPDATE dbo.special_agreement SET status = 'R', current_approver_id = NULL WHERE special_agreement_sno = @sno;
            COMMIT TRANSACTION;
            SELECT 'REJECTED' AS result, @sno AS special_agreement_sno, NULL AS next_approver;
            RETURN;
        END

        DECLARE @next VARCHAR(30);
        SELECT TOP 1 @next = approver_ecno FROM @st WHERE seq_no > @cur_seq ORDER BY seq_no;
        INSERT INTO dbo.special_agreement_history (special_agreement_sno, action_type, status_by, comment, version_no)
        VALUES (@sno, 'APPROVED', @by, @comments, @ver);
        UPDATE dbo.special_agreement
        SET current_approver_id = @next, status = CASE WHEN @next IS NULL THEN 'A' ELSE 'P' END
        WHERE special_agreement_sno = @sno;
        COMMIT TRANSACTION;
        SELECT 'SUCCESS' AS result, @sno AS special_agreement_sno, ISNULL(@next, 'FINAL_STAGE') AS next_approver;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── reads ───────────────────────────────────────────────────
-- Shared shape for the list and the approver inbox. status_effective turns an approved agreement past its
-- end date into 'X' (expired) with no background job.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSpecialAgreements
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @approver VARCHAR(30) = JSON_VALUE(@jsonInput, '$.approver_ecno');
    SELECT sa.special_agreement_sno, sa.agreement_no, sa.agreement_type,
           sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,
           d.com_name, d.div_name, d.brn_name, d.dept_name,
           sa.vendor_sno, k.company_name AS vendor_name, k.supp_code,
           sa.period_start_date, sa.period_end_date, sa.agreement_doc_url, sa.remarks, sa.terms_conditions,
           sa.status AS status_raw,
           CASE WHEN sa.status = 'A' AND sa.period_end_date < CAST(GETDATE() AS DATE) THEN 'X' ELSE sa.status END AS status,
           sa.version_no, sa.current_approver_id, sa.created_by, sa.created_at, sa.modified_at,
           (
               SELECT it.item_sno, it.prod_sno, p.prod_name, p.prod_code, p.uom_sno, um.uom_name,
                      it.rate_amount, it.max_qty, it.remarks
               FROM dbo.special_agreement_item it
               JOIN dbo.product_master p ON p.prod_sno = it.prod_sno
               LEFT JOIN dbo.uom_master um ON um.uom_sno = p.uom_sno
               WHERE it.special_agreement_sno = sa.special_agreement_sno AND it.is_active = 'Y'
               ORDER BY it.item_sno
               FOR JSON PATH
           ) AS items_json,
           (
               SELECT h.action_type, h.status_by, h.comment, h.version_no, h.created_at
               FROM dbo.special_agreement_history h
               WHERE h.special_agreement_sno = sa.special_agreement_sno
               ORDER BY h.history_sno DESC
               FOR JSON PATH
           ) AS history_json,
           (SELECT ws.stage_order_json FROM dbo.workflow_stage ws
            WHERE ws.workflow_types_id = sa.workflow_types_id AND ws.is_active = 'Y') AS stage_order_json
    FROM dbo.special_agreement sa
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    OUTER APPLY (SELECT TOP 1 v.com_name, v.div_name, v.brn_name, v.dept_name FROM dbo.vw_ActiveDeptRecords v
                 WHERE v.dept_sno = sa.dept_sno AND v.brn_sno = sa.brn_sno AND v.div_sno = sa.div_sno AND v.com_sno = sa.com_sno) d
    WHERE sa.is_active = 'Y'
      AND (@approver IS NULL OR (sa.status = 'P' AND sa.current_approver_id = @approver))
    ORDER BY sa.special_agreement_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================================
-- ProductMaster (product_master: prod_sno PK, prod_active). Create SP
-- (sp_nt_CreateProductRecord) is already bulk-safe and untouched â€” only
-- Update/Delete are new. Category/product-code regeneration on category
-- change is intentionally out of scope; Update only touches the columns the
-- Edit form actually exposes.
-- ============================================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateProductRecord
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.prod_sno') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.product_master WHERE prod_sno = @id)
    BEGIN
        RAISERROR('Product not found.', 16, 1);
        RETURN;
    END

    IF TRY_CAST(JSON_VALUE(@jsonInput, '$.account_head_sno') AS INT) IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.acct_account_head h WHERE h.head_sno = TRY_CAST(JSON_VALUE(@jsonInput, '$.account_head_sno') AS INT)
                       AND h.is_active = 'Y' AND h.is_group = 'N' AND h.head_type IN ('ASSET', 'EXPENSE'))
    BEGIN
        RAISERROR('Account head must be an active Asset/Expense ledger (not a group).', 16, 1);
        RETURN;
    END

    UPDATE dbo.product_master
    SET cat_sno              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.cat_sno') AS INT), cat_sno),
        subcat_sno           = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.subcat_sno') AS INT), subcat_sno),
        prod_name            = ISNULL(JSON_VALUE(@jsonInput, '$.prod_name'), prod_name),
        prod_description     = ISNULL(JSON_VALUE(@jsonInput, '$.prod_description'), prod_description),
        prod_hsn_code        = ISNULL(JSON_VALUE(@jsonInput, '$.hsn_code'), prod_hsn_code),
        uom_sno              = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.uom_sno') AS INT), uom_sno),
        prod_uom_con_factor  = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.prod_uom_con_factor') AS DECIMAL(18,6)), prod_uom_con_factor),
        prod_uom_con_uom_sno = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.prod_uom_con_uom_sno') AS INT), prod_uom_con_uom_sno),
        account_head_sno     = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.account_head_sno') AS INT), account_head_sno),
        prod_modified_date   = GETDATE(),
        prod_modified_by     = JSON_VALUE(@jsonInput, '$.modified_by')
    WHERE prod_sno = @id;

    SELECT * FROM dbo.product_master WHERE prod_sno = @id;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPoItemsForInvoiceAllocation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_basic_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.po_basic_sno') AS INT);

    IF @po_basic_sno IS NULL
        THROW 54020, 'po_basic_sno is required.', 1;

    SELECT
        poi.po_item_sno,
        ISNULL(poi.po_section, 'MATERIAL')          AS po_section,
        poi.prod_sno,
        ISNULL(poi.prod_name, pm.prod_name)         AS prod_name,
        poi.service_sno,
        sm.service_name,
        poi.qty,
        poi.unit_name,
        poi.net_cost                                AS line_value,
        ISNULL(alloc.already_allocated, 0)          AS already_allocated,
        (
            SELECT ISNULL(SUM(g.received_qty - ISNULL(g.rejected_qty, 0)), 0)
            FROM dbo.grn_item_details g
            WHERE g.po_item_sno = poi.po_item_sno AND g.is_active = 'Y'
        ) AS received_qty
    FROM dbo.po_item_details poi
    LEFT JOIN dbo.product_master pm ON pm.prod_sno = poi.prod_sno
    LEFT JOIN dbo.service_master sm ON sm.service_sno = poi.service_sno
    OUTER APPLY (
        SELECT SUM(iad.allocated_amount) AS already_allocated
        FROM dbo.invoice_allocation_details iad
        WHERE iad.po_item_sno = poi.po_item_sno AND iad.is_active = 'Y'
    ) alloc
    WHERE poi.po_basic_sno = @po_basic_sno
      AND poi.is_active IN ('1', 'Y')  -- po_item_details.is_active observed as '1' in production
    ORDER BY poi.po_item_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 5. create: Statutory = no supplier, optional document ───────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateServiceAgreement
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @com_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        DECLARE @div_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        DECLARE @brn_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        DECLARE @dept_sno           INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        DECLARE @service_sno        INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.service_sno') AS INT);
        DECLARE @vendor_sno         INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
        DECLARE @qty                DECIMAL(18,4) = TRY_CAST(JSON_VALUE(@jsonInput, '$.qty') AS DECIMAL(18,4));
        DECLARE @rate_amount        DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.rate_amount') AS DECIMAL(18,2));
        DECLARE @rate_uom_sno       INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.rate_uom_sno') AS INT);
        DECLARE @recurrence_cadence_sno INT       = TRY_CAST(JSON_VALUE(@jsonInput, '$.recurrence_cadence_sno') AS INT);
        DECLARE @po_generation_day  SMALLINT      = TRY_CAST(JSON_VALUE(@jsonInput, '$.po_generation_day') AS SMALLINT);
        DECLARE @notify_days_before SMALLINT      = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.notify_days_before') AS SMALLINT), 0);
        DECLARE @period_start_date  DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_start_date') AS DATE);
        DECLARE @period_end_date    DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_end_date') AS DATE);
        DECLARE @agreement_doc_url  NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.agreement_doc_url');
        DECLARE @remarks            NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks');
        DECLARE @terms_conditions   NVARCHAR(MAX) = JSON_VALUE(@jsonInput, '$.terms_conditions');
        DECLARE @ceiling_amount     DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.ceiling_amount') AS DECIMAL(18,2));
        DECLARE @created_by         VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.created_by');
        DECLARE @vendors_json       NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.vendors');
        DECLARE @statutory_json     NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.statutory');
        DECLARE @due_json           NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.statutory_due');

        -- sql/157: the type decides what else is required, so it is read first.
        DECLARE @service_type_code VARCHAR(30);
        SELECT @service_type_code = st.service_type_code
        FROM dbo.service_master sm
        JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
        WHERE sm.service_sno = @service_sno AND sm.is_active = 'Y';
        DECLARE @is_statutory BIT = CASE WHEN @service_type_code = 'STATUTORY' THEN 1 ELSE 0 END;

        IF @is_statutory = 1
        BEGIN
            -- a government / utility due: no supplier, one unit, no ceiling; the document is optional
            SELECT @vendor_sno = NULL, @vendors_json = NULL, @qty = 1, @rate_uom_sno = NULL, @ceiling_amount = NULL,
                   @agreement_doc_url = ISNULL(NULLIF(LTRIM(RTRIM(@agreement_doc_url)), ''), N'');
        END
        ELSE IF @vendors_json IS NOT NULL AND ISJSON(@vendors_json) = 1
            -- The first supplier in the split is the primary (service_agreement.vendor_sno).
            SET @vendor_sno = ISNULL(TRY_CAST(JSON_VALUE(@vendors_json, '$[0].vendor_sno') AS INT), @vendor_sno);

        IF @com_sno IS NULL OR @div_sno IS NULL OR @brn_sno IS NULL OR @dept_sno IS NULL
            OR @service_sno IS NULL OR (@vendor_sno IS NULL AND @is_statutory = 0) OR @created_by IS NULL
            THROW 58101, 'com_sno, div_sno, brn_sno, dept_sno, service_sno, at least one supplier and created_by are required.', 1;

        IF @qty IS NULL OR @qty <= 0
            THROW 58102, 'qty must be a positive quantity.', 1;

        IF @rate_amount IS NULL OR @rate_amount <= 0
            THROW 58103, 'rate_amount must be a positive amount (an approximate value is fine for an Unfixed or Statutory agreement).', 1;

        IF @period_start_date IS NULL OR @period_end_date IS NULL OR @period_end_date <= @period_start_date
            THROW 58104, 'period_start_date and period_end_date are required, and the period must end after it starts.', 1;

        IF @is_statutory = 0 AND (@agreement_doc_url IS NULL OR LTRIM(RTRIM(@agreement_doc_url)) = '')
            THROW 58105, 'agreement_doc_url is required — upload the agreement document before submitting.', 1;

        IF @recurrence_cadence_sno IS NULL
            THROW 58106, 'recurrence_cadence_sno is required — see sp_nt_GetRecurrenceCadenceRecords for valid options.', 1;

        DECLARE @interval_unit VARCHAR(10);
        SELECT @interval_unit = interval_unit FROM dbo.recurrence_cadence_master WHERE recurrence_cadence_sno = @recurrence_cadence_sno AND is_active = 'Y';
        IF @interval_unit IS NULL
            THROW 58107, 'recurrence_cadence_sno does not reference an active recurrence cadence.', 1;

        IF @interval_unit = 'MONTH'
        BEGIN
            IF @po_generation_day IS NULL OR @po_generation_day NOT BETWEEN 1 AND 31
                THROW 58108, 'po_generation_day (1-31) is required for a month-based recurrence cadence.', 1;
        END
        ELSE
            SET @po_generation_day = NULL;

        IF @service_type_code IS NULL OR @service_type_code NOT IN ('FIXED_RECURRING', 'VARIABLE_RECURRING', 'STATUTORY')
            THROW 58109, 'service_sno must reference an active Fixed, Unfixed or Statutory service.', 1;

        IF @service_type_code = 'FIXED_RECURRING'
            SET @ceiling_amount = NULL;
        ELSE IF @ceiling_amount IS NOT NULL AND @ceiling_amount <= 0
            THROW 58112, 'ceiling_amount must be a positive amount when provided.', 1;

        -- ── Resolve the ServiceAgreement workflow for this org scope ───────
        DECLARE @workflow_types_id INT, @first_approver VARCHAR(30);
        SELECT @workflow_types_id = wt.workflow_types_id
        FROM dbo.workflow_types wt
        INNER JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
        WHERE wt.com_sno = @com_sno AND wt.div_sno = @div_sno
          AND wt.brn_sno = @brn_sno AND wt.dept_sno = @dept_sno
          AND awm.entity_type = dbo.fn_resolve_approval_entity('ServiceAgreement', @service_type_code)
          AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y');

        IF @workflow_types_id IS NULL
            THROW 58110, 'No ServiceAgreement workflow configuration found for this company/division/branch/department.', 1;

        SELECT @first_approver = JSON_VALUE(s2.value, '$.approver_ecno')
        FROM dbo.vw_workflow_stages AS ws
        CROSS APPLY OPENJSON(ws.stages_json) AS s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) AS s2
        WHERE ws.workflow_types_id = @workflow_types_id
          AND s.[key] = '0' AND s2.[key] = '0';

        IF @first_approver IS NULL
            THROW 58111, 'No approver found for the first stage of the ServiceAgreement workflow.', 1;

        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
        DECLARE @seq  INT;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(agreement_no, 4) AS INT)), 0) + 1
        FROM dbo.service_agreement WITH (UPDLOCK, HOLDLOCK)
        WHERE agreement_no LIKE 'AGR-' + @year + '-%';
        DECLARE @agreement_no VARCHAR(30) = 'AGR-' + @year + '-' + RIGHT('0000' + CAST(@seq AS VARCHAR(4)), 4);

        INSERT INTO dbo.service_agreement (
            agreement_no, com_sno, div_sno, brn_sno, dept_sno, service_sno, vendor_sno,
            qty, rate_amount, rate_uom_sno, recurrence_cadence_sno, po_generation_day, notify_days_before,
            period_start_date, period_end_date, agreement_doc_url, remarks, terms_conditions, ceiling_amount,
            workflow_types_id, current_approver_id, status, is_active, created_by
        )
        VALUES (
            @agreement_no, @com_sno, @div_sno, @brn_sno, @dept_sno, @service_sno, @vendor_sno,
            @qty, @rate_amount, @rate_uom_sno, @recurrence_cadence_sno, @po_generation_day, @notify_days_before,
            @period_start_date, @period_end_date, @agreement_doc_url, @remarks, @terms_conditions, @ceiling_amount,
            @workflow_types_id, @first_approver, 'P', 'Y', @created_by
        );

        DECLARE @agreement_sno INT = SCOPE_IDENTITY();

        IF @is_statutory = 1
            EXEC dbo.sp_nt_SaveServiceAgreementStatutoryDue @agreement_sno = @agreement_sno, @due_json = @due_json;
        ELSE
        BEGIN
            DECLARE @total_per_cycle DECIMAL(18,2) = ROUND(@rate_amount * @qty, 2), @primary_vendor INT;
            EXEC dbo.sp_nt_SaveServiceAgreementSuppliers
                @agreement_sno = @agreement_sno, @vendors_json = @vendors_json, @fallback_vendor_sno = @vendor_sno,
                @total_amount = @total_per_cycle, @out_primary_vendor_sno = @primary_vendor OUTPUT;
            IF @primary_vendor IS NOT NULL AND @primary_vendor <> @vendor_sno
                UPDATE dbo.service_agreement SET vendor_sno = @primary_vendor WHERE agreement_sno = @agreement_sno;

            EXEC dbo.sp_nt_SaveServiceAgreementStatutory
                @agreement_sno = @agreement_sno, @service_type_code = @service_type_code, @statutory_json = @statutory_json;
        END

        DECLARE @version_no INT;
        EXEC dbo.sp_nt_SnapshotServiceAgreementVersion
            @agreement_sno = @agreement_sno, @action_type = 'SUBMITTED', @submitted_by = @created_by,
            @out_version_no = @version_no OUTPUT;

        INSERT INTO dbo.service_agreement_history (agreement_sno, action_type, status_by, comment, version_no)
        VALUES (@agreement_sno, 'SUBMITTED', @created_by, NULL, @version_no);

        COMMIT TRANSACTION;

        SELECT @agreement_sno AS agreement_sno, @agreement_no AS agreement_no, 'SUCCESS' AS result,
               N'Service agreement submitted for approval.' AS message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 6. edit / renew: same rules ─────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateServiceAgreement
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @agreement_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.agreement_sno') AS INT);
        DECLARE @com_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        DECLARE @div_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        DECLARE @brn_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        DECLARE @dept_sno           INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        DECLARE @service_sno        INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.service_sno') AS INT);
        DECLARE @vendor_sno         INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
        DECLARE @qty                DECIMAL(18,4) = TRY_CAST(JSON_VALUE(@jsonInput, '$.qty') AS DECIMAL(18,4));
        DECLARE @rate_amount        DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.rate_amount') AS DECIMAL(18,2));
        DECLARE @rate_uom_sno       INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.rate_uom_sno') AS INT);
        DECLARE @recurrence_cadence_sno INT       = TRY_CAST(JSON_VALUE(@jsonInput, '$.recurrence_cadence_sno') AS INT);
        DECLARE @po_generation_day  SMALLINT      = TRY_CAST(JSON_VALUE(@jsonInput, '$.po_generation_day') AS SMALLINT);
        DECLARE @notify_days_before SMALLINT      = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.notify_days_before') AS SMALLINT), 0);
        DECLARE @period_start_date  DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_start_date') AS DATE);
        DECLARE @period_end_date    DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_end_date') AS DATE);
        DECLARE @agreement_doc_url  NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.agreement_doc_url');
        DECLARE @remarks            NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks');
        DECLARE @terms_conditions   NVARCHAR(MAX) = JSON_VALUE(@jsonInput, '$.terms_conditions');
        DECLARE @ceiling_amount     DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.ceiling_amount') AS DECIMAL(18,2));
        DECLARE @edited_by          VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.edited_by');
        DECLARE @vendors_json       NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.vendors');
        DECLARE @statutory_json     NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.statutory');
        DECLARE @due_json           NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.statutory_due');

        IF @agreement_sno IS NULL OR @edited_by IS NULL
            THROW 58120, 'agreement_sno and edited_by are required.', 1;

        DECLARE @current_status CHAR(1), @old_period_end DATE;
        SELECT @current_status = status, @old_period_end = period_end_date
        FROM dbo.service_agreement WHERE agreement_sno = @agreement_sno AND is_active = 'Y';
        IF @current_status IS NULL
            THROW 58121, 'Service agreement not found or inactive.', 1;
        IF @current_status NOT IN ('A', 'R', 'X')
            THROW 58122, 'Only an Approved, Rejected or Expired agreement can be edited or renewed (it is currently Pending approval).', 1;

        DECLARE @is_renewal BIT = CASE WHEN @current_status = 'X' THEN 1 ELSE 0 END;

        -- sql/157: the type decides what else is required, so it is read first.
        DECLARE @service_type_code VARCHAR(30);
        SELECT @service_type_code = st.service_type_code
        FROM dbo.service_master sm
        JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
        WHERE sm.service_sno = @service_sno AND sm.is_active = 'Y';
        DECLARE @is_statutory BIT = CASE WHEN @service_type_code = 'STATUTORY' THEN 1 ELSE 0 END;

        IF @is_statutory = 1
            SELECT @vendor_sno = NULL, @vendors_json = NULL, @qty = 1, @rate_uom_sno = NULL, @ceiling_amount = NULL,
                   @agreement_doc_url = ISNULL(NULLIF(LTRIM(RTRIM(@agreement_doc_url)), ''), N'');
        ELSE IF @vendors_json IS NOT NULL AND ISJSON(@vendors_json) = 1
            SET @vendor_sno = ISNULL(TRY_CAST(JSON_VALUE(@vendors_json, '$[0].vendor_sno') AS INT), @vendor_sno);

        IF @com_sno IS NULL OR @div_sno IS NULL OR @brn_sno IS NULL OR @dept_sno IS NULL OR @service_sno IS NULL
           OR (@vendor_sno IS NULL AND @is_statutory = 0)
            THROW 58123, 'com_sno, div_sno, brn_sno, dept_sno, service_sno and at least one supplier are required.', 1;
        IF @qty IS NULL OR @qty <= 0
            THROW 58124, 'qty must be a positive quantity.', 1;
        IF @rate_amount IS NULL OR @rate_amount <= 0
            THROW 58125, 'rate_amount must be a positive amount.', 1;
        IF @period_start_date IS NULL OR @period_end_date IS NULL OR @period_end_date <= @period_start_date
            THROW 58126, 'period_start_date and period_end_date are required, and the period must end after it starts.', 1;
        IF @is_statutory = 0 AND (@agreement_doc_url IS NULL OR LTRIM(RTRIM(@agreement_doc_url)) = '')
            THROW 58127, 'agreement_doc_url is required.', 1;

        IF @is_renewal = 1
        BEGIN
            IF @period_start_date <= @old_period_end
            BEGIN
                DECLARE @renew_msg NVARCHAR(300) = N'A renewal must start after the expired term ended (' + CONVERT(NVARCHAR(10), @old_period_end, 23) + N').';
                THROW 58133, @renew_msg, 1;
            END
            IF @period_end_date < CAST(GETDATE() AS DATE)
                THROW 58134, 'The renewed period has already ended — choose a term that runs beyond today.', 1;
        END

        DECLARE @interval_unit VARCHAR(10);
        SELECT @interval_unit = interval_unit FROM dbo.recurrence_cadence_master WHERE recurrence_cadence_sno = @recurrence_cadence_sno AND is_active = 'Y';
        IF @interval_unit IS NULL
            THROW 58128, 'recurrence_cadence_sno does not reference an active recurrence cadence.', 1;
        IF @interval_unit = 'MONTH'
        BEGIN
            IF @po_generation_day IS NULL OR @po_generation_day NOT BETWEEN 1 AND 31
                THROW 58129, 'po_generation_day (1-31) is required for a month-based recurrence cadence.', 1;
        END
        ELSE
            SET @po_generation_day = NULL;

        IF @service_type_code IS NULL OR @service_type_code NOT IN ('FIXED_RECURRING', 'VARIABLE_RECURRING', 'STATUTORY')
            THROW 58135, 'service_sno must reference an active Fixed, Unfixed or Statutory service.', 1;
        IF @service_type_code = 'FIXED_RECURRING'
            SET @ceiling_amount = NULL;
        ELSE IF @ceiling_amount IS NOT NULL AND @ceiling_amount <= 0
            THROW 58132, 'ceiling_amount must be a positive amount when provided.', 1;

        DECLARE @workflow_types_id INT, @first_approver VARCHAR(30);
        SELECT @workflow_types_id = wt.workflow_types_id
        FROM dbo.workflow_types wt
        INNER JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
        WHERE wt.com_sno = @com_sno AND wt.div_sno = @div_sno
          AND wt.brn_sno = @brn_sno AND wt.dept_sno = @dept_sno
          AND awm.entity_type = dbo.fn_resolve_approval_entity('ServiceAgreement', @service_type_code)
          AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y');
        IF @workflow_types_id IS NULL
            THROW 58130, 'No ServiceAgreement workflow configuration found for this company/division/branch/department.', 1;

        SELECT @first_approver = JSON_VALUE(s2.value, '$.approver_ecno')
        FROM dbo.vw_workflow_stages AS ws
        CROSS APPLY OPENJSON(ws.stages_json) AS s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) AS s2
        WHERE ws.workflow_types_id = @workflow_types_id AND s.[key] = '0' AND s2.[key] = '0';
        IF @first_approver IS NULL
            THROW 58131, 'No approver found for the first stage of the ServiceAgreement workflow.', 1;

        UPDATE dbo.service_agreement
        SET com_sno = @com_sno, div_sno = @div_sno, brn_sno = @brn_sno, dept_sno = @dept_sno,
            service_sno = @service_sno, vendor_sno = @vendor_sno, qty = @qty, rate_amount = @rate_amount,
            rate_uom_sno = @rate_uom_sno, recurrence_cadence_sno = @recurrence_cadence_sno,
            po_generation_day = @po_generation_day, notify_days_before = @notify_days_before,
            period_start_date = @period_start_date, period_end_date = @period_end_date,
            agreement_doc_url = @agreement_doc_url, remarks = @remarks, terms_conditions = @terms_conditions,
            ceiling_amount = @ceiling_amount,
            workflow_types_id = @workflow_types_id, current_approver_id = @first_approver,
            status = 'P', modified_by = @edited_by, modified_at = GETDATE()
        WHERE agreement_sno = @agreement_sno;

        IF @is_statutory = 1
            EXEC dbo.sp_nt_SaveServiceAgreementStatutoryDue @agreement_sno = @agreement_sno, @due_json = @due_json;
        ELSE
        BEGIN
            DECLARE @total_per_cycle DECIMAL(18,2) = ROUND(@rate_amount * @qty, 2), @primary_vendor INT;
            EXEC dbo.sp_nt_SaveServiceAgreementSuppliers
                @agreement_sno = @agreement_sno, @vendors_json = @vendors_json, @fallback_vendor_sno = @vendor_sno,
                @total_amount = @total_per_cycle, @out_primary_vendor_sno = @primary_vendor OUTPUT;
            IF @primary_vendor IS NOT NULL AND @primary_vendor <> @vendor_sno
                UPDATE dbo.service_agreement SET vendor_sno = @primary_vendor WHERE agreement_sno = @agreement_sno;

            EXEC dbo.sp_nt_SaveServiceAgreementStatutory
                @agreement_sno = @agreement_sno, @service_type_code = @service_type_code, @statutory_json = @statutory_json;
        END

        DECLARE @edit_action VARCHAR(20) = CASE WHEN @is_renewal = 1 THEN 'RENEWED' ELSE 'RESUBMITTED' END;
        DECLARE @version_no INT;
        EXEC dbo.sp_nt_SnapshotServiceAgreementVersion
            @agreement_sno = @agreement_sno, @action_type = @edit_action, @submitted_by = @edited_by,
            @out_version_no = @version_no OUTPUT;

        INSERT INTO dbo.service_agreement_history (agreement_sno, action_type, status_by, comment, version_no)
        VALUES (@agreement_sno, @edit_action, @edited_by, NULL, @version_no);

        COMMIT TRANSACTION;

        SELECT @agreement_sno AS agreement_sno, @version_no AS version_no, 'SUCCESS' AS result,
               CASE WHEN @is_renewal = 1 THEN N'Service agreement renewed and submitted for approval.'
                    ELSE N'Service agreement updated and resubmitted for approval.' END AS message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetApprovedVendorsForServicePicker
AS
BEGIN
    SET NOCOUNT ON;

    SELECT kyc_basic_info_sno, company_name, supp_code, email, mobile_number
    FROM dbo.kyc_basic_info
    WHERE status = 'A' AND is_active = 'Y'
    ORDER BY company_name;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServiceAgreementHistory
    @agreement_sno INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT sa.agreement_sno, sa.agreement_no, sa.status, sm.service_name, st.service_type_code,
           (
               SELECT ver.version_no, ver.action_type, ver.outcome, ver.period_start_date, ver.period_end_date,
                      ver.submitted_by, ver.submitted_at, ver.decided_at, ver.superseded_at, ver.note,
                      JSON_QUERY(ver.terms_json) AS terms,
                      (
                          SELECT h.action_type, h.status_by, h.comment, h.created_at
                          FROM dbo.service_agreement_history h
                          WHERE h.agreement_sno = ver.agreement_sno AND ISNULL(h.version_no, 1) = ver.version_no
                          ORDER BY h.history_sno
                          FOR JSON PATH
                      ) AS events
               FROM dbo.service_agreement_version ver
               WHERE ver.agreement_sno = sa.agreement_sno
               ORDER BY ver.version_no DESC
               FOR JSON PATH
           ) AS versions_json,
           (
               SELECT c.cycle_sno, c.billing_period_start, c.qty, c.rate_amount, c.discount_pct, c.gst_pct,
                      c.net_cost, c.status, c.entered_by, c.entered_at,
                      (
                          SELECT cv.vendor_sno, kv.company_name AS vendor_name, cv.share_pct, cv.rate_amount,
                                 cv.net_cost, cv.po_basic_sno, po2.po_df_no AS po_no
                          FROM dbo.service_po_cycle_vendor cv
                          LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = cv.vendor_sno
                          LEFT JOIN dbo.po_request_info po2 ON po2.po_basic_sno = cv.po_basic_sno
                          WHERE cv.cycle_sno = c.cycle_sno
                          ORDER BY cv.cycle_vendor_sno
                          FOR JSON PATH
                      ) AS suppliers
               FROM dbo.service_po_cycle c
               WHERE c.agreement_sno = sa.agreement_sno
               ORDER BY c.billing_period_start DESC, c.cycle_sno DESC
               FOR JSON PATH
           ) AS cycles_json
    FROM dbo.service_agreement sa
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    WHERE sa.agreement_sno = @agreement_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE [dbo].[sp_get_kyc_info]
AS
BEGIN
    SELECT 
       
        bf.*, -- your basic info columns
        
        -- Aggregate addresses into JSON array
        ISNULL((SELECT address_type,door_no,street,area,city,taluk,state,pincode,location_link FROM kyc_address_info af 
         WHERE af.kyc_basic_info_sno = bf.kyc_basic_info_sno 
         FOR JSON PATH), '[]') AS kyc_address,
        
        -- Aggregate bank info into JSON array
        ISNULL((SELECT ac_holder_name,ac_number,ac_type,ifsc,bank_name,bank_branch_name,bank_address,is_primary FROM kyc_bank_info kbi 
         WHERE kbi.kyc_basic_info_sno = bf.kyc_basic_info_sno 
         FOR JSON PATH), '[]') AS kyc_bank_info,
        
        -- Aggregate contacts into JSON array
        ISNULL((SELECT contact_type,contact_name,contact_position,contact_mobile,contact_email,created_date,is_active FROM kyc_contact_info ci 
         WHERE ci.kyc_basic_info_sno = bf.kyc_basic_info_sno 
         FOR JSON PATH), '[]') AS kyc_contact_details,
        
        -- Aggregate documents into JSON array
        ISNULL((SELECT document_type,document_name,document_path,uploaded_date,is_active FROM kyc_document_info di 
         WHERE di.kyc_basic_info_sno = bf.kyc_basic_info_sno 
         FOR JSON PATH), '[]') AS kyc_uploaded_doc
         
    FROM kyc_basic_info bf
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- sql/122_service_approval_forward_send_back.sql
-- Service Agreement + Service PO approval: FORWARD and SEND BACK (the screens only had
-- approve / reject), plus the entry remarks / recent activity on the approver list.
-- Re-runnable (CREATE OR ALTER).
-- Generated by _build122.mjs from the LIVE Non_Trade definitions (see
-- [[project-service-agreement-workflow]] memory for the technique).

CREATE OR ALTER PROCEDURE dbo.sp_approve_service_agreement
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF ISJSON(@jsonInput) = 0
        BEGIN
            RAISERROR('Invalid JSON format for @jsonInput', 16, 1);
            RETURN;
        END

        DECLARE @agreement_sno    INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.agreement_sno') AS INT),
                @comments         VARCHAR(200)  = JSON_VALUE(@jsonInput, '$.comments'),
                @approval_stages  NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.approval_stages'),
                @approved_by      VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.approved_by'),
                @action           VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.action'),
                @send_back_to    VARCHAR(30)   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.send_back_to'))), '');

        IF @agreement_sno IS NULL
        BEGIN
            RAISERROR('agreement_sno is required.', 16, 1);
            RETURN;
        END

        IF @action IS NULL OR LTRIM(RTRIM(LOWER(@action))) NOT IN ('approve', 'reject', 'forward', 'send_back')
        BEGIN
            RAISERROR('Invalid action. Must be ''approve'', ''reject'', ''forward'' or ''send_back''.', 16, 1);
            RETURN;
        END
        SET @action = LOWER(LTRIM(RTRIM(@action)));

        IF @approval_stages IS NULL OR ISJSON(@approval_stages) = 0
        BEGIN
            RAISERROR('Invalid or missing approval_stages in JSON', 16, 1);
            RETURN;
        END

        IF @approved_by IS NULL OR LTRIM(RTRIM(@approved_by)) = ''
        BEGIN
            RAISERROR('Approver EC number is required.', 16, 1);
            RETURN;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.service_agreement WHERE agreement_sno = @agreement_sno AND is_active = 'Y')
        BEGIN
            RAISERROR('Service agreement not found or inactive.', 16, 1);
            RETURN;
        END

        -- The version this decision applies to (sql/88): the highest version_no
        -- is the one currently in approval.
        DECLARE @cur_version INT = (SELECT MAX(version_no) FROM dbo.service_agreement_version WHERE agreement_sno = @agreement_sno);

        BEGIN TRANSACTION;

        CREATE TABLE #approval_stages (
            seq_no INT, approver_ecno VARCHAR(30), stage VARCHAR(100),
            required_approvals VARCHAR(10), is_mandatory CHAR(1), escalation_hours VARCHAR(10),
            approver_condition VARCHAR(200), next_approver_ecno VARCHAR(30),
            can_forward CHAR(1), can_backward CHAR(1), can_edit_data CHAR(1)
        );

        INSERT INTO #approval_stages (
            seq_no, approver_ecno, stage, required_approvals, is_mandatory,
            escalation_hours, approver_condition, next_approver_ecno,
            can_forward, can_backward, can_edit_data
        )
        SELECT
            CAST(ojBase.[key] AS INT),
            JSON_VALUE(ojBase.[value], '$.approver_ecno'),
            JSON_VALUE(ojBase.[value], '$.stage'),
            JSON_VALUE(ojBase.[value], '$.required_approvals'),
            JSON_VALUE(ojBase.[value], '$.is_mandatory'),
            JSON_VALUE(ojBase.[value], '$.escalation_hours'),
            JSON_VALUE(ojBase.[value], '$.approver_condition'),
            JSON_VALUE(ojBase.[value], '$.next_approver_ecno'),
            JSON_VALUE(ojBase.[value], '$.can_forward'),
            JSON_VALUE(ojBase.[value], '$.can_backward'),
            JSON_VALUE(ojBase.[value], '$.can_edit_data')
        FROM OPENJSON(@approval_stages) AS ojBase;


        -- ── Forward / send back (sql/122) ─────────────────────────────────────
        -- Forward hands the item to the NEXT approver in the workflow without
        -- approving it; send back returns it to an EARLIER approver (who then
        -- approves it onward again). Both need the stage's can_forward /
        -- can_backward flag, and only the current approver may use them. The
        -- stage list is read from the workflow itself, not trusted from the client.
        IF @action IN ('forward', 'send_back')
        BEGIN
            DECLARE @fs_json NVARCHAR(MAX) = (
                SELECT TOP 1 ws.stage_order_json
                FROM dbo.workflow_stage ws
                JOIN dbo.service_agreement t ON t.workflow_types_id = ws.workflow_types_id
                WHERE t.agreement_sno = @agreement_sno AND ws.is_active = 'Y'
            );
            IF @fs_json IS NULL OR ISJSON(@fs_json) = 0 SET @fs_json = @approval_stages;

            DECLARE @fs TABLE (seq_no INT, approver_ecno VARCHAR(30), stage VARCHAR(100), can_forward CHAR(1), can_backward CHAR(1));
            INSERT INTO @fs (seq_no, approver_ecno, stage, can_forward, can_backward)
            SELECT CAST(j.[key] AS INT), JSON_VALUE(j.[value], '$.approver_ecno'), JSON_VALUE(j.[value], '$.stage'),
                   JSON_VALUE(j.[value], '$.can_forward'), JSON_VALUE(j.[value], '$.can_backward')
            FROM OPENJSON(@fs_json) j;

            IF NOT EXISTS (SELECT 1 FROM dbo.service_agreement WHERE agreement_sno = @agreement_sno AND status = 'P' AND current_approver_id = @approved_by)
            BEGIN
                RAISERROR('Only the current approver can forward or send back this agreement.', 16, 1);
                RETURN;
            END

            DECLARE @cur_seq INT = (SELECT MIN(seq_no) FROM @fs WHERE approver_ecno = @approved_by);
            IF @cur_seq IS NULL
            BEGIN
                RAISERROR('You are not an approver in this agreement''s workflow.', 16, 1);
                RETURN;
            END

            DECLARE @target VARCHAR(30) = NULL;
            IF @action = 'forward'
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM @fs WHERE seq_no = @cur_seq AND can_forward = 'Y')
                BEGIN
                    RAISERROR('Forwarding is not enabled for your approval stage.', 16, 1);
                    RETURN;
                END
                SELECT TOP 1 @target = approver_ecno FROM @fs WHERE seq_no > @cur_seq ORDER BY seq_no;
                IF @target IS NULL
                BEGIN
                    RAISERROR('There is no later approver to forward this to.', 16, 1);
                    RETURN;
                END
            END
            ELSE
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM @fs WHERE seq_no = @cur_seq AND can_backward = 'Y')
                BEGIN
                    RAISERROR('Sending back is not enabled for your approval stage.', 16, 1);
                    RETURN;
                END
                IF @send_back_to IS NULL OR NOT EXISTS (SELECT 1 FROM @fs WHERE approver_ecno = @send_back_to AND seq_no < @cur_seq)
                BEGIN
                    RAISERROR('Choose an earlier approver in the workflow to send this back to.', 16, 1);
                    RETURN;
                END
                IF @comments IS NULL OR LTRIM(RTRIM(@comments)) = ''
                BEGIN
                    RAISERROR('A reason is required when sending back.', 16, 1);
                    RETURN;
                END
                SET @target = @send_back_to;
            END

            DECLARE @fs_note NVARCHAR(500) = CASE WHEN @action = 'forward' THEN N'Forwarded to ' ELSE N'Sent back to ' END + @target
                + CASE WHEN NULLIF(LTRIM(RTRIM(@comments)), '') IS NULL THEN N'' ELSE N': ' + LTRIM(RTRIM(@comments)) END;

            INSERT INTO dbo.service_agreement_history (agreement_sno, action_type, status_by, comment, version_no)
            VALUES (@agreement_sno, CASE WHEN @action = 'forward' THEN 'FORWARDED' ELSE 'SENT_BACK' END, @approved_by, @fs_note, @cur_version);

            UPDATE dbo.service_agreement SET current_approver_id = @target WHERE agreement_sno = @agreement_sno;

            -- The new holder must be told even if they were notified about this item earlier in its life.
            UPDATE dbo.approval_notice_log SET status = 'FAILED', error_message = N'Re-notify after ' + @action, modified_at = GETDATE()
            WHERE entity_type = 'ServiceAgreement' AND entity_id = @agreement_sno AND approver_ecno = @target AND status = 'SENT';

            DROP TABLE #approval_stages;
            COMMIT TRANSACTION;
            SELECT CASE WHEN @action = 'forward' THEN 'FORWARDED' ELSE 'SENT_BACK' END AS result,
                   @agreement_sno AS agreement_sno, @approved_by AS actioned_by, @target AS next_approver;
            RETURN;
        END

        IF @action = 'reject'
        BEGIN
            INSERT INTO dbo.service_agreement_history (agreement_sno, action_type, status_by, comment, version_no)
            VALUES (@agreement_sno, 'REJECTED', @approved_by, @comments, @cur_version);

            UPDATE dbo.service_agreement SET status = 'R', current_approver_id = NULL WHERE agreement_sno = @agreement_sno;

            UPDATE dbo.service_agreement_version SET outcome = 'REJECTED', decided_at = GETDATE()
            WHERE agreement_sno = @agreement_sno AND version_no = @cur_version;

            DROP TABLE #approval_stages;
            COMMIT TRANSACTION;
            SELECT 'REJECTED' AS result, @agreement_sno AS agreement_sno, @approved_by AS rejected_by, GETDATE() AS rejected_on;
            RETURN;
        END

        DECLARE @next_current_approver VARCHAR(30);
        SELECT @next_current_approver = next_stage.approver_ecno
        FROM (
            SELECT approver_ecno, LEAD(approver_ecno, 1, NULL) OVER (ORDER BY seq_no) AS next_approver_ecno
            FROM #approval_stages
        ) current_stage
        LEFT JOIN #approval_stages next_stage ON next_stage.approver_ecno = current_stage.next_approver_ecno
        WHERE current_stage.approver_ecno = @approved_by;

        INSERT INTO dbo.service_agreement_history (agreement_sno, action_type, status_by, comment, version_no)
        VALUES (@agreement_sno, 'APPROVED', @approved_by, @comments, @cur_version);

        UPDATE dbo.service_agreement SET current_approver_id = @next_current_approver WHERE agreement_sno = @agreement_sno;

        DECLARE @auto_po_result VARCHAR(200) = NULL, @auto_po_basic_sno INT = NULL, @auto_po_no VARCHAR(50) = NULL,
                @auto_pr_basic_sno INT = NULL, @auto_pr_no VARCHAR(20) = NULL;

        IF @next_current_approver IS NULL
        BEGIN
            -- ── Final stage: Fixed and Unfixed both go straight to Approved
            --    now — rate/qty stay whatever was entered at creation, no
            --    re-entry/finalization step here any more. ──────────────
            DECLARE @period_start DATE;
            SELECT @period_start = sa.period_start_date FROM dbo.service_agreement sa WHERE sa.agreement_sno = @agreement_sno;

            UPDATE dbo.service_agreement SET status = 'A' WHERE agreement_sno = @agreement_sno;

            UPDATE dbo.service_agreement_version SET outcome = 'APPROVED', decided_at = GETDATE()
            WHERE agreement_sno = @agreement_sno AND version_no = @cur_version;

            -- sql/88: only THIS term's billing dates count. A renewed agreement already
            -- has log rows from its previous term, which must not suppress the first
            -- cycle of the new one.
            IF NOT EXISTS (SELECT 1 FROM dbo.service_agreement_recurring_pr_log WHERE agreement_sno = @agreement_sno AND billing_period_start >= @period_start)
            BEGIN
                DECLARE @first_billing_period_start DATE = CASE WHEN CAST(GETDATE() AS DATE) < @period_start THEN @period_start ELSE CAST(GETDATE() AS DATE) END;
                DECLARE @firstCycleJson NVARCHAR(MAX) = (
                    SELECT @agreement_sno AS agreement_sno, @first_billing_period_start AS billing_period_start, @approved_by AS issued_by
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );

                BEGIN TRY
                    EXEC dbo.sp_nt_IssueRecurringServicePOCycle
                        @jsonInput = @firstCycleJson, @silent = 1,
                        @out_result = @auto_po_result OUTPUT, @out_po_basic_sno = @auto_po_basic_sno OUTPUT, @out_po_no = @auto_po_no OUTPUT,
                        @out_pr_basic_sno = @auto_pr_basic_sno OUTPUT, @out_pr_no = @auto_pr_no OUTPUT;
                END TRY
                BEGIN CATCH
                    -- Do not fail the approval itself — service_agreement_recurring_pr_log
                    -- already has a FAILED row for ops to find and retry via a fresh sweep call.
                    SET @auto_po_result = 'ERROR: ' + ERROR_MESSAGE();
                END CATCH
            END
        END

        DROP TABLE #approval_stages;
        COMMIT TRANSACTION;

        SELECT
            'SUCCESS' AS result, @agreement_sno AS agreement_sno, @approved_by AS approved_by, GETDATE() AS approved_on,
            ISNULL(@next_current_approver, 'FINAL_STAGE') AS next_approver,
            @auto_po_result AS auto_po_result, @auto_po_basic_sno AS auto_po_basic_sno, @auto_po_no AS auto_po_no,
            @auto_pr_basic_sno AS auto_pr_basic_sno, @auto_pr_no AS auto_pr_no;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF OBJECT_ID('tempdb..#approval_stages') IS NOT NULL DROP TABLE #approval_stages;
        SELECT 'ERROR' AS result, ERROR_NUMBER() AS error_number, ERROR_MESSAGE() AS error_message;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 4. approval ─────────────────────────────────────────────────────────────
-- Gives back everything a saved payment reserved. Call inside the caller's transaction.
CREATE OR ALTER PROCEDURE dbo.sp_nt_ReversePaymentReservation
    @payment_sno INT, @by VARCHAR(30) = NULL, @reason NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE s SET adjusted_amount = s.adjusted_amount - a.amount
    FROM dbo.nt_supplier_advance_payment s
    JOIN dbo.payment_adjustment a ON a.adj_type = 'ADVANCE' AND a.ref_sno = s.advance_sno AND a.payment_sno = @payment_sno;
    DELETE FROM dbo.payment_adjustment WHERE payment_sno = @payment_sno;       -- frees its debit / credit notes too
    DELETE FROM dbo.tds_deduction WHERE payment_sno = @payment_sno;
    INSERT INTO dbo.payment_allocation_archive (payment_sno, invoice_alloc_sno, amount, created_date, reversed_by, reason)
    SELECT payment_sno, invoice_alloc_sno, amount, created_date, @by, @reason FROM dbo.payment_allocation_details WHERE payment_sno = @payment_sno;
    DELETE FROM dbo.payment_allocation_details WHERE payment_sno = @payment_sno;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ------------------------------------------------------------
-- sp_get_kyc_approval: as sql/110 + active bank rows only + what the approver needs to know about a resubmission.
-- ------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.sp_get_kyc_approval
    @Ecno VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        IF NULLIF(LTRIM(RTRIM(@Ecno)), '') IS NULL
            THROW 50001, 'Ecno cannot be null or empty.', 1;

        SELECT v.*,
               CAST(NULL AS NVARCHAR(200)) AS business_type_name,
               rs.resubmit_count, rs.resubmitted_date, rs.resubmit_note, rs.last_reject_reason
        INTO #kyc
        FROM dbo.vw_get_all_kyc_info v
        OUTER APPLY (
            SELECT COUNT(*) AS resubmit_count,
                   MAX(r.created_date) AS resubmitted_date,
                   (SELECT TOP 1 r2.supplier_note FROM dbo.kyc_resubmission r2
                     WHERE r2.kyc_basic_info_sno = v.kyc_basic_info_sno ORDER BY r2.resubmission_sno DESC) AS resubmit_note,
                   (SELECT TOP 1 l.reject_reason FROM dbo.kyc_resubmission r3
                      JOIN dbo.kyc_resubmit_link l ON l.link_sno = r3.link_sno
                     WHERE r3.kyc_basic_info_sno = v.kyc_basic_info_sno ORDER BY r3.resubmission_sno DESC) AS last_reject_reason
            FROM dbo.kyc_resubmission r
            WHERE r.kyc_basic_info_sno = v.kyc_basic_info_sno
        ) rs
        WHERE v.approver_ecno = @Ecno
          AND v.status = 'P';

        -- View column kyc_bank_info is fixed-width; long/multi-account JSON overflowed it (error 2628).
        ALTER TABLE #kyc ALTER COLUMN kyc_bank_info NVARCHAR(MAX) NULL;

        UPDATE k
        SET business_type_name = COALESCE(bt.business_types_name, NULLIF(LTRIM(RTRIM(k.business_type)), '')),
            kyc_bank_info = ISNULL((
                SELECT kbi.ac_holder_name, kbi.ac_number, kbi.ac_type,
                       COALESCE(bat.account_type_name, NULLIF(LTRIM(RTRIM(kbi.ac_type)), '')) AS ac_type_name,
                       kbi.ifsc, kbi.bank_name, kbi.bank_branch_name, kbi.bank_address, kbi.is_primary
                FROM dbo.kyc_bank_info kbi
                LEFT JOIN dbo.bank_account_type_master bat
                       ON bat.bank_account_type_sno = TRY_CONVERT(INT, kbi.ac_type)
                WHERE kbi.kyc_basic_info_sno = k.kyc_basic_info_sno AND ISNULL(kbi.is_active, 'Y') <> 'N'
                FOR JSON PATH), '[]')
        FROM #kyc k
        LEFT JOIN dbo.business_types bt
               ON bt.business_types_id = TRY_CONVERT(INT, k.business_type);

        SELECT * FROM #kyc;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproveServicePoCycle
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF ISJSON(@jsonInput) = 0
        BEGIN
            RAISERROR('Invalid JSON format for @jsonInput', 16, 1);
            RETURN;
        END

        DECLARE @cycle_sno       INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.cycle_sno') AS INT),
                @comments        VARCHAR(200)  = JSON_VALUE(@jsonInput, '$.comments'),
                @approval_stages NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.approval_stages'),
                @approved_by     VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.approved_by'),
                @action          VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.action'),
                @send_back_to    VARCHAR(30)   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.send_back_to'))), '');

        IF @cycle_sno IS NULL
        BEGIN
            RAISERROR('cycle_sno is required.', 16, 1);
            RETURN;
        END

        IF @action IS NULL OR LTRIM(RTRIM(LOWER(@action))) NOT IN ('approve', 'reject', 'forward', 'send_back')
        BEGIN
            RAISERROR('Invalid action. Must be ''approve'', ''reject'', ''forward'' or ''send_back''.', 16, 1);
            RETURN;
        END
        SET @action = LOWER(LTRIM(RTRIM(@action)));

        IF @approval_stages IS NULL OR ISJSON(@approval_stages) = 0
        BEGIN
            RAISERROR('Invalid or missing approval_stages in JSON', 16, 1);
            RETURN;
        END

        IF @approved_by IS NULL OR LTRIM(RTRIM(@approved_by)) = ''
        BEGIN
            RAISERROR('Approver EC number is required.', 16, 1);
            RETURN;
        END

        IF NOT EXISTS (SELECT 1 FROM dbo.service_po_cycle WHERE cycle_sno = @cycle_sno AND status = 'PENDING_APPROVAL')
        BEGIN
            RAISERROR('Service PO cycle not found or not awaiting approval.', 16, 1);
            RETURN;
        END

        BEGIN TRANSACTION;

        CREATE TABLE #po_approval_stages (
            seq_no INT, approver_ecno VARCHAR(30), stage VARCHAR(100),
            required_approvals VARCHAR(10), is_mandatory CHAR(1), escalation_hours VARCHAR(10),
            approver_condition VARCHAR(200), next_approver_ecno VARCHAR(30),
            can_forward CHAR(1), can_backward CHAR(1), can_edit_data CHAR(1)
        );

        INSERT INTO #po_approval_stages (
            seq_no, approver_ecno, stage, required_approvals, is_mandatory,
            escalation_hours, approver_condition, next_approver_ecno,
            can_forward, can_backward, can_edit_data
        )
        SELECT
            CAST(ojBase.[key] AS INT),
            JSON_VALUE(ojBase.[value], '$.approver_ecno'),
            JSON_VALUE(ojBase.[value], '$.stage'),
            JSON_VALUE(ojBase.[value], '$.required_approvals'),
            JSON_VALUE(ojBase.[value], '$.is_mandatory'),
            JSON_VALUE(ojBase.[value], '$.escalation_hours'),
            JSON_VALUE(ojBase.[value], '$.approver_condition'),
            JSON_VALUE(ojBase.[value], '$.next_approver_ecno'),
            JSON_VALUE(ojBase.[value], '$.can_forward'),
            JSON_VALUE(ojBase.[value], '$.can_backward'),
            JSON_VALUE(ojBase.[value], '$.can_edit_data')
        FROM OPENJSON(@approval_stages) AS ojBase;


        -- ── Forward / send back (sql/122) ─────────────────────────────────────
        -- Forward hands the item to the NEXT approver in the workflow without
        -- approving it; send back returns it to an EARLIER approver (who then
        -- approves it onward again). Both need the stage's can_forward /
        -- can_backward flag, and only the current approver may use them. The
        -- stage list is read from the workflow itself, not trusted from the client.
        IF @action IN ('forward', 'send_back')
        BEGIN
            DECLARE @fs_json NVARCHAR(MAX) = (
                SELECT TOP 1 ws.stage_order_json
                FROM dbo.workflow_stage ws
                JOIN dbo.service_po_cycle t ON t.workflow_types_id = ws.workflow_types_id
                WHERE t.cycle_sno = @cycle_sno AND ws.is_active = 'Y'
            );
            IF @fs_json IS NULL OR ISJSON(@fs_json) = 0 SET @fs_json = @approval_stages;

            DECLARE @fs TABLE (seq_no INT, approver_ecno VARCHAR(30), stage VARCHAR(100), can_forward CHAR(1), can_backward CHAR(1));
            INSERT INTO @fs (seq_no, approver_ecno, stage, can_forward, can_backward)
            SELECT CAST(j.[key] AS INT), JSON_VALUE(j.[value], '$.approver_ecno'), JSON_VALUE(j.[value], '$.stage'),
                   JSON_VALUE(j.[value], '$.can_forward'), JSON_VALUE(j.[value], '$.can_backward')
            FROM OPENJSON(@fs_json) j;

            IF NOT EXISTS (SELECT 1 FROM dbo.service_po_cycle WHERE cycle_sno = @cycle_sno AND status = 'PENDING_APPROVAL' AND current_approver_id = @approved_by)
            BEGIN
                RAISERROR('Only the current approver can forward or send back this cycle.', 16, 1);
                RETURN;
            END

            DECLARE @cur_seq INT = (SELECT MIN(seq_no) FROM @fs WHERE approver_ecno = @approved_by);
            IF @cur_seq IS NULL
            BEGIN
                RAISERROR('You are not an approver in this cycle''s workflow.', 16, 1);
                RETURN;
            END

            DECLARE @target VARCHAR(30) = NULL;
            IF @action = 'forward'
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM @fs WHERE seq_no = @cur_seq AND can_forward = 'Y')
                BEGIN
                    RAISERROR('Forwarding is not enabled for your approval stage.', 16, 1);
                    RETURN;
                END
                SELECT TOP 1 @target = approver_ecno FROM @fs WHERE seq_no > @cur_seq ORDER BY seq_no;
                IF @target IS NULL
                BEGIN
                    RAISERROR('There is no later approver to forward this to.', 16, 1);
                    RETURN;
                END
            END
            ELSE
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM @fs WHERE seq_no = @cur_seq AND can_backward = 'Y')
                BEGIN
                    RAISERROR('Sending back is not enabled for your approval stage.', 16, 1);
                    RETURN;
                END
                IF @send_back_to IS NULL OR NOT EXISTS (SELECT 1 FROM @fs WHERE approver_ecno = @send_back_to AND seq_no < @cur_seq)
                BEGIN
                    RAISERROR('Choose an earlier approver in the workflow to send this back to.', 16, 1);
                    RETURN;
                END
                IF @comments IS NULL OR LTRIM(RTRIM(@comments)) = ''
                BEGIN
                    RAISERROR('A reason is required when sending back.', 16, 1);
                    RETURN;
                END
                SET @target = @send_back_to;
            END

            DECLARE @fs_note NVARCHAR(500) = CASE WHEN @action = 'forward' THEN N'Forwarded to ' ELSE N'Sent back to ' END + @target
                + CASE WHEN NULLIF(LTRIM(RTRIM(@comments)), '') IS NULL THEN N'' ELSE N': ' + LTRIM(RTRIM(@comments)) END;

            INSERT INTO dbo.service_po_cycle_history (cycle_sno, action_type, status_by, comment)
            VALUES (@cycle_sno, CASE WHEN @action = 'forward' THEN 'FORWARDED' ELSE 'SENT_BACK' END, @approved_by, @fs_note);

            UPDATE dbo.service_po_cycle SET current_approver_id = @target WHERE cycle_sno = @cycle_sno;

            -- The new holder must be told even if they were notified about this item earlier in its life.
            UPDATE dbo.approval_notice_log SET status = 'FAILED', error_message = N'Re-notify after ' + @action, modified_at = GETDATE()
            WHERE entity_type = 'ServicePO' AND entity_id = @cycle_sno AND approver_ecno = @target AND status = 'SENT';

            DROP TABLE #po_approval_stages;
            COMMIT TRANSACTION;
            SELECT CASE WHEN @action = 'forward' THEN 'FORWARDED' ELSE 'SENT_BACK' END AS result,
                   @cycle_sno AS cycle_sno, @approved_by AS actioned_by, @target AS next_approver;
            RETURN;
        END

        IF @action = 'reject'
        BEGIN
            INSERT INTO dbo.service_po_cycle_history (cycle_sno, action_type, status_by, comment)
            VALUES (@cycle_sno, 'REJECTED', @approved_by, @comments);

            UPDATE dbo.service_po_cycle SET status = 'REJECTED', current_approver_id = NULL WHERE cycle_sno = @cycle_sno;

            DROP TABLE #po_approval_stages;
            COMMIT TRANSACTION;
            SELECT 'REJECTED' AS result, @cycle_sno AS cycle_sno, @approved_by AS rejected_by, GETDATE() AS rejected_on;
            RETURN;
        END

        DECLARE @next_current_approver VARCHAR(30);
        SELECT @next_current_approver = next_stage.approver_ecno
        FROM (
            SELECT approver_ecno, LEAD(approver_ecno, 1, NULL) OVER (ORDER BY seq_no) AS next_approver_ecno
            FROM #po_approval_stages
        ) current_stage
        LEFT JOIN #po_approval_stages next_stage ON next_stage.approver_ecno = current_stage.next_approver_ecno
        WHERE current_stage.approver_ecno = @approved_by;

        INSERT INTO dbo.service_po_cycle_history (cycle_sno, action_type, status_by, comment)
        VALUES (@cycle_sno, 'APPROVED', @approved_by, @comments);

        UPDATE dbo.service_po_cycle SET current_approver_id = @next_current_approver WHERE cycle_sno = @cycle_sno;

        DECLARE @out_po_basic_sno INT = NULL, @out_po_no VARCHAR(50) = NULL, @po_details_json NVARCHAR(MAX) = NULL;

        IF @next_current_approver IS NULL
        BEGIN
            -- ── Final stage: raise ONE PO PER SUPPLIER in the cycle's split (sql/88) ──
            DECLARE @agreement_sno INT, @pr_basic_sno INT, @qty DECIMAL(18,4),
                    @discount_pct DECIMAL(5,2), @gst_pct DECIMAL(5,2),
                    @com_sno INT, @div_sno INT, @brn_sno INT, @dept_sno INT,
                    @service_sno INT, @service_name NVARCHAR(150), @rate_uom_sno INT, @agreement_no VARCHAR(30),
                    @service_type_sno INT, @period_end DATE;

            SELECT @agreement_sno = spc.agreement_sno, @pr_basic_sno = spc.pr_basic_sno, @qty = spc.qty,
                   @discount_pct = ISNULL(spc.discount_pct, 0), @gst_pct = ISNULL(spc.gst_pct, 0),
                   @com_sno = spc.com_sno, @div_sno = spc.div_sno, @brn_sno = spc.brn_sno, @dept_sno = spc.dept_sno
            FROM dbo.service_po_cycle spc
            WHERE spc.cycle_sno = @cycle_sno;

            SELECT @service_sno = sa.service_sno, @rate_uom_sno = sa.rate_uom_sno,
                   @agreement_no = sa.agreement_no, @period_end = sa.period_end_date,
                   @service_name = sm.service_name, @service_type_sno = sm.service_type_sno
            FROM dbo.service_agreement sa
            JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
            WHERE sa.agreement_sno = @agreement_sno;

            -- Defensive: a cycle with no split rows (none should exist after sql/88's
            -- backfill) falls back to the agreement's primary supplier at 100%.
            IF NOT EXISTS (SELECT 1 FROM dbo.service_po_cycle_vendor WHERE cycle_sno = @cycle_sno)
                INSERT INTO dbo.service_po_cycle_vendor (cycle_sno, vendor_sno, share_pct, rate_amount, net_cost)
                SELECT spc.cycle_sno, sa.vendor_sno, 100, spc.rate_amount, spc.net_cost
                FROM dbo.service_po_cycle spc
                JOIN dbo.service_agreement sa ON sa.agreement_sno = spc.agreement_sno
                WHERE spc.cycle_sno = @cycle_sno;

            DECLARE @supplier_count INT = (SELECT COUNT(*) FROM dbo.service_po_cycle_vendor WHERE cycle_sno = @cycle_sno);
            DECLARE @po_list VARCHAR(500) = '';
            DECLARE @cv_sno INT, @cv_vendor INT, @cv_rate DECIMAL(18,2), @cv_net DECIMAL(18,2), @cv_pct DECIMAL(9,6);
            DECLARE @new_po_sno INT, @new_po_no VARCHAR(50), @po_seq INT;
            DECLARE @po_year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));

            DECLARE po_cur CURSOR LOCAL FAST_FORWARD FOR
                SELECT cycle_vendor_sno, vendor_sno, rate_amount, net_cost, share_pct
                FROM dbo.service_po_cycle_vendor
                WHERE cycle_sno = @cycle_sno
                ORDER BY cycle_vendor_sno;

            OPEN po_cur;
            FETCH NEXT FROM po_cur INTO @cv_sno, @cv_vendor, @cv_rate, @cv_net, @cv_pct;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                SELECT @po_seq = ISNULL(MAX(TRY_CAST(RIGHT(po_df_no, 4) AS INT)), 0) + 1
                FROM dbo.po_request_info WITH (UPDLOCK, HOLDLOCK)
                WHERE po_df_no LIKE 'SVO-' + @po_year + '-%';
                SET @new_po_no = 'SVO-' + @po_year + '-' + RIGHT('0000' + CAST(@po_seq AS VARCHAR(4)), 4);

                INSERT INTO dbo.po_request_info (
                    vendor_sno, brn_sno, dept_sno, com_sno, div_sno, budget_sno, budget_code, pr_basic_sno,
                    po_date, required_date, purpose, terms_conditions, delivery_address,
                    is_active, workflow_types_id, current_approver_id, status, po_df_no, service_type_sno
                )
                VALUES (
                    @cv_vendor, @brn_sno, @dept_sno, @com_sno, @div_sno, NULL, NULL, @pr_basic_sno,
                    CAST(GETDATE() AS DATE), @period_end,
                    N'Recurring service PO — Agreement ' + @agreement_no + N' (' + @service_name + N')'
                        + CASE WHEN @supplier_count > 1
                               THEN N' — ' + CONVERT(NVARCHAR(12), CAST(@cv_pct AS DECIMAL(9,2))) + N'% share'
                               ELSE N'' END,
                    dbo.fn_nt_DefaultTermsText(@com_sno, @div_sno, @brn_sno, @dept_sno), NULL,
                    'Y', NULL, NULL, 'A', @new_po_no, @service_type_sno
                );
                SET @new_po_sno = SCOPE_IDENTITY();

                INSERT INTO dbo.po_item_details (
                    po_basic_sno, pr_item_sno, service_sno, prod_name, specification,
                    qty, unit, unit_name, agreed_unit_price, total_cost, discount_pct, tax_pct, net_cost,
                    remarks, po_section, created_by, created_date, is_active
                )
                SELECT
                    @new_po_sno, NULL, @service_sno, sm.service_name, '',
                    @qty, @rate_uom_sno, um.uom_name, @cv_rate, @cv_rate * @qty, @discount_pct, @gst_pct, @cv_net,
                    NULL, 'SERVICE', @approved_by, GETDATE(), '1'
                FROM dbo.service_master sm
                LEFT JOIN dbo.uom_master um ON um.uom_sno = @rate_uom_sno
                WHERE sm.service_sno = @service_sno;

                INSERT INTO dbo.po_history_data (po_basic_sno, action_type, status_by, comment, is_active)
                VALUES (@new_po_sno, 'APPROVED_ISSUED', @approved_by, N'Issued after Service PO cycle approval (Agreement ' + @agreement_no + N').', 'Y');

                UPDATE dbo.service_po_cycle_vendor SET po_basic_sno = @new_po_sno WHERE cycle_vendor_sno = @cv_sno;

                -- The first PO is the "primary" one kept on the cycle / recurring log
                IF @out_po_basic_sno IS NULL
                BEGIN
                    SET @out_po_basic_sno = @new_po_sno;
                    SET @out_po_no = @new_po_no;
                END
                SET @po_list = @po_list + CASE WHEN @po_list = '' THEN '' ELSE ',' END + CAST(@new_po_sno AS VARCHAR(20));

                FETCH NEXT FROM po_cur INTO @cv_sno, @cv_vendor, @cv_rate, @cv_net, @cv_pct;
            END
            CLOSE po_cur;
            DEALLOCATE po_cur;

            UPDATE dbo.service_po_cycle SET status = 'GENERATED', po_basic_sno = @out_po_basic_sno WHERE cycle_sno = @cycle_sno;

            UPDATE dbo.service_agreement_recurring_pr_log
            SET po_basic_sno = @out_po_basic_sno, po_no = @out_po_no
            WHERE agreement_sno = @agreement_sno AND pr_basic_sno = @pr_basic_sno;

            -- One PDF-ready object per PO raised this cycle (usually one, or one
            -- per supplier on a split cycle) — same po_header/vendor/po_items
            -- shape sp_nt_ApproveSupplierQuotation returns, so the frontend can
            -- reuse the regular Purchase Order's PDF renderer unchanged.
            SET @po_details_json = (
                SELECT
                    po.po_basic_sno,
                    JSON_QUERY((
                        SELECT po.po_basic_sno, po.po_df_no,
                               CONVERT(VARCHAR(23), po.po_date, 126) AS po_date,
                               po.terms_conditions,
                               vadr.com_sno, vadr.com_name, ISNULL(vadr.logo, '') AS com_logo,
                               vadr.company_address, vadr.branch_address,
                               vadr.brn_name, vadr.dept_name
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    )) AS po_header,
                    JSON_QUERY((
                        SELECT k.kyc_basic_info_sno AS vendor_sno, k.company_name AS vendor_name,
                               k.kyc_address AS vendor_address, k.gst_no
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    )) AS vendor,
                    JSON_QUERY((
                        SELECT pid.prod_name, pid.specification, pid.qty, pid.unit AS uom_sno,
                               um.uom_name, pid.agreed_unit_price, pid.discount_pct, pid.tax_pct,
                               pid.total_cost, pid.net_cost
                        FROM dbo.po_item_details pid
                        LEFT JOIN dbo.uom_master um ON um.uom_sno = pid.unit
                        WHERE pid.po_basic_sno = po.po_basic_sno AND pid.is_active = 1
                        FOR JSON PATH
                    )) AS po_items
                FROM dbo.po_request_info po
                INNER JOIN dbo.vw_ActiveDeptRecords vadr
                    ON vadr.brn_sno = po.brn_sno AND vadr.dept_sno = po.dept_sno
                LEFT JOIN dbo.vw_get_all_kyc_info k ON k.kyc_basic_info_sno = po.vendor_sno
                WHERE po.po_basic_sno IN (SELECT TRY_CAST(value AS INT) FROM STRING_SPLIT(@po_list, ','))
                FOR JSON PATH
            );
        END

        DROP TABLE #po_approval_stages;
        COMMIT TRANSACTION;

        SELECT
            'SUCCESS' AS result, @cycle_sno AS cycle_sno, @approved_by AS approved_by, GETDATE() AS approved_on,
            ISNULL(@next_current_approver, 'FINAL_STAGE') AS next_approver,
            @out_po_basic_sno AS po_basic_sno, @out_po_no AS po_no,
            @po_list AS po_basic_snos, @supplier_count AS po_count,
            @po_details_json AS po_details;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF OBJECT_ID('tempdb..#po_approval_stages') IS NOT NULL DROP TABLE #po_approval_stages;
        SELECT 'ERROR' AS result, ERROR_NUMBER() AS error_number, ERROR_MESSAGE() AS error_message;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServicePoCycles
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @com_sno INT = NULL, @div_sno INT = NULL, @brn_sno INT = NULL, @dept_sno INT = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @com_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        SET @div_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        SET @brn_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        SET @dept_sno = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
    END

    SELECT spc.cycle_sno, spc.agreement_sno, sa.agreement_no,
           spc.com_sno, spc.div_sno, spc.brn_sno, spc.dept_sno,
           sm.service_name, st.service_type_code, st.service_type_name,
           k.company_name AS vendor_name,
           (
               SELECT cv.vendor_sno, kv.company_name AS vendor_name, cv.share_pct, cv.rate_amount, cv.net_cost,
                      cv.po_basic_sno, po2.po_df_no AS po_no
               FROM dbo.service_po_cycle_vendor cv
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = cv.vendor_sno
               LEFT JOIN dbo.po_request_info po2 ON po2.po_basic_sno = cv.po_basic_sno
               WHERE cv.cycle_sno = spc.cycle_sno
               ORDER BY cv.cycle_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           (
               SELECT v.vendor_sno, kv.company_name AS vendor_name, v.share_amount, v.share_pct
               FROM dbo.service_agreement_vendor v
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
               WHERE v.agreement_sno = spc.agreement_sno
               ORDER BY v.sort_order, v.agreement_vendor_sno
               FOR JSON PATH
           ) AS agreement_vendors_json,
           spc.billing_period_start, spc.qty, spc.rate_amount, spc.discount_pct, spc.gst_pct, spc.net_cost,
           sa.ceiling_amount, spc.status, spc.current_approver_id,
           stt.facility_type, stt.rate_type, stt.interest_rate_pct, stt.sanctioned_amount,
           spc.po_basic_sno, po.po_df_no AS po_no, po.po_date,
           spc.entered_by, spc.entered_at, spc.created_at
    FROM dbo.service_po_cycle spc
    JOIN dbo.service_agreement sa ON sa.agreement_sno = spc.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = spc.po_basic_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    WHERE (@com_sno IS NULL OR spc.com_sno = @com_sno)
      AND (@div_sno IS NULL OR spc.div_sno = @div_sno)
      AND (@brn_sno IS NULL OR spc.brn_sno = @brn_sno)
      AND (@dept_sno IS NULL OR spc.dept_sno = @dept_sno)
    ORDER BY spc.cycle_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- sql/90: Payment Run - an ADVANCE payment shows the gate entry / GRN (no. + date) of its PO.
--
-- The "Payments waiting" list takes Gate entry and GRN from the payment's invoice lines (fn_nt_PaymentLines). An advance
-- (payment_type 'ADVANCE', sql/69) is paid on an approved PO before any bill, so it has no lines and both columns were always
-- blank - even after the goods came in. sp_nt_GetPaymentEntries now falls back to the PO's own gate entries and approved /
-- received GRNs for an advance (gate_entry_nos, grn_nos, first_gate_entry_date, first_grn_date). Bills are unchanged, and the
-- due date / priority order of an advance is unchanged (it still falls due when the PO is approved).
--
-- Only dbo.sp_nt_GetPaymentEntries changes (the live 2026-11-06 text + the lines marked (90)). Re-runnable.
-- Rollback: sql/backups/payment_run_advance_receipt_2026-11-06_ROLLBACK.sql (the procedure exactly as it was).

-- ── 7. entries: the "awaiting me" list also holds payments the caller is an overdue ALTERNATE for, and a payment
--      stays visible to everyone who handled it ───────────────────────────────────────────────────────────────────────
-- Same as sql/65 (see its header for the views) except the two predicates marked (66) and the advance receipt marked (90).
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPaymentEntries
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @view VARCHAR(10) = LOWER(ISNULL(NULLIF(JSON_VALUE(@jsonInput, '$.view'), ''), 'run')),
            @pay INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_sno') AS INT),
            @vendor INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @comf INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT),
            @status VARCHAR(20) = NULLIF(JSON_VALUE(@jsonInput, '$.status'), ''),
            @ecno VARCHAR(30) = NULLIF(JSON_VALUE(@jsonInput, '$.ecno'), ''),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy'),
            @limit INT = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.limit') AS INT), 300),
            @today DATE = CAST(GETDATE() AS DATE);
    DECLARE @withLines BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.with_lines') IN ('0', 'false') THEN 0
                                  WHEN JSON_VALUE(@jsonInput, '$.with_lines') IN ('1', 'true') THEN 1
                                  WHEN @pay IS NOT NULL OR @view = 'run' THEN 1 ELSE 0 END,
            @msmeDays INT = ISNULL((SELECT TRY_CAST(setting_value AS INT) FROM dbo.nt_payment_run_setting WHERE setting_key = 'MSME_LIMIT_DAYS'), 45),
            @creditDays INT = ISNULL((SELECT TRY_CAST(setting_value AS INT) FROM dbo.nt_payment_run_setting WHERE setting_key = 'DEFAULT_CREDIT_DAYS'), 30);

    -- approved POs with an advance become advance payments waiting in the run (idempotent; never blocks the list)
    IF @view = 'run' AND @pay IS NULL
    BEGIN TRY
        EXEC dbo.sp_nt_SyncPoAdvancePayments;
    END TRY
    BEGIN CATCH
    END CATCH

    -- which payments
    SELECT TOP (@limit) pi.payment_sno
    INTO #p
    FROM dbo.payment_info pi
    WHERE pi.is_active = 'Y'
      AND ( (@pay IS NOT NULL AND pi.payment_sno = @pay)
         OR (@pay IS NULL AND ( (@view = 'run'  AND pi.status = 'Approved' AND pi.batch_sno IS NULL)
                             OR (@view = 'mine' AND pi.status = 'Pending Approval'
                                 AND ( pi.current_approver_id = @ecno
                                    OR EXISTS (SELECT 1 FROM dbo.approval_instance a2 CROSS APPLY OPENJSON(a2.stages_json) st      -- (66) an overdue alternate
                                               WHERE a2.entity_type = 'Payment' AND a2.entity_ref_id = pi.payment_sno AND a2.status = 'P'
                                                 AND st.[key] = CAST(a2.current_seq AS NVARCHAR(10))
                                                 AND EXISTS (SELECT 1 FROM OPENJSON(st.value, '$.alternates') al WHERE al.value COLLATE DATABASE_DEFAULT = @ecno)
                                                 AND DATEDIFF(MINUTE, a2.current_since, GETDATE()) >= ISNULL(TRY_CAST(JSON_VALUE(st.value, '$.escalation_hours') AS INT), 24) * 60)))
                             OR  @view = 'all') ) )
      AND (@status IS NULL OR pi.status = @status)
      AND (@vendor IS NULL OR pi.vendor_sno = @vendor)
      AND (@comf IS NULL OR pi.com_sno = @comf)
      AND (@view = 'mine' OR @hier IS NULL
           OR (@view <> 'run' AND (pi.created_by = @ecno OR pi.current_approver_id = @ecno
                                   OR EXISTS (SELECT 1 FROM dbo.payment_approval_history h WHERE h.payment_sno = pi.payment_sno AND h.status_by = @ecno)))   -- (66) everyone who handled it
           OR EXISTS (SELECT 1 FROM OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                      WHERE h.com_sno = pi.com_sno AND (h.div_sno IS NULL OR h.div_sno = pi.div_sno) AND (h.brn_sno IS NULL OR h.brn_sno = pi.brn_sno)))
    ORDER BY pi.payment_sno DESC;

    -- supplier's MSME class
    SELECT pi.payment_sno,
           CASE WHEN ISNULL(k.is_msme_avail, 'N') <> 'Y' AND NULLIF(LTRIM(RTRIM(k.msme_type)), '') IS NULL THEN NULL
                WHEN UPPER(LTRIM(RTRIM(k.msme_type))) = 'MICRO'  THEN 'MICRO'
                WHEN UPPER(LTRIM(RTRIM(k.msme_type))) = 'SMALL'  THEN 'SMALL'
                WHEN UPPER(LTRIM(RTRIM(k.msme_type))) = 'MEDIUM' THEN 'MEDIUM'
                ELSE 'MSME' END AS msme_class
    INTO #v
    FROM #p JOIN dbo.payment_info pi ON pi.payment_sno = #p.payment_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = pi.vendor_sno;

    -- lines, with the due date of each
    SELECT l.payment_sno, l.invoice_sno, l.invoice_no, l.supplier_invoice_no, l.po_no, l.invoice_date, l.amount, l.bucket_type,
           l.gate_entry_nos, l.gate_entry_date, l.grn_nos, l.grn_date, l.received_date,
           COALESCE(l.received_date, l.invoice_date) AS start_date,
           CAST(CASE WHEN v.msme_class IN ('MICRO', 'SMALL', 'MSME') AND COALESCE(l.received_date, l.invoice_date) IS NOT NULL
                     THEN DATEADD(DAY, @msmeDays, COALESCE(l.received_date, l.invoice_date)) END AS DATE) AS statutory_due,
           CAST(CASE WHEN l.agreed_due_date >= ISNULL(l.invoice_date, '19000101') THEN l.agreed_due_date END AS DATE) AS agreed_due
    INTO #l0
    FROM #p JOIN dbo.fn_nt_PaymentLines(@pay) l ON l.payment_sno = #p.payment_sno
    JOIN #v v ON v.payment_sno = l.payment_sno;

    SELECT x.*,
           CAST(CASE WHEN x.statutory_due IS NOT NULL AND x.agreed_due IS NOT NULL THEN (CASE WHEN x.agreed_due < x.statutory_due THEN x.agreed_due ELSE x.statutory_due END)
                     WHEN x.statutory_due IS NOT NULL THEN x.statutory_due
                     WHEN x.agreed_due IS NOT NULL THEN x.agreed_due
                     WHEN x.start_date IS NOT NULL THEN DATEADD(DAY, @creditDays, x.start_date) END AS DATE) AS due_date
    INTO #l
    FROM #l0 x;

    -- one row per payment
    SELECT pi.payment_sno, pi.payment_no, ISNULL(pi.payment_type, 'BILL') AS payment_type, pi.po_basic_sno, pi.adv_stage_no, pi.vendor_sno, k.company_name AS vendor_name, k.supp_code, k.email AS vendor_email,
           pi.mode, pi.bank_account AS debit_account, pi.reference_no, pi.remarks, pi.payment_date,
           pi.status, pi.current_approver_id, pi.workflow_types_id, pi.created_by, pi.created_date AS created_at, pi.approved_at, pi.processed_at,
           pi.batch_sno, b.batch_no,
           pi.gross_amount, pi.tds_amount, pi.advance_adjusted, pi.note_adjusted, ISNULL(pi.net_paid, pi.amount) AS net_paid, pi.amount,
           pi.com_sno, pi.div_sno, pi.brn_sno, pi.dept_sno, c.com_name,
           v.msme_class,
           CASE v.msme_class WHEN 'MICRO' THEN 'Micro' WHEN 'SMALL' THEN 'Small' WHEN 'MEDIUM' THEN 'Medium' WHEN 'MSME' THEN 'MSME' END AS msme_label,
           CASE v.msme_class WHEN 'MICRO' THEN 1 WHEN 'SMALL' THEN 2 WHEN 'MEDIUM' THEN 3 WHEN 'MSME' THEN 3 ELSE 4 END AS msme_tier,
           k.msme_no,
           CAST(CASE WHEN v.msme_class IN ('MICRO', 'SMALL', 'MSME') THEN 1 ELSE 0 END AS BIT) AS is_statutory,
           CAST(CASE WHEN k.pay_via_portal = 'Y' THEN 1 ELSE 0 END AS BIT) AS pay_via_portal, k.payment_portal_name, k.payment_portal_url,
           bk.ac_holder_name, CAST(bk.ac_number AS VARCHAR(30)) AS ac_number, bk.ifsc, bk.bank_name, bk.bank_branch_name,
           ch.channel,
           CAST(CASE WHEN ch.channel <> 'BANK' THEN 1
                     WHEN bk.ac_number IS NOT NULL AND NULLIF(LTRIM(RTRIM(bk.ifsc)), '') IS NOT NULL THEN 1 ELSE 0 END AS BIT) AS bank_ready,
           agg.invoice_count, agg.invoice_nos, agg.supplier_invoice_nos, COALESCE(agg.po_nos, apo.po_df_no) AS po_nos, COALESCE(agg.gate_entry_nos, arc.gate_entry_nos) AS gate_entry_nos, COALESCE(agg.grn_nos, arc.grn_nos) AS grn_nos,   -- (90)
           COALESCE(agg.first_gate_entry_date, arc.gate_entry_date) AS first_gate_entry_date, COALESCE(agg.first_grn_date, arc.grn_date) AS first_grn_date, agg.accepted_date, COALESCE(agg.due_date, pi.adv_due_date) AS due_date, agg.statutory_due_date,
           DATEDIFF(DAY, @today, COALESCE(agg.due_date, pi.adv_due_date)) AS days_to_due,
           CAST(CASE WHEN COALESCE(agg.due_date, pi.adv_due_date) < @today THEN 1 ELSE 0 END AS BIT) AS is_overdue
    INTO #e
    FROM #p
    JOIN dbo.payment_info pi ON pi.payment_sno = #p.payment_sno
    JOIN #v v ON v.payment_sno = pi.payment_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = pi.vendor_sno
    LEFT JOIN dbo.payment_batch b ON b.batch_sno = pi.batch_sno
    LEFT JOIN dbo.company_master c ON c.com_sno = pi.com_sno
    LEFT JOIN dbo.po_request_info apo ON apo.po_basic_sno = pi.po_basic_sno AND pi.payment_type = 'ADVANCE'
    OUTER APPLY (SELECT TOP 1 x.ac_holder_name, x.ac_number, x.ifsc, x.bank_name, x.bank_branch_name
                 FROM dbo.kyc_bank_info x
                 WHERE x.kyc_basic_info_sno = pi.vendor_sno AND ISNULL(x.is_active, 'Y') = 'Y'
                 ORDER BY CASE WHEN x.is_primary = 'Y' THEN 0 ELSE 1 END, x.kyc_address_sno DESC) bk
    CROSS APPLY (SELECT CASE WHEN ISNULL(pi.net_paid, pi.amount) = 0 THEN 'ADJUSTMENT'
                             WHEN k.pay_via_portal = 'Y' THEN 'PORTAL'
                             WHEN UPPER(pi.mode) IN ('CHEQUE', 'CASH', 'DD') THEN 'MANUAL'
                             ELSE 'BANK' END AS channel) ch
    OUTER APPLY (
        SELECT COUNT(*) AS invoice_count,
               STRING_AGG(l.invoice_no, ', ') WITHIN GROUP (ORDER BY l.invoice_sno) AS invoice_nos,
               STRING_AGG(NULLIF(LTRIM(RTRIM(l.supplier_invoice_no)), ''), ', ') WITHIN GROUP (ORDER BY l.invoice_sno) AS supplier_invoice_nos,
               (SELECT STRING_AGG(d.po_no, ', ') FROM (SELECT DISTINCT po_no FROM #l WHERE payment_sno = pi.payment_sno AND po_no IS NOT NULL) d) AS po_nos,
               (SELECT STRING_AGG(d.gate_entry_nos, ', ') FROM (SELECT DISTINCT gate_entry_nos FROM #l WHERE payment_sno = pi.payment_sno AND gate_entry_nos IS NOT NULL) d) AS gate_entry_nos,
               (SELECT STRING_AGG(d.grn_nos, ', ') FROM (SELECT DISTINCT grn_nos FROM #l WHERE payment_sno = pi.payment_sno AND grn_nos IS NOT NULL) d) AS grn_nos,
               MIN(l.gate_entry_date) AS first_gate_entry_date, MIN(l.grn_date) AS first_grn_date, MIN(l.start_date) AS accepted_date,
               MIN(l.due_date) AS due_date, MIN(l.statutory_due) AS statutory_due_date
        FROM #l l WHERE l.payment_sno = pi.payment_sno
    ) agg
    -- (90) an advance has no invoice lines: show the gate entries / approved GRNs of its PO (same rule as fn_nt_PaymentLines)
    OUTER APPLY (
        SELECT (SELECT STRING_AGG(e.gate_entry_no, ', ') WITHIN GROUP (ORDER BY e.gate_entry_sno)
                FROM dbo.nt_gate_entry e WHERE e.po_basic_sno = pi.po_basic_sno) AS gate_entry_nos,
               (SELECT MIN(e.received_date) FROM dbo.nt_gate_entry e WHERE e.po_basic_sno = pi.po_basic_sno) AS gate_entry_date,
               (SELECT STRING_AGG('GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6), ', ')
                           WITHIN GROUP (ORDER BY g.grn_basic_sno)
                FROM dbo.grn_basic_info g WHERE g.po_basic_sno = pi.po_basic_sno AND g.is_active = 'Y' AND g.status IN ('Approved', 'Received')) AS grn_nos,
               (SELECT MIN(g.received_date) FROM dbo.grn_basic_info g
                WHERE g.po_basic_sno = pi.po_basic_sno AND g.is_active = 'Y' AND g.status IN ('Approved', 'Received')) AS grn_date
        WHERE ISNULL(pi.payment_type, 'BILL') = 'ADVANCE' AND pi.po_basic_sno IS NOT NULL
    ) arc;

    IF @view = 'run' AND @pay IS NULL
        SELECT * FROM #e ORDER BY msme_tier, CASE WHEN due_date IS NULL THEN 1 ELSE 0 END, due_date, accepted_date, net_paid, payment_sno;
    ELSE
        SELECT * FROM #e ORDER BY payment_sno DESC;

    SELECT l.payment_sno, l.invoice_sno, l.invoice_no, l.supplier_invoice_no, l.po_no, l.invoice_date, l.amount, l.bucket_type,
           l.gate_entry_nos, l.gate_entry_date, l.grn_nos, l.grn_date, l.start_date AS received_date, l.due_date
    FROM #l l WHERE @withLines = 1
    ORDER BY l.payment_sno, l.invoice_sno;

    SELECT setting_key, setting_value FROM dbo.nt_payment_run_setting;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServicePoCyclesForApproval
    @Ecno VARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT spc.cycle_sno, spc.agreement_sno, sa.agreement_no,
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
           sa.ceiling_amount, spc.status, spc.current_approver_id, spc.entered_by, spc.entered_at, spc.remarks,
           (
               SELECT TOP 8 h.action_type, h.status_by, h.comment, h.created_at
               FROM dbo.service_po_cycle_history h
               WHERE h.cycle_sno = spc.cycle_sno
               ORDER BY h.history_sno DESC
               FOR JSON PATH
           ) AS history_json,
           stt.facility_type, stt.rate_type, stt.interest_rate_pct, stt.sanctioned_amount,
           (
               SELECT ws.stage_order_json
               FROM dbo.workflow_stage ws
               WHERE ws.workflow_types_id = spc.workflow_types_id AND ws.is_active = 'Y'
           ) AS stage_order_json
    FROM dbo.service_po_cycle spc
    JOIN dbo.service_agreement sa ON sa.agreement_sno = spc.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    WHERE spc.status = 'PENDING_APPROVAL' AND spc.current_approver_id = @Ecno
    ORDER BY spc.cycle_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 6. one payment's approval: trail, adjustments, path, what the caller may do ─
-- @jsonInput: { payment_sno, ecno }   Eight result sets, always in this order (shapes fixed even with no instance):
--   RS1 trail (payment_approval_history)         RS2 TDS / advances / notes
--   RS3 the stages with their state              RS4 summary + what the caller may do
--   RS5 forward targets (later stages)           RS6 send-back targets (earlier stages that acted)
--   RS7 the action log                           RS8 the condition fields of this workflow type (labels, units)
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPaymentActivity
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @pay INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_sno') AS INT), @ecno VARCHAR(30) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.ecno'))), '');
    DECLARE @wf INT, @pstatus VARCHAR(20), @creator VARCHAR(30), @entity VARCHAR(50), @net DECIMAL(18,2), @gross DECIMAL(18,2), @ctx NVARCHAR(MAX);
    SELECT @wf = workflow_types_id, @pstatus = status, @creator = created_by, @net = ISNULL(net_paid, amount), @gross = ISNULL(gross_amount, amount)
    FROM dbo.payment_info WHERE payment_sno = @pay;
    SELECT @entity = m.entity_type FROM dbo.workflow_types wt JOIN dbo.approval_workflow_master m ON m.workflow_id = wt.workflow_id WHERE wt.workflow_types_id = @wf;
    SET @entity = ISNULL(@entity, dbo.fn_resolve_approval_entity('Payment', 'STANDARD'));
    SELECT @ctx = context_json FROM dbo.fn_payment_approval_context(@pay);

    DECLARE @inst INT, @stages NVARCHAR(MAX), @cycle INT, @cur INT, @ret INT, @since DATETIME, @istatus CHAR(1);
    SELECT @inst = instance_id, @stages = stages_json, @cycle = cycle_no, @cur = current_seq, @ret = return_to_seq, @since = current_since, @istatus = status
    FROM dbo.approval_instance WHERE entity_type = 'Payment' AND entity_ref_id = @pay;

    CREATE TABLE #stg (seq INT PRIMARY KEY, stage_name NVARCHAR(100), approver_ecno VARCHAR(30), approver_name NVARCHAR(200),
                       alternates_json NVARCHAR(MAX), alternate_names NVARCHAR(MAX), escalation_hours INT,
                       can_forward CHAR(1), can_backward CHAR(1), condition_json NVARCHAR(MAX), condition_met BIT, state VARCHAR(16),
                       acted_by VARCHAR(30), acted_by_name NVARCHAR(200), acted_at DATETIME, comments NVARCHAR(1000));
    CREATE TABLE #codes (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY);
    CREATE TABLE #people (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY, name NVARCHAR(200) COLLATE DATABASE_DEFAULT NULL);

    DECLARE @my_role VARCHAR(20) = 'NONE', @alt_at DATETIME = NULL, @stage NVARCHAR(MAX), @primary VARCHAR(30), @esc_h INT;
    DECLARE @can_act BIT = 0, @can_forward BIT = 0, @can_back BIT = 0;

    IF @inst IS NOT NULL
    BEGIN
        INSERT INTO #stg (seq, stage_name, approver_ecno, alternates_json, escalation_hours, can_forward, can_backward, condition_json)
        SELECT CAST(s.[key] AS INT), JSON_VALUE(s.value, '$.stage'), JSON_VALUE(s.value, '$.approver_ecno'), JSON_QUERY(s.value, '$.alternates'),
               ISNULL(TRY_CAST(JSON_VALUE(s.value, '$.escalation_hours') AS INT), 24),
               ISNULL(JSON_VALUE(s.value, '$.can_forward'), 'N'), ISNULL(JSON_VALUE(s.value, '$.can_backward'), 'N'), JSON_QUERY(s.value, '$.condition')
        FROM OPENJSON(@stages) s;

        UPDATE o SET condition_met = dbo.fn_approval_condition_met(o.condition_json, @ctx) FROM #stg o;

        -- the state of each stage in THIS round: the latest thing that happened to it, else where it sits in the path
        UPDATE o
        SET state = CASE
                        WHEN @istatus = 'P' AND o.seq = @cur THEN 'CURRENT'
                        WHEN la.action = 'REJECT'    THEN 'REJECTED'
                        WHEN la.action = 'APPROVE'   THEN 'DONE'
                        WHEN la.action = 'FORWARD'   THEN 'FORWARDED'
                        WHEN la.action = 'SKIP'      THEN 'SKIPPED'
                        WHEN la.action = 'SEND_BACK' THEN 'SENT_BACK'
                        WHEN @istatus = 'P' AND o.seq > @cur THEN CASE WHEN o.condition_met = 1 THEN 'UPCOMING' ELSE 'NOT_REQUIRED' END
                        WHEN @istatus = 'P' AND o.seq < @cur THEN 'DONE'
                        ELSE 'NOT_REQUIRED'
                    END,
            acted_by = la.acted_by, acted_at = la.acted_at, comments = la.comments
        FROM #stg o
        OUTER APPLY (SELECT TOP 1 l.action, l.acted_by, l.acted_at, l.comments
                     FROM dbo.approval_action_log l
                     WHERE l.instance_id = @inst AND l.cycle_no = @cycle AND l.from_seq = o.seq
                       AND l.action IN ('APPROVE', 'FORWARD', 'REJECT', 'SKIP', 'SEND_BACK')
                     ORDER BY l.log_id DESC) la;

        INSERT INTO #codes (code)
        SELECT DISTINCT LTRIM(RTRIM(c)) FROM (
            SELECT @creator AS c
            UNION SELECT approver_ecno FROM #stg
            UNION SELECT a.value COLLATE DATABASE_DEFAULT FROM #stg o CROSS APPLY OPENJSON(o.alternates_json) a
            UNION SELECT acted_by FROM #stg
            UNION SELECT acted_by FROM dbo.approval_action_log WHERE instance_id = @inst
            UNION SELECT target_ecno FROM dbo.approval_action_log WHERE instance_id = @inst
        ) x WHERE c IS NOT NULL AND LTRIM(RTRIM(c)) <> '';

        INSERT INTO #people (code, name)
        SELECT c.code, MAX(COALESCE(NULLIF(LTRIM(RTRIM(e.ename)), ''), ns.full_name))
        FROM #codes c
        LEFT JOIN dbo.vw_verified_employees e ON e.ecno = c.code
        LEFT JOIN dbo.nt_nonstaff_login ns ON ns.login_id = c.code
        GROUP BY c.code;

        UPDATE o SET approver_name = ISNULL(p.name, o.approver_ecno), acted_by_name = ISNULL(pa.name, o.acted_by),
                     alternate_names = (SELECT STRING_AGG(ISNULL(pp.name, a.value COLLATE DATABASE_DEFAULT), N', ')
                                        FROM OPENJSON(o.alternates_json) a LEFT JOIN #people pp ON pp.code = a.value COLLATE DATABASE_DEFAULT)
        FROM #stg o LEFT JOIN #people p ON p.code = o.approver_ecno LEFT JOIN #people pa ON pa.code = o.acted_by;

        IF @istatus = 'P' AND @cur IS NOT NULL
        BEGIN
            SELECT @stage = (SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@cur AS NVARCHAR(10)));
            SELECT @primary = JSON_VALUE(@stage, '$.approver_ecno'), @esc_h = ISNULL(TRY_CAST(JSON_VALUE(@stage, '$.escalation_hours') AS INT), 24);
            IF @ecno IS NOT NULL AND @ecno = @primary
                SET @my_role = 'PRIMARY';
            ELSE IF @ecno IS NOT NULL AND EXISTS (SELECT 1 FROM OPENJSON(@stage, '$.alternates') a WHERE a.value COLLATE DATABASE_DEFAULT = @ecno)
            BEGIN
                SET @alt_at = DATEADD(HOUR, @esc_h, @since);
                SET @my_role = CASE WHEN GETDATE() >= @alt_at THEN 'ALTERNATE' ELSE 'ALTERNATE_WAITING' END;
            END
            SET @can_act = CASE WHEN @my_role IN ('PRIMARY', 'ALTERNATE') THEN 1 ELSE 0 END;
            SET @can_forward = CASE WHEN @can_act = 1 AND EXISTS (SELECT 1 FROM #stg WHERE seq = @cur AND can_forward = 'Y')
                                         AND EXISTS (SELECT 1 FROM #stg WHERE seq > @cur) THEN 1 ELSE 0 END;
            SET @can_back = CASE WHEN @can_act = 1 AND EXISTS (SELECT 1 FROM #stg WHERE seq = @cur AND can_backward = 'Y')
                                      AND EXISTS (SELECT 1 FROM dbo.approval_action_log l WHERE l.instance_id = @inst AND l.cycle_no = @cycle
                                                  AND l.from_seq < @cur AND l.action IN ('APPROVE', 'FORWARD')) THEN 1 ELSE 0 END;
        END
    END

    -- RS1
    SELECT h.action_type, h.status_by, h.comment, CONVERT(VARCHAR(30), h.created_at, 120) AS created_at
    FROM dbo.payment_approval_history h WHERE h.payment_sno = @pay ORDER BY h.history_sno DESC;

    -- RS2
    SELECT a.adj_type, a.ref_sno, a.invoice_sno, a.amount,
           CASE a.adj_type WHEN 'ADVANCE' THEN adv.advance_no WHEN 'DEBIT_NOTE' THEN dn.debit_note_no WHEN 'CREDIT_NOTE' THEN cn.credit_note_no END AS ref_no,
           inv.invoice_no
    FROM dbo.payment_adjustment a
    LEFT JOIN dbo.nt_supplier_advance_payment adv ON a.adj_type = 'ADVANCE' AND adv.advance_sno = a.ref_sno
    LEFT JOIN dbo.debit_note_basic_info dn ON a.adj_type = 'DEBIT_NOTE' AND dn.debit_note_sno = a.ref_sno
    LEFT JOIN dbo.credit_note_basic_info cn ON a.adj_type = 'CREDIT_NOTE' AND cn.credit_note_sno = a.ref_sno
    LEFT JOIN dbo.invoice_info inv ON inv.invoice_sno = a.invoice_sno
    WHERE a.payment_sno = @pay
    ORDER BY a.adjustment_sno;

    -- RS3
    SELECT seq, stage_name, approver_ecno, approver_name, alternates_json, alternate_names, escalation_hours, can_forward, can_backward,
           condition_json, condition_met, state, acted_by, acted_by_name, acted_at, comments
    FROM #stg ORDER BY seq;

    -- RS4
    SELECT @pay AS payment_sno, @pstatus AS payment_status, CAST(CASE WHEN @inst IS NULL THEN 0 ELSE 1 END AS BIT) AS has_instance,
           @cycle AS cycle_no, @cur AS current_seq, @ret AS return_to_seq, @since AS current_since,
           @my_role AS my_role, @alt_at AS alternate_available_at,
           @can_act AS can_approve, @can_act AS can_reject, @can_forward AS can_forward, @can_back AS can_send_back,
           @entity AS entity_type, @net AS amount, @gross AS gross_amount, @creator AS created_by;

    -- RS5: later stages, including ones the rules did not require
    SELECT seq, stage_name, approver_ecno, approver_name, condition_met AS required_by_rule
    FROM #stg WHERE @can_forward = 1 AND seq > @cur ORDER BY seq;

    -- RS6: every earlier stage that already acted in this round
    SELECT o.seq, o.stage_name, o.approver_ecno, o.approver_name, 'STAGE' AS target_type
    FROM #stg o
    WHERE @can_back = 1 AND o.seq < @cur
      AND EXISTS (SELECT 1 FROM dbo.approval_action_log l
                  WHERE l.instance_id = @inst AND l.cycle_no = @cycle AND l.from_seq = o.seq AND l.action IN ('APPROVE', 'FORWARD'))
    ORDER BY o.seq;

    -- RS7
    SELECT l.log_id, l.cycle_no, l.action, l.from_seq, l.to_seq, l.stage_name, l.acted_by, ISNULL(pa.name, l.acted_by) AS acted_by_name,
           l.acted_as, l.target_ecno, ISNULL(pt.name, l.target_ecno) AS target_name, l.comments, l.before_json, l.after_json, l.acted_at
    FROM dbo.approval_action_log l
    LEFT JOIN #people pa ON pa.code = l.acted_by
    LEFT JOIN #people pt ON pt.code = l.target_ecno
    WHERE l.instance_id = ISNULL(@inst, -1)
    ORDER BY l.log_id;

    -- RS8
    SELECT field_key, field_label, value_kind, option_source, unit, help_text, sort_order
    FROM dbo.approval_condition_field
    WHERE is_active = 'Y' AND entity_type = dbo.fn_approval_field_entity(@entity)
    ORDER BY sort_order, field_key;

    DROP TABLE #stg; DROP TABLE #codes; DROP TABLE #people;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 2. generated Service POs still waiting for a GRN ────────────────────────
-- @jsonInput: { hierarchy: [{com_sno,div_sno,brn_sno}] }  (absent = no filter; the API always sends it, [] = nothing)
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPendingServiceGrnPOs
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @h NVARCHAR(MAX) = CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_QUERY(@jsonInput, '$.hierarchy') END;

    ;WITH cpo AS (
        SELECT c.cycle_sno, v.po_basic_sno, v.vendor_sno
        FROM dbo.service_po_cycle c
        JOIN dbo.service_po_cycle_vendor v ON v.cycle_sno = c.cycle_sno AND v.po_basic_sno IS NOT NULL
        WHERE c.status = 'GENERATED'
        UNION ALL
        SELECT c.cycle_sno, c.po_basic_sno, CAST(NULL AS INT)
        FROM dbo.service_po_cycle c
        WHERE c.status = 'GENERATED' AND c.po_basic_sno IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM dbo.service_po_cycle_vendor v WHERE v.cycle_sno = c.cycle_sno AND v.po_basic_sno = c.po_basic_sno)
    )
    SELECT po.po_basic_sno, po.po_df_no AS po_no, po.po_date, po.com_sno, po.div_sno, po.brn_sno, po.dept_sno, d.dept_name,
           cpo.cycle_sno, sa.agreement_sno, sa.agreement_no, sm.service_name, st.service_type_code,
           COALESCE(cpo.vendor_sno, po.vendor_sno, sa.vendor_sno) AS vendor_sno, k.company_name AS vendor_name,
           ISNULL(it.net_cost, 0) AS net_cost,
           (SELECT COUNT(*) FROM dbo.service_po_invoice i WHERE i.is_active = 'Y' AND (i.po_basic_sno = po.po_basic_sno OR (i.po_basic_sno IS NULL AND i.cycle_sno = cpo.cycle_sno))) AS invoice_count
    FROM cpo
    JOIN dbo.po_request_info po ON po.po_basic_sno = cpo.po_basic_sno
    JOIN dbo.service_po_cycle c ON c.cycle_sno = cpo.cycle_sno
    JOIN dbo.service_agreement sa ON sa.agreement_sno = c.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.dept_master d ON d.dept_sno = po.dept_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = COALESCE(cpo.vendor_sno, po.vendor_sno, sa.vendor_sno)
    OUTER APPLY (SELECT SUM(ISNULL(pid.net_cost, 0)) AS net_cost FROM dbo.po_item_details pid WHERE pid.po_basic_sno = po.po_basic_sno AND pid.is_active IN ('1', 'Y')) it
    WHERE NOT EXISTS (SELECT 1 FROM dbo.service_grn g WHERE g.po_basic_sno = po.po_basic_sno AND g.status IN ('Pending Approval', 'Approved'))
      AND (@h IS NULL OR EXISTS (SELECT 1 FROM OPENJSON(@h) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') x
                                 WHERE x.com_sno = po.com_sno
                                   AND (x.div_sno IS NULL OR x.div_sno = po.div_sno)
                                   AND (x.brn_sno IS NULL OR x.brn_sno = po.brn_sno)))
    ORDER BY po.po_basic_sno DESC;
END
GO
SET QUOTED_IDENTIFIER OFF;
SET ANSI_NULLS ON;
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateBranchRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);

    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.branch_master WHERE brn_sno = @id)
    BEGIN
        RAISERROR('Branch not found.', 16, 1);
        RETURN;
    END

    DECLARE @addSno INT = (SELECT add_sno FROM dbo.branch_master WHERE brn_sno = @id);

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.branch_master
        SET com_sno    = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT), com_sno),
            div_sno    = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT), div_sno),
            brn_name   = ISNULL(JSON_VALUE(@jsonInput, '$.brn_name'), brn_name),
            brn_prefix = ISNULL(JSON_VALUE(@jsonInput, '$.brn_prefix'), brn_prefix)
        WHERE brn_sno = @id;

        IF @addSno IS NOT NULL
        BEGIN
            UPDATE dbo.address_master
            SET add_door_no    = ISNULL(JSON_VALUE(@jsonInput, '$.add_door_no'), add_door_no),
                add_street     = ISNULL(JSON_VALUE(@jsonInput, '$.add_street'), add_street),
                add_city       = ISNULL(JSON_VALUE(@jsonInput, '$.add_city'), add_city),
                add_state      = ISNULL(JSON_VALUE(@jsonInput, '$.add_state'), add_state),
                add_state_code = ISNULL(JSON_VALUE(@jsonInput, '$.add_state_code'), add_state_code),
                add_pin_code   = ISNULL(JSON_VALUE(@jsonInput, '$.add_pin_code'), add_pin_code)
            WHERE add_sno = @addSno;
        END

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT b.*, a.add_door_no, a.add_street, a.add_city, a.add_state, a.add_state_code, a.add_pin_code
    FROM dbo.branch_master b
    LEFT JOIN dbo.address_master a ON a.add_sno = b.add_sno
    WHERE b.brn_sno = @id;
END

GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 8. the run: no alert e-mail any more, per-invoice snapshot, gross / TDS / advance / notes on each item ──
-- ── 5. a run refuses a portal supplier's payment ──
-- ── 3. the run: pay what today's fund covers ────────────────────────────────
-- @jsonInput: { payment_snos: [..in the order they should appear in the file], fund_plan_amount, created_by, payment_date?, hierarchy?,
--               payment_bank_sno? }   (payment_bank_sno: the account to pay from; default = the company's default / only account)
-- Marks the payments 'Processed', snapshots the payee bank details, and posts each payment's journal. -> batch row, items.
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreatePaymentBatch
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @list NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.payment_snos'),
            @fund DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.fund_plan_amount') AS DECIMAL(18,2)),
            @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.created_by'),
            @vdate DATE = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_date') AS DATE), CAST(GETDATE() AS DATE)),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy'),
            @bank_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_bank_sno') AS INT);
    IF @by IS NULL THROW 56100, 'created_by is required.', 1;

    DECLARE @raw TABLE (line_no INT, payment_sno INT);
    INSERT INTO @raw SELECT TRY_CAST(j.[key] AS INT) + 1, TRY_CAST(j.value AS INT) FROM OPENJSON(@list) j;
    IF NOT EXISTS (SELECT 1 FROM @raw) OR EXISTS (SELECT 1 FROM @raw WHERE payment_sno IS NULL) THROW 56101, 'Select at least one payment.', 1;
    DECLARE @sel TABLE (line_no INT, payment_sno INT PRIMARY KEY);
    INSERT INTO @sel SELECT MIN(line_no), payment_sno FROM @raw GROUP BY payment_sno;
    IF @fund IS NULL OR @fund <= 0 THROW 56103, 'Enter today''s fund plan before proceeding.', 1;

    DECLARE @h_pay INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'SUPPLIER_PAYABLE'),
            @h_tds INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'TDS_PAYABLE'),
            @h_adv INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'ADVANCE_SUPPLIER'),
            @h_bank INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'BANK'),
            @h_dn INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'DN_ADJ');
    IF @h_pay IS NULL OR @h_tds IS NULL OR @h_adv IS NULL OR @h_bank IS NULL OR @h_dn IS NULL THROW 56108, 'System account heads are missing.', 1;

    DECLARE @bsno INT, @bno VARCHAR(30);
    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @lk INT;
        EXEC @lk = sp_getapplock @Resource = N'pay_run_batch', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
        IF @lk < 0 THROW 56107, 'Another payment run is being created right now - please try again in a moment.', 1;

        DECLARE @bad NVARCHAR(500) = (
            SELECT STRING_AGG(ISNULL(pi.payment_no, CAST(s.payment_sno AS VARCHAR(12))), ', ')
            FROM @sel s LEFT JOIN dbo.payment_info pi WITH (UPDLOCK, HOLDLOCK) ON pi.payment_sno = s.payment_sno
            WHERE pi.payment_sno IS NULL OR pi.is_active <> 'Y' OR pi.status <> 'Approved' OR pi.batch_sno IS NOT NULL);
        IF @bad IS NOT NULL
        BEGIN
            DECLARE @badMsg NVARCHAR(700) = N'No longer waiting for payment (already paid, cancelled, or not approved): ' + @bad + N'. Refresh the list.';
            THROW 56102, @badMsg, 1;
        END

        IF @hier IS NOT NULL AND EXISTS (
            SELECT 1 FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno
            WHERE NOT EXISTS (SELECT 1 FROM OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                              WHERE h.com_sno = pi.com_sno AND (h.div_sno IS NULL OR h.div_sno = pi.div_sno) AND (h.brn_sno IS NULL OR h.brn_sno = pi.brn_sno)))
            THROW 56110, 'You do not have access to one or more of the selected payments.', 1;

        IF (SELECT COUNT(*) FROM (SELECT DISTINCT ISNULL(pi.com_sno, -1) com_sno, ISNULL(pi.div_sno, -1) div_sno, ISNULL(pi.brn_sno, -1) brn_sno
                                  FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno) scopes) > 1
            THROW 56105, 'A payment file covers one company, division and branch at a time - untick payments from the other scope.', 1;

        DECLARE @total DECIMAL(18,2) = (SELECT SUM(ISNULL(pi.net_paid, pi.amount)) FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno);
        IF @total > @fund + 0.005
        BEGIN
            DECLARE @fundMsg NVARCHAR(300) = N'The selected payments total ' + FORMAT(@total, 'N2') + N', more than the fund plan of ' + FORMAT(@fund, 'N2') + N'.';
            THROW 56104, @fundMsg, 1;
        END

        -- a bank transfer needs the supplier's bank account
        DECLARE @nobank NVARCHAR(500) = (
            SELECT STRING_AGG(ISNULL(k.company_name, '?') + ' (' + pi.payment_no + ')', ', ')
            FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno
            LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = pi.vendor_sno
            WHERE ISNULL(pi.net_paid, pi.amount) > 0 AND ISNULL(k.pay_via_portal, 'N') <> 'Y' AND UPPER(pi.mode) NOT IN ('CHEQUE', 'CASH', 'DD')
              AND NOT EXISTS (SELECT 1 FROM dbo.kyc_bank_info x WHERE x.kyc_basic_info_sno = pi.vendor_sno AND ISNULL(x.is_active, 'Y') = 'Y'
                              AND x.ac_number IS NOT NULL AND NULLIF(LTRIM(RTRIM(x.ifsc)), '') IS NOT NULL));
        IF @nobank IS NOT NULL
        BEGIN
            DECLARE @nobankMsg NVARCHAR(700) = N'Supplier bank details (account number and IFSC) are missing for: ' + @nobank + N'. Update the supplier KYC, or untick them.';
            THROW 56106, @nobankMsg, 1;
        END

        -- a supplier paid on their portal is paid there and then recorded (sp_nt_RecordPortalPayment, sql/69) - never put in a run or a file
        DECLARE @portal NVARCHAR(500) = (
            SELECT STRING_AGG(ISNULL(k.company_name, '?') + ' (' + pi.payment_no + ')', ', ')
            FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno
            JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = pi.vendor_sno
            WHERE k.pay_via_portal = 'Y' AND ISNULL(pi.net_paid, pi.amount) > 0);
        IF @portal IS NOT NULL
        BEGIN
            DECLARE @portalMsg NVARCHAR(700) = N'Paid on the supplier''s portal, not in a run: ' + @portal + N'. Pay it there and record the transaction, or untick it.';
            THROW 56115, @portalMsg, 1;
        END

        -- the sender: which of the company's bank accounts this run is paid from. Needed only when the file will hold a bank
        -- transfer (a NEFT / RTGS payment to a supplier's account); a run of cheques, cash, portal payments and adjustments has no file.
        DECLARE @com INT = (SELECT MIN(pi.com_sno) FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno),
                @div INT = (SELECT MIN(pi.div_sno) FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno),
                @brn INT = (SELECT MIN(pi.brn_sno) FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno);
        DECLARE @file_lines INT = (
            SELECT COUNT(*) FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno
            LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = pi.vendor_sno
            WHERE ISNULL(pi.net_paid, pi.amount) > 0 AND ISNULL(k.pay_via_portal, 'N') <> 'Y' AND UPPER(pi.mode) IN ('NEFT', 'RTGS'));
        DECLARE @pb INT = NULL, @pb_type VARCHAR(20), @pb_prefix VARCHAR(30), @pb_client VARCHAR(30), @pb_file_code INT,
                @pb_email VARCHAR(100), @pb_bank NVARCHAR(100), @pb_acno VARCHAR(30);
        IF @file_lines > 0
        BEGIN
            IF @bank_sno IS NOT NULL
            BEGIN
                SELECT @pb = payment_bank_sno FROM dbo.payment_bank_master
                WHERE payment_bank_sno = @bank_sno AND is_active = 'Y' AND com_sno = @com AND div_sno = @div AND brn_sno = @brn;
                IF @pb IS NULL THROW 56113, N'The chosen bank account is not available for this company/division/branch (or it was switched off). Choose another.', 1;
            END
            ELSE
            BEGIN
                SELECT @pb = payment_bank_sno FROM dbo.payment_bank_master
                WHERE is_active = 'Y' AND com_sno = @com AND div_sno = @div AND brn_sno = @brn AND is_default = 'Y';
                IF @pb IS NULL
                BEGIN
                    DECLARE @n_banks INT = (SELECT COUNT(*) FROM dbo.payment_bank_master WHERE is_active = 'Y' AND com_sno = @com AND div_sno = @div AND brn_sno = @brn);
                    IF @n_banks = 0 THROW 56111, N'No bank account is set up for this company/division/branch. Add one in Masters > Payment Bank, then run again.', 1;
                    IF @n_banks > 1 THROW 56112, N'This company/division/branch has more than one bank account - choose which one this run is paid from.', 1;
                    SELECT @pb = payment_bank_sno FROM dbo.payment_bank_master WHERE is_active = 'Y' AND com_sno = @com AND div_sno = @div AND brn_sno = @brn;
                END
            END
            SELECT @pb_type = file_type, @pb_prefix = file_prefix, @pb_client = client_code, @pb_file_code = file_code,
                   @pb_email = alert_email, @pb_bank = bank_name, @pb_acno = ac_number
            FROM dbo.payment_bank_master WHERE payment_bank_sno = @pb;
            IF @pb_type <> 'BANK_UPLOAD' THROW 56114, N'This bank account has a payment file type the run cannot write yet.', 1;
        END

        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(batch_no, 6) AS INT)), 0) + 1 FROM dbo.payment_batch WITH (UPDLOCK, HOLDLOCK) WHERE batch_no LIKE 'PB-' + @year + '-%';
        SET @bno = 'PB-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

        -- The file name: <prefix>_<client>_<client><DDMM>.<seq>. Reserve its number in the daily register while the run lock
        -- is held. The unique constraint is a second concurrency guard, independent of payment_batch/file-name parsing.
        DECLARE @fname VARCHAR(200) = NULL, @fseq INT = NULL, @file_creation_sno BIGINT = NULL;
        IF @pb IS NOT NULL
        BEGIN
            DECLARE @base VARCHAR(120) = @pb_prefix + '_' + @pb_client + '_' + @pb_client
                                         + RIGHT('0' + CAST(DAY(@vdate) AS VARCHAR(2)), 2) + RIGHT('0' + CAST(MONTH(@vdate) AS VARCHAR(2)), 2);
            SELECT @fseq = ISNULL(MAX(file_no) + 1, @pb_file_code)
            FROM dbo.payment_file_creation_no WITH (UPDLOCK, HOLDLOCK)
            WHERE file_prefix = @pb_prefix AND client_code = @pb_client AND file_date = @vdate;
            IF @fseq < @pb_file_code SET @fseq = @pb_file_code;
            SET @fname = @base + '.' + CAST(@fseq AS VARCHAR(10));
            INSERT INTO dbo.payment_file_creation_no (payment_bank_sno, file_prefix, client_code, file_date, file_no, file_name, created_by)
            VALUES (@pb, @pb_prefix, @pb_client, @vdate, @fseq, @fname, @by);
            SET @file_creation_sno = SCOPE_IDENTITY();
        END

        INSERT INTO dbo.payment_batch (batch_no, batch_date, com_sno, div_sno, brn_sno, fund_plan_amount, total_amount, item_count, status, created_by,
                                       file_name, file_no, payment_bank_sno, file_type, sender_client_code, sender_alert_email, sender_bank_name, sender_account_no)
        SELECT @bno, @vdate, MIN(pi.com_sno), MIN(pi.div_sno), MIN(pi.brn_sno), @fund, @total, COUNT(*), 'Generated', @by,
               @fname, @fseq, @pb, @pb_type, @pb_client, @pb_email, @pb_bank, @pb_acno
        FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno;
        SET @bsno = SCOPE_IDENTITY();
        IF @file_creation_sno IS NOT NULL
            UPDATE dbo.payment_file_creation_no SET batch_sno = @bsno WHERE payment_file_creation_sno = @file_creation_sno;

        INSERT INTO dbo.payment_batch_item (batch_sno, payment_sno, line_no, vendor_sno, vendor_name, supp_code, vendor_email, amount, mode, debit_account, channel,
                                            beneficiary_name, account_no, ifsc, bank_name, branch_name, invoice_nos, supplier_invoice_nos, msme_label, narration,
                                            gross_amount, tds_amount, advance_amount, note_amount)
        SELECT @bsno, pi.payment_sno, ROW_NUMBER() OVER (ORDER BY s.line_no), pi.vendor_sno, k.company_name, k.supp_code, k.email,
               ISNULL(pi.net_paid, pi.amount), pi.mode, pi.bank_account, ch.channel,
               CASE WHEN ch.channel = 'BANK' THEN bk.ac_holder_name END, CASE WHEN ch.channel = 'BANK' THEN CAST(bk.ac_number AS VARCHAR(40)) END,
               CASE WHEN ch.channel = 'BANK' THEN bk.ifsc END, CASE WHEN ch.channel = 'BANK' THEN bk.bank_name END, CASE WHEN ch.channel = 'BANK' THEN bk.bank_branch_name END,
               inv.invoice_nos, inv.supplier_invoice_nos,
               CASE WHEN ISNULL(k.is_msme_avail, 'N') = 'Y' OR NULLIF(LTRIM(RTRIM(k.msme_type)), '') IS NOT NULL THEN ISNULL(NULLIF(LTRIM(RTRIM(k.msme_type)), ''), 'MSME') END,
               LEFT(pi.payment_no + ISNULL(' ' + inv.first_supplier_invoice, ''), 60),
               ISNULL(pi.gross_amount, pi.amount), ISNULL(pi.tds_amount, 0), ISNULL(pi.advance_adjusted, 0), ISNULL(pi.note_adjusted, 0)
        FROM @sel s
        JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = pi.vendor_sno
        OUTER APPLY (SELECT TOP 1 x.ac_holder_name, x.ac_number, x.ifsc, x.bank_name, x.bank_branch_name
                     FROM dbo.kyc_bank_info x
                     WHERE x.kyc_basic_info_sno = pi.vendor_sno AND ISNULL(x.is_active, 'Y') = 'Y'
                       AND x.ac_number IS NOT NULL AND NULLIF(LTRIM(RTRIM(x.ifsc)), '') IS NOT NULL   -- same test as the 56106 guard: the account snapshotted is one the guard accepted
                     ORDER BY CASE WHEN x.is_primary = 'Y' THEN 0 ELSE 1 END, x.kyc_address_sno DESC) bk
        CROSS APPLY (SELECT CASE WHEN ISNULL(pi.net_paid, pi.amount) = 0 THEN 'ADJUSTMENT'
                                 WHEN k.pay_via_portal = 'Y' THEN 'PORTAL'
                                 WHEN UPPER(pi.mode) IN ('CHEQUE', 'CASH', 'DD') THEN 'MANUAL'
                                 ELSE 'BANK' END AS channel) ch
        OUTER APPLY (SELECT STRING_AGG(l.invoice_no, ', ') WITHIN GROUP (ORDER BY l.invoice_sno) AS invoice_nos,
                            STRING_AGG(NULLIF(LTRIM(RTRIM(l.supplier_invoice_no)), ''), ', ') WITHIN GROUP (ORDER BY l.invoice_sno) AS supplier_invoice_nos,
                            MIN(NULLIF(LTRIM(RTRIM(l.supplier_invoice_no)), '')) AS first_supplier_invoice
                     FROM dbo.fn_nt_PaymentLines(pi.payment_sno) l) inv;

        UPDATE pi SET status = 'Processed', batch_sno = @bsno, processed_at = GETDATE(), payment_date = @vdate, modified_by = @by, modified_date = GETDATE()
        FROM dbo.payment_info pi JOIN @sel s ON s.payment_sno = pi.payment_sno;
        INSERT INTO dbo.payment_approval_history (payment_sno, action_type, status_by, comment)
        SELECT s.payment_sno, 'PAID', @by, N'Paid in ' + @bno FROM @sel s;

        -- what each payment paid on each invoice, frozen for the auditor / payment inputter (sql/70): paid before, this payment, balance left
        INSERT INTO dbo.payment_batch_item_invoice (batch_item_sno, batch_sno, payment_sno, invoice_sno, invoice_no, supplier_invoice_no, invoice_date, invoice_amount, gst_amount,
                                                    payable_total, paid_before, this_gross, tds_amount, balance_after, awaiting_2b, part_no, kind)
        SELECT q.batch_item_sno, @bsno, q.payment_sno, q.invoice_sno, q.invoice_no, q.supplier_invoice_no, q.invoice_date, q.invoice_amount, q.gst_amount,
               q.payable_total, q.paid_before, q.amount, q.tds, q.balance_after,
               CASE WHEN q.balance_after > 0.01 AND q.on_hold = 1 THEN 1 ELSE 0 END, q.prior_n + 1,
               CASE WHEN q.balance_after > 0.01 THEN 'PART' WHEN q.prior_n = 0 THEN 'FULL' ELSE 'FINAL' END
        FROM (
            SELECT bi.batch_item_sno, bi.payment_sno, l.invoice_sno, l.invoice_no, l.supplier_invoice_no, l.invoice_date, i.invoice_amount,
                   CASE WHEN i.taxable_value IS NOT NULL AND i.invoice_amount > 0 AND i.taxable_value <= i.invoice_amount THEN i.invoice_amount - i.taxable_value END AS gst_amount,
                   tot.payable_total, ISNULL(pr.paid_before, 0) AS paid_before, l.amount,
                   ISNULL(td.tds, 0) AS tds, ISNULL(pr.prior_n, 0) AS prior_n,
                   CAST(tot.payable_total - ISNULL(pr.paid_before, 0) - l.amount AS DECIMAL(18,2)) AS balance_after,
                   CASE WHEN EXISTS (SELECT 1 FROM dbo.invoice_allocation_details a3 CROSS APPLY dbo.fn_nt_BillPayable(a3.invoice_alloc_sno) bp
                                     WHERE a3.invoice_sno = l.invoice_sno AND a3.is_active = 'Y' AND bp.on_hold_2b = 1) THEN 1 ELSE 0 END AS on_hold
            FROM dbo.payment_batch_item bi
            CROSS APPLY dbo.fn_nt_PaymentLines(bi.payment_sno) l
            JOIN dbo.invoice_info i ON i.invoice_sno = l.invoice_sno
            CROSS APPLY (SELECT SUM(a2.release_amount) AS payable_total FROM dbo.invoice_allocation_details a2 WHERE a2.invoice_sno = l.invoice_sno AND a2.is_active = 'Y') tot
            OUTER APPLY (SELECT SUM(pad.amount) AS paid_before, COUNT(DISTINCT pad.payment_sno) AS prior_n
                         FROM dbo.payment_allocation_details pad
                         JOIN dbo.invoice_allocation_details a4 ON a4.invoice_alloc_sno = pad.invoice_alloc_sno
                         JOIN dbo.payment_info p2 ON p2.payment_sno = pad.payment_sno AND p2.status = 'Processed' AND p2.payment_sno < bi.payment_sno
                         WHERE a4.invoice_sno = l.invoice_sno) pr
            OUTER APPLY (SELECT SUM(d.tds_amount) AS tds FROM dbo.tds_deduction d WHERE d.payment_sno = bi.payment_sno AND d.invoice_sno = l.invoice_sno) td
            WHERE bi.batch_sno = @bsno
        ) q;

        -- journals: the same entries the release used to post
        DECLARE @jl TABLE (head_sno INT, debit DECIMAL(18,2), credit DECIMAL(18,2));
        DECLARE @p INT, @pn VARCHAR(30), @pv INT, @gross DECIMAL(18,2), @tds DECIMAL(18,2), @adv DECIMAL(18,2), @net DECIMAL(18,2), @dn DECIMAL(18,2), @cn DECIMAL(18,2),
                @jc INT, @jd INT, @jb INT, @jdp INT, @j INT;
        DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT payment_sno FROM @sel ORDER BY line_no;
        OPEN cur; FETCH NEXT FROM cur INTO @p;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SELECT @pn = payment_no, @pv = vendor_sno, @gross = ISNULL(gross_amount, amount), @tds = ISNULL(tds_amount, 0), @adv = ISNULL(advance_adjusted, 0),
                   @net = ISNULL(net_paid, amount), @jc = com_sno, @jd = div_sno, @jb = brn_sno, @jdp = dept_sno
            FROM dbo.payment_info WHERE payment_sno = @p;
            SELECT @dn = ISNULL(SUM(CASE WHEN adj_type = 'DEBIT_NOTE' THEN amount END), 0), @cn = ISNULL(SUM(CASE WHEN adj_type = 'CREDIT_NOTE' THEN amount END), 0)
            FROM dbo.payment_adjustment WHERE payment_sno = @p;

            INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, dept_sno, created_by)
            VALUES (@vdate, 'PAYMENT', @p, N'Payment ' + @pn, @jc, @jd, @jb, @jdp, @by);
            SET @j = SCOPE_IDENTITY();
            UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@j AS VARCHAR(6)), 6) WHERE journal_sno = @j;

            DELETE FROM @jl;
            INSERT INTO @jl VALUES (@h_pay, @gross + @cn, 0);
            IF @tds > 0 INSERT INTO @jl VALUES (@h_tds, 0, @tds);
            IF @adv > 0 INSERT INTO @jl VALUES (@h_adv, 0, @adv);
            IF @net > 0 INSERT INTO @jl VALUES (@h_bank, 0, @net);
            IF @dn > 0  INSERT INTO @jl VALUES (@h_dn, 0, @dn);
            IF @cn > 0  BEGIN INSERT INTO @jl VALUES (@h_dn, @cn, 0); INSERT INTO @jl VALUES (@h_pay, 0, @cn); END
            IF (SELECT SUM(debit) - SUM(credit) FROM @jl) <> 0 THROW 56109, 'Payment journal is not balanced.', 1;
            INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno) SELECT @j, head_sno, debit, credit, @pv FROM @jl;
            UPDATE dbo.payment_info SET journal_sno = @j WHERE payment_sno = @p;

            FETCH NEXT FROM cur INTO @p;
        END
        CLOSE cur; DEALLOCATE cur;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT b.batch_sno, b.batch_no, b.batch_date, b.com_sno, b.div_sno, b.brn_sno, b.fund_plan_amount, b.total_amount, b.item_count, b.status, b.created_by,
           CONVERT(VARCHAR(30), b.created_at, 120) AS created_at,
           b.file_name, b.file_no, b.payment_bank_sno, b.file_type, b.sender_client_code, b.sender_alert_email, b.sender_bank_name, b.sender_account_no
    FROM dbo.payment_batch b WHERE b.batch_sno = @bsno;
    SELECT i.batch_item_sno, i.batch_sno, i.payment_sno, p.payment_no, i.line_no, i.vendor_sno, i.vendor_name, i.supp_code, i.vendor_email, i.amount, i.mode, i.debit_account,
           i.channel, i.beneficiary_name, i.account_no, i.ifsc, i.bank_name, i.branch_name, i.invoice_nos, i.supplier_invoice_nos, i.msme_label, i.narration, i.gross_amount, i.tds_amount, i.advance_amount, i.note_amount,
           p.com_sno, p.div_sno, p.brn_sno, p.dept_sno
    FROM dbo.payment_batch_item i JOIN dbo.payment_info p ON p.payment_sno = i.payment_sno
    WHERE i.batch_sno = @bsno ORDER BY i.line_no;

    SELECT l.batch_item_sno, l.batch_sno, l.payment_sno, l.invoice_sno, l.invoice_no, l.supplier_invoice_no, l.invoice_date, l.invoice_amount, l.gst_amount,
           l.payable_total, l.paid_before, l.this_gross, l.tds_amount, l.balance_after, l.awaiting_2b, l.part_no, l.kind
    FROM dbo.payment_batch_item_invoice l WHERE l.batch_sno = @bsno
    ORDER BY l.batch_item_sno, l.invoice_sno;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
  
CREATE OR ALTER PROCEDURE sp_approve_kyc_datas  
    @jsonInput NVARCHAR(MAX)  
AS  
BEGIN  
    SET NOCOUNT ON;  
  
    BEGIN TRY  
  
  select @jsonInput
        -- ─── Validate JSON ───────────────────────────────────────────  
        IF ISJSON(@jsonInput) = 0  
        BEGIN  
            RAISERROR('Invalid JSON format for @jsonInput', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Extract Input Fields ────────────────────────────────────  
        DECLARE @kyc_basic_info_sno   INT           = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno'),  
                @ecno                 VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.ecno'),  
                @action               VARCHAR(30)   = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action')))),  
                @edit_data            NVARCHAR(MAX) = JSON_VALUE(@jsonInput, '$.edit_data'),  
                @approval_stages      NVARCHAR(MAX),  
                @workflow_types_id    INT;  
  
  
                select @jsonInput   
        -- ─── Validate: action ────────────────────────────────────────  
        IF @action IS NULL OR @action NOT IN ('approve', 'reject')  
        BEGIN  
            RAISERROR('Invalid action. Must be ''approve'' or ''reject''.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Validate: kyc_basic_info_sno ───────────────────────────  
        IF @kyc_basic_info_sno IS NULL  
        BEGIN  
            RAISERROR('kyc_basic_info_sno is required.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Validate: ecno ─────────────────────────────────────────  
        IF @ecno IS NULL OR LTRIM(RTRIM(@ecno)) = ''  
        BEGIN  
            RAISERROR('ecno (approver employee code) is required.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Get workflow_types_id from pending KYC record ──────────  
        SELECT @workflow_types_id = workflow_types_id  
        FROM kyc_basic_info  
        WHERE kyc_basic_info_sno = @kyc_basic_info_sno  
          AND status = 'P';  
  
        IF @workflow_types_id IS NULL  
        BEGIN  
            RAISERROR('KYC record not found or is not in Pending (P) status.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Get stage_order_json from workflow view ─────────────────  
        SELECT @approval_stages = JSON_VALUE(s.value, '$.stage_order_json')  
        FROM vw_workflow_stages AS ws  
        CROSS APPLY OPENJSON(ws.stages_json) AS s  
        WHERE ws.workflow_types_id = @workflow_types_id  
          AND s.[key] = '0';  
  
        IF @approval_stages IS NULL  
        BEGIN  
            RAISERROR('No approval stages found for this workflow.', 16, 1);  
            RETURN;  
        END  
  
        -- ─── Build Temp Table for Approval Stages ───────────────────  
        CREATE TABLE #approval_stages (  
            seq_no               INT,  
            approver_ecno        VARCHAR(30),  
            stage                VARCHAR(100),  
            required_approvals   VARCHAR(10),  
            is_mandatory         CHAR(1),  
            escalation_hours     VARCHAR(10),  
            approver_condition   VARCHAR(200),  
            next_approver_ecno   VARCHAR(30),  
            can_forward          CHAR(1),  
            can_backward         CHAR(1),  
            can_edit_data        CHAR(1)  
        );  
  
        INSERT INTO #approval_stages (  
            seq_no, approver_ecno, stage, required_approvals, is_mandatory,  
            escalation_hours, approver_condition, next_approver_ecno,  
            can_forward, can_backward, can_edit_data  
        )  
        SELECT  
            CAST(ojBase.[key] AS INT) + 1,  
            JSON_VALUE(ojBase.[value], '$.approver_ecno'),  
            JSON_VALUE(ojBase.[value], '$.stage'),  
            JSON_VALUE(ojBase.[value], '$.required_approvals'),  
            JSON_VALUE(ojBase.[value], '$.is_mandatory'),  
            JSON_VALUE(ojBase.[value], '$.escalation_hours'),  
            JSON_VALUE(ojBase.[value], '$.approver_condition'),  
            JSON_VALUE(ojBase.[value], '$.next_approver_ecno'),  
            JSON_VALUE(ojBase.[value], '$.can_forward'),  
            JSON_VALUE(ojBase.[value], '$.can_backward'),  
            JSON_VALUE(ojBase.[value], '$.can_edit_data')  
        FROM OPENJSON(@approval_stages) AS ojBase;  
  
        -- ─── Resolve Current Approver Stage ─────────────────────────  
        DECLARE @current_seq_no      INT,  
                @next_approver_ecno  VARCHAR(30),  
                @max_seq_no          INT,  
                @new_supp_code       VARCHAR(50),  
                @next_seq            INT;  
  
        SELECT @current_seq_no     = seq_no,  
               @next_approver_ecno = next_approver_ecno  
        FROM #approval_stages  
        WHERE approver_ecno = @ecno;  
  
        IF @current_seq_no IS NULL  
        BEGIN  
            RAISERROR('Current user is not a valid approver for this KYC workflow.', 16, 1);  
            RETURN;  
        END  
  
        SELECT @max_seq_no = MAX(seq_no) FROM #approval_stages;  
  
        -- ─── Resolve Next Approver (before branch logic) ────────────  
        -- If next_approver_ecno not set in config, derive from next seq row  
        IF @next_approver_ecno IS NULL OR LTRIM(RTRIM(@next_approver_ecno)) = ''  
        BEGIN  
            SELECT @next_approver_ecno = approver_ecno  
            FROM #approval_stages  
            WHERE seq_no = @current_seq_no + 1;  
            -- If still NULL → this is the final stage  
        END  
  
        -- ════════════════════════════════════════════════════════════  
        -- APPROVE BRANCH  
        -- ════════════════════════════════════════════════════════════  
        IF @action = 'approve'  
        BEGIN  
            -- 1. Insert approval history (always, for every stage)  
            INSERT INTO kyc_history (  
                kyc_basic_info_sno,  
                kyc_edit_data,  
                is_active,  
                approver_ecno,  
                status,  
                status_by,  
                status_date  
            )  
            VALUES (  
                @kyc_basic_info_sno,  
                NULL,  
                'Y',  
                @ecno,  
                'A',  
                @ecno,  
                GETDATE()  
            );  
  
            -- 2. Check: Final stage OR no next approver → Fully Approved  
            IF @current_seq_no = @max_seq_no  
               OR @next_approver_ecno IS NULL  
               OR LTRIM(RTRIM(@next_approver_ecno)) = ''  
            BEGIN  
                -- Generate sequential supplier code: SUPP-YYYY-01, 02, 03...  
                SELECT @next_seq = ISNULL(  
                    MAX(  
                        TRY_CAST(  
                            SUBSTRING(  
                                supp_code,  
                                LEN('SUPP' + CAST(YEAR(GETDATE()) AS VARCHAR(4)) ) + 1,  
                                LEN(supp_code)  
                            ) AS INT  
                        )  
                    ), 0  
                ) + 1  
                FROM kyc_basic_info  
                WHERE supp_code LIKE 'SUPP' + CAST(YEAR(GETDATE()) AS VARCHAR(4))   
                  AND status = 'A';  
  
                SET @new_supp_code = dbo.fn_generate_supp_code(@kyc_basic_info_sno)
  
                UPDATE kyc_basic_info  
                SET status        = 'A',  
                    supp_code     = @new_supp_code,  
                    approver_ecno = @ecno,  
                    modified_by   = @ecno,  
                    modified_date = GETDATE()  
                WHERE kyc_basic_info_sno = @kyc_basic_info_sno;  
  
                SELECT 'SUCCESS'                                       AS result,  
                       'KYC fully approved. Supplier code generated.'  AS message,  
                       @new_supp_code                                  AS supp_code;  
            END  
  
            -- 3. Not final stage → advance to next approver, keep status = 'P'  
            ELSE  
            BEGIN  
                UPDATE kyc_basic_info  
                SET approver_ecno = @next_approver_ecno,  
                    status        = 'P',  
                    modified_by   = @ecno,  
                    modified_date = GETDATE()  
                WHERE kyc_basic_info_sno = @kyc_basic_info_sno;  
  
                SELECT 'SUCCESS'                                     AS result,  
                       'Stage approved. Forwarded to next approver.' AS message,  
                       @next_approver_ecno                           AS next_approver_ecno;  
            END  
        END  
  
        -- ════════════════════════════════════════════════════════════  
        -- REJECT BRANCH  
        -- ════════════════════════════════════════════════════════════  
        ELSE IF @action = 'reject'  
        BEGIN  
            DECLARE @current_edit_data NVARCHAR(MAX);  
  
            -- 1. Snapshot current KYC data as JSON for history  
            SELECT @current_edit_data = (  
                SELECT  
                    kbi.div_sno,  
                    kbi.approver_ecno,  
                    kbi.brn_sno,  
                    kbi.dept_sno,  
                    kbi.com_sno,  
                    kbi.company_name,  
                    kbi.contact_person,  
                    kbi.email,  
                    kbi.mobile_number,  
                    kbi.business_type,  
                    kbi.is_gst_avail,  
                    kbi.gst_no,  
                    kbi.is_msme_avail,  
                    kbi.msme_no,  
                    kbi.pan_no,  
                    kbi.is_active,  
                    kbi.status,  
                    kbi.supp_code,  
                    kbi.old_supp_code,  
                    kbi.reference_no,  
                    kbi.instance_id,  
                    kbi.workflow_types_id  
                FROM kyc_basic_info kbi  
                WHERE kbi.kyc_basic_info_sno = @kyc_basic_info_sno  
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER  
            );  
  
            -- 2. Insert rejection record into history  
            INSERT INTO kyc_history (  
                kyc_basic_info_sno,  
                kyc_edit_data,  
                is_active,  
                approver_ecno,  
                status,  
                status_by,  
                status_date  
            )  
            VALUES (  
                @kyc_basic_info_sno,  
                @current_edit_data,  
                'Y',  
                @ecno,  
                'R',  
                @ecno,  
                GETDATE()  
            );  
  
            -- 3. Update KYC record status to Rejected  
            UPDATE kyc_basic_info  
            SET status        = 'R',  
                modified_by   = @ecno,  
                modified_date = GETDATE()  
            WHERE kyc_basic_info_sno = @kyc_basic_info_sno;  
  
            SELECT 'SUCCESS'       AS result,  
                   'KYC rejected.' AS message,  
                   'R'             AS status;  
        END  
  
        -- ─── Cleanup ─────────────────────────────────────────────────  
        DROP TABLE #approval_stages;  
  
    END TRY  
    BEGIN CATCH  
        IF OBJECT_ID('tempdb..#approval_stages') IS NOT NULL  
            DROP TABLE #approval_stages;  
  
        SELECT  
            'ERROR'           AS result,  
            ERROR_NUMBER()    AS error_number,  
            ERROR_MESSAGE()   AS error_message,  
            ERROR_LINE()      AS error_line,  
            ERROR_PROCEDURE() AS error_procedure;  
    END CATCH  
  
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 4. approve / reject ─────────────────────────────────────────────────────
-- @jsonInput: { grn_sno, action: 'approve'|'reject', approved_by, comments }
-- result = APPROVED_NEXT | FINAL | REJECTED  (+ next_approver, entered_by, grn_no)
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproveServiceGrn
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @final BIT = 0, @sp BIT = 0, @own BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;   -- own the transaction only when the caller has none
    BEGIN TRY
        DECLARE @grn INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.grn_sno') AS INT),
                @action VARCHAR(10) = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action')))),
                @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.approved_by'),
                @comments NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.comments');

        IF @grn IS NULL OR @by IS NULL THROW 58321, 'grn_sno and approved_by are required.', 1;
        IF @action IS NULL OR @action NOT IN ('approve', 'reject') THROW 58322, 'Invalid action. Must be approve or reject.', 1;
        IF @action = 'reject' AND (@comments IS NULL OR LTRIM(RTRIM(@comments)) = '') THROW 58323, 'Give a reason when rejecting.', 1;

        IF @own = 1 BEGIN TRANSACTION; ELSE BEGIN SAVE TRANSACTION sgrn_approve; SET @sp = 1; END

        DECLARE @status VARCHAR(20), @cur VARCHAR(30), @wf INT, @idx INT, @entered VARCHAR(30), @grn_no VARCHAR(30);
        SELECT @status = status, @cur = current_approver_id, @wf = workflow_types_id, @idx = stage_idx, @entered = entered_by, @grn_no = grn_no
        FROM dbo.service_grn WITH (UPDLOCK, HOLDLOCK) WHERE grn_sno = @grn;
        IF @@ROWCOUNT = 0 THROW 58324, 'Service GRN not found.', 1;
        IF @status <> 'Pending Approval' THROW 58325, 'This Service GRN is not awaiting approval.', 1;
        IF @cur IS NULL OR @cur <> @by THROW 58326, 'This Service GRN is not waiting for your approval.', 1;

        IF @action = 'reject'
        BEGIN
            UPDATE dbo.service_grn SET status = 'Rejected', current_approver_id = NULL WHERE grn_sno = @grn;
            INSERT dbo.service_grn_history (grn_sno, action_type, status_by, comment) VALUES (@grn, 'REJECTED', @by, @comments);
            IF @own = 1 COMMIT TRANSACTION;
            SELECT 'REJECTED' AS result, @grn AS grn_sno, @grn_no AS grn_no, @entered AS entered_by, CAST(NULL AS VARCHAR(30)) AS next_approver;
            RETURN;
        END

        DECLARE @next VARCHAR(30);
        SELECT TOP 1 @next = JSON_VALUE(j.[value], '$.approver_ecno')
        FROM dbo.workflow_stage ws
        CROSS APPLY OPENJSON(ws.stage_order_json) j
        WHERE ws.workflow_types_id = @wf AND ws.is_active = 'Y' AND CAST(j.[key] AS INT) > @idx
        ORDER BY CAST(j.[key] AS INT);

        INSERT dbo.service_grn_history (grn_sno, action_type, status_by, comment) VALUES (@grn, 'APPROVED', @by, @comments);

        IF @next IS NOT NULL
        BEGIN
            UPDATE dbo.service_grn
            SET current_approver_id = @next,
                stage_idx = (SELECT TOP 1 CAST(j.[key] AS INT)
                             FROM dbo.workflow_stage ws CROSS APPLY OPENJSON(ws.stage_order_json) j
                             WHERE ws.workflow_types_id = @wf AND ws.is_active = 'Y' AND CAST(j.[key] AS INT) > @idx
                             ORDER BY CAST(j.[key] AS INT))
            WHERE grn_sno = @grn;
        END
        ELSE
        BEGIN
            UPDATE dbo.service_grn SET status = 'Approved', current_approver_id = NULL, approved_by = @by, approved_at = GETDATE() WHERE grn_sno = @grn;
            SET @final = 1;
        END

        IF @own = 1 COMMIT TRANSACTION;

        -- the GRN is now approved: post this PO's waiting supplier invoices to the Payment list
        IF @final = 1
        BEGIN TRY
            EXEC dbo.sp_nt_SyncServicePoInvoicesToPayables;
        END TRY
        BEGIN CATCH
            -- never undo an approval over a sync problem; the Payment list re-runs the sync every time it loads
        END CATCH

        SELECT CASE WHEN @final = 1 THEN 'FINAL' ELSE 'APPROVED_NEXT' END AS result, @grn AS grn_sno, @grn_no AS grn_no, @entered AS entered_by, @next AS next_approver;
    END TRY
    BEGIN CATCH
        IF @own = 1 AND @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        ELSE IF @sp = 1 AND XACT_STATE() = 1 ROLLBACK TRANSACTION sgrn_approve;
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER OFF;
SET ANSI_NULLS ON;
GO


-- ============================================================================
-- BranchMaster (branch_master: brn_sno PK, is_active + linked address_master
-- row via add_sno). Same bulk pattern as CompanyMaster.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_CreateBranchRecords]
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 50000, N'Invalid JSON payload provided.', 1;

    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    IF EXISTS (
        SELECT 1 FROM OPENJSON(@json) WITH (brn_name VARCHAR(100) '$.brn_name', com_sno INT '$.com_sno', div_sno INT '$.div_sno')
        WHERE brn_name IS NULL OR LTRIM(RTRIM(brn_name)) = '' OR com_sno IS NULL OR div_sno IS NULL
    )
        THROW 50001, N'brn_name, com_sno and div_sno are required for every row.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Rows TABLE (
            rn INT IDENTITY(1,1),
            brn_name VARCHAR(100), brn_prefix VARCHAR(10), com_sno INT, div_sno INT,
            add_door_no VARCHAR(50), add_street VARCHAR(100), add_city VARCHAR(50), add_state VARCHAR(50),
            add_state_code VARCHAR(10), add_pin_code VARCHAR(10),
            add_pan VARCHAR(10), is_gst_applicable VARCHAR(1), add_gst VARCHAR(15), add_tan VARCHAR(10), add_cin VARCHAR(21),
            add_sno INT NULL, brn_sno_out INT NULL
        );

        INSERT INTO @Rows (brn_name, brn_prefix, com_sno, div_sno, add_door_no, add_street, add_city, add_state, add_state_code, add_pin_code,
                            add_pan, is_gst_applicable, add_gst, add_tan, add_cin)
        SELECT brn_name, brn_prefix, com_sno, div_sno, add_door_no, add_street, add_city, add_state, add_state_code, add_pin_code,
               add_pan, is_gst_applicable, add_gst, add_tan, add_cin
        FROM OPENJSON(@json)
        WITH (
            brn_name          VARCHAR(100) '$.brn_name',
            brn_prefix        VARCHAR(10)  '$.brn_prefix',
            com_sno           INT          '$.com_sno',
            div_sno           INT          '$.div_sno',
            add_door_no       VARCHAR(50)  '$.add_door_no',
            add_street        VARCHAR(100) '$.add_street',
            add_city          VARCHAR(50)  '$.add_city',
            add_state         VARCHAR(50)  '$.add_state',
            add_state_code    VARCHAR(10)  '$.add_state_code',
            add_pin_code      VARCHAR(10)  '$.add_pin_code',
            add_pan           VARCHAR(10)  '$.add_pan',
            is_gst_applicable VARCHAR(1)   '$.is_gst_applicable',
            add_gst           VARCHAR(15)  '$.add_gst',
            add_tan           VARCHAR(10)  '$.add_tan',
            add_cin           VARCHAR(21)  '$.add_cin'
        );

        DECLARE @rn INT, @maxRn INT = (SELECT MAX(rn) FROM @Rows);
        SET @rn = 1;
        WHILE @rn <= @maxRn
        BEGIN
            DECLARE @addSno INT, @brnSno INT;

            INSERT INTO dbo.address_master (
                add_door_no, add_street, add_city, add_state, add_state_code, add_pin_code,
                add_pan, is_gst_applicable, add_gst, add_tan, add_cin
            )
            SELECT add_door_no, add_street, add_city, add_state, add_state_code, add_pin_code,
                   add_pan, is_gst_applicable, add_gst, add_tan, add_cin
            FROM @Rows WHERE rn = @rn;
            SET @addSno = SCOPE_IDENTITY();

            INSERT INTO dbo.branch_master (brn_name, brn_prefix, com_sno, div_sno, add_sno, is_active, created_date)
            SELECT brn_name, brn_prefix, com_sno, div_sno, @addSno, 'Y', GETDATE()
            FROM @Rows WHERE rn = @rn;
            SET @brnSno = SCOPE_IDENTITY();

            UPDATE @Rows SET add_sno = @addSno, brn_sno_out = @brnSno WHERE rn = @rn;
            SET @rn += 1;
        END

        COMMIT TRANSACTION;

        SELECT t.* FROM dbo.branch_master t JOIN @Rows r ON r.brn_sno_out = t.brn_sno ORDER BY r.rn;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END

GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 5. the GRN list ─────────────────────────────────────────────────────────
-- @jsonInput: { hierarchy:[...], ecno }   Shows every GRN in the user's org scope, plus any waiting on this ecno.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServiceGrns
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @h NVARCHAR(MAX) = CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_QUERY(@jsonInput, '$.hierarchy') END,
            @ecno VARCHAR(30) = CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_VALUE(@jsonInput, '$.ecno') END;

    SELECT g.grn_sno, g.grn_no, g.po_basic_sno, po.po_df_no AS po_no, g.com_sno, g.div_sno, g.brn_sno, g.dept_sno, d.dept_name,
           g.agreement_sno, sa.agreement_no, sm.service_name, st.service_type_code,
           g.vendor_sno, k.company_name AS vendor_name, ISNULL(it.net_cost, 0) AS net_cost,
           g.received_date, g.remarks, g.status, g.current_approver_id, g.entered_by, g.approved_by, g.approved_at, g.created_at,
           CAST(CASE WHEN g.status = 'Pending Approval' AND g.current_approver_id = @ecno THEN 1 ELSE 0 END AS BIT) AS can_act,
           lastc.comment AS last_comment, lastc.status_by AS last_comment_by,
           (SELECT COUNT(*) FROM dbo.service_po_invoice i WHERE i.is_active = 'Y' AND (i.po_basic_sno = g.po_basic_sno OR (i.po_basic_sno IS NULL AND i.cycle_sno = g.cycle_sno))) AS invoice_count,
           (SELECT COUNT(*) FROM dbo.service_po_invoice i WHERE i.is_active = 'Y' AND i.payable_invoice_sno IS NOT NULL AND (i.po_basic_sno = g.po_basic_sno OR (i.po_basic_sno IS NULL AND i.cycle_sno = g.cycle_sno))) AS payable_count
    FROM dbo.service_grn g
    JOIN dbo.po_request_info po ON po.po_basic_sno = g.po_basic_sno
    JOIN dbo.service_agreement sa ON sa.agreement_sno = g.agreement_sno
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.dept_master d ON d.dept_sno = g.dept_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = g.vendor_sno
    OUTER APPLY (SELECT SUM(ISNULL(pid.net_cost, 0)) AS net_cost FROM dbo.po_item_details pid WHERE pid.po_basic_sno = g.po_basic_sno AND pid.is_active IN ('1', 'Y')) it
    OUTER APPLY (SELECT TOP 1 hh.comment, hh.status_by FROM dbo.service_grn_history hh WHERE hh.grn_sno = g.grn_sno AND hh.action_type IN ('APPROVED', 'REJECTED') AND hh.comment IS NOT NULL ORDER BY hh.history_sno DESC) lastc
    WHERE (@h IS NULL OR (g.current_approver_id = @ecno AND g.status = 'Pending Approval')
           OR EXISTS (SELECT 1 FROM OPENJSON(@h) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') x
                      WHERE x.com_sno = g.com_sno
                        AND (x.div_sno IS NULL OR x.div_sno = g.div_sno)
                        AND (x.brn_sno IS NULL OR x.brn_sno = g.brn_sno)))
    ORDER BY CASE WHEN g.status = 'Pending Approval' THEN 0 ELSE 1 END, g.grn_sno DESC;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- 129_kyc_insert_workflow_no_hardcode.sql
-- sp_InsertKYCData no longer hard-codes the workflow type id (Dev fell back to 5, Non_Trade was pinned
-- to 16). KYC is organisation-independent, so the workflow is looked up from the configured KYC workflow
-- (fn_scopeless_workflow_types) and the insert fails loudly if none is configured.
-- Apply to Non_Trade deliberately: resolves to the lowest-id active KYC type (16 today).
-- ============================================================
-- sp_InsertKYCData: KYC routed through the mapping
CREATE OR ALTER PROCEDURE [dbo].[sp_InsertKYCData]
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE
            @kyc_basic_info_sno INT,
            @company_name       NVARCHAR(255),
            @contact_name       NVARCHAR(100),
            @email              NVARCHAR(100),
            @mobile_number      VARCHAR(15),
            @business_type      NVARCHAR(50),
            @is_gst_avail       CHAR(1),
            @gst_no             VARCHAR(20),
            @is_msme_avail      CHAR(1),
            @msme_no            VARCHAR(20),
            @pan_no             VARCHAR(20),
            @created_by         VARCHAR(50),
            @addresses          NVARCHAR(MAX),
            @bankDetails        NVARCHAR(MAX),
            @contacts           NVARCHAR(MAX),
            @document           NVARCHAR(MAX),
            @approver_ecno      VARCHAR(20),
            @supplier_cat_code  VARCHAR(20),
            @legal_name         VARCHAR(100),
            @trade_name         VARCHAR(100),
            @txp_type           VARCHAR(10),
            @gst_status         VARCHAR(1),
            @gst_blk_status     VARCHAR(10),
            @date_of_reg        date,
            @workflow_types_id  INT,
            @pay_via_portal     CHAR(1),
            @portal_name        NVARCHAR(150),
            @portal_url         NVARCHAR(500),
            @pay_instructions   NVARCHAR(1000);
        -- Extract scalar values from JSON
        SELECT
            @company_name  = JSON_VALUE(@jsonInput, '$.company_name'),
            @contact_name  = JSON_VALUE(@jsonInput, '$.contact_name'),
            @email         = JSON_VALUE(@jsonInput, '$.email'),
            @mobile_number = JSON_VALUE(@jsonInput, '$.mobile_number'),
            @business_type = JSON_VALUE(@jsonInput, '$.business_type'),
            @is_gst_avail  = CASE WHEN JSON_VALUE(@jsonInput, '$.is_gst_avail')  = 'true' THEN 'Y' ELSE 'N' END,
            @gst_no        = JSON_VALUE(@jsonInput, '$.gst_no'),
            @is_msme_avail = CASE WHEN JSON_VALUE(@jsonInput, '$.is_msme_avail') = 'true' THEN 'Y' ELSE 'N' END,
            @msme_no       = JSON_VALUE(@jsonInput, '$.msme_no'),
            @pan_no        = JSON_VALUE(@jsonInput, '$.pan_no'),
            @created_by    = ISNULL(JSON_VALUE(@jsonInput, '$.created_by'), ''),
            @supplier_cat_code=JSON_VALUE(@jsonInput, '$.supplier_cat_code'),
            @legal_name=JSON_VALUE(@jsonInput, '$.legal_name'),
            @trade_name= JSON_VALUE(@jsonInput, '$.trade_name'),
            @txp_type=  JSON_VALUE(@jsonInput, '$.txp_type'),
            @gst_status  =  JSON_VALUE(@jsonInput, '$.gst_status'),
            @gst_blk_status=  JSON_VALUE(@jsonInput, '$.gst_blk_status'),
            @date_of_reg  =JSON_VALUE(@jsonInput, '$.date_of_reg');



        -- Supplier pays via its own website/portal instead of a bank account.
        SET @pay_via_portal = CASE WHEN JSON_VALUE(@jsonInput, '$.pay_via_portal') IN ('true','1','Y') THEN 'Y' ELSE 'N' END;
        SET @portal_name      = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.payment_portal_name'))), '');
        SET @portal_url       = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.payment_portal_url'))), '');
        SET @pay_instructions = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.payment_instructions'))), '');
        IF @pay_via_portal = 'Y' AND (@portal_name IS NULL OR @portal_url IS NULL)
            THROW 50021, 'Portal payment needs the portal name and portal URL.', 1;

        -- KYC is not tied to company/division/branch/department: one KYC workflow serves every organisation,
        -- so take the lowest-id active workflow type routed to KYC. No hard-coded id.
        SET @workflow_types_id = dbo.fn_scopeless_workflow_types(dbo.fn_resolve_approval_entity('KYC', 'SUPPLIER'));
        IF @workflow_types_id IS NULL
            THROW 50008, 'No active KYC approval workflow is configured.', 1;
      SELECT @approver_ecno = JSON_VALUE(s2.value, '$.approver_ecno')
        FROM vw_workflow_stages AS ws
        CROSS APPLY OPENJSON(ws.stages_json) AS s
        CROSS APPLY OPENJSON(JSON_VALUE(s.value, '$.stage_order_json')) AS s2
        WHERE ws.workflow_types_id = @workflow_types_id
          AND s.[key]  = '0'
          AND s2.[key] = '0';

        --IF @approver_ecno IS NULL
        --    THROW 50007, 'No approver found for the first stage of the workflow.', 1;


        SET @addresses   = JSON_QUERY(@jsonInput, '$.addresses');
        SET @bankDetails = JSON_QUERY(@jsonInput, '$.bankDetails');
        SET @contacts    = JSON_QUERY(@jsonInput, '$.contacts');
        SET @document    = JSON_VALUE(@jsonInput, '$.document');

        -- 1. Insert into kyc_basic_info
        INSERT INTO kyc_basic_info (
            company_name, contact_person, email, mobile_number,
            business_type, is_gst_avail, gst_no, is_msme_avail,
            msme_no, pan_no, created_by, created_date, is_active, status ,workflow_types_id ,approver_ecno ,supplier_cat_code,
            legal_name,trade_name,txp_type, gst_status,gst_blk_status ,date_of_reg,
            pay_via_portal, payment_portal_name, payment_portal_url, payment_instructions
        )
        VALUES (
            @company_name, @contact_name, @email, @mobile_number,
            @business_type, @is_gst_avail, @gst_no, @is_msme_avail,
            @msme_no, @pan_no, @created_by, GETDATE(), 'Y', 'P' ,@workflow_types_id ,@approver_ecno ,@supplier_cat_code
            ,@legal_name,@trade_name,@txp_type,@gst_status,@gst_blk_status,@date_of_reg,
            @pay_via_portal, @portal_name, @portal_url, @pay_instructions
        );

        SET @kyc_basic_info_sno = SCOPE_IDENTITY();

        -- 2. Insert into kyc_address_info
        IF ISJSON(@addresses) = 1
        BEGIN
            INSERT INTO kyc_address_info (
                kyc_basic_info_sno, address_type, door_no, street, area, city,
                taluk, state, state_code, pincode, location_link, is_primary,
                created_date, is_active, status
            )
            SELECT
                @kyc_basic_info_sno,
                CASE WHEN JSON_VALUE(value, '$.isPrimary') = 'true' THEN 'PRIMARY' ELSE 'SECONDARY' END,
                JSON_VALUE(value, '$.door_no'),
                JSON_VALUE(value, '$.street'),
                JSON_VALUE(value, '$.area'),
                JSON_VALUE(value, '$.city'),
                JSON_VALUE(value, '$.taluk'),
                JSON_VALUE(value, '$.state'),
                TRY_CONVERT(INT, JSON_VALUE(value, '$.state_code')),
                JSON_VALUE(value, '$.pincode'),
                NULLIF(JSON_VALUE(value, '$.location_link'), ''),
                CASE WHEN JSON_VALUE(value, '$.isPrimary') = 'true' THEN 'Y' ELSE 'N' END,
                GETDATE(), 'Y', 'P'
            FROM OPENJSON(@addresses);
        END

        -- 3. Insert into kyc_bank_info (none when the supplier pays via its portal)
        IF @pay_via_portal = 'N' AND ISJSON(@bankDetails) = 1
        BEGIN
            INSERT INTO kyc_bank_info (
                kyc_basic_info_sno, ac_holder_name, ac_number, ac_type, ifsc,
                bank_name, bank_branch_name, bank_address, is_primary,
                created_date, is_active, status
            )
            SELECT
                @kyc_basic_info_sno,
                JSON_VALUE(value, '$.ac_holder_name'),
                JSON_VALUE(value, '$.ac_number'),
                JSON_VALUE(value, '$.ac_type'),
                JSON_VALUE(value, '$.ifsc'),
                JSON_VALUE(value, '$.bank_name'),
                JSON_VALUE(value, '$.bank_branch_name'),
                JSON_VALUE(value, '$.bank_address'),
                CASE WHEN JSON_VALUE(value, '$.isPrimary') = 'true' THEN 'Y' ELSE 'N' END,
                GETDATE(), 'Y', 'P'
            FROM OPENJSON(@bankDetails);
        END

        -- 4. Insert into kyc_contact_info
        IF ISJSON(@contacts) = 1
        BEGIN
            INSERT INTO kyc_contact_info (
                kyc_basic_info_sno, contact_type, contact_name, contact_position,
                contact_mobile, contact_email, created_date, is_active, status
            )
            SELECT
                @kyc_basic_info_sno,
                CASE WHEN JSON_VALUE(value, '$.isPrimary') = 'true' THEN 'PRIMARY' ELSE 'SECONDARY' END,
                JSON_VALUE(value, '$.ownername'),
                JSON_VALUE(value, '$.ownerposition'),
                JSON_VALUE(value, '$.ownermobile'),
                JSON_VALUE(value, '$.owneremail'),
                GETDATE(), 'Y', 'P'
            FROM OPENJSON(@contacts);
        END

        -- 5. Insert into kyc_document_info
        IF ISJSON(@document) = 1
        BEGIN
            INSERT INTO kyc_document_info (
                kyc_basic_info_sno, document_type, document_name,
                document_path, file_size, uploaded_date, is_active, status
            )
            SELECT
                @kyc_basic_info_sno,
                JSON_VALUE(value, '$.documentType'),
                JSON_VALUE(value, '$.filename'),
                JSON_VALUE(value, '$.url'),
                JSON_VALUE(value, '$.size'),
                GETDATE(), 'Y', 'P'
            FROM OPENJSON(@document);
        END

        COMMIT TRANSACTION;
                  SELECT
            @kyc_basic_info_sno AS kyc_basic_info_sno,
            'KYC Data Saved Successfully' AS message,
            'Success' AS Status;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        DECLARE @ErrorMessage  NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @ErrorSeverity INT            = ERROR_SEVERITY();
        DECLARE @ErrorState    INT            = ERROR_STATE();

        SELECT @ErrorMessage AS errorMessage, 'Error' AS Status;
        RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 7. every version keeps the due block too ────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_SnapshotServiceAgreementVersion
    @agreement_sno INT,
    @action_type VARCHAR(20),
    @submitted_by VARCHAR(30),
    @submitted_at DATETIME = NULL,
    @outcome VARCHAR(10) = 'PENDING',
    @note NVARCHAR(300) = NULL,
    @out_version_no INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @terms NVARCHAR(MAX) = (
        SELECT sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,
               sa.service_sno, sm.service_name, st.service_type_code, st.service_type_name,
               sa.qty, sa.rate_amount, sa.rate_uom_sno, um.uom_name AS rate_uom_name,
               sa.recurrence_cadence_sno, rc.cadence_name, sa.po_generation_day, sa.notify_days_before,
               sa.period_start_date, sa.period_end_date, sa.agreement_doc_url,
               sa.remarks, sa.terms_conditions, sa.ceiling_amount,
               (
                   SELECT v.vendor_sno, kv.company_name AS vendor_name, v.share_amount, v.share_pct
                   FROM dbo.service_agreement_vendor v
                   LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
                   WHERE v.agreement_sno = sa.agreement_sno
                   ORDER BY v.sort_order, v.agreement_vendor_sno
                   FOR JSON PATH
               ) AS suppliers,
               JSON_QUERY((SELECT s.facility_type, s.facility_ref_no, s.sanctioned_amount, s.drawing_power,
                          s.rate_type, s.benchmark_rate_pct, s.spread_pct, s.interest_rate_pct,
                          s.benchmark_name, s.disbursed_amount, s.disbursement_date, s.interest_payment_day, s.day_count_basis
                   FROM dbo.service_agreement_statutory s
                   WHERE s.agreement_sno = sa.agreement_sno
                   FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS statutory,
               -- sql/157
               JSON_QUERY((SELECT d.kind, d.amount_type, d.payee_sno, y.payee_name, d.reference_no
                   FROM dbo.service_agreement_statutory_due d
                   LEFT JOIN dbo.statutory_payee y ON y.payee_sno = d.payee_sno
                   WHERE d.agreement_sno = sa.agreement_sno AND d.is_active = 'Y'
                   FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS statutory_due
        FROM dbo.service_agreement sa
        JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
        JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
        LEFT JOIN dbo.uom_master um ON um.uom_sno = sa.rate_uom_sno
        LEFT JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = sa.recurrence_cadence_sno
        WHERE sa.agreement_sno = @agreement_sno
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );

    IF @terms IS NULL
        THROW 58180, 'Cannot snapshot: agreement not found.', 1;

    DECLARE @version_no INT =
        ISNULL((SELECT MAX(version_no) FROM dbo.service_agreement_version WITH (UPDLOCK, HOLDLOCK) WHERE agreement_sno = @agreement_sno), 0) + 1;

    UPDATE dbo.service_agreement_version
    SET superseded_at = GETDATE()
    WHERE agreement_sno = @agreement_sno AND superseded_at IS NULL;

    INSERT INTO dbo.service_agreement_version (
        agreement_sno, version_no, action_type, outcome, period_start_date, period_end_date,
        terms_json, note, submitted_by, submitted_at
    )
    SELECT @agreement_sno, @version_no, @action_type, @outcome, sa.period_start_date, sa.period_end_date,
           @terms, @note, @submitted_by, ISNULL(@submitted_at, GETDATE())
    FROM dbo.service_agreement sa
    WHERE sa.agreement_sno = @agreement_sno;

    SET @out_version_no = @version_no;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServiceAgreements
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @com_sno INT = NULL, @div_sno INT = NULL, @brn_sno INT = NULL, @dept_sno INT = NULL, @status CHAR(1) = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @com_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        SET @div_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        SET @brn_sno  = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        SET @dept_sno = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        SET @status   = JSON_VALUE(@jsonInput, '$.status');
    END

    SELECT sa.agreement_sno, sa.agreement_no, sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,
           sa.service_sno, sm.service_name, st.service_type_code, st.service_type_name,
           sa.vendor_sno, k.company_name AS vendor_name,
           (
               SELECT v.vendor_sno, kv.company_name AS vendor_name, v.share_amount, v.share_pct
               FROM dbo.service_agreement_vendor v
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
               WHERE v.agreement_sno = sa.agreement_sno
               ORDER BY v.sort_order, v.agreement_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           (SELECT COUNT(*) FROM dbo.service_agreement_vendor v WHERE v.agreement_sno = sa.agreement_sno) AS supplier_count,
           sa.qty, sa.rate_amount, sa.rate_uom_sno, um.uom_name AS rate_uom_name,
           sa.recurrence_cadence_sno, rc.cadence_name, rc.interval_unit, rc.interval_value,
           sa.po_generation_day, sa.notify_days_before,
           sa.period_start_date, sa.period_end_date, sa.agreement_doc_url, sa.remarks, sa.terms_conditions,
           sa.ceiling_amount,
           stt.facility_type, stt.facility_ref_no, stt.sanctioned_amount, stt.drawing_power,
           stt.rate_type, stt.benchmark_rate_pct, stt.spread_pct, stt.interest_rate_pct,
           stt.benchmark_name, stt.disbursed_amount, stt.disbursement_date, stt.interest_payment_day, stt.day_count_basis,
           (SELECT MAX(ver.version_no) FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno) AS version_no,
           (SELECT COUNT(*) FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno AND ver.action_type = 'RENEWED') AS renewal_count,
           sa.current_approver_id, sa.status, sa.created_by, sa.created_at
    FROM dbo.service_agreement sa
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.uom_master um ON um.uom_sno = sa.rate_uom_sno
    LEFT JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = sa.recurrence_cadence_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    WHERE sa.is_active = 'Y'
      AND (@com_sno IS NULL OR sa.com_sno = @com_sno)
      AND (@div_sno IS NULL OR sa.div_sno = @div_sno)
      AND (@brn_sno IS NULL OR sa.brn_sno = @brn_sno)
      AND (@dept_sno IS NULL OR sa.dept_sno = @dept_sno)
      AND (@status IS NULL OR sa.status = @status)
    ORDER BY sa.agreement_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServiceAgreementsForApproval
    @Ecno VARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT sa.agreement_sno, sa.agreement_no, sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno,
           sa.service_sno, sm.service_name, st.service_type_code, st.service_type_name,
           sa.vendor_sno, k.company_name AS vendor_name,
           (
               SELECT v.vendor_sno, kv.company_name AS vendor_name, v.share_amount, v.share_pct
               FROM dbo.service_agreement_vendor v
               LEFT JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
               WHERE v.agreement_sno = sa.agreement_sno
               ORDER BY v.sort_order, v.agreement_vendor_sno
               FOR JSON PATH
           ) AS vendors_json,
           sa.qty, sa.rate_amount, sa.rate_uom_sno, um.uom_name AS rate_uom_name,
           sa.recurrence_cadence_sno, rc.cadence_name,
           sa.po_generation_day, sa.notify_days_before,
           sa.period_start_date, sa.period_end_date, sa.agreement_doc_url, sa.remarks, sa.terms_conditions,
           sa.ceiling_amount,
           stt.facility_type, stt.facility_ref_no, stt.sanctioned_amount, stt.drawing_power,
           stt.rate_type, stt.benchmark_rate_pct, stt.spread_pct, stt.interest_rate_pct,
           stt.benchmark_name, stt.disbursed_amount, stt.disbursement_date, stt.interest_payment_day, stt.day_count_basis,
           cv.cur_version AS version_no,
           (SELECT ver.action_type FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno AND ver.version_no = cv.cur_version) AS submit_action,
           (SELECT ver.terms_json FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno AND ver.version_no = cv.cur_version - 1) AS prev_terms_json,
           sa.current_approver_id, sa.status, sa.created_by, sa.created_at,
           (
               SELECT TOP 8 h.action_type, h.status_by, h.comment, h.created_at
               FROM dbo.service_agreement_history h
               WHERE h.agreement_sno = sa.agreement_sno
               ORDER BY h.history_sno DESC
               FOR JSON PATH
           ) AS history_json,
           (
               SELECT ws.stage_order_json
               FROM dbo.workflow_stage ws
               WHERE ws.workflow_types_id = sa.workflow_types_id AND ws.is_active = 'Y'
           ) AS stage_order_json
    FROM dbo.service_agreement sa
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    LEFT JOIN dbo.uom_master um ON um.uom_sno = sa.rate_uom_sno
    LEFT JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = sa.recurrence_cadence_sno
    LEFT JOIN dbo.service_agreement_statutory stt ON stt.agreement_sno = sa.agreement_sno
    OUTER APPLY (SELECT MAX(ver.version_no) AS cur_version FROM dbo.service_agreement_version ver WHERE ver.agreement_sno = sa.agreement_sno) cv
    WHERE sa.is_active = 'Y' AND sa.status = 'P' AND sa.current_approver_id = @Ecno
    ORDER BY sa.agreement_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_GetBranchesRecords]
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @HierarchyJson NVARCHAR(MAX) = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
        SET @HierarchyJson = JSON_QUERY(@jsonInput, '$.hierarchy');

    BEGIN TRY
        SELECT v.*
        FROM ActiveBranches v
        WHERE (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                WHERE h.com_sno = v.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = v.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = v.brn_sno)
            )
        );
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 5. what can be adjusted against a payment ───────────────────────────────
-- Same recordsets as before; the advances are now only those that may be used on the bills being paid: the ones paid against
-- their PO (scope OWN) and, once a PO is cancelled / closed, its leftover advance on the supplier's other bills (scope SUPPLIER).
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPaymentAdjustments
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @v INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @bills NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.invoice_snos');
    SELECT advance_sno, advance_no, po_basic_sno, po_no, paid_date, amount, balance, scope
    FROM dbo.fn_nt_PaymentAdvancesForBills(@v, @bills) ORDER BY CASE scope WHEN 'OWN' THEN 0 ELSE 1 END, paid_date, advance_sno;

    SELECT note_sno, note_no, po_basic_sno, grn_basic_sno, note_date, amount, remarks, scope, source_invoices
    FROM dbo.fn_nt_PaymentNotesForBills(@v, @bills) WHERE note_type = 'DEBIT' ORDER BY note_sno;

    SELECT note_sno, note_no, po_basic_sno, grn_basic_sno, note_date, amount, remarks, scope, source_invoices
    FROM dbo.fn_nt_PaymentNotesForBills(@v, @bills) WHERE note_type = 'CREDIT' ORDER BY note_sno;

    SELECT section_code, description, rate_individual, rate_other, rate_no_pan, single_threshold, annual_threshold, excess_only, is_active
    FROM dbo.tds_section_master ORDER BY section_code;

    -- advances approved for this supplier but not paid yet (waiting in Payment Run) - shown so the bill is not paid in full by mistake
    SELECT p.payment_sno, p.payment_no, p.po_basic_sno, po.po_df_no AS po_no, ISNULL(p.net_paid, p.amount) AS amount, p.status
    FROM dbo.payment_info p LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = p.po_basic_sno
    WHERE p.vendor_sno = @v AND p.payment_type = 'ADVANCE' AND p.is_active = 'Y' AND p.status = 'Approved' AND p.batch_sno IS NULL
    ORDER BY p.payment_sno;
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- 85_tds_typed_rate_no_thresholds.sql   (Non_Trade, re-runnable)
--
-- Payment page (request 2026-11-04): "can entered TDS be calculated, no other validations". A TDS rate typed on the Payment screen is now
-- applied as it is: TDS = (the part of this payment that covers the invoice's taxable value) x typed rate / 100, rounded to the rupee.
-- Before, the typed rate still went through the section's threshold rules (single / annual limit, excess-only), so a typed 3% could still
-- produce TDS 0 (e.g. 194A below its 10,000 limit, 194Q below 50 lakh) - that looked like "not calculated".
--
-- Unchanged: the base is still taxable-first (GST is never taxed), a section without a typed rate keeps its threshold logic, and
-- tds_deduction.base_deducted records the full base for a typed rate so later threshold catch-ups count it.
-- Only sp_nt_ReleasePaymentNet changes (the line that applies a typed rate). Rollback: sql/backups/tds_typed_rate_no_thresholds_2026-11-04_ROLLBACK.sql
-- ============================================================
-- ── save / pay less now: also lets the Payment Run check cut an approved payment (defer_gst) ──
-- ── TDS rate can be typed on the payment (tds_overrides[].rate), remembered on the invoice ──
-- ── 6. Save a payment - or let the approver pay less now ────────────────────
-- @jsonInput: { vendor_sno, payment_date, mode, bank_account?, reference_no?, remarks?, created_by, preview?, apply_tds?,
--   allocations: [{ invoice_alloc_sno, amount }], advances: [{ advance_sno, amount }], notes: [{ type: 'DEBIT'|'CREDIT', note_sno }] }
--
-- A bill may be paid in part: amount can be anything from 0.01 up to what can be paid on it now (fn_nt_BillPayable.payable_now - less
-- than the outstanding while the GST waits for GSTR-2B).  The rest stays on the bill for another payment.
--
-- Revise (the approver pays less now):  { revise_payment_sno, revised_by, reason, allocations: [{ invoice_sno, amount }] }
--   each listed invoice is cut down to `amount` (0 = leave that invoice out of this payment; never more than saved); invoices not
--   listed stay as they are.  TDS is worked out again on the new amounts, advances are trimmed to what is still payable (the
--   rest goes back to the advance), notes stay.  The payment keeps its number, status and place in the approval chain.
--
-- TDS base is taxable-first: payments on a bill cover its taxable value first and its GST after, so TDS is taken on the taxable
-- value only and never twice on the same rupee.
CREATE OR ALTER PROCEDURE dbo.sp_nt_ReleasePaymentNet
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @rev INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.revise_payment_sno') AS INT),
            @revBy VARCHAR(30) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.revised_by'))), ''),
            @revReason NVARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.reason'))), ''),
            @v INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @pdate DATE = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_date') AS DATE), CAST(GETDATE() AS DATE)),
            @mode VARCHAR(10) = JSON_VALUE(@jsonInput, '$.mode'), @bank VARCHAR(100) = JSON_VALUE(@jsonInput, '$.bank_account'),
            @ref VARCHAR(100) = JSON_VALUE(@jsonInput, '$.reference_no'), @rem VARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks'),
            @by VARCHAR(20) = JSON_VALUE(@jsonInput, '$.created_by'),
            @preview BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.preview') IN ('1', 'true') THEN 1 ELSE 0 END,
            @applyTds BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.apply_tds') IN ('0', 'false') THEN 0 ELSE 1 END,
            @allocJson NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.allocations'),
            @advJson NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.advances'),
            @noteJson NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.notes'),
            @tdsJson NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.tds_overrides'),
            @gstDefer BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.defer_gst') IN ('1', 'true') THEN 1 ELSE 0 END;
    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END, @in_tran BIT = 0;

    IF @rev IS NULL AND (@v IS NULL OR @mode IS NULL OR @by IS NULL OR @allocJson IS NULL) THROW 55011, 'vendor_sno, mode, created_by and allocations are required.', 1;
    IF @rev IS NOT NULL AND (@revBy IS NULL OR @allocJson IS NULL) THROW 55011, 'revised_by and allocations are required to change a payment.', 1;
    IF @rev IS NOT NULL SET @preview = 0;

    DECLARE @alloc TABLE (invoice_alloc_sno INT, amount DECIMAL(18,2));
    DECLARE @adv TABLE (advance_sno INT, amount DECIMAL(18,2));
    DECLARE @notes TABLE (note_type VARCHAR(6), note_sno INT, amount DECIMAL(18,2), note_no VARCHAR(60));
    DECLARE @old TABLE (invoice_alloc_sno INT, invoice_sno INT, amount DECIMAL(18,2));
    DECLARE @want TABLE (invoice_sno INT, amount DECIMAL(18,2));
    DECLARE @inv TABLE (invoice_sno INT PRIMARY KEY, gross DECIMAL(18,2), base DECIMAL(18,2), section VARCHAR(10),
                        taxable DECIMAL(18,2) NULL, rate DECIMAL(6,3) NULL, tds DECIMAL(18,2) NOT NULL DEFAULT 0, fy INT NULL, rate_override DECIMAL(6,3) NULL,
                        -- (sql/84) the section's own rate, what the invoice had before this payment, and who entered the rate now on it
                        section_rate DECIMAL(6,3) NULL, stored_section VARCHAR(10) NULL, stored_rate DECIMAL(6,3) NULL,
                        rate_by VARCHAR(20) NULL, rate_at DATETIME NULL, rate_changed BIT NOT NULL DEFAULT 0);
    DECLARE @psno INT, @pno VARCHAR(30), @oldNet DECIMAL(18,2), @oldGross DECIMAL(18,2);

    BEGIN TRY
        IF @preview = 0
        BEGIN
            IF @own_tran = 1 BEGIN TRANSACTION; ELSE SAVE TRANSACTION pay_release_net;
            SET @in_tran = 1;
        END

        IF @rev IS NOT NULL
        BEGIN
            SELECT @v = vendor_sno FROM dbo.payment_info WHERE payment_sno = @rev AND is_active = 'Y';
            IF @v IS NULL THROW 55030, N'Payment not found.', 1;
        END

        -- one save per supplier at a time: the checks below cannot race another payment for the same bill / note / advance
        IF @in_tran = 1
        BEGIN
            DECLARE @lockName NVARCHAR(100) = N'pay_release_vendor_' + CAST(@v AS NVARCHAR(12)), @lk INT;
            EXEC @lk = sp_getapplock @Resource = @lockName, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
            IF @lk < 0 THROW 55023, 'Another payment for this supplier is being saved right now - please try again in a moment.', 1;
        END

        IF @rev IS NOT NULL
        BEGIN
            DECLARE @pst VARCHAR(20), @ptype VARCHAR(10);
            SELECT @pst = status, @ptype = payment_type, @mode = mode, @bank = bank_account, @ref = reference_no, @rem = remarks, @pdate = payment_date,
                   @pno = payment_no, @psno = payment_sno, @oldNet = ISNULL(net_paid, amount), @oldGross = ISNULL(gross_amount, amount)
            FROM dbo.payment_info WITH (UPDLOCK) WHERE payment_sno = @rev AND is_active = 'Y';
            IF @pst <> 'Pending Approval' AND NOT (@gstDefer = 1 AND @pst = 'Approved' AND EXISTS (SELECT 1 FROM dbo.payment_info WHERE payment_sno = @rev AND batch_sno IS NULL))
                THROW 55031, N'Only a payment that is awaiting approval can be changed.', 1;
            IF ISNULL(@ptype, 'BILL') <> 'BILL' THROW 55031, N'An advance payment has no invoices to reduce.', 1;
            IF @revReason IS NULL THROW 55033, N'Give the reason for paying less now.', 1;

            INSERT INTO @old SELECT pad.invoice_alloc_sno, iad.invoice_sno, pad.amount
            FROM dbo.payment_allocation_details pad JOIN dbo.invoice_allocation_details iad ON iad.invoice_alloc_sno = pad.invoice_alloc_sno
            WHERE pad.payment_sno = @rev;
            IF NOT EXISTS (SELECT 1 FROM @old) THROW 55031, N'This payment has no invoices.', 1;

            INSERT INTO @want
            SELECT TRY_CAST(JSON_VALUE(value, '$.invoice_sno') AS INT), SUM(TRY_CAST(JSON_VALUE(value, '$.amount') AS DECIMAL(18,2)))
            FROM OPENJSON(@allocJson) GROUP BY TRY_CAST(JSON_VALUE(value, '$.invoice_sno') AS INT);
            IF EXISTS (SELECT 1 FROM @want w WHERE w.invoice_sno IS NULL OR w.amount IS NULL OR w.amount < 0
                       OR NOT EXISTS (SELECT 1 FROM @old o WHERE o.invoice_sno = w.invoice_sno))
                THROW 55032, N'Each line needs an invoice of this payment and an amount of zero or more.', 1;
            IF EXISTS (SELECT 1 FROM @want w JOIN (SELECT invoice_sno, SUM(amount) AS total FROM @old GROUP BY invoice_sno) t ON t.invoice_sno = w.invoice_sno
                       WHERE w.amount > t.total + 0.005)
                THROW 55032, N'An amount cannot be raised above what the payment was saved for - only reduced.', 1;

            -- cut each listed invoice down, spread over its bills pro rata; the rounding difference goes on the biggest bill
            INSERT INTO @alloc (invoice_alloc_sno, amount)
            SELECT o.invoice_alloc_sno, CASE WHEN w.invoice_sno IS NULL THEN o.amount ELSE ROUND(o.amount * w.amount / t.total, 2) END
            FROM @old o
            JOIN (SELECT invoice_sno, SUM(amount) AS total FROM @old GROUP BY invoice_sno) t ON t.invoice_sno = o.invoice_sno
            LEFT JOIN @want w ON w.invoice_sno = o.invoice_sno;
            ;WITH d AS (
                SELECT a.invoice_alloc_sno, w.amount - SUM(a.amount) OVER (PARTITION BY o.invoice_sno) AS diff,
                       ROW_NUMBER() OVER (PARTITION BY o.invoice_sno ORDER BY a.amount DESC, a.invoice_alloc_sno) AS rn
                FROM @alloc a JOIN @old o ON o.invoice_alloc_sno = a.invoice_alloc_sno JOIN @want w ON w.invoice_sno = o.invoice_sno
            )
            UPDATE a SET amount = a.amount + d.diff FROM @alloc a JOIN d ON d.invoice_alloc_sno = a.invoice_alloc_sno WHERE d.rn = 1;
            DELETE FROM @alloc WHERE amount <= 0;
            IF NOT EXISTS (SELECT 1 FROM @alloc) THROW 55032, N'Not every invoice can be taken out - reject or cancel the payment instead.', 1;
            IF NOT EXISTS (SELECT 1 FROM @old o LEFT JOIN @alloc a ON a.invoice_alloc_sno = o.invoice_alloc_sno WHERE ISNULL(a.amount, 0) < o.amount - 0.005)
                THROW 55032, N'Nothing was reduced.', 1;

            -- what the payment carries over: advances, notes, whether TDS was on
            INSERT INTO @adv SELECT ref_sno, amount FROM dbo.payment_adjustment WHERE payment_sno = @rev AND adj_type = 'ADVANCE';
            INSERT INTO @notes (note_type, note_sno, amount)
            SELECT CASE adj_type WHEN 'DEBIT_NOTE' THEN 'DEBIT' ELSE 'CREDIT' END, ref_sno, amount
            FROM dbo.payment_adjustment WHERE payment_sno = @rev AND adj_type IN ('DEBIT_NOTE', 'CREDIT_NOTE');
            SET @applyTds = CASE WHEN EXISTS (SELECT 1 FROM dbo.tds_deduction WHERE payment_sno = @rev) THEN 1 ELSE 0 END;
            SET @tdsJson = NULL;   -- the sections chosen when it was saved stay on the invoices

            -- give back what the payment held, so every check below sees the bills / advances as they are without it
            UPDATE s SET adjusted_amount = s.adjusted_amount - a.amount FROM dbo.nt_supplier_advance_payment s JOIN @adv a ON a.advance_sno = s.advance_sno;
            DELETE FROM dbo.payment_adjustment WHERE payment_sno = @rev;
            DELETE FROM dbo.tds_deduction WHERE payment_sno = @rev;
            DELETE FROM dbo.payment_allocation_details WHERE payment_sno = @rev;
            SET @by = LEFT(@revBy, 20);
        END
        ELSE
        BEGIN
            INSERT INTO @alloc SELECT TRY_CAST(JSON_VALUE(value, '$.invoice_alloc_sno') AS INT), TRY_CAST(JSON_VALUE(value, '$.amount') AS DECIMAL(18,2)) FROM OPENJSON(@allocJson);
            IF @advJson IS NOT NULL
                INSERT INTO @adv SELECT TRY_CAST(JSON_VALUE(value, '$.advance_sno') AS INT), TRY_CAST(JSON_VALUE(value, '$.amount') AS DECIMAL(18,2)) FROM OPENJSON(@advJson);
            IF @noteJson IS NOT NULL
                INSERT INTO @notes (note_type, note_sno) SELECT DISTINCT UPPER(JSON_VALUE(value, '$.type')), TRY_CAST(JSON_VALUE(value, '$.note_sno') AS INT) FROM OPENJSON(@noteJson);
        END

        -- ── the bills ───────────────────────────────────────────────────────
        IF NOT EXISTS (SELECT 1 FROM @alloc) OR EXISTS (SELECT 1 FROM @alloc WHERE invoice_alloc_sno IS NULL OR amount IS NULL OR amount <= 0)
            THROW 55012, 'Each allocation needs an invoice_alloc_sno and a positive amount.', 1;
        IF EXISTS (SELECT 1 FROM (SELECT invoice_alloc_sno FROM @alloc GROUP BY invoice_alloc_sno HAVING COUNT(*) > 1) x)
            THROW 55012, 'A bill is listed twice in the payment.', 1;

        -- every bill must belong to this supplier and still have that much unpaid release amount (a saved / approved payment has already reserved its share)
        IF EXISTS (
            SELECT 1 FROM @alloc a
            LEFT JOIN dbo.invoice_allocation_details iad ON iad.invoice_alloc_sno = a.invoice_alloc_sno AND iad.is_active = 'Y'
            LEFT JOIN dbo.invoice_info i ON i.invoice_sno = iad.invoice_sno
            OUTER APPLY dbo.fn_nt_BillPayable(a.invoice_alloc_sno) bp
            WHERE iad.invoice_alloc_sno IS NULL OR i.vendor_sno <> @v OR a.amount > bp.outstanding + 0.01
        )
            THROW 55013, 'An allocation is unknown, belongs to another supplier, or exceeds its unpaid release amount.', 1;

        -- GSTR-2B hold: until the invoice shows in 2B (or Accounts releases the hold) only its taxable part may be paid
        IF EXISTS (SELECT 1 FROM @alloc a CROSS APPLY dbo.fn_nt_BillPayable(a.invoice_alloc_sno) bp WHERE a.amount > bp.payable_now + 0.01)
        BEGIN
            DECLARE @heldMsg NVARCHAR(900) = (
                SELECT N'Payment held until the invoice appears in GSTR-2B (or Accounts releases the hold) - ' + STRING_AGG(
                       inv.invoice_no + CASE WHEN bp.taxable_known = 1 THEN N': only ' + FORMAT(bp.payable_now, 'N2') + N' can be paid now, the GST part ' + FORMAT(bp.hold_2b, 'N2') + N' follows after 2B'
                                             ELSE N': nothing can be paid before 2B (no taxable value on the invoice to split it)' END, N'; ')
                FROM @alloc a CROSS APPLY dbo.fn_nt_BillPayable(a.invoice_alloc_sno) bp
                JOIN dbo.invoice_info inv ON inv.invoice_sno = bp.invoice_sno
                WHERE a.amount > bp.payable_now + 0.01);
            THROW 55021, @heldMsg, 1;
        END

        -- per-invoice figures. TDS base is taxable-first: min(paid + this, taxable part) - min(paid, taxable part)
        INSERT INTO @inv (invoice_sno, gross, base, section, rate_override, stored_section, stored_rate, rate_by, rate_at)
        SELECT i.invoice_sno, SUM(a.amount),
               ROUND(SUM(CASE WHEN bp.settled + bp.reserved + a.amount < bp.taxable_part THEN bp.settled + bp.reserved + a.amount ELSE bp.taxable_part END
                        - CASE WHEN bp.settled + bp.reserved < bp.taxable_part THEN bp.settled + bp.reserved ELSE bp.taxable_part END), 2),
               i.tds_section_code, i.tds_rate_override, i.tds_section_code, i.tds_rate_override, i.tds_rate_entered_by, i.tds_rate_entered_at
        FROM @alloc a
        JOIN dbo.invoice_allocation_details iad ON iad.invoice_alloc_sno = a.invoice_alloc_sno
        JOIN dbo.invoice_info i ON i.invoice_sno = iad.invoice_sno
        CROSS APPLY dbo.fn_nt_BillPayable(a.invoice_alloc_sno) bp
        GROUP BY i.invoice_sno, i.tds_section_code, i.tds_rate_override, i.tds_rate_entered_by, i.tds_rate_entered_at;

        DECLARE @gross DECIMAL(18,2) = (SELECT SUM(amount) FROM @alloc);

        -- optional per-invoice TDS section chosen on the payment screen: tds_overrides [{ invoice_sno, section }] ('' = no TDS)
        IF @tdsJson IS NOT NULL
            UPDATE x SET section = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(o.value, '$.section')))), ''),
                         rate_override = TRY_CAST(NULLIF(LTRIM(RTRIM(JSON_VALUE(o.value, '$.rate'))), '') AS DECIMAL(6,3))
            FROM @inv x JOIN OPENJSON(@tdsJson) o ON x.invoice_sno = TRY_CAST(JSON_VALUE(o.value, '$.invoice_sno') AS INT);

        IF EXISTS (SELECT 1 FROM @inv WHERE rate_override < 0 OR rate_override > 100) THROW 55040, 'The TDS rate must be between 0 and 100 percent.', 1;

        -- (sql/84) a rate typed (or cleared) now that differs from what the invoice had was entered by this login, per invoice.
        -- A rate that is only carried over from an earlier payment keeps its original enterer.
        IF @rev IS NULL AND @tdsJson IS NOT NULL
            UPDATE @inv SET rate_changed = 1,
                            rate_by = CASE WHEN rate_override IS NULL THEN NULL ELSE @by END,
                            rate_at = CASE WHEN rate_override IS NULL THEN NULL ELSE GETDATE() END
            WHERE ISNULL(rate_override, -1) <> ISNULL(stored_rate, -1)
               OR (rate_override IS NOT NULL AND ISNULL(section, '') <> ISNULL(stored_section, ''));

        IF @applyTds = 1
        BEGIN
            DECLARE @isno INT, @ibase DECIMAL(18,2), @isec VARCHAR(10), @t DECIMAL(18,2), @r DECIMAL(6,3), @tx DECIMAL(18,2), @fy INT, @ro DECIMAL(6,3), @sr DECIMAL(6,3);
            DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT invoice_sno, base, section, rate_override FROM @inv WHERE section IS NOT NULL ORDER BY invoice_sno;
            OPEN cur; FETCH NEXT FROM cur INTO @isno, @ibase, @isec, @ro;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                DECLARE @xp DECIMAL(18,2) = ISNULL((SELECT SUM(base) FROM @inv WHERE section = @isec AND taxable IS NOT NULL), 0),
                        @xd DECIMAL(18,2) = ISNULL((SELECT SUM(taxable) FROM @inv WHERE section = @isec AND taxable IS NOT NULL), 0);
                EXEC dbo.sp_nt_CalcTDS @vendor_sno = @v, @section = @isec, @base = @ibase, @on_date = @pdate,
                     @extra_prior = @xp, @extra_deducted = @xd, @tds = @t OUTPUT, @rate = @r OUTPUT, @taxable = @tx OUTPUT, @fy = @fy OUTPUT;
                SET @sr = @r;   -- the section's own rate for this supplier, before any typed rate
                -- a rate typed on the payment screen is simply applied (sql/85): TDS = the amount of this payment that covers the invoice's taxable
                -- value x the typed rate. No threshold rules (single / annual limit, excess-only) - those apply only to the section's own rate.
                IF @ro IS NOT NULL BEGIN SET @r = @ro; SET @tx = @ibase; SET @t = ROUND(@ibase * @ro / 100.0, 0); END
                UPDATE @inv SET taxable = @tx, rate = @r, tds = @t, fy = @fy, section_rate = @sr WHERE invoice_sno = @isno;
                FETCH NEXT FROM cur INTO @isno, @ibase, @isec, @ro;
            END
            CLOSE cur; DEALLOCATE cur;
        END
        DECLARE @tds DECIMAL(18,2) = ISNULL((SELECT SUM(tds) FROM @inv), 0);
        DECLARE @invJson NVARCHAR(MAX) = (SELECT '[' + STRING_AGG(CAST(invoice_sno AS VARCHAR(12)), ',') + ']' FROM @inv);

        -- ── advances ────────────────────────────────────────────────────────
        IF EXISTS (SELECT 1 FROM @adv a LEFT JOIN dbo.nt_supplier_advance_payment s ON s.advance_sno = a.advance_sno AND s.vendor_sno = @v AND s.is_active = 'Y'
                   WHERE a.amount IS NULL OR a.amount <= 0 OR s.advance_sno IS NULL OR a.amount > s.amount - s.adjusted_amount + 0.01)
            THROW 55014, 'An advance is unknown, belongs to another supplier, or the amount exceeds its balance.', 1;
        -- an advance belongs to its PO's invoices; it goes to the supplier's other invoices only when that PO is not going forward
        IF @rev IS NULL AND EXISTS (SELECT 1 FROM @adv a WHERE NOT EXISTS (SELECT 1 FROM dbo.fn_nt_PaymentAdvancesForBills(@v, @invJson) f WHERE f.advance_sno = a.advance_sno))
        BEGIN
            DECLARE @advMsg NVARCHAR(500) = N'An advance is kept for the invoices of the PO it was paid against - it can be used on other invoices only once that PO is cancelled or fully settled: '
                + (SELECT STRING_AGG(s.advance_no, ', ') FROM @adv a JOIN dbo.nt_supplier_advance_payment s ON s.advance_sno = a.advance_sno
                   WHERE NOT EXISTS (SELECT 1 FROM dbo.fn_nt_PaymentAdvancesForBills(@v, @invJson) f WHERE f.advance_sno = a.advance_sno));
            THROW 55025, @advMsg, 1;
        END
        -- a payment that was cut down uses less advance: trim it (newest advance first) to what is still payable; the rest stays on the advance
        IF @rev IS NOT NULL AND (SELECT ISNULL(SUM(amount), 0) FROM @adv) > @gross - @tds
        BEGIN
            DECLARE @excess DECIMAL(18,2) = (SELECT SUM(amount) FROM @adv) - (@gross - @tds), @asno INT, @aamt DECIMAL(18,2), @cut DECIMAL(18,2);
            DECLARE acur CURSOR LOCAL FAST_FORWARD FOR SELECT advance_sno, amount FROM @adv ORDER BY advance_sno DESC;
            OPEN acur; FETCH NEXT FROM acur INTO @asno, @aamt;
            WHILE @@FETCH_STATUS = 0 AND @excess > 0
            BEGIN
                SET @cut = CASE WHEN @aamt < @excess THEN @aamt ELSE @excess END;
                UPDATE @adv SET amount = amount - @cut WHERE advance_sno = @asno;
                SET @excess = @excess - @cut;
                FETCH NEXT FROM acur INTO @asno, @aamt;
            END
            CLOSE acur; DEALLOCATE acur;
            DELETE FROM @adv WHERE amount <= 0;
        END
        DECLARE @advTotal DECIMAL(18,2) = ISNULL((SELECT SUM(amount) FROM @adv), 0);
        IF @advTotal > @gross - @tds + 0.01 THROW 55015, 'Advance adjusted cannot exceed the amount payable after TDS.', 1;

        -- ── notes (sql/64: only notes offered for the bills being paid; a note already redeemed elsewhere is named) ──
        IF EXISTS (SELECT 1 FROM @notes WHERE note_type NOT IN ('DEBIT', 'CREDIT') OR note_sno IS NULL) THROW 55016, 'Each note needs type DEBIT or CREDIT and a note_sno.', 1;
        UPDATE n SET amount = d.total_amount, note_no = d.debit_note_no FROM @notes n JOIN dbo.debit_note_basic_info d ON d.debit_note_sno = n.note_sno AND d.vendor_sno = @v AND d.is_active = 'Y'
            WHERE n.note_type = 'DEBIT';
        UPDATE n SET amount = c.total_amount, note_no = c.credit_note_no FROM @notes n JOIN dbo.credit_note_basic_info c ON c.credit_note_sno = n.note_sno AND c.vendor_sno = @v AND c.is_active = 'Y'
            WHERE n.note_type = 'CREDIT';
        IF EXISTS (SELECT 1 FROM @notes WHERE amount IS NULL) THROW 55017, 'A note is unknown, belongs to another supplier, or is no longer active.', 1;

        DECLARE @gone NVARCHAR(400) = (SELECT STRING_AGG(n.note_no + ' (' + ISNULL(pi.payment_no, 'another payment') + ')', ', ')
            FROM @notes n JOIN dbo.payment_adjustment pa ON pa.adj_type = CASE n.note_type WHEN 'DEBIT' THEN 'DEBIT_NOTE' ELSE 'CREDIT_NOTE' END AND pa.ref_sno = n.note_sno
            LEFT JOIN dbo.payment_info pi ON pi.payment_sno = pa.payment_sno);
        IF @gone IS NOT NULL
        BEGIN
            DECLARE @goneMsg NVARCHAR(500) = N'Already redeemed in another payment - refresh and untick it: ' + @gone;
            THROW 55024, @goneMsg, 1;
        END

        IF @rev IS NULL
        BEGIN
            DECLARE @offered TABLE (note_type VARCHAR(6), note_sno INT);
            INSERT INTO @offered SELECT note_type, note_sno FROM dbo.fn_nt_PaymentNotesForBills(@v, @invJson);
            IF EXISTS (SELECT 1 FROM @notes n WHERE NOT EXISTS (SELECT 1 FROM @offered o WHERE o.note_type = n.note_type AND o.note_sno = n.note_sno))
            BEGIN
                DECLARE @off NVARCHAR(400) = (SELECT STRING_AGG(n.note_no, ', ') FROM @notes n WHERE NOT EXISTS (SELECT 1 FROM @offered o WHERE o.note_type = n.note_type AND o.note_sno = n.note_sno));
                DECLARE @offMsg NVARCHAR(500) = N'Not available for the invoices being paid (its own bill is still open, or it belongs to another company): ' + @off;
                THROW 55022, @offMsg, 1;
            END
        END

        DECLARE @dn DECIMAL(18,2) = ISNULL((SELECT SUM(amount) FROM @notes WHERE note_type = 'DEBIT'), 0),
                @cn DECIMAL(18,2) = ISNULL((SELECT SUM(amount) FROM @notes WHERE note_type = 'CREDIT'), 0);

        DECLARE @net DECIMAL(18,2) = @gross - @tds - @advTotal - @dn + @cn;
        IF @net < 0 THROW 55018, 'Debit notes and advances exceed what is payable - nothing to pay.', 1;

        IF @preview = 1
        BEGIN
            SELECT @gross AS gross_amount, @tds AS tds_amount, @advTotal AS advance_adjusted, @dn AS debit_notes, @cn AS credit_notes, @net AS net_paid;
            SELECT i.invoice_sno, inv.invoice_no, i.gross, i.base AS taxable_base, i.section AS tds_section, i.rate AS tds_rate_pct, i.taxable AS tds_taxable, i.tds AS tds_amount,
                   i.section_rate AS tds_section_rate_pct,
                   CAST(CASE WHEN i.section IS NOT NULL AND i.rate_override IS NOT NULL THEN 1 ELSE 0 END AS BIT) AS tds_rate_entered,
                   i.rate_by AS tds_rate_entered_by, CONVERT(VARCHAR(30), i.rate_at, 120) AS tds_rate_entered_at,
                   b.payable_total, b.paid_before, CAST(b.payable_total - b.paid_before - i.gross AS DECIMAL(18,2)) AS balance_after,
                   CAST(CASE WHEN b.paid_before > 0 OR b.payable_total - b.paid_before - i.gross > 0.01 THEN 1 ELSE 0 END AS BIT) AS is_part,
                   inv.vendor_invoice_no AS supplier_invoice_no
            FROM @inv i JOIN dbo.invoice_info inv ON inv.invoice_sno = i.invoice_sno
            CROSS APPLY (SELECT SUM(bp.release_amount) AS payable_total, SUM(bp.settled + bp.reserved) AS paid_before
                         FROM dbo.invoice_allocation_details iad CROSS APPLY dbo.fn_nt_BillPayable(iad.invoice_alloc_sno) bp
                         WHERE iad.invoice_sno = i.invoice_sno AND iad.is_active = 'Y') b;
            RETURN;
        END

        -- ── write ───────────────────────────────────────────────────────────
        IF @rev IS NULL
        BEGIN
            -- org of the payment: the invoice's own, else its PO's (some invoices carry no company) - the approval workflow is looked up on it
            DECLARE @com INT, @div INT, @brn INT, @dept INT;
            SELECT TOP 1 @com  = IIF(i.com_sno IS NULL, p.com_sno,  i.com_sno),  @div  = IIF(i.com_sno IS NULL, p.div_sno,  i.div_sno),
                         @brn  = IIF(i.com_sno IS NULL, p.brn_sno,  i.brn_sno),  @dept = IIF(i.com_sno IS NULL, p.dept_sno, i.dept_sno)
            FROM @inv x JOIN dbo.invoice_info i ON i.invoice_sno = x.invoice_sno
            LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = i.po_basic_sno
            ORDER BY x.invoice_sno;

            DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT;
            SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(payment_no, 6) AS INT)), 0) + 1 FROM dbo.payment_info WITH (UPDLOCK, HOLDLOCK) WHERE payment_no LIKE 'PAY-' + @year + '-%';
            SET @pno = 'PAY-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

            INSERT INTO dbo.payment_info (payment_no, vendor_sno, payment_date, amount, mode, bank_account, reference_no, status, remarks, is_active, created_by, created_date,
                                          gross_amount, tds_amount, advance_adjusted, note_adjusted, net_paid, com_sno, div_sno, brn_sno, dept_sno)
            VALUES (@pno, @v, @pdate, @gross, @mode, @bank, @ref, 'Pending Approval', @rem, 'Y', @by, GETDATE(),
                    @gross, @tds, @advTotal, @dn - @cn, @net, @com, @div, @brn, @dept);
            SET @psno = SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            UPDATE dbo.payment_info SET amount = @gross, gross_amount = @gross, tds_amount = @tds, advance_adjusted = @advTotal, note_adjusted = @dn - @cn,
                   net_paid = @net, modified_by = @by, modified_date = GETDATE()
            WHERE payment_sno = @psno;
        END

        INSERT INTO dbo.payment_allocation_details (payment_sno, invoice_alloc_sno, amount, created_date) SELECT @psno, invoice_alloc_sno, amount, GETDATE() FROM @alloc;
        IF @tdsJson IS NOT NULL   -- remember the chosen section on the invoice for its later part-payments
            UPDATE inv SET tds_section_code = x.section, tds_rate_override = x.rate_override,
                           tds_rate_entered_by = CASE WHEN x.rate_override IS NULL THEN NULL ELSE x.rate_by END,
                           tds_rate_entered_at = CASE WHEN x.rate_override IS NULL THEN NULL ELSE x.rate_at END
            FROM dbo.invoice_info inv JOIN @inv x ON x.invoice_sno = inv.invoice_sno;

        -- (sql/84) one record per invoice whose TDS rate was entered / changed / cleared on this payment: who (login), when, old -> new
        IF @rev IS NULL AND @tdsJson IS NOT NULL
            INSERT INTO dbo.invoice_tds_rate_log (invoice_sno, payment_sno, vendor_sno, section_code, section_rate_pct, previous_rate_pct, entered_rate_pct,
                                                  action_type, tds_taxable, tds_amount, entered_by, entered_at)
            SELECT invoice_sno, @psno, @v, section, section_rate, stored_rate, rate_override,
                   CASE WHEN rate_override IS NULL THEN 'CLEARED' WHEN stored_rate IS NULL THEN 'ENTERED' ELSE 'CHANGED' END,
                   taxable, tds, @by, GETDATE()
            FROM @inv WHERE rate_changed = 1;

        -- TDS: track every payment base (even when TDS = 0) so annual thresholds work
        INSERT INTO dbo.tds_deduction (vendor_sno, section_code, fin_year, invoice_sno, payment_sno, base_amount, base_deducted, rate_pct, tds_amount,
                                       section_rate_pct, rate_entered_by, rate_entered_at)
        SELECT @v, section, fy, invoice_sno, @psno, base, ISNULL(taxable, 0), ISNULL(rate, 0), tds,
               section_rate, CASE WHEN rate_override IS NOT NULL THEN rate_by END, CASE WHEN rate_override IS NOT NULL THEN rate_at END
        FROM @inv WHERE section IS NOT NULL AND fy IS NOT NULL;
        INSERT INTO dbo.payment_adjustment (payment_sno, adj_type, ref_sno, invoice_sno, amount) SELECT @psno, 'TDS', NULL, invoice_sno, tds FROM @inv WHERE tds > 0;

        INSERT INTO dbo.payment_adjustment (payment_sno, adj_type, ref_sno, amount) SELECT @psno, 'ADVANCE', advance_sno, amount FROM @adv;
        UPDATE s SET adjusted_amount = s.adjusted_amount + a.amount FROM dbo.nt_supplier_advance_payment s JOIN @adv a ON a.advance_sno = s.advance_sno;
        INSERT INTO dbo.payment_adjustment (payment_sno, adj_type, ref_sno, amount) SELECT @psno, CASE note_type WHEN 'DEBIT' THEN 'DEBIT_NOTE' ELSE 'CREDIT_NOTE' END, note_sno, amount FROM @notes;

        IF @rev IS NULL
        BEGIN
            DECLARE @sub NVARCHAR(200) = (SELECT @psno AS payment_sno, @by AS created_by FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            EXEC dbo.sp_nt_SubmitPaymentForApproval @jsonInput = @sub, @silent = 1;
        END
        ELSE
        BEGIN
            DECLARE @hist NVARCHAR(500) = LEFT(CASE WHEN @gstDefer = 1 THEN N'GST kept back (' ELSE N'Paying less now (' END + FORMAT(@oldGross, 'N2') + N' -> ' + FORMAT(@gross, 'N2') + N'; net ' + FORMAT(@oldNet, 'N2') + N' -> ' + FORMAT(@net, 'N2')
                + N'): ' + @revReason, 500);
            INSERT INTO dbo.payment_approval_history (payment_sno, action_type, status_by, comment) VALUES (@psno, CASE WHEN @gstDefer = 1 THEN 'GST_DEFERRED' ELSE 'REVISED' END, @by, @hist);
        END

        IF @own_tran = 1 COMMIT TRANSACTION;
        SELECT p.payment_sno, p.payment_no, @gross AS gross_amount, @tds AS tds_amount, @advTotal AS advance_adjusted,
               @dn AS debit_notes, @cn AS credit_notes, @net AS net_paid, CAST(NULL AS INT) AS journal_sno, 'SUCCESS' AS result,
               p.com_sno, p.div_sno, p.brn_sno, p.dept_sno,
               p.status, p.current_approver_id, p.created_by, CAST(CASE WHEN p.status = 'Approved' THEN 1 ELSE 0 END AS BIT) AS is_final
        FROM dbo.payment_info p WHERE p.payment_sno = @psno;
    END TRY
    BEGIN CATCH
        IF @in_tran = 1 AND @own_tran = 1
        BEGIN
            IF XACT_STATE() <> 0 ROLLBACK TRAN;
        END
        ELSE IF @in_tran = 1 AND XACT_STATE() = 1
        BEGIN
            ROLLBACK TRAN pay_release_net;      -- undo only our own writes; the caller decides the rest
        END;
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 7. Approval queue: also list PRs the caller is the ALTERNATE for, once overdue ─────
-- Same as before (current approver + hierarchy scope) plus: my_role / cycle_no /
-- awaiting_requester / stage_pending_since. The requester of a PR that was sent
-- back to them already matches current_approver_id.
CREATE OR ALTER PROCEDURE dbo.sp_get_pr_details_for_approval
    @Ecno           VARCHAR(20),
    @HierarchyJson  NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY

        SELECT
            vw.*,
            CASE WHEN vw.current_approver_id = @Ecno THEN 'PRIMARY' ELSE 'ALTERNATE' END AS my_role,
            ai.cycle_no             AS approval_cycle_no,
            ai.awaiting_requester   AS awaiting_requester,
            ai.current_since        AS stage_pending_since
        FROM dbo.vw_PR_Basic_Info vw
        LEFT JOIN dbo.approval_instance ai
               ON ai.entity_type = 'PurchaseRequisition' AND ai.entity_ref_id = vw.pr_basic_sno
        WHERE vw.status = 'P'
          AND (
                vw.current_approver_id = @Ecno
                OR EXISTS (
                    SELECT 1
                    FROM dbo.approval_instance a2
                    CROSS APPLY OPENJSON(a2.stages_json) st
                    WHERE a2.entity_type = 'PurchaseRequisition'
                      AND a2.entity_ref_id = vw.pr_basic_sno
                      AND a2.status = 'P' AND a2.awaiting_requester = 0
                      AND st.[key] = CAST(a2.current_seq AS NVARCHAR(10))
                      AND EXISTS (SELECT 1 FROM OPENJSON(st.value, '$.alternates') a WHERE a.value COLLATE DATABASE_DEFAULT = @Ecno)
                      AND DATEDIFF(MINUTE, a2.current_since, GETDATE())
                          >= ISNULL(TRY_CAST(JSON_VALUE(st.value, '$.escalation_hours') AS INT), 24) * 60
                )
              )
          AND (
                @HierarchyJson IS NULL
                OR EXISTS (
                    SELECT 1
                    FROM OPENJSON(@HierarchyJson)
                    WITH (
                        com_sno INT '$.com_sno',
                        div_sno INT '$.div_sno',
                        brn_sno INT '$.brn_sno'
                    ) h
                    WHERE h.com_sno = vw.com_sno
                      AND (h.div_sno IS NULL OR h.div_sno = vw.div_sno)
                      AND (h.brn_sno IS NULL OR h.brn_sno = vw.brn_sno)
                )
              )

    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- 167: Editing an approval workflow must also update the items already waiting in it.
-- Database: Non_trade_Dev (then Non_Trade after approval). Re-runnable.
-- Rollback: sql/backups/workflow_edit_resync_2026-11-20/ (trigger text as it was before this file)
--
-- Problem (user report 2026-11-20): "if the approval flow is changed, the saved (pending) data should change too".
--   sql/115 + 145 only reacted when ONE PERSON WAS REPLACED BY ANOTHER (a pure swap). Removing or adding a stage
--   did nothing, so:
--     * PR / Payment (run by the stage SNAPSHOT in approval_instance.stages_json) kept the old flow forever,
--       e.g. PR26270049 stayed with IA002 after IA002's stage was removed from workflow 304;
--     * PO / quotation / KYC / service agreement / service PO (read the LIVE chain) became un-approvable, because the
--       person they wait for is no longer in the flow ("Current approver is not part of the approval workflow").
--
-- Rules now (all only for items still PENDING):
--   1. Person replaced by another person (unchanged): item, snapshot and notices move to the new person.
--   2. PR / Payment (snapshot engine) - the pending item is re-based on the edited flow:
--        a) nobody has approved it yet in this cycle -> it starts at the FIRST stage of the new flow;
--        b) someone already approved -> it continues from its own stage: same person if that stage still exists,
--           otherwise the next remaining stage. Stages added BEFORE it are not re-run, stages added AFTER it will be.
--           Past approvals in the log are re-numbered to the new stage numbers (a removed approver's row loses its
--           stage number but stays in the log);
--        c) every stage it was still waiting for was removed -> left untouched (it can still be completed from its
--           own snapshot, nothing is auto-approved).
--      The new person gets the usual "reassigned to you" notice and the old one the "reassigned away" notice.
--   3. PO / quotation / KYC / service agreement / service PO (live chain): if the person they wait for was removed and
--      not replaced, they move to the next remaining approver of the old order, or to the last approver of the new
--      flow when none is left.
--   Stage properties only (escalation hours, can_forward, ...) are NOT pushed into pending items - only a change in
--   WHO approves / in which order.
--
-- Also: sp_nt_ResyncPendingApprovalChains(@wf, @return_rows) can be run by hand to apply rule 2 to items whose flow was
--   edited BEFORE this file existed (it is what the trigger calls).
-- ============================================================

-- ── 1. the re-basing procedure for snapshot-engine items (PR + Payment) ─────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_ResyncPendingApprovalChains
    @wf          INT = NULL,     -- NULL = every workflow
    @return_rows BIT = 0         -- 1 = return what changed (manual run); keep 0 when called from a trigger
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @own BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    IF @own = 1 BEGIN TRAN; ELSE SAVE TRAN resync_pending_chains;

    BEGIN TRY
        CREATE TABLE #ai (inst INT PRIMARY KEY, etype VARCHAR(40) COLLATE DATABASE_DEFAULT, eid INT, wf INT, cycle_no INT,
                          cur INT, ret INT, awaiting BIT, since DATETIME, new_json NVARCHAR(MAX), has_actions BIT);

        INSERT INTO #ai
        SELECT ai.instance_id, ai.entity_type, ai.entity_ref_id, ai.workflow_types_id, ai.cycle_no, ai.current_seq,
               ai.return_to_seq, ai.awaiting_requester, ai.current_since, ws.stage_order_json,
               CASE WHEN EXISTS (SELECT 1 FROM dbo.approval_action_log l
                                 WHERE l.instance_id = ai.instance_id AND l.cycle_no = ai.cycle_no
                                   AND l.action IN ('APPROVE', 'FORWARD')) THEN 1 ELSE 0 END
        FROM dbo.approval_instance ai
        CROSS APPLY (SELECT TOP 1 w.stage_order_json FROM dbo.workflow_stage w
                     WHERE w.workflow_types_id = ai.workflow_types_id AND w.is_active = 'Y' AND ISJSON(w.stage_order_json) = 1
                     ORDER BY w.stage_id) ws
        WHERE ai.status = 'P' AND ai.current_seq IS NOT NULL AND ISJSON(ai.stages_json) = 1
          AND (@wf IS NULL OR ai.workflow_types_id = @wf);

        IF NOT EXISTS (SELECT 1 FROM #ai) GOTO done;

        CREATE TABLE #oc (inst INT, idx INT, appr VARCHAR(50) COLLATE DATABASE_DEFAULT);   -- the item's own (old) chain
        CREATE TABLE #nc (inst INT, idx INT, appr VARCHAR(50) COLLATE DATABASE_DEFAULT);   -- the workflow as it is now

        INSERT INTO #oc
        SELECT a.inst, CAST(j.[key] AS INT), NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.approver_ecno'))), '')
        FROM #ai a JOIN dbo.approval_instance ai ON ai.instance_id = a.inst CROSS APPLY OPENJSON(ai.stages_json) j;

        INSERT INTO #nc
        SELECT a.inst, CAST(j.[key] AS INT), NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.approver_ecno'))), '')
        FROM #ai a CROSS APPLY OPENJSON(a.new_json) j;

        -- only items whose WHO / ORDER differs; and never when the new flow has an unnamed stage
        DELETE a FROM #ai a
        WHERE NOT EXISTS (SELECT 1 FROM #nc n WHERE n.inst = a.inst)
           OR EXISTS (SELECT 1 FROM #nc n WHERE n.inst = a.inst AND n.appr IS NULL)
           OR ISNULL((SELECT STRING_AGG(ISNULL(o.appr, ''), '|') WITHIN GROUP (ORDER BY o.idx) FROM #oc o WHERE o.inst = a.inst), '')
            = ISNULL((SELECT STRING_AGG(ISNULL(n.appr, ''), '|') WITHIN GROUP (ORDER BY n.idx) FROM #nc n WHERE n.inst = a.inst), '');

        IF NOT EXISTS (SELECT 1 FROM #ai) GOTO done;

        -- old stage number -> new stage number. new_idx: same person, else the next remaining stage of the old order.
        -- same_idx: same person only (used to re-number the log).
        CREATE TABLE #imap (inst INT, old_idx INT, new_idx INT NULL, same_idx INT NULL, PRIMARY KEY (inst, old_idx));
        INSERT INTO #imap (inst, old_idx, new_idx, same_idx)
        SELECT o.inst, o.idx, COALESCE(s.nidx, nx.nidx), s.nidx
        FROM #oc o
        JOIN #ai a ON a.inst = o.inst
        OUTER APPLY (SELECT MIN(n.idx) AS nidx FROM #nc n WHERE n.inst = o.inst AND n.appr = o.appr) s
        OUTER APPLY (SELECT TOP 1 (SELECT MIN(n2.idx) FROM #nc n2 WHERE n2.inst = o2.inst AND n2.appr = o2.appr) AS nidx
                     FROM #oc o2
                     WHERE o2.inst = o.inst AND o2.idx > o.idx
                       AND EXISTS (SELECT 1 FROM #nc n3 WHERE n3.inst = o2.inst AND n3.appr = o2.appr)
                     ORDER BY o2.idx) nx;

        CREATE TABLE #pos (inst INT PRIMARY KEY, new_cur INT, new_ret INT NULL,
                           old_appr VARCHAR(50) COLLATE DATABASE_DEFAULT NULL, new_appr VARCHAR(50) COLLATE DATABASE_DEFAULT NULL);
        INSERT INTO #pos (inst, new_cur, new_ret, old_appr, new_appr)
        SELECT a.inst,
               CASE WHEN a.awaiting = 0 AND a.has_actions = 0 THEN 0 ELSE m.new_idx END,
               CASE WHEN a.ret IS NULL OR (a.awaiting = 0 AND a.has_actions = 0) THEN NULL ELSE mr.new_idx END,
               (SELECT o.appr FROM #oc o WHERE o.inst = a.inst AND o.idx = a.cur), NULL
        FROM #ai a
        LEFT JOIN #imap m  ON m.inst  = a.inst AND m.old_idx  = a.cur
        LEFT JOIN #imap mr ON mr.inst = a.inst AND mr.old_idx = a.ret;

        DELETE FROM #pos WHERE new_cur IS NULL;      -- rule 2c: everything it waited for is gone -> leave it alone
        UPDATE p SET new_appr = (SELECT n.appr FROM #nc n WHERE n.inst = p.inst AND n.idx = p.new_cur) FROM #pos p;

        -- past approvals follow the new stage numbers (current cycle only; older cycles belong to older chains)
        UPDATE l SET from_seq = CASE WHEN l.from_seq IS NULL THEN NULL ELSE mf.same_idx END,
                     to_seq   = CASE WHEN l.to_seq   IS NULL THEN NULL ELSE mt.same_idx END
        FROM dbo.approval_action_log l
        JOIN #ai a  ON a.inst = l.instance_id AND l.cycle_no = a.cycle_no
        JOIN #pos p ON p.inst = a.inst
        LEFT JOIN #imap mf ON mf.inst = a.inst AND mf.old_idx = l.from_seq
        LEFT JOIN #imap mt ON mt.inst = a.inst AND mt.old_idx = l.to_seq;

        UPDATE ai SET stages_json = a.new_json, current_seq = p.new_cur, return_to_seq = p.new_ret,
                      current_since = CASE WHEN a.awaiting = 0 AND ISNULL(p.old_appr, '') <> ISNULL(p.new_appr, '') THEN GETDATE() ELSE ai.current_since END,
                      updated_at = GETDATE()
        FROM dbo.approval_instance ai
        JOIN #ai a  ON a.inst = ai.instance_id
        JOIN #pos p ON p.inst = a.inst;

        -- the person who now holds the item (not while it waits for the requester)
        CREATE TABLE #mv (entity_type VARCHAR(40) COLLATE DATABASE_DEFAULT, entity_id INT, label NVARCHAR(200) COLLATE DATABASE_DEFAULT,
                          wf INT, old_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT, new_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);

        UPDATE b SET current_approver_id = p.new_appr
        OUTPUT 'PurchaseRequisition', inserted.pr_basic_sno, N'PR ' + inserted.pr_no, a.wf, deleted.current_approver_id, p.new_appr INTO #mv
        FROM dbo.pr_basic_info b
        JOIN #ai a  ON a.etype = 'PurchaseRequisition' AND a.eid = b.pr_basic_sno
        JOIN #pos p ON p.inst = a.inst
        WHERE b.status = 'P' AND a.awaiting = 0 AND ISNULL(b.current_approver_id, '') <> p.new_appr;

        IF OBJECT_ID('dbo.payment_info', 'U') IS NOT NULL
            UPDATE t SET current_approver_id = p.new_appr
            OUTPUT 'Payment', inserted.payment_sno, N'Payment ' + inserted.payment_no, a.wf, deleted.current_approver_id, p.new_appr INTO #mv
            FROM dbo.payment_info t
            JOIN #ai a  ON a.etype = 'Payment' AND a.eid = t.payment_sno
            JOIN #pos p ON p.inst = a.inst
            WHERE t.status = 'Pending Approval' AND a.awaiting = 0 AND ISNULL(t.current_approver_id, '') <> p.new_appr;

        IF EXISTS (SELECT 1 FROM #mv WHERE old_ecno IS NOT NULL)
        BEGIN
            INSERT INTO dbo.approver_reassignment_log (entity_type, entity_id, label, workflow_types_id, old_ecno, new_ecno, recipient_ecno, recipient_role)
            SELECT entity_type, entity_id, label, wf, old_ecno, new_ecno, old_ecno, 'OLD' FROM #mv WHERE old_ecno IS NOT NULL
            UNION ALL
            SELECT entity_type, entity_id, label, wf, old_ecno, new_ecno, new_ecno, 'NEW' FROM #mv WHERE old_ecno IS NOT NULL;

            INSERT INTO dbo.approval_notice_log (entity_type, entity_id, approver_ecno, status)
            SELECT mv.entity_type, mv.entity_id, mv.new_ecno, 'SENT'
            FROM #mv mv
            WHERE mv.old_ecno IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM dbo.approval_notice_log l
                              WHERE l.entity_type = mv.entity_type AND l.entity_id = mv.entity_id AND l.approver_ecno = mv.new_ecno);
        END;

        IF @return_rows = 1
            SELECT a.etype AS entity_type, a.eid AS entity_id, a.wf AS workflow_types_id,
                   p.old_appr AS was_with, p.new_appr AS now_with, p.new_cur AS new_stage_no,
                   CASE WHEN a.awaiting = 0 AND a.has_actions = 0 THEN 'nobody approved yet: restarted on new flow'
                        ELSE 'continues from its own stage' END AS rule_applied
            FROM #ai a JOIN #pos p ON p.inst = a.inst ORDER BY a.etype, a.eid;

        done:
        IF @own = 1 COMMIT;
    END TRY
    BEGIN CATCH
        IF @own = 1 AND @@TRANCOUNT > 0 ROLLBACK;
        ELSE IF @own = 0 AND XACT_STATE() = 1 ROLLBACK TRAN resync_pending_chains;
        THROW;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── product procedures: carry account_head_sno ──────────────────────────────
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_CreateProductRecord]
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    -- ───────────────────────────────────────────
    -- 1. Basic Input Validation
    -- ───────────────────────────────────────────
    IF @jsonInput IS NULL OR LTRIM(RTRIM(@jsonInput)) = ''
    BEGIN
        SELECT 'Failed' AS Status, 'JSON input is required' AS ErrorMessage;
        RETURN;
    END

    IF ISJSON(@jsonInput) = 0
    BEGIN
        SELECT 'Failed' AS Status, 'Invalid JSON format' AS ErrorMessage;
        RETURN;
    END

    -- ───────────────────────────────────────────
    -- 2. Normalize: wrap single object into array
    --    Handles both {} and [{}] inputs transparently
    -- ───────────────────────────────────────────
    DECLARE @normalizedJson NVARCHAR(MAX);

    SET @normalizedJson = CASE
        WHEN LEFT(LTRIM(@jsonInput), 1) = '{'
        THEN '[' + @jsonInput + ']'   -- single object → wrap as array
        ELSE @jsonInput               -- already an array
    END;

    -- Re-validate after normalization
    IF ISJSON(@normalizedJson) = 0
    BEGIN
        SELECT 'Failed' AS Status, 'Invalid JSON structure after normalization' AS ErrorMessage;
        RETURN;
    END

    BEGIN TRY

        -- ───────────────────────────────────────────
        -- 3. Parse JSON Array into Temp Table ONCE
        --    WITH clause = single parse pass (faster)
        --    ROW_NUMBER() used instead of [key]
        --    ([key] not available when WITH clause is used)
        -- ───────────────────────────────────────────
        CREATE TABLE #parsed_input (
            row_index            INT,
            company_sno          INT,
            division_sno         INT,
            branch_sno           INT,
            dept_sno             INT,
            cat_sno              INT,
            subcat_sno           INT,
            prod_name            VARCHAR(255),
            prod_description     VARCHAR(MAX),
            prod_notes           VARCHAR(MAX),
            hsn_code             VARCHAR(50),
            uom_sno              INT,
            tax_sno              INT,
            prod_uom_con_factor  DECIMAL(18,6),
            prod_uom_con_uom_sno INT,
            account_head_sno     INT,
            created_by           VARCHAR(50)
        );

        INSERT INTO #parsed_input
        SELECT
            ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1  AS row_index,
            company_sno,
            division_sno,
            branch_sno,
            dept_sno,
            cat_sno,
            subcat_sno,
            LTRIM(RTRIM(prod_name))                         AS prod_name,
            LTRIM(RTRIM(ISNULL(prod_description, '')))      AS prod_description,
            LTRIM(RTRIM(ISNULL(prod_notes, '')))            AS prod_notes,
            LTRIM(RTRIM(ISNULL(hsn_code, '')))              AS hsn_code,
            uom_sno,
            tax_sno,
            prod_uom_con_factor,
            prod_uom_con_uom_sno,
            account_head_sno,
            created_by
        FROM OPENJSON(@normalizedJson)
        WITH (
            company_sno          INT             '$.company_sno',
            division_sno         INT             '$.division_sno',
            branch_sno           INT             '$.branch_sno',
            dept_sno             INT             '$.dept_sno',
            cat_sno              INT             '$.cat_sno',
            subcat_sno           INT             '$.subcat_sno',
            prod_name            VARCHAR(255)    '$.prod_name',
            prod_description     VARCHAR(MAX)    '$.prod_description',
            prod_notes           VARCHAR(MAX)    '$.prod_notes',
            hsn_code             VARCHAR(50)     '$.hsn_code',
            uom_sno              INT             '$.uom_sno',
            tax_sno              INT             '$.tax_sno',
            prod_uom_con_factor  DECIMAL(18,6)   '$.prod_uom_con_factor',
            prod_uom_con_uom_sno INT             '$.prod_uom_con_uom_sno',
            account_head_sno     INT             '$.account_head_sno',
            created_by           VARCHAR(50)     '$.created_by'
        );

        -- ───────────────────────────────────────────
        -- 4. Row-Level Validation
        --    Collects ALL failures across ALL rows before aborting
        -- ───────────────────────────────────────────
        CREATE TABLE #validation_errors (
            row_index    INT,
            ErrorMessage VARCHAR(500)
        );

        INSERT INTO #validation_errors (row_index, ErrorMessage)
        SELECT row_index, 'cat_sno is required'
            FROM #parsed_input WHERE cat_sno IS NULL
        UNION ALL
        SELECT row_index, 'prod_name is required'
            FROM #parsed_input WHERE prod_name IS NULL OR prod_name = ''
        UNION ALL
        SELECT row_index, 'uom_sno is required'
            FROM #parsed_input WHERE uom_sno IS NULL;

        IF EXISTS (SELECT 1 FROM #validation_errors)
        BEGIN
            SELECT
                'Failed'   AS Status,
                row_index  AS RowIndex,
                ErrorMessage
            FROM #validation_errors
            ORDER BY row_index;

            DROP TABLE #parsed_input;
            DROP TABLE #validation_errors;
            RETURN;
        END

        DROP TABLE #validation_errors;

        -- ───────────────────────────────────────────
        -- 5. Validate All Categories Exist (set-based)
        -- ───────────────────────────────────────────
        IF EXISTS (
            SELECT 1
            FROM (SELECT DISTINCT cat_sno FROM #parsed_input) pi
            LEFT JOIN category_master cm ON cm.cat_sno = pi.cat_sno
            WHERE cm.cat_sno IS NULL
        )
        BEGIN
            SELECT
                'Failed'             AS Status,
                pi.cat_sno           AS InvalidCatSno,
                'Category not found' AS ErrorMessage
            FROM (SELECT DISTINCT cat_sno FROM #parsed_input) pi
            LEFT JOIN category_master cm ON cm.cat_sno = pi.cat_sno
            WHERE cm.cat_sno IS NULL;

            DROP TABLE #parsed_input;
            RETURN;
        END

        -- 5a. account head (optional): must be an active LEDGER (not a group) of type ASSET or EXPENSE
        IF EXISTS (
            SELECT 1 FROM #parsed_input pi
            WHERE pi.account_head_sno IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM acct_account_head h WHERE h.head_sno = pi.account_head_sno AND h.is_active = 'Y'
                              AND h.is_group = 'N' AND h.head_type IN ('ASSET', 'EXPENSE'))
        )
        BEGIN
            SELECT 'Failed' AS Status, pi.row_index AS RowIndex,
                   'account_head_sno must be an active Asset/Expense ledger (not a group)' AS ErrorMessage
            FROM #parsed_input pi
            WHERE pi.account_head_sno IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM acct_account_head h WHERE h.head_sno = pi.account_head_sno AND h.is_active = 'Y'
                              AND h.is_group = 'N' AND h.head_type IN ('ASSET', 'EXPENSE'));
            DROP TABLE #parsed_input;
            RETURN;
        END

        -- ───────────────────────────────────────────
        -- 5b. Validate product-specific UOM conversion factor + unit
        --     A non-base UOM with no fixed uom_master.uom_con_factor (e.g.
        --     Box, Tin) varies per product, so prod_uom_con_factor AND
        --     prod_uom_con_uom_sno must both be supplied. The chosen
        --     conversion unit must exist and belong to the SAME uom_class as
        --     the product's own uom_sno (a Tin's contents can only be
        --     expressed in a MASS unit, never a VOLUME/LENGTH one).
        -- ───────────────────────────────────────────
        IF EXISTS (
            SELECT 1
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND (pi.prod_uom_con_factor IS NULL OR pi.prod_uom_con_factor <= 0)
        )
        BEGIN
            SELECT
                'Failed'                                                    AS Status,
                pi.row_index                                                AS RowIndex,
                'prod_uom_con_factor is required for unit ' + um.uom_name +
                    ' (its conversion is not fixed and varies per product)' AS ErrorMessage
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND (pi.prod_uom_con_factor IS NULL OR pi.prod_uom_con_factor <= 0);

            DROP TABLE #parsed_input;
            RETURN;
        END

        IF EXISTS (
            SELECT 1
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND pi.prod_uom_con_uom_sno IS NULL
        )
        BEGIN
            SELECT
                'Failed'                                                    AS Status,
                pi.row_index                                                AS RowIndex,
                'prod_uom_con_uom_sno is required for unit ' + um.uom_name +
                    ' (choose the unit the quantity above is expressed in)' AS ErrorMessage
            FROM #parsed_input pi
            JOIN uom_master um ON um.uom_sno = pi.uom_sno
            WHERE um.uom_base_uom_flag = 'N'
              AND um.uom_con_factor IS NULL
              AND pi.prod_uom_con_uom_sno IS NULL;

            DROP TABLE #parsed_input;
            RETURN;
        END

        IF EXISTS (
            SELECT 1
            FROM #parsed_input pi
            JOIN uom_master um    ON um.uom_sno = pi.uom_sno
            LEFT JOIN uom_master cu ON cu.uom_sno = pi.prod_uom_con_uom_sno
            WHERE pi.prod_uom_con_uom_sno IS NOT NULL
              AND (cu.uom_sno IS NULL OR cu.uom_class <> um.uom_class)
        )
        BEGIN
            SELECT
                'Failed'                                                        AS Status,
                pi.row_index                                                    AS RowIndex,
                'prod_uom_con_uom_sno must be a valid unit of the same class (' +
                    um.uom_class + ') as ' + um.uom_name                        AS ErrorMessage
            FROM #parsed_input pi
            JOIN uom_master um    ON um.uom_sno = pi.uom_sno
            LEFT JOIN uom_master cu ON cu.uom_sno = pi.prod_uom_con_uom_sno
            WHERE pi.prod_uom_con_uom_sno IS NOT NULL
              AND (cu.uom_sno IS NULL OR cu.uom_class <> um.uom_class);

            DROP TABLE #parsed_input;
            RETURN;
        END

        -- ───────────────────────────────────────────
        -- 6. Generate Product Codes — set-based per category
        --    MAX existing seq fetched once per category (with lock)
        --    ROW_NUMBER() per cat assigns each new row its offset
        -- ───────────────────────────────────────────
        CREATE TABLE #products_with_code (
            row_index            INT,
            company_sno          INT,
            division_sno         INT,
            branch_sno           INT,
            dept_sno             INT,
            cat_sno              INT,
            subcat_sno           INT,
            prod_name            VARCHAR(255),
            prod_description     VARCHAR(MAX),
            prod_notes           VARCHAR(MAX),
            prod_code            VARCHAR(50),
            hsn_code             VARCHAR(50),
            uom_sno              INT,
            tax_sno              INT,
            prod_uom_con_factor  DECIMAL(18,6),
            prod_uom_con_uom_sno INT,
            account_head_sno     INT,
            created_by           VARCHAR(50)
        );

        ;WITH CategoryPrefix AS (
            SELECT
                cm.cat_sno,
                cm.cat_notes AS cat_prefix,
                ISNULL(MAX(
                    CASE
                        WHEN ISNUMERIC(
                            SUBSTRING(pm.prod_code, LEN(cm.cat_notes) + 1, LEN(pm.prod_code))
                        ) = 1
                        THEN CAST(
                            SUBSTRING(pm.prod_code, LEN(cm.cat_notes) + 1, LEN(pm.prod_code))
                        AS INT)
                        ELSE 0
                    END
                ), 0) AS max_seq
            FROM (SELECT DISTINCT cat_sno FROM #parsed_input) pi
            JOIN category_master cm ON cm.cat_sno = pi.cat_sno
            LEFT JOIN product_master pm WITH (UPDLOCK, ROWLOCK)
                ON  pm.cat_sno   = cm.cat_sno
                AND pm.prod_code LIKE cm.cat_notes + '%'
            GROUP BY cm.cat_sno, cm.cat_notes
        ),
        RankedRows AS (
            SELECT
                pi.*,
                cp.cat_prefix,
                cp.max_seq,
                ROW_NUMBER() OVER (
                    PARTITION BY pi.cat_sno
                    ORDER BY pi.row_index
                ) AS rn
            FROM #parsed_input pi
            JOIN CategoryPrefix cp ON cp.cat_sno = pi.cat_sno
        )
        INSERT INTO #products_with_code
        SELECT
            row_index,
            company_sno,
            division_sno,
            branch_sno,
            dept_sno,
            cat_sno,
            subcat_sno,
            prod_name,
            prod_description,
            prod_notes,
            cat_prefix + RIGHT('00000' + CAST((max_seq + rn) AS VARCHAR(5)), 5) AS prod_code,
            hsn_code,
            uom_sno,
            tax_sno,
            prod_uom_con_factor,
            prod_uom_con_uom_sno,
            account_head_sno,
            created_by
        FROM RankedRows;

        DROP TABLE #parsed_input;

        -- ───────────────────────────────────────────
        -- 7. Bulk Insert with OUTPUT clause
        --    All prod_sno values captured safely — no SCOPE_IDENTITY() race
        -- ───────────────────────────────────────────
        CREATE TABLE #inserted_results (
            prod_sno  INT,
            prod_code VARCHAR(50)
        );

        BEGIN TRANSACTION;

            INSERT INTO [dbo].[product_master] (
                company_sno,
                division_sno,
                branch_sno,
                dept_sno,
                cat_sno,
                subcat_sno,
                prod_name,
                prod_description,
                prod_notes,
                prod_code,
                uom_sno,
                tax_sno,
                prod_hsn_code,
                prod_uom_con_factor,
                prod_uom_con_uom_sno,
                account_head_sno,
                prod_active,
                prod_created_date,
                prod_created_by
            )
            OUTPUT
                INSERTED.prod_sno,
                INSERTED.prod_code
            INTO #inserted_results (prod_sno, prod_code)
            SELECT
                company_sno,
                division_sno,
                branch_sno,
                dept_sno,
                cat_sno,
                subcat_sno,
                prod_name,
                prod_description,
                prod_notes,
                prod_code,
                uom_sno,
                tax_sno,
                hsn_code             AS prod_hsn_code,
                prod_uom_con_factor,
                prod_uom_con_uom_sno,
                account_head_sno,
                'Y'                  AS prod_active,
                GETDATE()            AS prod_created_date,
                created_by           AS prod_created_by
            FROM #products_with_code
            ORDER BY row_index;

        COMMIT TRANSACTION;

        -- ───────────────────────────────────────────
        -- 8. Return Results — joined via prod_code
        -- ───────────────────────────────────────────
        SELECT
            'Success'                       AS Status,
            'Product inserted successfully' AS Message,
            ir.prod_sno,
            ir.prod_code,
            pwc.prod_name,
            pwc.cat_sno,
            pwc.row_index                   AS InputRowIndex
        FROM #inserted_results ir
        JOIN #products_with_code pwc ON pwc.prod_code = ir.prod_code
        ORDER BY pwc.row_index;

        DROP TABLE #products_with_code;
        DROP TABLE #inserted_results;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        IF OBJECT_ID('tempdb..#parsed_input')       IS NOT NULL DROP TABLE #parsed_input;
        IF OBJECT_ID('tempdb..#validation_errors')  IS NOT NULL DROP TABLE #validation_errors;
        IF OBJECT_ID('tempdb..#products_with_code') IS NOT NULL DROP TABLE #products_with_code;
        IF OBJECT_ID('tempdb..#inserted_results')   IS NOT NULL DROP TABLE #inserted_results;

        SELECT
            'Failed'        AS Status,
            ERROR_MESSAGE() AS ErrorMessage,
            ERROR_NUMBER()  AS ErrorNumber,
            ERROR_LINE()    AS ErrorLine;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_GetProductRecords]
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- NOTE: must NOT use a bare `SELECT *` here — uom_master is joined
        -- twice (um for the purchase UOM, cuom for the conversion unit), and
        -- node-mssql silently collapses same-named duplicate columns
        -- (uom_name, uom_code, uom_class, ...) into arrays rather than erroring,
        -- which would corrupt every existing consumer expecting a plain string.
        -- pm.*/cm.*/scm.*/um.* reproduces exactly what the old bare `SELECT *`
        -- returned (same 4 tables, no cuom.* mixed in); only the two aliased
        -- cuom columns are new.
        SELECT pm.*, cm.*, scm.*, um.*,
               cuom.uom_name AS con_uom_name,
               cuom.uom_code AS con_uom_code,
               ah.head_name  AS account_head_name,
               ah.head_path  AS account_head_path
        FROM product_master pm
        INNER JOIN category_master cm ON pm.cat_sno = cm.cat_sno
        INNER JOIN subcategory_master scm ON scm.subcat_sno = pm.subcat_sno
        INNER JOIN uom_master um ON um.uom_sno = pm.uom_sno
        LEFT JOIN uom_master cuom ON cuom.uom_sno = pm.prod_uom_con_uom_sno
        LEFT JOIN acct_account_head ah ON ah.head_sno = pm.account_head_sno
        WHERE prod_active = 'Y'
        ORDER BY prod_sno;
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- sql/89: the supplier portal's "Purchase Orders" page showed wrong amounts, blank item names, and could list unapproved POs.
--
-- 1) WRONG AMOUNTS. sp_nt_GetPODetailForSupplier returned po_item_details.net_cost as the line "Amount" (and the page summed it into
--    "Order value" / "Grand total"). That column is not one thing: on regular PO lines it holds the GST AMOUNT (500 x Rs 700 at 12% GST
--    -> net_cost 42,000, total_cost 392,000), on Service PO lines it holds the total incl. GST (35,000 + 12% -> net_cost 39,200,
--    total_cost 35,000). On Dev that made 59 of 159 active lines show the tax instead of the amount. total_cost is not reliable either
--    (15 lines). So the amounts are now COMPUTED from the line's own components, the same for every PO:
--        taxable = qty x unit price x (1 - discount%)      gst = taxable x GST%      total = taxable + gst     (each rounded to paise)
--    On Dev this equals a stored incl-GST column on all 159 lines. The item keys the page already reads (ordered_qty, unit_price,
--    total_amount, ...) keep their names - total_amount is now the line total incl. GST - and discount_pct / tax_pct / taxable_amount /
--    tax_amount are added so the page can show how the amount is made up.
--
-- 2) BLANK NAMES. po_item_details.prod_name / unit_name are NULL on 60 of 109 regular lines (the PO was saved with the product id only).
--    The detail now falls back to product_master / uom_master, exactly as the GRN and gate-entry procedures already do.
--
-- 3) UNAPPROVED POs. The list showed every active PO of the supplier whatever its status, so a PO still waiting for approval
--    (status 'P', e.g. a Service PO in workflow) was shown as "issued" and could be accepted. The list, the detail and Accept now
--    require status 'A' (approved). The list also accepts is_active 'Y' or '1' like the detail already did.
--
-- Re-runnable.  Rollback: sql/backups/supplier_po_page_2026-11-05_ROLLBACK.sql (the three procedures exactly as they were).

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPOsForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @kyc_basic_info_sno INT = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');

    SELECT
        p.po_basic_sno,
        p.po_df_no                              AS po_no,
        CONVERT(VARCHAR(10), p.po_date, 120)     AS po_date,
        CONVERT(VARCHAR(10), p.required_date,120) AS required_date,
        p.delivery_address,
        p.status,
        p.supplier_ack_status,
        CONVERT(VARCHAR(30), p.supplier_ack_date, 120) AS supplier_ack_date,
        c.com_name                              AS com_name,
        (
            SELECT COUNT(*)
            FROM dbo.nt_dispatch_slip d
            WHERE d.po_basic_sno = p.po_basic_sno
        )                                        AS dispatch_count
    FROM dbo.po_request_info p
    LEFT JOIN dbo.company_master c ON c.com_sno = p.com_sno
    WHERE p.is_active IN ('Y','1')
      AND p.status = 'A'                        -- approved POs only: a PO still in approval is not "issued" to the supplier yet
      AND p.vendor_sno = @kyc_basic_info_sno
    ORDER BY p.po_basic_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPODetailForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @kyc_basic_info_sno INT = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');
    DECLARE @po_basic_sno       INT = JSON_VALUE(@jsonInput, '$.po_basic_sno');

    SELECT
        p.po_basic_sno,
        p.po_df_no                              AS po_no,
        CONVERT(VARCHAR(10), p.po_date, 120)     AS po_date,
        CONVERT(VARCHAR(10), p.required_date,120) AS required_date,
        COALESCE(NULLIF(LTRIM(RTRIM(p.delivery_address)), ''),
                 NULLIF(LTRIM(RTRIM(addr.branch_address)), ''),
                 NULLIF(LTRIM(RTRIM(addr.company_address)), '')) AS delivery_address,
        p.terms_conditions,
        p.purpose,
        p.status,
        p.supplier_ack_status,
        CONVERT(VARCHAR(30), p.supplier_ack_date, 120) AS supplier_ack_date,
        p.po_pdf_url,
        c.com_name                              AS com_name,
        k.company_name                          AS vendor_name,
        (
            SELECT
                i.po_item_sno,
                i.prod_sno,
                COALESCE(NULLIF(LTRIM(RTRIM(i.prod_name)), ''), pm.prod_name, svcm1.service_name) AS prod_name,
                i.specification,
                i.qty                                                          AS ordered_qty,
                COALESCE(NULLIF(LTRIM(RTRIM(i.unit_name)), ''), um.uom_name)   AS unit_name,
                i.agreed_unit_price                                            AS unit_price,
                ISNULL(i.discount_pct, 0)                                      AS discount_pct,
                ISNULL(i.tax_pct, 0)                                           AS tax_pct,
                amt.taxable_amount,
                amt.tax_amount,
                amt.taxable_amount + amt.tax_amount                            AS total_amount
            FROM dbo.po_item_details i
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = i.prod_sno
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = i.service_sno
            LEFT JOIN dbo.uom_master     um ON um.uom_sno  = i.unit
            CROSS APPLY (
                SELECT CAST(ROUND(ISNULL(i.qty, 0) * ISNULL(i.agreed_unit_price, 0) * (1 - ISNULL(i.discount_pct, 0) / 100.0), 2) AS DECIMAL(18,2)) AS taxable_amount
            ) b
            CROSS APPLY (
                SELECT b.taxable_amount,
                       CAST(ROUND(b.taxable_amount * ISNULL(i.tax_pct, 0) / 100.0, 2) AS DECIMAL(18,2)) AS tax_amount
            ) amt
            WHERE i.po_basic_sno = p.po_basic_sno
              AND i.is_active IN ('Y','1')
            ORDER BY i.po_item_sno
            FOR JSON PATH
        )                                        AS items
    FROM dbo.po_request_info p
    LEFT JOIN dbo.company_master c   ON c.com_sno  = p.com_sno
    LEFT JOIN dbo.kyc_basic_info k   ON k.kyc_basic_info_sno = p.vendor_sno
    OUTER APPLY (
        SELECT TOP 1 v.branch_address, v.company_address
        FROM dbo.vw_ActiveDeptRecords v
        WHERE v.brn_sno = p.brn_sno AND v.dept_sno = p.dept_sno
    ) addr
    WHERE p.is_active IN ('Y','1')
      AND p.status = 'A'
      AND p.po_basic_sno = @po_basic_sno
      AND p.vendor_sno = @kyc_basic_info_sno;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- PR Tracking — show the PO-approval stage and WHO everyone is, end to end.
-- Database : Non_Trade (re-runnable; same objects exist in Non_Trade)
--
-- Request (2026-09-24): once a PR is raised the requester should see what stage
-- it is at, who has approved it (with their comment), and the approvals still
-- to come — through PO raised, Gate Entry and GRN.
--
-- What sql/29 + sql/30 already gave the timeline: the PR's own approval chain
-- and history (with comments), and the Quotation / PO / Dispatch / Gate Entry /
-- GRN / Inventory rows. What was missing:
--
--   1. The approval that sits BETWEEN "PR approved" and "PO raised". In this
--      system a PO is not approved on its own: the Purchase team selects a
--      supplier quotation and THAT goes through an approval chain
--      (supplier_quotation_info.workflow_types_id -> workflow_stage), and on
--      the last approval sp_nt_ApproveSupplierQuotation creates the PO
--      (history row PO_CREATED, "PO STPL… auto-generated"). The timeline showed
--      only raw quotation history rows — no chain, no "pending with", no names.
--      -> new RS14 (stage chain per quotation workflow) + names on RS2/RS3.
--
--   2. Names. RS12/RS13 resolved approver names through vw_verified_employees
--      only, so a NON-STAFF approver (e.g. ED001 on the KYC/PO workflows) showed
--      as a bare code. Every name now resolves staff first, then
--      nt_nonstaff_login.full_name (same COALESCE as sql/33). Gate-entry /
--      GRN / PO-history actors get names too.
--
--   3. The list screens ("My Requests" / "Team / Org View") said "PR approval
--      pending" with the approver's name only while the PR itself was pending.
--      Once the PR was approved and the quotation was waiting on an approver
--      the row just said "Purchase Quotation" with nobody named. It now says
--      "PO Approval" and "with <approver>".
--
-- All names come from ONE small temp table (#people) filled once per call,
-- rather than joining the cross-database vw_verified_employees view in every
-- result set.
--
-- Result-set order of sp_nt_GetPRTrackingTimeline is APPENDED to, never
-- reordered: RS1..RS13 keep their positions (columns are only added), RS14 =
-- quotation approval chains, RS15 = PR core row. The Node service destructures
-- by position, so it must be updated together with this file.
--
-- Only objects this feature created are touched (CREATE OR ALTER). Nothing the
-- approval / PO procedures depend on changes.
-- ============================================================

-- ── 1. sp_nt_GetPRTrackingTimeline ──────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPRTrackingTimeline
    @pr_no VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @base_pr_no VARCHAR(20) =
        LEFT(@pr_no, CASE WHEN CHARINDEX('/', @pr_no) > 0 THEN CHARINDEX('/', @pr_no) - 1 ELSE LEN(@pr_no) END);

    DECLARE @pr_basic_sno INT, @workflow_types_id INT;
    SELECT @pr_basic_sno = pr_basic_sno, @workflow_types_id = workflow_types_id
    FROM dbo.pr_basic_info
    WHERE pr_no = @base_pr_no AND is_active = 'Y';

    IF @pr_basic_sno IS NULL
    BEGIN
        SELECT CAST(NULL AS INT) AS pr_basic_sno WHERE 1 = 0;
        RETURN;
    END

    DECLARE @poIds TABLE (po_basic_sno INT PRIMARY KEY);
    INSERT INTO @poIds (po_basic_sno)
    SELECT po_basic_sno FROM dbo.po_request_info WHERE pr_basic_sno = @pr_basic_sno;

    -- Workflow types whose stage chains the caller needs: the PR's own, plus every
    -- one a quotation of this PR was routed through.
    DECLARE @sqWorkflows TABLE (workflow_types_id INT PRIMARY KEY);
    INSERT INTO @sqWorkflows (workflow_types_id)
    SELECT DISTINCT workflow_types_id
    FROM dbo.supplier_quotation_info
    WHERE pr_basic_sno = @pr_basic_sno AND workflow_types_id IS NOT NULL;

    -- ── #people: every person code that appears below -> a display name ───────
    -- COLLATE DATABASE_DEFAULT: temp tables take tempdb's collation, which can differ from this
    -- database's and would raise a collation-conflict error when joined to its columns.
    CREATE TABLE #codes (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY);
    INSERT INTO #codes (code)
    SELECT DISTINCT LTRIM(RTRIM(c)) FROM (
        SELECT created_by          AS c FROM dbo.pr_basic_info          WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT current_approver_id FROM dbo.pr_basic_info         WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT approver_ecno       FROM dbo.pr_history_data       WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT status_by           FROM dbo.pr_history_data       WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT JSON_VALUE(s.value, '$.approver_ecno')
              FROM dbo.workflow_stage ws
              CROSS APPLY OPENJSON(ws.stage_order_json) AS s
              WHERE ws.is_active = 'Y'
                AND (ws.workflow_types_id = @workflow_types_id
                     OR ws.workflow_types_id IN (SELECT workflow_types_id FROM @sqWorkflows))
        UNION SELECT created_by          FROM dbo.supplier_quotation_info WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT approver_ecno       FROM dbo.supplier_quotation_info WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT transferred_from    FROM dbo.supplier_quotation_info WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT transferred_to      FROM dbo.supplier_quotation_info WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT approver_ecno       FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT status_by           FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT selected_by         FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT transferred_from    FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT transferred_to      FROM dbo.supplier_quotation_history WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT current_approver_id FROM dbo.po_request_info       WHERE pr_basic_sno = @pr_basic_sno
        UNION SELECT approver_ecno       FROM dbo.po_history_data       WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
        UNION SELECT status_by           FROM dbo.po_history_data       WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
        UNION SELECT created_by          FROM dbo.nt_gate_entry         WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
        UNION SELECT receiver_ecno       FROM dbo.nt_gate_entry         WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
        UNION SELECT created_by          FROM dbo.grn_basic_info        WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
        UNION SELECT status_by           FROM dbo.grn_history_data      WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
    ) x
    WHERE c IS NOT NULL AND LTRIM(RTRIM(c)) <> '';

    CREATE TABLE #people (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY, name NVARCHAR(200) COLLATE DATABASE_DEFAULT NULL);
    INSERT INTO #people (code, name)
    SELECT c.code,
           MAX(COALESCE(NULLIF(LTRIM(RTRIM(e.ename)), ''), ns.full_name)) AS name
    FROM #codes c
    LEFT JOIN dbo.vw_verified_employees e ON e.ecno = c.code
    LEFT JOIN dbo.nt_nonstaff_login ns   ON ns.login_id = c.code
    GROUP BY c.code;

    -- RS1: PR header
    SELECT * FROM dbo.vw_PR_Basic_Info WHERE pr_basic_sno = @pr_basic_sno;

    -- RS2: Purchase Quotation header rows (+ supplier name, who submitted it, who it is with now)
    SELECT sq.*, pc.name AS created_by_name, pa.name AS approver_name, k.company_name AS vendor_name
    FROM dbo.supplier_quotation_info sq
    LEFT JOIN #people pc ON pc.code = sq.created_by
    LEFT JOIN #people pa ON pa.code = sq.approver_ecno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sq.vendor_sno
    WHERE sq.pr_basic_sno = @pr_basic_sno
    ORDER BY sq.created_date, sq.sq_basic_sno;

    -- RS3: Purchase Quotation history / audit trail (+ names)
    SELECT sqh.*, pb.name AS status_by_name, pa.name AS approver_name, pt.name AS transferred_to_name
    FROM dbo.supplier_quotation_history sqh
    LEFT JOIN #people pb ON pb.code = sqh.status_by
    LEFT JOIN #people pa ON pa.code = sqh.approver_ecno
    LEFT JOIN #people pt ON pt.code = sqh.transferred_to
    WHERE sqh.pr_basic_sno = @pr_basic_sno
    ORDER BY sqh.sq_history_sno;

    -- RS4: PO header rows (+ supplier name, who it is with if still moving)
    SELECT po.*, pc.name AS current_approver_name, k.company_name AS vendor_name
    FROM dbo.po_request_info po
    LEFT JOIN #people pc ON pc.code = po.current_approver_id
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = po.vendor_sno
    WHERE po.pr_basic_sno = @pr_basic_sno
    ORDER BY po.po_date, po.po_basic_sno;

    -- RS5: PO history / audit trail (+ names)
    SELECT phd.*, pb.name AS status_by_name
    FROM dbo.po_history_data phd
    LEFT JOIN #people pb ON pb.code = phd.status_by
    WHERE phd.po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
    ORDER BY phd.po_history_sno;

    -- RS6: Supplier dispatch slips
    SELECT ds.*
    FROM dbo.nt_dispatch_slip ds
    WHERE ds.po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
    ORDER BY ds.created_at;

    -- RS7: Dispatch delivery lines
    SELECT dd.*
    FROM dbo.nt_dispatch_slip_delivery dd
    WHERE dd.dispatch_slip_sno IN (
        SELECT dispatch_slip_sno FROM dbo.nt_dispatch_slip
        WHERE po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
    )
    ORDER BY dd.created_at;

    -- RS8: Gate Entry (+ who received / logged it)
    SELECT ge.*, pr.name AS receiver_name, pc.name AS created_by_name
    FROM dbo.nt_gate_entry ge
    LEFT JOIN #people pr ON pr.code = ge.receiver_ecno
    LEFT JOIN #people pc ON pc.code = ge.created_by
    WHERE ge.po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
    ORDER BY ge.created_at;

    -- RS9: GRN header rows (+ who posted it, and the formatted GRN reference that
    -- nt_stock_movements.reference_no uses — see RS11)
    SELECT g.*,
           pc.name AS created_by_name,
           CASE WHEN g.grn_no IS NULL THEN NULL
                ELSE 'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-'
                     + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6)
           END AS grn_ref
    FROM dbo.grn_basic_info g
    LEFT JOIN #people pc ON pc.code = g.created_by
    WHERE g.po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
    ORDER BY g.created_date;

    -- RS10: GRN history / audit trail (+ names)
    SELECT gh.*, pb.name AS status_by_name
    FROM dbo.grn_history_data gh
    LEFT JOIN #people pb ON pb.code = gh.status_by
    WHERE gh.po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
    ORDER BY gh.status_at;

    -- RS11: Inventory movements realized from this PR's GRN(s) — "Received Stock"
    SELECT sm.*
    FROM dbo.nt_stock_movements sm
    WHERE sm.reference_no IN (
        SELECT 'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-'
                + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6)
        FROM dbo.grn_basic_info g
        WHERE g.po_basic_sno IN (SELECT po_basic_sno FROM @poIds)
          AND g.grn_no IS NOT NULL
    )
    ORDER BY sm.created_at;

    -- RS12: the PR's own approval stage chain, in order, with names
    SELECT
        CAST(s.[key] AS INT) + 1                    AS stage_no,
        JSON_VALUE(s.value, '$.stage')               AS stage_name,
        JSON_VALUE(s.value, '$.approver_ecno')       AS approver_ecno,
        p.name                                       AS approver_name,
        JSON_VALUE(s.value, '$.is_mandatory')        AS is_mandatory,
        JSON_VALUE(s.value, '$.required_approvals')  AS required_approvals
    FROM dbo.workflow_stage ws
    CROSS APPLY OPENJSON(ws.stage_order_json) AS s
    LEFT JOIN #people p ON p.code = JSON_VALUE(s.value, '$.approver_ecno')
    WHERE ws.workflow_types_id = @workflow_types_id
      AND ws.is_active = 'Y'
    ORDER BY stage_no;

    -- RS13: the PR's full ordered approval history — who, what, when, and the comment
    SELECT
        phd.pr_history_sno,
        phd.approver_ecno,
        phd.status_by,
        p.name AS status_by_name,
        phd.status,
        phd.status_date,
        phd.commends
    FROM dbo.pr_history_data phd
    LEFT JOIN #people p ON p.code = phd.status_by
    WHERE phd.pr_basic_sno = @pr_basic_sno
    ORDER BY phd.pr_history_sno;

    -- RS14 (new): the approval chain(s) the PR's quotations were routed through —
    -- this is the "PO approval": the last approver's sign-off raises the PO.
    SELECT
        ws.workflow_types_id,
        CAST(s.[key] AS INT) + 1                    AS stage_no,
        JSON_VALUE(s.value, '$.stage')               AS stage_name,
        JSON_VALUE(s.value, '$.approver_ecno')       AS approver_ecno,
        p.name                                       AS approver_name,
        JSON_VALUE(s.value, '$.can_forward')         AS can_forward
    FROM dbo.workflow_stage ws
    CROSS APPLY OPENJSON(ws.stage_order_json) AS s
    LEFT JOIN #people p ON p.code = JSON_VALUE(s.value, '$.approver_ecno')
    WHERE ws.workflow_types_id IN (SELECT workflow_types_id FROM @sqWorkflows)
      AND ws.is_active = 'Y'
    ORDER BY ws.workflow_types_id, stage_no;

    -- RS15 (new): the PR row itself — status and who it is with RIGHT NOW
    SELECT
        pb.pr_basic_sno, pb.pr_no, pb.status, pb.workflow_types_id,
        pb.current_approver_id, pa.name AS current_approver_name,
        pb.created_by, pc.name AS created_by_name, pb.created_date
    FROM dbo.pr_basic_info pb
    LEFT JOIN #people pa ON pa.code = pb.current_approver_id
    LEFT JOIN #people pc ON pc.code = pb.created_by
    WHERE pb.pr_basic_sno = @pr_basic_sno;

    DROP TABLE #people;
    DROP TABLE #codes;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 2. sp_nt_GetMyPRTracking ────────────────────────────────────────────────
-- Same columns as before. New: while the PR is approved but its quotation is
-- waiting on an approver, current_stage = 'PO Approval' and current_approver_*
-- name that approver (previously "Purchase Quotation", nobody named). Names now
-- fall back to nt_nonstaff_login.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetMyPRTracking
    @ecno VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;

    ;WITH PRList AS (
        SELECT
            pbf.pr_basic_sno,
            pbf.pr_no,
            pbf.status                 AS pr_status,
            pbf.purpose,
            pbf.required_date,
            pbf.created_date,
            vadr.com_name, vadr.div_name, vadr.brn_name, vadr.dept_name,
            COALESCE(pbf.current_approver_id,
                     CASE WHEN po.po_basic_sno IS NULL THEN sqa.approver_ecno END) AS current_approver_id,
            sq.sq_basic_sno,
            sq.status                  AS quotation_status,
            po.po_basic_sno,
            po.status                  AS po_status,
            po.supplier_ack_status,
            po.po_pdf_url,
            ds.dispatch_slip_sno,
            ge.gate_entry_sno,
            ge.status                  AS gate_entry_status,
            grn.grn_basic_sno,
            grn.status                 AS grn_status,
            CASE
                WHEN grn.grn_basic_sno IS NOT NULL AND grn.status IN ('Received', 'Partial') THEN 'Received Stock'
                WHEN grn.grn_basic_sno IS NOT NULL                                            THEN 'GRN'
                WHEN ge.gate_entry_sno IS NOT NULL                                             THEN 'Gate Entry'
                WHEN ds.dispatch_slip_sno IS NOT NULL                                          THEN 'Dispatched'
                WHEN po.po_basic_sno IS NOT NULL AND po.status = 'A'                           THEN 'PO Sent / In Transit'
                WHEN po.po_basic_sno IS NOT NULL                                               THEN 'PO Approval'
                WHEN sqa.approver_ecno IS NOT NULL                                             THEN 'PO Approval'
                WHEN sq.sq_basic_sno IS NOT NULL                                               THEN 'Purchase Quotation'
                WHEN pbf.status = 'A'                                                          THEN 'PR Approved — Awaiting Quotation/PO'
                WHEN pbf.status = 'R'                                                          THEN 'PR Rejected'
                ELSE 'PR Approval Pending'
            END AS current_stage
        FROM dbo.pr_basic_info pbf
        INNER JOIN dbo.vw_ActiveDeptRecords vadr
            ON pbf.brn_sno = vadr.brn_sno AND pbf.dept_sno = vadr.dept_sno
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.supplier_quotation_info
            WHERE pr_basic_sno = pbf.pr_basic_sno ORDER BY sq_basic_sno DESC
        ) sq
        OUTER APPLY (
            SELECT TOP 1 approver_ecno FROM dbo.supplier_quotation_info
            WHERE pr_basic_sno = pbf.pr_basic_sno AND status = 'P' AND approver_ecno IS NOT NULL
            ORDER BY sq_basic_sno DESC
        ) sqa
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.po_request_info
            WHERE pr_basic_sno = pbf.pr_basic_sno ORDER BY po_basic_sno DESC
        ) po
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.nt_dispatch_slip
            WHERE po_basic_sno = po.po_basic_sno ORDER BY dispatch_slip_sno DESC
        ) ds
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.nt_gate_entry
            WHERE po_basic_sno = po.po_basic_sno ORDER BY gate_entry_sno DESC
        ) ge
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.grn_basic_info
            WHERE po_basic_sno = po.po_basic_sno ORDER BY grn_basic_sno DESC
        ) grn
        WHERE pbf.created_by = @ecno AND pbf.is_active = 'Y'
    )
    SELECT
        r.*,
        COALESCE(NULLIF(LTRIM(RTRIM(ea.ename)), ''), nsa.full_name) AS current_approver_name
    FROM PRList r
    LEFT JOIN dbo.vw_verified_employees ea ON ea.ecno = r.current_approver_id
    LEFT JOIN dbo.nt_nonstaff_login nsa    ON nsa.login_id = r.current_approver_id
    ORDER BY r.created_date DESC, r.pr_basic_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 3. sp_nt_GetOrgPRTracking ───────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetOrgPRTracking
    @com_sno  INT,
    @div_sno  INT = NULL,
    @brn_sno  INT = NULL,
    @dept_sno INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    ;WITH PRList AS (
        SELECT
            pbf.pr_basic_sno,
            pbf.pr_no,
            pbf.status                 AS pr_status,
            pbf.purpose,
            pbf.required_date,
            pbf.created_date,
            pbf.created_by,
            vve.ename                  AS created_by_name,
            COALESCE(pbf.current_approver_id,
                     CASE WHEN po.po_basic_sno IS NULL THEN sqa.approver_ecno END) AS current_approver_id,
            vadr.com_name, vadr.div_name, vadr.brn_name, vadr.dept_name,
            sq.sq_basic_sno,
            sq.status                  AS quotation_status,
            po.po_basic_sno,
            po.status                  AS po_status,
            po.supplier_ack_status,
            ds.dispatch_slip_sno,
            ge.gate_entry_sno,
            ge.status                  AS gate_entry_status,
            grn.grn_basic_sno,
            grn.status                 AS grn_status,
            CASE
                WHEN grn.grn_basic_sno IS NOT NULL AND grn.status IN ('Received', 'Partial') THEN 'Received Stock'
                WHEN grn.grn_basic_sno IS NOT NULL                                            THEN 'GRN'
                WHEN ge.gate_entry_sno IS NOT NULL                                             THEN 'Gate Entry'
                WHEN ds.dispatch_slip_sno IS NOT NULL                                          THEN 'Dispatched'
                WHEN po.po_basic_sno IS NOT NULL AND po.status = 'A'                           THEN 'PO Sent / In Transit'
                WHEN po.po_basic_sno IS NOT NULL                                               THEN 'PO Approval'
                WHEN sqa.approver_ecno IS NOT NULL                                             THEN 'PO Approval'
                WHEN sq.sq_basic_sno IS NOT NULL                                               THEN 'Purchase Quotation'
                WHEN pbf.status = 'A'                                                          THEN 'PR Approved — Awaiting Quotation/PO'
                WHEN pbf.status = 'R'                                                          THEN 'PR Rejected'
                ELSE 'PR Approval Pending'
            END AS current_stage
        FROM dbo.pr_basic_info pbf
        INNER JOIN dbo.vw_ActiveDeptRecords vadr
            ON pbf.brn_sno = vadr.brn_sno AND pbf.dept_sno = vadr.dept_sno
        INNER JOIN dbo.vw_verified_employees vve
            ON pbf.created_by = vve.ecno
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.supplier_quotation_info
            WHERE pr_basic_sno = pbf.pr_basic_sno ORDER BY sq_basic_sno DESC
        ) sq
        OUTER APPLY (
            SELECT TOP 1 approver_ecno FROM dbo.supplier_quotation_info
            WHERE pr_basic_sno = pbf.pr_basic_sno AND status = 'P' AND approver_ecno IS NOT NULL
            ORDER BY sq_basic_sno DESC
        ) sqa
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.po_request_info
            WHERE pr_basic_sno = pbf.pr_basic_sno ORDER BY po_basic_sno DESC
        ) po
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.nt_dispatch_slip
            WHERE po_basic_sno = po.po_basic_sno ORDER BY dispatch_slip_sno DESC
        ) ds
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.nt_gate_entry
            WHERE po_basic_sno = po.po_basic_sno ORDER BY gate_entry_sno DESC
        ) ge
        OUTER APPLY (
            SELECT TOP 1 * FROM dbo.grn_basic_info
            WHERE po_basic_sno = po.po_basic_sno ORDER BY grn_basic_sno DESC
        ) grn
        WHERE pbf.is_active = 'Y'
          AND pbf.com_sno  = @com_sno
          AND (@div_sno  IS NULL OR pbf.div_sno  = @div_sno)
          AND (@brn_sno  IS NULL OR pbf.brn_sno  = @brn_sno)
          AND (@dept_sno IS NULL OR pbf.dept_sno = @dept_sno)
    )
    SELECT
        r.*,
        COALESCE(NULLIF(LTRIM(RTRIM(ea.ename)), ''), nsa.full_name) AS current_approver_name
    FROM PRList r
    LEFT JOIN dbo.vw_verified_employees ea ON ea.ecno = r.current_approver_id
    LEFT JOIN dbo.nt_nonstaff_login nsa    ON nsa.login_id = r.current_approver_id
    WHERE r.current_stage NOT IN ('Received Stock', 'PR Rejected')
    ORDER BY r.created_date DESC, r.pr_basic_sno DESC;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- 147: Auto-approve a later stage whose approver already approved this PR in the same cycle.
-- Database: Non_Trade. Re-runnable. Rollback: sql/backups/approval_auto_skip_2026-11-02/sp_nt_PrApprovalAct.ROLLBACK.sql
--
-- Bug: stage 1's alternate is also stage 2's approver (e.g. workflow 19: NSU00002 / alt KTM1004 -> KTM1004).
--   KTM1004 approves stage 1 as alternate, the PR moves to stage 2 and KTM1004 has to approve it again.
-- Fix: after an approve, while the next required stage's approver already has an APPROVE row in this
--   cycle, that stage is approved automatically (logged as action APPROVE, acted_as 'AUTO', acted_by =
--   that stage's approver, plus a pr_history_data 'A' row) and the engine moves on. A send back or an
--   edit starts a new cycle, so everyone approves again after that.
-- ============================================================
-- ── 5. The engine ───────────────────────────────────────────────────────────
-- @jsonInput: {"pr_no":"PR2627..","action":"approve|reject|forward|send_back|edit|resubmit",
--              "approved_by":"<session ecno>","comments":"..",
--              "target_seq":2,            -- forward (later stage) / send_back (earlier stage that acted)
--              "target":"REQUESTER",      -- send_back to the person who raised it
--              "edits":{"purpose":"..","required_date":"2026-10-01","priority_sno":1,
--                       "items":[{"pr_item_sno":12,"qty":5,"est_cost":100}]}}
-- Real errors are THROWN (the old procedure returned an 'ERROR' row that the screen
-- read as success).
CREATE OR ALTER PROCEDURE dbo.sp_nt_PrApprovalAct
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    -- No XACT_ABORT: a validation THROW must leave the caller's transaction (if any)
    -- rollback-able to our savepoint instead of dooming it.

    IF ISJSON(@jsonInput) = 0
        THROW 52001, N'Invalid JSON payload.', 1;

    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @pr_in       VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.pr_no'))), ''),
            @action      VARCHAR(20)    = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action')))),
            @by          VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.approved_by'))), ''),
            @comments    NVARCHAR(1000) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.comments'))), ''),
            @target_seq  INT            = TRY_CAST(JSON_VALUE(@jsonInput, '$.target_seq') AS INT),
            @target      VARCHAR(30)    = UPPER(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.target'))), '')),
            @edits       NVARCHAR(MAX)  = JSON_QUERY(@jsonInput, '$.edits');

    IF @pr_in IS NULL THROW 52002, N'pr_no is required.', 1;
    IF @by IS NULL    THROW 52003, N'Approver EC number is required.', 1;
    IF @action IS NULL OR @action NOT IN ('approve','reject','forward','send_back','edit','resubmit')
        THROW 52004, N'Invalid action. Use approve | reject | forward | send_back | edit | resubmit.', 1;
    IF @action IN ('reject','send_back','edit') AND @comments IS NULL
        THROW 52008, N'A comment is required for this action.', 1;

    -- The approval screen lists a split PR as "PRxxxx/2"; the row itself is the base number.
    DECLARE @pr_no VARCHAR(30) = LEFT(@pr_in, CASE WHEN CHARINDEX('/', @pr_in) > 0 THEN CHARINDEX('/', @pr_in) - 1 ELSE LEN(@pr_in) END);

    DECLARE @pr_sno INT, @pr_status CHAR(1), @created_by VARCHAR(20), @mode VARCHAR(30), @wf INT, @cur_appr VARCHAR(20);
    DECLARE @inst INT, @stages NVARCHAR(MAX), @cycle INT, @cur INT, @ret INT, @await BIT, @since DATETIME, @istatus CHAR(1);
    DECLARE @stage NVARCHAR(MAX), @stage_name NVARCHAR(100), @primary VARCHAR(30), @esc_h INT, @role VARCHAR(10);
    DECLARE @ctx NVARCHAR(MAX);
    DECLARE @next INT, @next_appr VARCHAR(30), @result VARCHAR(20), @msg NVARCHAR(2048), @now DATETIME = GETDATE();
    DECLARE @before NVARCHAR(MAX), @after NVARCHAR(MAX), @hist_floor INT;

    BEGIN TRY
        IF @own_tran = 1
        BEGIN
            BEGIN TRAN;
        END
        ELSE
        BEGIN
            SAVE TRAN pr_approval_act;
        END

        SELECT @pr_sno = pr_basic_sno, @pr_status = status, @created_by = created_by,
               @mode = request_mode, @wf = workflow_types_id, @cur_appr = current_approver_id
        FROM dbo.pr_basic_info WITH (UPDLOCK)
        WHERE pr_no = @pr_no AND is_active = 'Y';

        IF @pr_sno IS NULL THROW 52005, N'Purchase Request not found or inactive.', 1;
        IF @pr_status <> 'P' THROW 52009, N'This Purchase Request is no longer pending approval.', 1;

        -- ── the approval instance (created by the trigger; rebuilt here for PRs raised before it existed)
        SELECT @inst = instance_id, @stages = stages_json, @cycle = cycle_no, @cur = current_seq, @ret = return_to_seq,
               @await = awaiting_requester, @since = current_since, @istatus = status
        FROM dbo.approval_instance WITH (UPDLOCK, HOLDLOCK)
        WHERE entity_type = 'PurchaseRequisition' AND entity_ref_id = @pr_sno;

        IF @inst IS NULL
        BEGIN
            -- Prefer the active chain; a workflow retired after this PR was raised still keeps its configured chain
            -- for the PR already in flight. Never invent a one-stage chain: that silently skipped later approvers.
            SELECT TOP 1 @stages = stage_order_json FROM dbo.workflow_stage
            WHERE workflow_types_id = @wf AND ISJSON(stage_order_json) = 1
            ORDER BY CASE WHEN is_active = 'Y' THEN 0 ELSE 1 END, stage_id;
            IF @stages IS NULL
                THROW 52006, N'No approval stages are configured for this requisition. Ask an administrator to check its workflow.', 1;

            SELECT TOP 1 @cur = CAST(s.[key] AS INT) FROM OPENJSON(@stages) s
            WHERE JSON_VALUE(s.value, '$.approver_ecno') = @cur_appr ORDER BY CAST(s.[key] AS INT);
            IF @cur IS NULL THROW 52007, N'Could not work out the current approval stage for this requisition.', 1;

            INSERT INTO dbo.approval_instance (entity_type, entity_ref_id, workflow_types_id, stages_json, cycle_no, current_seq, status, current_since)
            VALUES ('PurchaseRequisition', @pr_sno, @wf, @stages, 1, @cur, 'P', @now);
            SELECT @inst = SCOPE_IDENTITY(), @cycle = 1, @ret = NULL, @await = 0, @since = @now, @istatus = 'P';
        END

        IF @istatus <> 'P' THROW 52009, N'This Purchase Request is no longer pending approval.', 1;

        SET @stage = (SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@cur AS NVARCHAR(10)));
        SELECT @stage_name = JSON_VALUE(@stage, '$.stage'),
               @primary    = JSON_VALUE(@stage, '$.approver_ecno'),
               @esc_h      = ISNULL(TRY_CAST(JSON_VALUE(@stage, '$.escalation_hours') AS INT), 24);

        -- Self-heal: the PR was re-assigned outside the engine (manual SQL, an older screen).
        IF @await = 0 AND ISNULL(@primary, '') <> ISNULL(@cur_appr, '')
        BEGIN
            DECLARE @healed INT;
            SELECT TOP 1 @healed = CAST(s.[key] AS INT) FROM OPENJSON(@stages) s
            WHERE JSON_VALUE(s.value, '$.approver_ecno') = @cur_appr ORDER BY CAST(s.[key] AS INT);
            IF @healed IS NULL THROW 52007, N'The approval chain and the current approver are out of step; ask an administrator to check the workflow.', 1;
            SET @cur = @healed;
            SET @stage = (SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@cur AS NVARCHAR(10)));
            SELECT @stage_name = JSON_VALUE(@stage, '$.stage'), @primary = JSON_VALUE(@stage, '$.approver_ecno'),
                   @esc_h = ISNULL(TRY_CAST(JSON_VALUE(@stage, '$.escalation_hours') AS INT), 24);
            UPDATE dbo.approval_instance SET current_seq = @cur, current_since = @now, updated_at = @now WHERE instance_id = @inst;
            SET @since = @now;
        END

        -- ── who may act now
        IF @await = 1
        BEGIN
            IF @by <> @created_by
                THROW 52020, N'This requisition was sent back to the requester and is waiting for their correction.', 1;
            IF @action NOT IN ('edit','resubmit')
                THROW 52021, N'The requester can only edit or resubmit a requisition that was sent back.', 1;
            SET @role = 'REQUESTER';
        END
        ELSE
        BEGIN
            IF @action = 'resubmit'
                THROW 52022, N'Resubmit applies only to a requisition that was sent back to the requester.', 1;

            IF @by = @primary
                SET @role = 'PRIMARY';
            ELSE IF EXISTS (SELECT 1 FROM OPENJSON(@stage, '$.alternates') a WHERE a.value COLLATE DATABASE_DEFAULT = @by)
            BEGIN
                IF DATEDIFF(MINUTE, @since, @now) >= @esc_h * 60
                    SET @role = 'ALTERNATE';
                ELSE
                BEGIN
                    SET @msg = CONCAT(N'You are the alternate approver for this stage. You can act once it has been pending for ',
                                      @esc_h, N' hours (from ', CONVERT(VARCHAR(16), DATEADD(HOUR, @esc_h, @since), 120), N').');
                    THROW 52023, @msg, 1;
                END
            END
            ELSE
            BEGIN
                SET @msg = CONCAT(N'User ', @by, N' is not the current approver (expected ', ISNULL(@primary, N'-'), N').');
                THROW 52024, @msg, 1;
            END
        END

        SELECT @ctx = context_json FROM dbo.fn_pr_approval_context(@pr_sno);

        -- ════════ APPROVE ════════
        IF @action = 'approve'
        BEGIN
            SET @next = CASE WHEN @ret IS NOT NULL THEN @ret
                             ELSE dbo.fn_approval_next_seq(@stages, @cur, @ctx) END;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'APPROVE', @cur, @next, @stage_name, @by, @role, @comments);

            IF @ret IS NULL
                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
                SELECT @inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SKIP', CAST(s.[key] AS INT), JSON_VALUE(s.value, '$.stage'), @by, 'SYSTEM',
                       N'Not required - approval condition not met'
                FROM OPENJSON(@stages) s
                WHERE CAST(s.[key] AS INT) > @cur AND (@next IS NULL OR CAST(s.[key] AS INT) < @next);

            INSERT INTO dbo.pr_history_data (pr_basic_sno, pr_edit_data, workflow_types_id, approver_ecno, status, status_by, status_date, commends, is_active, pr_no)
            VALUES (@pr_sno, NULL, NULL, @primary, 'A', @by, @now, LEFT(@comments, 250), 'Y', @pr_no);

            -- Auto-approve: the next stage's approver already approved in this cycle (typically as the
            -- alternate of an earlier stage), so they are not asked a second time.
            DECLARE @auto_appr VARCHAR(30), @auto_from INT, @auto_prev_seq INT, @auto_prev_as VARCHAR(10), @auto_note NVARCHAR(500);
            WHILE @next IS NOT NULL
            BEGIN
                SELECT @auto_appr = NULL, @auto_prev_seq = NULL, @auto_prev_as = NULL;
                SET @auto_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@next AS NVARCHAR(10)));
                IF @auto_appr IS NULL BREAK;
                SELECT TOP 1 @auto_prev_seq = l.from_seq, @auto_prev_as = l.acted_as
                FROM dbo.approval_action_log l
                WHERE l.instance_id = @inst AND l.cycle_no = @cycle AND l.action = 'APPROVE'
                  AND l.acted_by = @auto_appr AND ISNULL(l.acted_as, '') <> 'AUTO'
                ORDER BY l.log_id DESC;
                IF @auto_prev_seq IS NULL BREAK;

                SET @auto_from = @next;
                SET @next = dbo.fn_approval_next_seq(@stages, @auto_from, @ctx);
                SET @auto_note = CONCAT(N'Auto-approved - already approved at stage ', @auto_prev_seq + 1,
                                        CASE WHEN @auto_prev_as = 'ALTERNATE' THEN N' as alternate' ELSE N'' END);

                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, comments)
                VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'APPROVE', @auto_from, @next,
                        JSON_VALUE((SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@auto_from AS NVARCHAR(10))), '$.stage'),
                        @auto_appr, 'AUTO', @auto_note);

                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
                SELECT @inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SKIP', CAST(s.[key] AS INT), JSON_VALUE(s.value, '$.stage'), @auto_appr, 'SYSTEM',
                       N'Not required - approval condition not met'
                FROM OPENJSON(@stages) s
                WHERE CAST(s.[key] AS INT) > @auto_from AND (@next IS NULL OR CAST(s.[key] AS INT) < @next);

                INSERT INTO dbo.pr_history_data (pr_basic_sno, pr_edit_data, workflow_types_id, approver_ecno, status, status_by, status_date, commends, is_active, pr_no)
                VALUES (@pr_sno, NULL, NULL, @auto_appr, 'A', @auto_appr, @now, LEFT(@auto_note, 250), 'Y', @pr_no);
            END

            IF @next IS NULL
            BEGIN
                UPDATE dbo.approval_instance SET status = 'A', current_seq = NULL, return_to_seq = NULL, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = NULL, status = 'A' WHERE pr_basic_sno = @pr_sno;
                SET @next_appr = NULL;
            END
            ELSE
            BEGIN
                SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@next AS NVARCHAR(10)));
                IF @next_appr IS NULL THROW 52011, N'The next approval stage has no approver configured.', 1;
                UPDATE dbo.approval_instance SET current_seq = @next, return_to_seq = NULL, current_since = @now, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
            END
            SET @result = 'SUCCESS';
        END

        -- ════════ REJECT ════════
        ELSE IF @action = 'reject'
        BEGIN
            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'REJECT', @cur, @stage_name, @by, @role, @comments);

            INSERT INTO dbo.pr_history_data (pr_basic_sno, pr_edit_data, workflow_types_id, approver_ecno, status, status_by, status_date, commends, is_active, pr_no)
            VALUES (@pr_sno, NULL, NULL, @primary, 'R', @by, @now, LEFT(@comments, 250), 'Y', @pr_no);

            UPDATE dbo.approval_instance SET status = 'R', current_seq = NULL, return_to_seq = NULL, updated_at = @now WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET status = 'R', current_approver_id = NULL WHERE pr_basic_sno = @pr_sno;
            SET @result = 'REJECTED';
        END

        -- ════════ FORWARD (jump to a later stage, even one the rules did not require) ════════
        ELSE IF @action = 'forward'
        BEGIN
            IF ISNULL(JSON_VALUE(@stage, '$.can_forward'), 'N') <> 'Y'
                THROW 52030, N'This stage is not allowed to forward.', 1;
            IF @target_seq IS NULL OR @target_seq <= @cur
                THROW 52031, N'Choose a later stage to forward to.', 1;

            SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@target_seq AS NVARCHAR(10)));
            IF @next_appr IS NULL THROW 52032, N'That stage does not exist or has no approver.', 1;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'FORWARD', @cur, @target_seq, @stage_name, @by, @role, @next_appr, @comments);

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments)
            SELECT @inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SKIP', CAST(s.[key] AS INT), JSON_VALUE(s.value, '$.stage'), @by, 'SYSTEM',
                   N'Bypassed - forwarded past this stage'
            FROM OPENJSON(@stages) s
            WHERE CAST(s.[key] AS INT) > @cur AND CAST(s.[key] AS INT) < @target_seq;

            UPDATE dbo.approval_instance SET current_seq = @target_seq, return_to_seq = NULL, current_since = @now, updated_at = @now WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
            SET @next = @target_seq;
            SET @result = 'FORWARDED';
        END

        -- ════════ SEND BACK (requester, or a stage that already acted in this cycle) ════════
        ELSE IF @action = 'send_back'
        BEGIN
            IF ISNULL(JSON_VALUE(@stage, '$.can_backward'), 'N') <> 'Y'
                THROW 52040, N'This stage is not allowed to send back.', 1;

            IF @target = 'REQUESTER'
            BEGIN
                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
                VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SEND_BACK', @cur, NULL, @stage_name, @by, @role, @created_by, @comments);

                UPDATE dbo.approval_instance SET awaiting_requester = 1, return_to_seq = @cur, current_since = @now, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = @created_by WHERE pr_basic_sno = @pr_sno;
                SET @next_appr = @created_by;
            END
            ELSE
            BEGIN
                IF @target_seq IS NULL OR @target_seq >= @cur
                    THROW 52041, N'Choose the requester or an earlier approver to send this back to.', 1;
                IF NOT EXISTS (SELECT 1 FROM dbo.approval_action_log
                               WHERE instance_id = @inst AND cycle_no = @cycle AND from_seq = @target_seq AND action IN ('APPROVE','FORWARD'))
                    THROW 52042, N'You can send back only to the requester or to an approver who has already acted on this requisition.', 1;

                SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@target_seq AS NVARCHAR(10)));

                INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
                VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'SEND_BACK', @cur, @target_seq, @stage_name, @by, @role, @next_appr, @comments);

                UPDATE dbo.approval_instance SET current_seq = @target_seq, return_to_seq = @cur, current_since = @now, updated_at = @now WHERE instance_id = @inst;
                UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
                SET @next = @target_seq;
            END
            SET @result = 'SENT_BACK';
        END

        -- ════════ RESUBMIT (requester, no changes) ════════
        ELSE IF @action = 'resubmit'
        BEGIN
            SET @next = ISNULL(@ret, @cur);
            SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = CAST(@next AS NVARCHAR(10)));

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'RESUBMIT', NULL, @next, @stage_name, @by, @role, @next_appr, @comments);

            UPDATE dbo.approval_instance SET awaiting_requester = 0, current_seq = @next, return_to_seq = NULL, current_since = @now, updated_at = @now WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;
            SET @result = 'RESUBMITTED';
        END

        -- ════════ EDIT VALUES (always restarts the approval) ════════
        ELSE IF @action = 'edit'
        BEGIN
            IF @role <> 'REQUESTER' AND ISNULL(JSON_VALUE(@stage, '$.can_edit_data'), 'N') <> 'Y'
                THROW 52050, N'This stage is not allowed to edit values.', 1;
            IF @mode = 'VENDOR_DRIVEN'
                THROW 52051, N'Editing values is not supported for vendor-driven requisitions yet.', 1;
            IF @edits IS NULL OR ISJSON(@edits) = 0
                THROW 52052, N'No edits were supplied.', 1;

            DECLARE @new_purpose VARCHAR(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@edits, '$.purpose'))), ''),
                    @new_req     DATE         = TRY_CAST(JSON_VALUE(@edits, '$.required_date') AS DATE),
                    @new_prio    INT          = TRY_CAST(JSON_VALUE(@edits, '$.priority_sno') AS INT);

            CREATE TABLE #edit_items (pr_item_sno INT PRIMARY KEY, qty DECIMAL(10,3) NULL, est_cost DECIMAL(10,3) NULL);
            INSERT INTO #edit_items (pr_item_sno, qty, est_cost)
            SELECT e.pr_item_sno, e.qty, e.est_cost
            FROM OPENJSON(@edits, '$.items') WITH (pr_item_sno INT '$.pr_item_sno', qty DECIMAL(10,3) '$.qty', est_cost DECIMAL(10,3) '$.est_cost') e
            WHERE e.pr_item_sno IS NOT NULL;

            IF EXISTS (SELECT 1 FROM #edit_items e
                       WHERE NOT EXISTS (SELECT 1 FROM dbo.pr_item_details i
                                         WHERE i.pr_item_sno = e.pr_item_sno AND i.pr_basic_sno = @pr_sno AND i.is_active = 'Y'))
                THROW 52053, N'One of the edited lines does not belong to this requisition.', 1;
            IF EXISTS (SELECT 1 FROM #edit_items WHERE qty <= 0 OR est_cost < 0)
                THROW 52054, N'Quantity must be greater than zero and cost cannot be negative.', 1;
            IF EXISTS (SELECT 1 FROM #edit_items e JOIN dbo.pr_item_details i ON i.pr_item_sno = e.pr_item_sno
                       WHERE ISNULL(e.qty, i.qty) * ISNULL(e.est_cost, i.est_cost) > 9999999)
                THROW 52055, N'A line total exceeds the allowed limit.', 1;
            IF @new_prio IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.priority_master WHERE priority_sno = @new_prio)
                THROW 52056, N'Unknown priority.', 1;

            SET @before = (SELECT
                              (SELECT purpose, required_date, priority_sno FROM dbo.pr_basic_info WHERE pr_basic_sno = @pr_sno FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS header,
                              (SELECT i.pr_item_sno, i.qty, i.est_cost, i.total_cost FROM dbo.pr_item_details i
                               WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y' FOR JSON PATH) AS items,
                              (SELECT amount FROM dbo.fn_pr_approval_context(@pr_sno)) AS amount
                           FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);

            UPDATE dbo.pr_basic_info
            SET purpose = ISNULL(@new_purpose, purpose), required_date = ISNULL(@new_req, required_date),
                priority_sno = ISNULL(@new_prio, priority_sno), modified_by = @by, modified_date = CAST(@now AS DATE)
            WHERE pr_basic_sno = @pr_sno;

            UPDATE i
            SET qty = ISNULL(e.qty, i.qty), est_cost = ISNULL(e.est_cost, i.est_cost),
                total_cost = ROUND(ISNULL(e.qty, i.qty) * ISNULL(e.est_cost, i.est_cost), 3),
                modified_by = @by, modified_date = CAST(@now AS DATE)
            FROM dbo.pr_item_details i JOIN #edit_items e ON e.pr_item_sno = i.pr_item_sno
            WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y';

            SET @after = (SELECT
                              (SELECT purpose, required_date, priority_sno FROM dbo.pr_basic_info WHERE pr_basic_sno = @pr_sno FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS header,
                              (SELECT i.pr_item_sno, i.qty, i.est_cost, i.total_cost FROM dbo.pr_item_details i
                               WHERE i.pr_basic_sno = @pr_sno AND i.is_active = 'Y' FOR JSON PATH) AS items,
                              (SELECT amount FROM dbo.fn_pr_approval_context(@pr_sno)) AS amount
                           FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            DROP TABLE #edit_items;

            IF @before = @after
                THROW 52057, N'Nothing was changed, so the approval was not restarted.', 1;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, from_seq, stage_name, acted_by, acted_as, comments, before_json, after_json)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle, 'EDIT', @cur, @stage_name, @by, @role, @comments, @before, @after);

            -- restart: fresh cycle from stage 1 on the current workflow definition
            DECLARE @fresh NVARCHAR(MAX) = (SELECT TOP 1 stage_order_json FROM dbo.workflow_stage
                                            WHERE workflow_types_id = @wf AND is_active = 'Y' AND ISJSON(stage_order_json) = 1 ORDER BY stage_id);
            IF @fresh IS NOT NULL SET @stages = @fresh;
            SET @next_appr = (SELECT JSON_VALUE(s.value, '$.approver_ecno') FROM OPENJSON(@stages) s WHERE s.[key] = '0');
            IF @next_appr IS NULL THROW 52011, N'The first approval stage has no approver configured.', 1;
            SET @hist_floor = ISNULL((SELECT MAX(pr_history_sno) FROM dbo.pr_history_data WHERE pr_basic_sno = @pr_sno), 0);

            UPDATE dbo.approval_instance
            SET stages_json = @stages, cycle_no = @cycle + 1, current_seq = 0, return_to_seq = NULL, awaiting_requester = 0,
                status = 'P', current_since = @now, history_floor = @hist_floor, updated_at = @now
            WHERE instance_id = @inst;
            UPDATE dbo.pr_basic_info SET current_approver_id = @next_appr WHERE pr_basic_sno = @pr_sno;

            INSERT INTO dbo.approval_action_log (instance_id, entity_type, entity_ref_id, cycle_no, action, to_seq, stage_name, acted_by, acted_as, target_ecno, comments)
            VALUES (@inst, 'PurchaseRequisition', @pr_sno, @cycle + 1, 'RESTART', 0, JSON_VALUE((SELECT s.value FROM OPENJSON(@stages) s WHERE s.[key] = '0'), '$.stage'),
                    @by, 'SYSTEM', @next_appr, N'Approval restarted from the first stage after values were edited');
            SET @next = 0;
            SET @result = 'EDITED';
        END

        IF @own_tran = 1 COMMIT TRAN;

        SELECT @result                                AS result,
               @pr_no                                 AS pr_no,
               @by                                    AS approved_by,
               @now                                   AS approved_on,
               1                                      AS stages_processed,
               CASE WHEN @result = 'REJECTED' THEN NULL
                    ELSE ISNULL(@next_appr, 'FINAL_STAGE') END AS next_approver,
               CAST(NULL AS VARCHAR(200))             AS next_condition,
               CAST(NULL AS CHAR(1))                  AS next_can_forward,
               @pr_sno                                AS pr_basic_sno,
               @mode                                  AS request_mode,
               @next                                  AS next_seq,
               @role                                  AS acted_as;
    END TRY
    BEGIN CATCH
        IF OBJECT_ID('tempdb..#edit_items') IS NOT NULL DROP TABLE #edit_items;
        IF @own_tran = 1
        BEGIN
            IF XACT_STATE() <> 0 ROLLBACK TRAN;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRAN pr_approval_act;      -- undo only our own writes; the caller decides the rest
        END;
        THROW;
    END CATCH
END
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- 160: Quotation approval (sp_nt_ApproveSupplierQuotation) - build the PO from the QUOTATION's own organisation.
--
-- Bug (2026-11-11, KTM1006 approving PR26270099, quotations 7077/7078): "Unable to resolve PO prefix
-- (company/division/branch)." The proc loaded company/division from the PR (pr.com_sno/pr.div_sno) but branch/department
-- from the quotation (sq.brn_sno/sq.dept_sno). Since the buyer may raise a quotation under a different billing scope than
-- the PR (PR = 1/16/8/18 It-Hardware, quotation = 1/1/1/1), that mix was 1/16/1/1 - a combination that does not exist in
-- vw_ActiveDeptRecords - so the prefix came back NULL and the final approval died. Quotations whose PR and billing scope
-- match (e.g. 40/41/42) were unaffected.
--
-- Fix: company/division now come from the quotation (sq.com_sno/sq.div_sno), falling back to the PR's when the quotation
-- has none (old rows). Applied in the two places that mix them: the @com_sno/@div_sno load (drives the PO-number prefix)
-- and the po_request_info INSERT (po.com_sno/po.div_sno + the default-terms lookup), so the PO header, its number and its
-- terms all describe the same organisation. Nothing else in the proc changed. Re-runnable (CREATE OR ALTER).
-- Previous live definition: sql/backups/approve_quotation_org_2026-11-11/live_sp_nt_ApproveSupplierQuotation.sql
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproveSupplierQuotation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        ------------------------------------------------------------------
        -- 1. Validate input
        ------------------------------------------------------------------
        IF ISJSON(@jsonInput) = 0
        BEGIN
            RAISERROR('Invalid JSON format for @jsonInput', 16, 1);
            RETURN;
        END

        DECLARE @sq_basic_sno    INT            = TRY_CAST(JSON_VALUE(@jsonInput, '$.sq_basic_sno') AS INT),
                @pr_no           VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.pr_no'))), ''),
                @comments        VARCHAR(1000)  = JSON_VALUE(@jsonInput, '$.comments'),
                @approval_stages NVARCHAR(MAX)  = JSON_QUERY(@jsonInput, '$.approval_stages'),
                @approved_by     VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.approved_by'))), ''),
                @action          VARCHAR(30)    = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action'))));

        -- kept from the Non_Trade version (2026-10-13 hotfix): the approval screen may send forward_to / backward_to
        -- instead of transfer_to_ecno. Superset of the Dev behaviour.
        DECLARE @transfer_to VARCHAR(30) = COALESCE(
            CASE @action
                WHEN 'forward'  THEN NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.forward_to'))), '')
                WHEN 'backward' THEN NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.backward_to'))), '')
            END,
            NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.transfer_to_ecno'))), ''));

        IF @sq_basic_sno IS NULL
        BEGIN
            RAISERROR('sq_basic_sno is required.', 16, 1);
            RETURN;
        END

        IF @action IS NULL OR @action NOT IN ('approve', 'reject', 'forward', 'backward')
        BEGIN
            RAISERROR('Invalid action. Use approve | reject | forward | backward.', 16, 1);
            RETURN;
        END

        IF @approved_by IS NULL
        BEGIN
            RAISERROR('approved_by (approver EC number) is required.', 16, 1);
            RETURN;
        END

        IF @action IN ('forward', 'backward')
           AND @transfer_to IS NULL
        BEGIN
            RAISERROR('transfer_to_ecno is required for forward/backward.', 16, 1);
            RETURN;
        END

        IF @approval_stages IS NULL OR ISJSON(@approval_stages) = 0
        BEGIN
            RAISERROR('Invalid or missing approval_stages.', 16, 1);
            RETURN;
        END

        ------------------------------------------------------------------
        -- 2. Load quotation header
        ------------------------------------------------------------------
        DECLARE @pr_basic_sno      INT,
                @vendor_sno        INT,
                @com_sno           INT,
                @div_sno           INT,
                @brn_sno           INT,
                @dept_sno          INT,
                @workflow_types_id INT,
                @cur_transfer_from VARCHAR(30),
                @sq_pr_no          VARCHAR(30);

        SELECT
            @pr_basic_sno      = sq.pr_basic_sno,
            @vendor_sno        = sq.vendor_sno,
            @com_sno           = COALESCE(sq.com_sno, pr.com_sno),   -- the quotation's OWN scope (billing org), PR's only as fallback
            @div_sno           = COALESCE(sq.div_sno, pr.div_sno),
            @brn_sno           = sq.brn_sno,
            @dept_sno          = sq.dept_sno,
            @workflow_types_id = sq.workflow_types_id,
            @cur_transfer_from = sq.transferred_from,
            @sq_pr_no          = sq.pr_no
        FROM supplier_quotation_info sq
        INNER JOIN pr_basic_info pr ON pr.pr_basic_sno = sq.pr_basic_sno
        WHERE sq.sq_basic_sno = @sq_basic_sno
          AND sq.is_active = 1;

        IF @pr_basic_sno IS NULL
        BEGIN
            RAISERROR('Invalid sq_basic_sno or inactive quotation.', 16, 1);
            RETURN;
        END

        IF @pr_no IS NULL
    SET @pr_no = @sq_pr_no;

        ------------------------------------------------------------------
        -- 3. Materialize approval stages into temp table
        ------------------------------------------------------------------
        CREATE TABLE #approval_stages (
            seq_no             INT,
            approver_ecno      VARCHAR(30),
          stage              VARCHAR(100),
            required_approvals VARCHAR(10),
            is_mandatory       CHAR(1),
            escalation_hours   VARCHAR(10),
            approver_condition VARCHAR(200),
            next_approver_ecno VARCHAR(30),
            can_forward        CHAR(1),
            can_backward       CHAR(1),
            can_edit_data      CHAR(1)
        );

        INSERT INTO #approval_stages (
            seq_no, approver_ecno, stage, required_approvals, is_mandatory,
            escalation_hours, approver_condition, next_approver_ecno,
            can_forward, can_backward, can_edit_data
        )
        SELECT
            CAST(oj.[key] AS INT),
            JSON_VALUE(oj.[value], '$.approver_ecno'),
            JSON_VALUE(oj.[value], '$.stage'),
            JSON_VALUE(oj.[value], '$.required_approvals'),
            JSON_VALUE(oj.[value], '$.is_mandatory'),
            JSON_VALUE(oj.[value], '$.escalation_hours'),
            JSON_VALUE(oj.[value], '$.approver_condition'),
            JSON_VALUE(oj.[value], '$.next_approver_ecno'),
            JSON_VALUE(oj.[value], '$.can_forward'),
            JSON_VALUE(oj.[value], '$.can_backward'),
            JSON_VALUE(oj.[value], '$.can_edit_data')
        FROM OPENJSON(@approval_stages) AS oj;

        DECLARE @stage_ecno VARCHAR(30) =
            CASE
                WHEN EXISTS (SELECT 1 FROM #approval_stages WHERE approver_ecno = @approved_by)
                    THEN @approved_by
                ELSE @cur_transfer_from
            END;

        IF @action IN ('approve', 'forward', 'backward')
           AND NOT EXISTS (SELECT 1 FROM #approval_stages WHERE approver_ecno = @stage_ecno)
        BEGIN
            RAISERROR('Current approver is not part of the approval workflow.', 16, 1);
            RETURN;
        END

        BEGIN TRANSACTION;

        ------------------------------------------------------------------
        -- 4A. REJECT
        -- Reject process for all quotations under same PR
        ------------------------------------------------------------------
        IF @action = 'reject'
        BEGIN
            INSERT INTO supplier_quotation_history (
                sq_basic_sno, sq_edit_data, is_active, workflow_types_id,
                approver_ecno, status, status_by, transferred_from,
                transferred_to, comment, action_type, pr_basic_sno,
                selected_by, pr_no
            )
            SELECT
                sq.sq_basic_sno, NULL, 1, sq.workflow_types_id,
                @approved_by, 'R', @approved_by, sq.transferred_from,
                sq.transferred_to, @comments, 'REJECTED', sq.pr_basic_sno,
                NULL, sq.pr_no
            FROM supplier_quotation_info sq
            WHERE sq.pr_no = @pr_no
              AND sq.is_active = 1;

            UPDATE supplier_quotation_info
            SET status           = 'R',
                approver_ecno    = NULL,
                transferred_from = NULL,
                transferred_to   = NULL,
                modifed_by       = @approved_by,
                modifed_date     = GETDATE()
            WHERE pr_no = @pr_no
              AND is_active = 1;

            COMMIT TRANSACTION;
            DROP TABLE #approval_stages;

            SELECT 'REJECTED'    AS result,
                   @sq_basic_sno AS sq_basic_sno,
                   @pr_no        AS pr_no,
                   @approved_by  AS rejected_by,
                   GETDATE()     AS rejected_on,
                   @comments     AS rejection_reason;
            RETURN;
        END

        ------------------------------------------------------------------
        -- 4B. FORWARD / BACKWARD
        -- Update workflow columns for all quotations under same PR
        -- Keep status as process flag only; do not touch is_selected
        ------------------------------------------------------------------
      IF @action IN ('forward', 'backward')
        BEGIN
            DECLARE @can CHAR(1);

            SELECT @can =
                CASE
                    WHEN @action = 'forward' THEN can_forward
                    ELSE can_backward
                END
            FROM #approval_stages
            WHERE approver_ecno = @stage_ecno;

            IF ISNULL(@can, 'N') <> 'Y'
            BEGIN
                ROLLBACK TRANSACTION;
                DROP TABLE #approval_stages;
                RAISERROR('Current approver is not allowed to %s.', 16, 1, @action);
                RETURN;
            END

            INSERT INTO supplier_quotation_history (
                sq_basic_sno, sq_edit_data, is_active, workflow_types_id,
                approver_ecno, status, status_by, transferred_from,
                transferred_to, comment, action_type, pr_basic_sno,
                selected_by, pr_no
            )
            SELECT
                sq.sq_basic_sno, NULL, 1, sq.workflow_types_id,
                @transfer_to, sq.status, @approved_by, @approved_by,
                @transfer_to, @comments, UPPER(@action), sq.pr_basic_sno,
                sq.is_selected, sq.pr_no
            FROM supplier_quotation_info sq
            WHERE sq.pr_no = @pr_no
              AND sq.is_active = 1;

            UPDATE supplier_quotation_info
            SET approver_ecno    = @transfer_to,
                transferred_from = @approved_by,
                transferred_to   = @transfer_to,
                modifed_by       = @approved_by,
                modifed_date     = GETDATE()
            WHERE pr_no = @pr_no
              AND is_active = 1;

            COMMIT TRANSACTION;
            DROP TABLE #approval_stages;

            SELECT UPPER(@action) AS result,
                   @sq_basic_sno  AS sq_basic_sno,
                   @pr_no         AS pr_no,
                   @approved_by   AS transferred_from,
                   @transfer_to   AS transferred_to,
                   GETDATE()      AS transferred_on;
            RETURN;
        END

        ------------------------------------------------------------------
        -- 4C. APPROVE — resolve next stage
        -- Update workflow columns for all quotations under same PR
        -- Keep final status/is_selected only for chosen quotation at final stage
        ------------------------------------------------------------------
        DECLARE @next_approver  VARCHAR(30),
                @next_condition VARCHAR(200);

        ;WITH stage_cte AS
        (
            SELECT
                seq_no,
                approver_ecno,
                LEAD(approver_ecno) OVER (ORDER BY seq_no) AS next_ecno
            FROM #approval_stages
        )
        SELECT
            @next_approver  = s2.approver_ecno,
            @next_condition = s2.approver_condition
        FROM stage_cte s1
        LEFT JOIN #approval_stages s2
               ON s2.approver_ecno = s1.next_ecno
        WHERE s1.approver_ecno = @stage_ecno;

        INSERT INTO supplier_quotation_history (
            sq_basic_sno, sq_edit_data, is_active, workflow_types_id,
            approver_ecno, status, status_by, transferred_from,
            transferred_to, comment, action_type, pr_basic_sno,
            selected_by, pr_no
        )
        VALUES (
            @sq_basic_sno, NULL, 1, @workflow_types_id,
            @approved_by,
            CASE WHEN @next_approver IS NULL THEN 'A' ELSE 'P' END,
            @approved_by, NULL,
            NULL,
            @comments,
            CASE WHEN @next_approver IS NULL THEN 'FINAL_APPROVED' ELSE 'APPROVED' END,
            @pr_basic_sno,
            CASE WHEN @next_approver IS NULL THEN @approved_by ELSE NULL END,
            @pr_no
        );

        ------------------------------------------------------------------
        -- Intermediate approval: move all quotations in same PR
    -- to next approver, but do not finalize selection/status
        ------------------------------------------------------------------
        IF @next_approver IS NOT NULL
        BEGIN
            UPDATE supplier_quotation_info
            SET approver_ecno    = @next_approver,
                transferred_from = NULL,
                transferred_to   = NULL,
                modifed_by       = @approved_by,
                modifed_date     = GETDATE()
            WHERE pr_no = @pr_no
              AND is_active = 1;

            COMMIT TRANSACTION;
            DROP TABLE #approval_stages;

            SELECT 'APPROVED'      AS result,
                   @sq_basic_sno   AS sq_basic_sno,
                   @pr_no          AS pr_no,
                   @approved_by    AS approved_by,
                   GETDATE()       AS approved_on,
                   @next_approver  AS next_approver,
                   @next_condition AS next_condition,
                   'N'             AS is_final;
            RETURN;
        END

        --================================================================
        -- 5. FINAL STAGE → selected quotation only gets approved/selected
        -- other quotations only workflow columns reset; status/is_selected
        -- remain independent
        --================================================================

        UPDATE supplier_quotation_info
        SET status           = 'A',
            is_selected      = 1,
            approver_ecno    = NULL,
            transferred_from = NULL,
            transferred_to   = NULL,
            modifed_by       = @approved_by,
            modifed_date     = GETDATE()
        WHERE sq_basic_sno = @sq_basic_sno
          AND is_active = 1;

        UPDATE supplier_quotation_info
        SET is_selected      = 0,
            approver_ecno    = NULL,
            transferred_from = NULL,
            transferred_to   = NULL,
            modifed_by       = @approved_by,
            modifed_date     = GETDATE()
        WHERE pr_no = @pr_no
          AND sq_basic_sno <> @sq_basic_sno
          AND is_active = 1;

        ------------------------------------------------------------------
        -- 5a. Insert PO header — OR reuse an existing active PO for the
        -- same (pr_basic_sno, vendor_sno) pair (Part B grouping rule: a
        -- Service PO for this vendor+PR may already exist, e.g. the
        -- Electrical worked example's combined PO). Symmetric to the
        -- merge-check in sp_nt_CreateServicePO.
        ------------------------------------------------------------------
        DECLARE @po_basic_sno INT;
        DECLARE @po_df_no VARCHAR(50);
        DECLARE @is_new_po BIT = 0;

        SELECT @po_basic_sno = po_basic_sno, @po_df_no = po_df_no
        FROM po_request_info
        WHERE pr_basic_sno = @pr_basic_sno
          AND vendor_sno = @vendor_sno
          AND is_active = 'Y';

        IF @po_basic_sno IS NULL
        BEGIN
            SET @is_new_po = 1;

            INSERT INTO po_request_info (
                vendor_sno, brn_sno, dept_sno, com_sno, div_sno,
                pr_basic_sno, po_date,
                terms_conditions,
      is_active, workflow_types_id, status,
                po_df_no,
                split_pr_no
            )
            SELECT
                sq.vendor_sno,
                sq.brn_sno,
                sq.dept_sno,
                COALESCE(sq.com_sno, pr.com_sno),
                COALESCE(sq.div_sno, pr.div_sno),
                sq.pr_basic_sno,
                GETDATE(),
                COALESCE(dbo.fn_nt_DefaultTermsText(COALESCE(sq.com_sno, pr.com_sno), COALESCE(sq.div_sno, pr.div_sno), sq.brn_sno, sq.dept_sno), sq.payment_terms),
                'Y',
                sq.workflow_types_id,
                'A',
                NULL,
                @pr_no
            FROM supplier_quotation_info sq
            INNER JOIN pr_basic_info pr ON pr.pr_basic_sno = sq.pr_basic_sno
            WHERE sq.sq_basic_sno = @sq_basic_sno;

            SET @po_basic_sno = SCOPE_IDENTITY();

            ------------------------------------------------------------------
            -- 5b. Generate formatted PO number: com_prefix+div_prefix+brn_prefix+seq
            ------------------------------------------------------------------
            DECLARE @po_prefix VARCHAR(30),
                    @next_seq  INT;

            SELECT @po_prefix = ISNULL(vadr.com_prefix, '')
                              + ISNULL(vadr.div_prefix, '')
                              + ISNULL(vadr.brn_prefix, '')
            FROM vw_ActiveDeptRecords vadr
            WHERE vadr.com_sno  = @com_sno
              AND vadr.div_sno  = @div_sno
              AND vadr.brn_sno  = @brn_sno
              AND vadr.dept_sno = @dept_sno;

            IF @po_prefix IS NULL OR @po_prefix = ''
            BEGIN
                ROLLBACK TRANSACTION;
                DROP TABLE #approval_stages;
                RAISERROR('Unable to resolve PO prefix (company/division/branch).', 16, 1);
                RETURN;
            END

            -- Find last sequence for this prefix; lock to avoid duplicates under concurrency
            SELECT @next_seq = ISNULL(MAX(
                       TRY_CAST(SUBSTRING(po_df_no, LEN(@po_prefix) + 1, 20) AS INT)
                   ), 0) + 1
            FROM po_request_info WITH (UPDLOCK, HOLDLOCK)
            WHERE po_df_no LIKE @po_prefix + '%'
              AND TRY_CAST(SUBSTRING(po_df_no, LEN(@po_prefix) + 1, 20) AS INT) IS NOT NULL;

            SET @po_df_no = @po_prefix + RIGHT('000' + CAST(@next_seq AS VARCHAR(10)), 3);

            UPDATE po_request_info
            SET po_df_no = @po_df_no
            WHERE po_basic_sno = @po_basic_sno;
        END

        ------------------------------------------------------------------
        -- 5c. Insert PO line items (po_section='MATERIAL' — a combined PO
        -- may also carry SERVICE-section lines inserted separately by
        -- sp_nt_CreateServicePO, either before or after this runs)
        ------------------------------------------------------------------
       INSERT INTO po_item_details (
    po_basic_sno, pr_item_sno, prod_sno, service_sno, specification,
    qty, unit, agreed_unit_price, discount_pct, tax_pct,
    total_cost, net_cost, remarks, po_section,
    created_by, created_date, is_active, split_pr_no
)
SELECT
    @po_basic_sno,
    sid.pr_item_sno,
    sid.prod_sno,
    svl.service_sno,
    sid.specification,
    sid.qty,
    sid.unit,
    sid.unit_price,
    sid.discount_pct,
    sid.tax_pct,
    sid.total_amount,              -- total_cost
    calc.net_cost,                 -- net_cost
    sid.remarks,
    CASE WHEN svl.service_sno IS NOT NULL AND sid.prod_sno IS NULL THEN 'SERVICE' ELSE 'MATERIAL' END,
    @approved_by,
    GETDATE(),
    1,
    @pr_no
FROM supplier_quotation_items sid
LEFT JOIN dbo.pr_item_details svl ON svl.pr_item_sno = sid.pr_item_sno AND svl.service_sno IS NOT NULL
CROSS APPLY (
    SELECT
      ((sid.qty * sid.unit_price - (sid.qty * sid.unit_price * ISNULL(sid.discount_pct,0) / 100.0))
            * ISNULL(sid.tax_pct,0) / 100.0) AS net_cost
) calc
WHERE sid.sq_basic_sno = @sq_basic_sno
  AND sid.is_active = 1;

        ------------------------------------------------------------------
        -- 5d. PO creation history
        ------------------------------------------------------------------
        INSERT INTO supplier_quotation_history (
            sq_basic_sno, sq_edit_data, is_active, workflow_types_id,
            approver_ecno, status, status_by, transferred_from,
            transferred_to, comment, action_type, pr_basic_sno,
            selected_by, pr_no
        )
        VALUES (
            @sq_basic_sno, NULL, 1, @workflow_types_id,
            @approved_by, 'A', @approved_by, NULL,
            NULL,
            'PO ' + @po_df_no + CASE WHEN @is_new_po = 1
                THEN ' auto-generated on final quotation approval'
                ELSE ' — MATERIAL lines appended to the existing PO already shared with this vendor on this PR'
                END,
            'PO_CREATED',
            @pr_basic_sno,
            @approved_by,
            @pr_no
        );

        COMMIT TRANSACTION;
        DROP TABLE #approval_stages;

        ------------------------------------------------------------------
        -- 6. Final response
        ------------------------------------------------------------------
        DECLARE @po_header_json NVARCHAR(MAX),
                @vendor_json    NVARCHAR(MAX),
                @po_items_json  NVARCHAR(MAX),
                @approver_name  NVARCHAR(200);

        SELECT @po_header_json = (
            SELECT
                po.po_basic_sno,
                po.po_df_no,
                po.split_pr_no                              AS po_pr_no,
                CONVERT(VARCHAR(23), po.po_date, 126)       AS po_date,
                po.status                                   AS po_status,
                po.terms_conditions,
                vadr.com_sno,
                vadr.com_name,
                ISNULL(vadr.logo, '')                       AS com_logo,
                vadr.company_address,
                vadr.branch_address,
                vadr.div_sno,
                vadr.div_name,
                vadr.div_prefix,
                vadr.brn_name,
                vadr.brn_prefix,
                vadr.dept_name,
                pr.pr_basic_sno                             AS source_pr_basic_sno,
                pr.pr_no                                    AS source_pr_no,
                CONVERT(VARCHAR(23), pr.reg_date, 126)      AS pr_reg_date,
                CONVERT(VARCHAR(23), pr.required_date, 126) AS pr_required_date,
                pr.purpose                                  AS pr_purpose,
                pr.priority_sno
            FROM po_request_info po
            INNER JOIN vw_ActiveDeptRecords vadr
                ON vadr.brn_sno = po.brn_sno
               AND vadr.dept_sno = po.dept_sno
            INNER JOIN pr_basic_info pr
                ON pr.pr_basic_sno = po.pr_basic_sno
            WHERE po.po_basic_sno = @po_basic_sno
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );

        SELECT @vendor_json = (
            SELECT
               vgaki.kyc_basic_info_sno AS vendor_sno,
                vgaki.company_name       AS vendor_name,
                vgaki.supp_code          AS vendor_code,
                vgaki.contact_person,
                vgaki.mobile_number      AS vendor_mobile,
                vgaki.email              AS vendor_email,
                vgaki.kyc_address        AS vendor_address,
                vgaki.gst_no,
                vgaki.pan_no,
                vgaki.business_type
            FROM vw_get_all_kyc_info vgaki
            WHERE vgaki.kyc_basic_info_sno = @vendor_sno
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );

        -- v2: LEFT JOIN product_master/uom_master/pr_item_details (were
        -- INNER — would silently exclude SERVICE-section lines already on a
        -- combined PO, since those rows have prod_sno=NULL) + LEFT JOIN
        -- po_section, so the response shows every line on
        -- the PO, both sections combined.
        SELECT @po_items_json = (
            SELECT
                pid.po_item_sno,
                pid.po_basic_sno,
                @po_df_no                                    AS po_df_no,
                pid.split_pr_no                              AS pr_no,
                pid.pr_item_sno,
                pid.po_section,
                pid.prod_sno,
                COALESCE(pm.prod_name, svcm1.service_name) AS prod_name,
                COALESCE(pm.prod_code, svcm1.service_code) AS prod_code,
                pm.prod_notes,
                pid.service_sno,
                pid.specification,
                pid.qty,
                pid.unit                                     AS uom_sno,
                uom.uom_name,
                uom.uom_code,
                pid.agreed_unit_price,
                pid.discount_pct,
                pid.tax_pct,
                pid.total_cost,
                pid.net_cost,
                pid.remarks,
                prid.est_cost                                AS pr_est_cost,
                prid.total_cost                              AS pr_total_cost,
                prid.qty                                     AS pr_qty,
                pid.created_by,
                CONVERT(VARCHAR(23), pid.created_date, 126)  AS created_date,
                pid.is_active
            FROM po_item_details pid
            LEFT JOIN product_master pm     ON pm.prod_sno = pid.prod_sno
            LEFT JOIN service_master svcm1  ON svcm1.service_sno = pid.service_sno
            LEFT JOIN uom_master uom        ON uom.uom_sno = pid.unit
            LEFT JOIN pr_item_details prid  ON prid.pr_item_sno = pid.pr_item_sno
            WHERE pid.po_basic_sno = @po_basic_sno
              AND pid.is_active = 1
            ORDER BY pid.po_item_sno
            FOR JSON PATH
        );

        SELECT @approver_name = vve.ename
        FROM vw_verified_employees vve
        WHERE vve.ecno = @approved_by;

        IF @approver_name IS NULL
            SELECT @approver_name = nsl.full_name
            FROM dbo.nt_nonstaff_login nsl
            WHERE nsl.login_id = @approved_by;

        SELECT
            'FINAL_APPROVED'                     AS result,
            'Y'                                  AS is_final,
            @sq_basic_sno                        AS sq_basic_sno,
            @pr_no                               AS pr_no,
            @approved_by                         AS final_approved_by,
            @approver_name  AS final_approved_by_name,
            CONVERT(VARCHAR(23), GETDATE(), 126) AS final_approved_on,
            @is_new_po                           AS is_new_po,
            JSON_QUERY(@po_header_json)          AS po_header,
    JSON_QUERY(@vendor_json)             AS vendor,
            JSON_QUERY(@po_items_json)           AS po_items;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        IF OBJECT_ID('tempdb..#approval_stages') IS NOT NULL
            DROP TABLE #approval_stages;

        SELECT
            'ERROR'            AS result,
            ERROR_NUMBER()     AS error_number,
            ERROR_MESSAGE()    AS error_message,
            ERROR_LINE()       AS error_line,
            ERROR_PROCEDURE()  AS error_procedure;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- Supplier Status — every supplier with where its approval stands.
-- Database : Non_Trade (re-runnable; same objects can be created in Non_Trade)
--
-- Request (2026-09-24): a page for the EXISTING suppliers showing whether each
-- is approved or still awaiting approval (and, for a pending one, who it is
-- waiting on and what the rest of the chain is).
--
-- Why new procedures rather than sp_get_kyc_info / sp_get_kyc_approval:
--   * sp_get_kyc_info returns every kyc_basic_info row but with all the JSON
--     address/bank/contact/document blobs — far more than a status list needs —
--     and no approver names, no stage position, no service-vendor requests.
--   * sp_get_kyc_approval is "pending for ONE approver".
--   Neither is touched; both keep serving the KYC Data View / KYC Approval
--   screens exactly as before.
--
-- Two places hold a supplier's approval:
--   source 'KYC'         kyc_basic_info + kyc_history (regular supplier KYC; also the
--                        row a Service Vendor KYC is provisioned into on approval,
--                        vendor_category = 'SERVICE')
--   source 'SERVICE_KYC' service_vendor_kyc + service_vendor_kyc_history — ONLY the
--                        requests not yet provisioned into kyc_basic_info (pending /
--                        rejected ones), so an approved service vendor is listed once.
--
-- What is NOT available and therefore not shown: approval COMMENTS for regular
-- KYC. sp_approve_kyc_datas receives `comments` from the API but never stores
-- them (kyc_history has no comment column). Service Vendor KYC does store them
-- (service_vendor_kyc_history.comment) and they are returned.
--
-- Names resolve staff first, then non-staff (nt_nonstaff_login.full_name), via one
-- small #people table filled per call — the same approach as sql/96.
-- ============================================================

-- ── 1. sp_nt_GetSupplierStatusList ──────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetSupplierStatusList
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #s (
        source              VARCHAR(12)   COLLATE DATABASE_DEFAULT NOT NULL,
        record_id           INT           NOT NULL,
        company_name        NVARCHAR(300) NULL,
        supp_code           VARCHAR(50)   NULL,
        status              CHAR(1)       NULL,
        category            VARCHAR(20)   NOT NULL,
        contact_person      NVARCHAR(200) NULL,
        email               NVARCHAR(200) NULL,
        mobile_number       VARCHAR(50)   NULL,
        gst_no              VARCHAR(50)   NULL,
        pan_no              VARCHAR(50)   NULL,
        business_type_name  NVARCHAR(200) NULL,
        created_by          VARCHAR(50)   COLLATE DATABASE_DEFAULT NULL,
        created_date        DATETIME      NULL,
        current_approver_id VARCHAR(50)   COLLATE DATABASE_DEFAULT NULL,
        stage_no            INT           NULL,
        total_stages        INT           NULL,
        last_action_by      VARCHAR(50)   COLLATE DATABASE_DEFAULT NULL,
        last_action_date    DATETIME      NULL
    );

    -- ── A. regular KYC (and provisioned service vendors) ─────────────────────
    INSERT INTO #s
    SELECT
        'KYC',
        k.kyc_basic_info_sno,
        COALESCE(NULLIF(LTRIM(RTRIM(k.company_name)), ''), NULLIF(LTRIM(RTRIM(k.legal_name)), ''), NULLIF(LTRIM(RTRIM(k.trade_name)), '')),
        k.supp_code,
        k.status,
        CASE WHEN k.vendor_category = 'SERVICE' THEN 'Service Vendor' ELSE 'Supplier' END,
        k.contact_person,
        k.email,
        k.mobile_number,
        k.gst_no,
        k.pan_no,
        COALESCE(bt.business_types_name, NULLIF(LTRIM(RTRIM(k.business_type)), '')),
        k.created_by,
        k.created_date,
        CASE WHEN k.status = 'P' THEN k.approver_ecno END,
        CASE WHEN k.status = 'P' THEN (
            SELECT TOP 1 CAST(st.[key] AS INT) + 1
            FROM dbo.workflow_stage ws
            CROSS APPLY OPENJSON(ws.stage_order_json) AS st
            WHERE ws.workflow_types_id = k.workflow_types_id AND ws.is_active = 'Y'
              AND JSON_VALUE(st.value, '$.approver_ecno') = k.approver_ecno
        ) END,
        (
            SELECT COUNT(*)
            FROM dbo.workflow_stage ws
            CROSS APPLY OPENJSON(ws.stage_order_json) AS st
            WHERE ws.workflow_types_id = k.workflow_types_id AND ws.is_active = 'Y'
        ),
        COALESCE(h.status_by, k.modified_by),
        COALESCE(CAST(h.status_date AS DATETIME), k.modified_date)
    FROM dbo.kyc_basic_info k
    LEFT JOIN dbo.business_types bt ON bt.business_types_id = TRY_CONVERT(INT, k.business_type)
    OUTER APPLY (
        SELECT TOP 1 status_by, status_date
        FROM dbo.kyc_history
        WHERE kyc_basic_info_sno = k.kyc_basic_info_sno
        ORDER BY kyc_history_sno DESC
    ) h;

    -- ── names ────────────────────────────────────────────────────────────────
    CREATE TABLE #codes (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY);
    INSERT INTO #codes (code)
    SELECT DISTINCT LTRIM(RTRIM(c)) FROM (
        SELECT created_by AS c FROM #s
        UNION SELECT current_approver_id FROM #s
        UNION SELECT last_action_by FROM #s
    ) x
    WHERE c IS NOT NULL AND LTRIM(RTRIM(c)) <> '';

    CREATE TABLE #people (code VARCHAR(50) COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY, name NVARCHAR(200) COLLATE DATABASE_DEFAULT NULL);
    INSERT INTO #people (code, name)
    SELECT c.code, MAX(COALESCE(NULLIF(LTRIM(RTRIM(e.ename)), ''), ns.full_name))
    FROM #codes c
    LEFT JOIN dbo.vw_verified_employees e ON e.ecno = c.code
    LEFT JOIN dbo.nt_nonstaff_login ns   ON ns.login_id = c.code
    GROUP BY c.code;

    SELECT
        s.source, s.record_id, s.company_name, s.supp_code, s.status, s.category,
        s.contact_person, s.email, s.mobile_number, s.gst_no, s.pan_no, s.business_type_name,
        s.created_by, pc.name AS created_by_name, s.created_date,
        s.current_approver_id, pa.name AS current_approver_name, s.stage_no, s.total_stages,
        s.last_action_by, pl.name AS last_action_by_name, s.last_action_date
    FROM #s s
    LEFT JOIN #people pc ON pc.code = s.created_by
    LEFT JOIN #people pa ON pa.code = s.current_approver_id
    LEFT JOIN #people pl ON pl.code = s.last_action_by
    ORDER BY
        CASE s.status WHEN 'P' THEN 0 WHEN 'A' THEN 1 ELSE 2 END,   -- pending first
        s.created_date DESC, s.record_id DESC;

    DROP TABLE #people;
    DROP TABLE #codes;
    DROP TABLE #s;
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- 145: PO approval screen needs the quotation's freight / other charges (and their GST %) to show them and
-- include them in the total. sp_nt_GetQuotationsForApproval never returned them, so the screen's total
-- silently left them out. Only change vs sql/144: four extra columns in the per-quotation JSON. Re-runnable.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetQuotationsForApproval
    @Ecno VARCHAR(20),
    @HierarchyJson NVARCHAR(MAX) = NULL
AS
BEGIN TRY
    SET NOCOUNT ON;

    ;WITH pr_groups AS
    (
        SELECT
            pbf.pr_basic_sno,
            pbf.brn_sno,
            vadr.brn_name,
            vadr.brn_prefix,
            vadr.dept_name,
            vadr.div_prefix,
            vadr.div_name,
            vadr.div_sno,
            vadr.com_name,
            vadr.com_sno,
            vadr.company_address,
            vadr.branch_address,
            vve.ename AS pr_created_by_name,
            pbf.dept_sno,
            pbf.reg_date,
            pbf.required_date,
            pbf.priority_sno,
            pbf.purpose,
            pbf.is_active,
            pbf.created_by,
            pbf.created_date,
            pbf.modified_by,
            pbf.modified_date,
            pbf.workflow_types_id AS pr_workflow_types_id,
            pbf.current_approver_id AS pr_current_approver_id,
            pbf.status AS pr_status,
            pbf.pr_no AS base_pr_no,
            g.grp,
            gc.group_count,
            -- ✅ DISPLAY value: suffix /group only when there is more than one bucket
            CASE
                WHEN g.grp IS NOT NULL AND gc.group_count > 1
                    THEN pbf.pr_no + '/' + CAST(g.grp AS VARCHAR(10))
                ELSE pbf.pr_no
            END AS split_pr_no
        FROM pr_basic_info pbf
        INNER JOIN vw_ActiveDeptRecords vadr
            ON pbf.brn_sno = vadr.brn_sno
           AND pbf.dept_sno = vadr.dept_sno
        INNER JOIN vw_verified_employees vve
            ON pbf.created_by = vve.ecno
        OUTER APPLY
        (
            SELECT DISTINCT pid.[group] AS grp
            FROM pr_item_details pid
            WHERE pid.pr_basic_sno = pbf.pr_basic_sno
              AND pid.is_active = 'Y'
        ) g

        OUTER APPLY
        (
            -- ✅ FIX: COUNT(DISTINCT [group]) ignores NULLs, so a PR with
            --        ungrouped items (group = NULL) + one numbered group (group = 1)
            --        was counted as 1 instead of 2, which made the CASE above
            --        skip the "/group" suffix. We add 1 if any NULL-group item exists.
            SELECT
                COUNT(DISTINCT pid2.[group])
                + MAX(CASE WHEN pid2.[group] IS NULL THEN 1 ELSE 0 END) AS group_count
            FROM pr_item_details pid2
            WHERE pid2.pr_basic_sno = pbf.pr_basic_sno
              AND pid2.is_active = 'Y'
        ) gc
        WHERE pbf.is_active = 'Y'
          AND pbf.status = 'A'
    ),

    -- ✅ Pre-filter only PRs that have quotations pending for this approver.
    --    Quotations are stored against the BASE pr_no, so we match on base_pr_no.
    --    (If your quotations are stored as 'PR.../group', change to pg.split_pr_no.)
    eligible_prs AS
    (
        SELECT DISTINCT pg.pr_basic_sno, pg.grp
        FROM pr_groups pg
        INNER JOIN supplier_quotation_info sq
            ON sq.pr_no = pg.split_pr_no
           AND sq.pr_no = pg.split_pr_no          -- ⬅ join key (was split_pr_no)
        WHERE sq.is_active = 1
          AND sq.status IN ('P')
        AND sq.approver_ecno = @Ecno
    )

    SELECT
        -- ── PR Header ────────────────────────────────────────────
        pg.pr_basic_sno,
        pg.split_pr_no          AS pr_no,          -- ✅ now returns PR26270001/1 for grouped rows
        pg.base_pr_no,
        pg.grp                  AS [group],

        pg.brn_sno,
        pg.brn_name,
        pg.brn_prefix,
        pg.dept_name,
        pg.div_prefix,
        pg.div_name,
        pg.div_sno,
        pg.com_name,
        pg.com_sno,
        pg.company_address,
        pg.branch_address,
        pg.dept_sno,

        pg.reg_date,
        pg.required_date,
        pg.priority_sno,
        pg.purpose,

        pg.pr_created_by_name,
        pg.created_by           AS pr_created_by,
        pg.created_date         AS pr_created_date,

        -- ── PR Items (original) ───────────────────────────────────
        JSON_QUERY(
        (
            SELECT
                pid.pr_item_sno,
                pid.pr_basic_sno,
                pid.prod_sno,
                COALESCE(pm.prod_name, svcm1.service_name) AS prod_name,
                COALESCE(pm.prod_code, svcm1.service_code) AS prod_code,
                pm.prod_notes,
                pid.specification,
                pid.qty,
                pid.unit,
                uom.uom_name,
                uom.uom_code,
                pid.est_cost,
                pid.total_cost,
                pid.remarks,
                pid.[group],
                CASE
                    WHEN pid.[group] IS NOT NULL AND pg.group_count > 1
                        THEN pg.base_pr_no + '/' + CAST(pid.[group] AS VARCHAR(10))
                    ELSE pg.base_pr_no
                END AS pr_no
            FROM pr_item_details pid
            LEFT JOIN dbo.product_master pm ON pm.prod_sno = pid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp1 ON svcp1.pr_item_sno = pid.pr_item_sno AND svcp1.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm1 ON svcm1.service_sno = svcp1.service_sno
            INNER JOIN uom_master uom      ON uom.uom_sno  = pid.unit
            WHERE pid.pr_basic_sno = pg.pr_basic_sno
              AND pid.is_active = 'Y'
              AND (
                    (pid.[group] = pg.grp)
                    OR (pid.[group] IS NULL AND pg.grp IS NULL)
                  )
            FOR JSON PATH
        )) AS original_pr_item_details,

        -- ── ✅ All Quotations for this PR as a JSON array ─────────
        JSON_QUERY(
        (
            SELECT
                sq.sq_basic_sno,
                sq.vendor_sno,
                vgaki.company_name,
                vgaki.contact_person,
                vgaki.email,
                vgaki.mobile_number,
                vgaki.business_type,
                vgaki.gst_no,
                vgaki.pan_no,
                vgaki.supp_code,
                vgaki.kyc_address,
                sq.quotation_ref_no,
                sq.quotation_date,
                sq.valid_upto,
                sq.currency_code,
                sq.payment_terms,
                sq.delivery_days,
                sq.remarks,

                CAST(CASE WHEN ISNULL(sq.is_selected, 0) = 1 THEN 1 ELSE 0 END AS BIT) AS is_selected,

                sq.is_active,
                sq.workflow_types_id,
                sq.status,
                sq.created_by,
                sq.created_date,
                sq.modifed_by,
                sq.modifed_date,
                sq.sq_quotation_file,
                sq.transferred_from,
                sq.transferred_to,
                sq.approver_ecno,
                sq.buyback_available,
                sq.buyback_value,
                sq.advance_payment_required,
                sq.advance_payment_pct,
                sq.freight_charges,
                sq.freight_gst_pct,
                sq.freight_type,
                sq.other_charges,
                sq.other_charges_gst_pct,
                sq.sq_adv_sno,

                COALESCE(appr.ename, apprns.full_name)  AS approver_name,
                sqcr.ename  AS quotation_created_by_name,

                -- Quotation Items
                JSON_QUERY(
                (
                    SELECT
                        sid.sq_item_sno,
                        sid.sq_basic_sno,
                        sid.pr_item_sno,
                        sid.prod_sno,
                        COALESCE(pm2.prod_name, svcm2.service_name) AS prod_name,
                        COALESCE(pm2.prod_code, svcm2.service_code) AS prod_code,
                       sid.specification,
                        sid.qty,
                        sid.unit,
                        uom2.uom_name,
                        uom2.uom_code,
                        sid.unit_price,
                        sid.discount_pct,
                        sid.tax_pct,
                        sid.total_amount,
                        sid.delivery_days,                            sid.remarks,
                        JSON_QUERY(sid.additional_json) AS additional,
                        pid2.est_cost   AS pr_est_cost,
                        pid2.total_cost AS pr_total_cost,
                        pid2.qty        AS pr_qty
                    FROM supplier_quotation_items sid
                    LEFT JOIN dbo.product_master pm2 ON pm2.prod_sno = sid.prod_sno
            LEFT JOIN dbo.pr_item_details svcp2 ON svcp2.pr_item_sno = sid.pr_item_sno AND svcp2.service_sno IS NOT NULL
            LEFT JOIN dbo.service_master svcm2 ON svcm2.service_sno = svcp2.service_sno
                    INNER JOIN uom_master uom2     ON uom2.uom_sno  = sid.unit
              INNER  JOIN pr_item_details pid2 ON pid2.pr_item_sno = sid.pr_item_sno
                    WHERE
                    sid.sq_basic_sno = sq.sq_basic_sno
                      AND sid.is_active = 1
                    FOR JSON PATH
                )) AS quotation_item_details,

                -- Advance Details
                JSON_QUERY(
                (
                    SELECT
                        sad.sq_adv_sno,
                        sad.sq_basic_sno,
                        sad.quotation_ref_no,
                        sad.payment_terms,
                        sad.advance_payment_pct,
                        sad.gst_applicable,
                        sad.gst_pct,
                        sad.reason,
                        sad.note,
                        sad.adv_issue_stages,
                        sad.is_active,
                        sad.created_by,
                        sad.created_date
                    FROM supplier_advance sad
                    WHERE sad.sq_basic_sno = sq.sq_basic_sno
                      AND sad.is_active = 'Y'
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                )) AS advance_details,

                -- Quotation History
                JSON_QUERY(
                (
                    SELECT
                        sh.sq_history_sno,
     sh.sq_basic_sno,
                        sh.status,
                        sh.status_by,
                        COALESCE(ve.ename, vens.full_name)  AS status_by_name,
                        sh.comment,
                        sh.action_type,
                        sh.pr_basic_sno,
                        sh.selected_by,
                        sh.pr_no,
                        sh.transferred_from,
                        sh.transferred_to,
                        sh.sq_edit_data
                    FROM supplier_quotation_history sh
                    LEFT JOIN vw_verified_employees ve ON ve.ecno = sh.status_by
                    LEFT JOIN dbo.nt_nonstaff_login vens ON vens.login_id = sh.status_by
                    WHERE sh.sq_basic_sno = sq.sq_basic_sno
                      AND sh.is_active = 1
                    FOR JSON PATH
                )) AS quotation_history,

                -- Workflow Stage
                (
                    SELECT  ws.stage_order_json
                    FROM workflow_stage ws
                    WHERE ws.workflow_types_id = sq.workflow_types_id
                      AND ws.is_active = 'Y'
                ) AS stage_order_json

            FROM supplier_quotation_info sq
            INNER  JOIN kyc_basic_info vm          ON vm.kyc_basic_info_sno = sq.vendor_sno
            LEFT   JOIN vw_verified_employees appr ON appr.ecno = sq.approver_ecno
            LEFT   JOIN dbo.nt_nonstaff_login apprns ON apprns.login_id = sq.approver_ecno
            INNER  JOIN vw_verified_employees sqcr ON sqcr.ecno = sq.created_by
            INNER JOIN vw_get_all_kyc_info vgaki  ON vgaki.kyc_basic_info_sno = sq.vendor_sno

            WHERE sq.pr_basic_sno = pg.pr_basic_sno
              AND sq.pr_no        = pg.split_pr_no   --
              AND sq.is_active    = 1
              AND sq.status      IN ('P')
              AND sq.approver_ecno = @Ecno
            ORDER BY
                CAST(CASE WHEN ISNULL(sq.is_selected, 0) = 1 THEN 1 ELSE 0 END AS BIT) DESC,
                sq.sq_basic_sno
            FOR JSON PATH   -- ✅ produces: [{ quotation1 }, { quotation2 }, ...]
        )) AS quotations

    FROM pr_groups pg
    INNER JOIN eligible_prs ep
        ON ep.pr_basic_sno = pg.pr_basic_sno
       AND (ep.grp = pg.grp OR (ep.grp IS NULL AND pg.grp IS NULL))
    WHERE (
            @HierarchyJson IS NULL
            OR EXISTS (
                SELECT 1 FROM OPENJSON(@HierarchyJson)
                WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                WHERE h.com_sno = pg.com_sno
                  AND (h.div_sno IS NULL OR h.div_sno = pg.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = pg.brn_sno)
          )
      )
    ORDER BY
        pg.pr_basic_sno,
        pg.grp;

END TRY
BEGIN CATCH
    DECLARE @ErrorMessage  NVARCHAR(4000) = ERROR_MESSAGE(),
            @ErrorSeverity INT            = ERROR_SEVERITY(),
            @ErrorState    INT            = ERROR_STATE();

    RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
END CATCH;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 2. the trigger: swaps (as before) + the new rules ───────────────────────────────────────────────────────────
CREATE OR ALTER TRIGGER dbo.trg_workflow_stage_reassign_approvers
ON dbo.workflow_stage
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(stage_order_json) RETURN;

    BEGIN TRY
        CREATE TABLE #old (wf INT, pos INT, ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);
        CREATE TABLE #new (wf INT, pos INT, ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);

        INSERT INTO #old
        SELECT d.workflow_types_id, TRY_CAST(j.[key] AS INT), NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.approver_ecno'))), '')
        FROM deleted d CROSS APPLY OPENJSON(d.stage_order_json) j
        WHERE ISJSON(d.stage_order_json) = 1 AND d.is_active = 'Y';

        INSERT INTO #new
        SELECT i.workflow_types_id, TRY_CAST(j.[key] AS INT), NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.approver_ecno'))), '')
        FROM inserted i CROSS APPLY OPENJSON(i.stage_order_json) j
        WHERE ISJSON(i.stage_order_json) = 1 AND i.is_active = 'Y';

        -- approvers that left / joined (by workflow), numbered in stage order
        CREATE TABLE #removed (wf INT, n INT, ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);
        CREATE TABLE #added   (wf INT, n INT, ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);

        INSERT INTO #removed
        SELECT wf, ROW_NUMBER() OVER (PARTITION BY wf ORDER BY MIN(pos)), ecno
        FROM #old o WHERE ecno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM #new n WHERE n.wf = o.wf AND n.ecno = o.ecno)
        GROUP BY wf, ecno;

        INSERT INTO #added
        SELECT wf, ROW_NUMBER() OVER (PARTITION BY wf ORDER BY MIN(pos)), ecno
        FROM #new n WHERE ecno IS NOT NULL AND NOT EXISTS (SELECT 1 FROM #old o WHERE o.wf = n.wf AND o.ecno = n.ecno)
        GROUP BY wf, ecno;

        CREATE TABLE #map (wf INT, old_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT, new_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);
        -- 1) same stage position: the person standing in stage N was swapped for a new person
        --    (still works when the same save also adds/removes other stages)
        INSERT INTO #map
        SELECT o.wf, o.ecno, n.ecno
        FROM #old o
        JOIN #new n ON n.wf = o.wf AND n.pos = o.pos
        WHERE o.ecno IS NOT NULL AND n.ecno IS NOT NULL AND o.ecno <> n.ecno
          AND EXISTS (SELECT 1 FROM #removed r WHERE r.wf = o.wf AND r.ecno = o.ecno)
          AND EXISTS (SELECT 1 FROM #added   a WHERE a.wf = n.wf AND a.ecno = n.ecno)
        GROUP BY o.wf, o.ecno, n.ecno;

        -- 2) stages were reordered: pair what is left in stage order, only when the counts match
        INSERT INTO #map
        SELECT r.wf, r.ecno, a.ecno
        FROM (SELECT wf, ecno, ROW_NUMBER() OVER (PARTITION BY wf ORDER BY n) k FROM #removed rr
              WHERE NOT EXISTS (SELECT 1 FROM #map m WHERE m.wf = rr.wf AND m.old_ecno = rr.ecno)) r
        JOIN (SELECT wf, ecno, ROW_NUMBER() OVER (PARTITION BY wf ORDER BY n) k FROM #added aa
              WHERE NOT EXISTS (SELECT 1 FROM #map m WHERE m.wf = aa.wf AND m.new_ecno = aa.ecno)) a ON a.wf = r.wf AND a.k = r.k
        WHERE (SELECT COUNT(*) FROM #removed x WHERE x.wf = r.wf AND NOT EXISTS (SELECT 1 FROM #map m WHERE m.wf = x.wf AND m.old_ecno = x.ecno))
            = (SELECT COUNT(*) FROM #added y WHERE y.wf = r.wf AND NOT EXISTS (SELECT 1 FROM #map m WHERE m.wf = y.wf AND m.new_ecno = y.ecno));

        -- 3) a person was REMOVED and nobody replaced them: for items that read the live chain (PO, quotation, KYC,
        --    service agreement, service PO) they would wait for someone who is no longer in the flow. Hand them to the
        --    next remaining approver of the old order, else the last approver of the new flow.
        CREATE TABLE #map2 (wf INT, old_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT, new_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);
        INSERT INTO #map2
        SELECT r.wf, r.ecno,
               COALESCE(
                 (SELECT TOP 1 o2.ecno FROM #old o2
                  WHERE o2.wf = r.wf AND o2.ecno IS NOT NULL
                    AND o2.pos > (SELECT MIN(o1.pos) FROM #old o1 WHERE o1.wf = r.wf AND o1.ecno = r.ecno)
                    AND EXISTS (SELECT 1 FROM #new n WHERE n.wf = o2.wf AND n.ecno = o2.ecno)
                  ORDER BY o2.pos),
                 (SELECT TOP 1 n.ecno FROM #new n WHERE n.wf = r.wf AND n.ecno IS NOT NULL ORDER BY n.pos DESC))
        FROM #removed r
        WHERE NOT EXISTS (SELECT 1 FROM #map m WHERE m.wf = r.wf AND m.old_ecno = r.ecno);
        DELETE FROM #map2 WHERE new_ecno IS NULL;

        -- everything that moves for live-chain items
        CREATE TABLE #mapall (wf INT, old_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT, new_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);
        INSERT INTO #mapall SELECT wf, old_ecno, new_ecno FROM #map UNION SELECT wf, old_ecno, new_ecno FROM #map2;

        -- The approval engine reads the approver from the stage snapshot taken when the item was raised
        -- (approval_instance.stages_json: PR + Payment). Swap the person there too (pure swaps).
        CREATE TABLE #mapk (k INT PRIMARY KEY, wf INT, old_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT, new_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);
        INSERT INTO #mapk SELECT ROW_NUMBER() OVER (ORDER BY wf, old_ecno), wf, old_ecno, new_ecno FROM #map;
        DECLARE @k INT = 1, @kmax INT = (SELECT COUNT(*) FROM #mapk);
        WHILE @k <= @kmax
        BEGIN
            UPDATE ai SET stages_json = dbo.fn_approval_stages_swap(ai.stages_json, m.old_ecno, m.new_ecno), updated_at = GETDATE()
            FROM dbo.approval_instance ai JOIN #mapk m ON m.k = @k AND m.wf = ai.workflow_types_id
            WHERE ai.status = 'P' AND ai.stages_json LIKE N'%"' + m.old_ecno + N'"%';
            SET @k += 1;
        END;

        CREATE TABLE #moved (entity_type VARCHAR(40) COLLATE DATABASE_DEFAULT, entity_id INT, label NVARCHAR(200) COLLATE DATABASE_DEFAULT,
                             wf INT, old_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT, new_ecno VARCHAR(50) COLLATE DATABASE_DEFAULT);

        -- PR / Payment: pure swaps only here (their removals / additions are handled by the re-basing procedure below)
        UPDATE t SET current_approver_id = m.new_ecno
        OUTPUT 'PurchaseRequisition', inserted.pr_basic_sno, N'PR ' + inserted.pr_no, m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.pr_basic_info t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.current_approver_id
        WHERE t.status = 'P';

        IF OBJECT_ID('dbo.payment_info', 'U') IS NOT NULL
        BEGIN
            UPDATE t SET current_approver_id = m.new_ecno
            OUTPUT 'Payment', inserted.payment_sno, N'Payment ' + inserted.payment_no, m.wf, m.old_ecno, m.new_ecno INTO #moved
            FROM dbo.payment_info t JOIN #map m ON m.wf = t.workflow_types_id AND m.old_ecno = t.current_approver_id
            WHERE t.status = 'Pending Approval';
        END;

        -- live-chain items: swaps and removals
        UPDATE t SET current_approver_id = m.new_ecno
        OUTPUT 'PurchaseOrder', inserted.po_basic_sno, N'PO ' + ISNULL(inserted.po_df_no, CAST(inserted.po_basic_sno AS VARCHAR(20))), m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.po_request_info t JOIN #mapall m ON m.wf = t.workflow_types_id AND m.old_ecno = t.current_approver_id
        WHERE t.status = 'P';

        UPDATE t SET approver_ecno = m.new_ecno
        OUTPUT 'Quotation', inserted.sq_basic_sno, N'Quotation ' + ISNULL(inserted.quotation_ref_no, inserted.pr_no), m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.supplier_quotation_info t JOIN #mapall m ON m.wf = t.workflow_types_id AND m.old_ecno = t.approver_ecno
        WHERE t.status = 'P';

        -- a quotation forwarded to / from the replaced approver keeps pointing at them otherwise
        UPDATE t SET transferred_to = m.new_ecno
        FROM dbo.supplier_quotation_info t JOIN #mapall m ON m.wf = t.workflow_types_id AND m.old_ecno = t.transferred_to
        WHERE t.status = 'P' AND t.is_active = 1;
        UPDATE t SET transferred_from = m.new_ecno
        FROM dbo.supplier_quotation_info t JOIN #mapall m ON m.wf = t.workflow_types_id AND m.old_ecno = t.transferred_from
        WHERE t.status = 'P' AND t.is_active = 1;

        UPDATE t SET approver_ecno = m.new_ecno
        OUTPUT 'KYC', inserted.kyc_basic_info_sno, N'KYC ' + ISNULL(inserted.company_name, ''), m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.kyc_basic_info t JOIN #mapall m ON m.wf = t.workflow_types_id AND m.old_ecno = t.approver_ecno
        WHERE t.status = 'P';

        UPDATE t SET current_approver_id = m.new_ecno
        OUTPUT 'ServiceAgreement', inserted.agreement_sno, N'Service Agreement ' + inserted.agreement_no, m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.service_agreement t JOIN #mapall m ON m.wf = t.workflow_types_id AND m.old_ecno = t.current_approver_id
        WHERE t.status = 'P';

        UPDATE c SET current_approver_id = m.new_ecno
        OUTPUT 'ServicePO', inserted.cycle_sno, N'Service PO ' + inserted.pr_no, m.wf, m.old_ecno, m.new_ecno INTO #moved
        FROM dbo.service_po_cycle c JOIN #mapall m ON m.wf = c.workflow_types_id AND m.old_ecno = c.current_approver_id
        WHERE c.status = 'PENDING_APPROVAL';

        IF EXISTS (SELECT 1 FROM #moved)
        BEGIN
            INSERT INTO dbo.approver_reassignment_log (entity_type, entity_id, label, workflow_types_id, old_ecno, new_ecno, recipient_ecno, recipient_role)
            SELECT entity_type, entity_id, label, wf, old_ecno, new_ecno, old_ecno, 'OLD' FROM #moved
            UNION ALL
            SELECT entity_type, entity_id, label, wf, old_ecno, new_ecno, new_ecno, 'NEW' FROM #moved;

            -- the new approver gets the specific "reassigned to you" message, not a second generic one
            INSERT INTO dbo.approval_notice_log (entity_type, entity_id, approver_ecno, status)
            SELECT mv.entity_type, mv.entity_id, mv.new_ecno, 'SENT'
            FROM #moved mv
            WHERE NOT EXISTS (SELECT 1 FROM dbo.approval_notice_log l
                              WHERE l.entity_type = mv.entity_type AND l.entity_id = mv.entity_id AND l.approver_ecno = mv.new_ecno);
        END;

        -- PR / Payment: re-base every pending item of each edited workflow on the flow as it is now
        -- (does its own logging + notices)
        DECLARE @wf INT;
        DECLARE wf_cur CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT wf FROM #new;
        OPEN wf_cur;
        FETCH NEXT FROM wf_cur INTO @wf;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.sp_nt_ResyncPendingApprovalChains @wf = @wf, @return_rows = 0;
            FETCH NEXT FROM wf_cur INTO @wf;
        END;
        CLOSE wf_cur; DEALLOCATE wf_cur;
    END TRY
    BEGIN CATCH
        -- never block saving a workflow because the follow-up reassignment failed; the stage edit itself stands
        DECLARE @msg NVARCHAR(500) = LEFT(ERROR_MESSAGE(), 500);
        IF XACT_STATE() = -1 THROW;
        PRINT N'trg_workflow_stage_reassign_approvers: ' + @msg;
    END CATCH
END;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF OBJECT_ID(N'dbo.FK_po_request_info_parent') IS NOT NULL ALTER TABLE dbo.[po_request_info] DROP CONSTRAINT [FK_po_request_info_parent];
GO
IF OBJECT_ID(N'dbo.FK_po_request_info_amends') IS NOT NULL ALTER TABLE dbo.[po_request_info] DROP CONSTRAINT [FK_po_request_info_amends];
GO
IF OBJECT_ID(N'dbo.FK_po_request_info_merged_into') IS NOT NULL ALTER TABLE dbo.[po_request_info] DROP CONSTRAINT [FK_po_request_info_merged_into];
GO
IF OBJECT_ID(N'dbo.FK_nt_po_child_request_po') IS NOT NULL ALTER TABLE dbo.[nt_po_child_request] DROP CONSTRAINT [FK_nt_po_child_request_po];
GO
IF OBJECT_ID(N'dbo.FK_sol_company_link') IS NOT NULL ALTER TABLE dbo.[supplier_onboarding_link_company] DROP CONSTRAINT [FK_sol_company_link];
GO
IF OBJECT_ID(N'dbo.FK_payment_bank_reply_file_batch') IS NOT NULL ALTER TABLE dbo.[payment_bank_reply_file] DROP CONSTRAINT [FK_payment_bank_reply_file_batch];
GO
IF OBJECT_ID(N'dbo.FK_payment_bank_reply_line_file') IS NOT NULL ALTER TABLE dbo.[payment_bank_reply_line] DROP CONSTRAINT [FK_payment_bank_reply_line_file];
GO
IF OBJECT_ID(N'dbo.FK_payment_bank_reply_file_reverse') IS NOT NULL ALTER TABLE dbo.[payment_bank_reply_file] DROP CONSTRAINT [FK_payment_bank_reply_file_reverse];
GO
DROP INDEX IF EXISTS [UX_payment_info_advance_stage] ON dbo.[payment_info];
GO
DROP INDEX IF EXISTS [UX_payment_info_agreement_advance] ON dbo.[payment_info];
GO
DROP INDEX IF EXISTS [IX_po_request_info_merged_into] ON dbo.[po_request_info];
GO
DROP INDEX IF EXISTS [IX_po_request_info_amends] ON dbo.[po_request_info];
GO
DROP INDEX IF EXISTS [IX_po_request_info_parent] ON dbo.[po_request_info];
GO
ALTER TABLE dbo.[service_agreement] DROP CONSTRAINT IF EXISTS [CK_service_agreement_advance];
GO
ALTER TABLE dbo.[nt_grn_excess_requests] DROP COLUMN [amendment_po_sno];
GO
ALTER TABLE dbo.[po_item_details] DROP COLUMN [amends_po_item_sno];
GO
ALTER TABLE dbo.[service_agreement] DROP COLUMN [advance_type], [advance_amount];
GO
ALTER TABLE dbo.[branch_master] DROP COLUMN [brn_mobile], [brn_email];
GO
ALTER TABLE dbo.[payment_info] DROP COLUMN [agreement_sno], [advance_agreed_amount], [advance_change_reason];
GO
ALTER TABLE dbo.[po_request_info] DROP CONSTRAINT IF EXISTS [DF_po_request_info_receipt_status];
GO
ALTER TABLE dbo.[po_request_info] DROP COLUMN [merged_into_po_sno], [merged_gate_entry_sno], [amends_po_sno], [amendment_no], [amend_grn_basic_sno], [receipt_status], [received_at], [parent_po_sno], [child_kind], [child_no], [advance_type], [advance_amount];
GO
CREATE UNIQUE NONCLUSTERED INDEX [UX_payment_info_advance_stage] ON [dbo].[payment_info] ([po_basic_sno], [adv_stage_no]) WHERE ([payment_type]='ADVANCE');   -- prod's original filter; fails if two ADVANCE rows now share (po_basic_sno, adv_stage_no)
GO
DROP TABLE IF EXISTS dbo.[hsn_master];
GO
DROP TABLE IF EXISTS dbo.[nt_po_child_request];
GO
DROP TABLE IF EXISTS dbo.[payment_bank_reply_file];
GO
DROP TABLE IF EXISTS dbo.[supplier_onboarding_link_company];
GO
DROP TABLE IF EXISTS dbo.[nt_po_family_log];
GO
DROP TABLE IF EXISTS dbo.[supplier_onboarding_link];
GO
DROP TABLE IF EXISTS dbo.[payment_extra_line];
GO
DROP TABLE IF EXISTS dbo.[payment_advance_due];
GO
DROP TABLE IF EXISTS dbo.[approval_edit_history];
GO
DROP TABLE IF EXISTS dbo.[payment_bank_reply_line];
GO
