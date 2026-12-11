-- 179_service_advance_due_on_agreement_approval.sql   (Non_trade_Dev ONLY - needs sql/177 and sql/178; not applied to Non_Trade)
--
-- A Service Agreement's advance now falls due when the AGREEMENT is approved, not when its first Service PO cycle is approved.
--
-- WHY: sql/178 created the advance payment only once a PO carrying the advance existed. An agreement approved on Dev (AGR-2026-0029, Returnable
-- 5,00,000) showed nothing in Payment Run because its first PO cycle (1061) was still waiting for approval. The user expects the advance in
-- Payment Run as soon as the agreement is approved.
--
-- WHAT
--   * payment_info.agreement_sno (new, nullable): which agreement an advance belongs to (it has no PO yet).
--   * UX_payment_info_advance_stage (po_basic_sno, adv_stage_no) is now filtered to rows that HAVE a PO - several PO-less advances would otherwise
--     collide on NULL. New UX_payment_info_agreement_advance (agreement_sno, vendor_sno) keeps it to one advance per agreement + supplier.
--   * sp_nt_SyncServiceAdvancePayments: rewritten to read approved agreements (see its header). Replaces the PO-based sync of sql/178.
--   * sp_nt_GetPaymentEntries: returns agreement_sno / agreement_no so Payment Run can say which agreement an advance is for.
--
-- DESIGN CHOICES (not confirmed with the user)
--   * The payment carries no PO, so once paid it is a supplier advance with no PO - offered against any of that supplier's bills, not just one PO's.
--   * No gate on ADVANCE_FROM_DATE (only agreements saved after sql/177 can carry an advance). Due date = the agreement's latest approval date.
--   * Edit + re-approve never changes or re-creates the payment (see the sync's header).
--
-- Re-runnable. Rollback: sql/backups/service_advance_due_on_agreement_approval_2026-12-02_ROLLBACK.sql (the two procedures as they were after sql/178;
-- the new column and the two indexes stay, they are harmless).

IF COL_LENGTH('dbo.service_agreement', 'advance_type') IS NULL
    THROW 50179, 'Apply sql/177_service_agreement_advance.sql first (service_agreement.advance_type is missing).', 1;
GO
IF OBJECT_ID('dbo.sp_nt_SyncServiceAdvancePayments') IS NULL
    THROW 50180, 'Apply sql/178_service_advance_payment.sql first.', 1;
GO
IF COL_LENGTH('dbo.payment_info', 'agreement_sno') IS NULL
    ALTER TABLE dbo.payment_info ADD agreement_sno INT NULL;
GO
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_payment_info_advance_stage' AND object_id = OBJECT_ID('dbo.payment_info')
           AND (filter_definition IS NULL OR filter_definition NOT LIKE '%po_basic_sno%'))
    DROP INDEX UX_payment_info_advance_stage ON dbo.payment_info;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_payment_info_advance_stage' AND object_id = OBJECT_ID('dbo.payment_info'))
    CREATE UNIQUE INDEX UX_payment_info_advance_stage ON dbo.payment_info (po_basic_sno, adv_stage_no) WHERE payment_type = 'ADVANCE' AND po_basic_sno IS NOT NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_payment_info_agreement_advance' AND object_id = OBJECT_ID('dbo.payment_info'))
    CREATE UNIQUE INDEX UX_payment_info_agreement_advance ON dbo.payment_info (agreement_sno, vendor_sno) WHERE payment_type = 'ADVANCE' AND agreement_sno IS NOT NULL;
GO

-- ── Service Agreement advance -> advance payment waiting in Payment Run ────────────────────────────────────────────────────────
-- sql/177 gives an agreement an optional advance (Returnable / Non-Returnable + amount). The moment the AGREEMENT is approved (status 'A') the
-- advance falls due: one payment_info row of type ADVANCE per supplier, already 'Approved' (the agreement approval is the authority), waiting in
-- Payment Run. It does not wait for the first Service PO cycle to be approved (sql/178 did - that is what this replaces). With several suppliers each
-- gets their share by share % (the last supplier takes the rounding remainder - the same arithmetic as the POs, sp_nt_ApproveServicePoCycle).
--   * Paid ONCE per agreement + supplier (unique index UX_payment_info_agreement_advance). A cancelled one stays cancelled. Editing and re-approving the
--     agreement does not create or change a payment: if the advance amount is edited after its payment was created, fix that payment by hand.
--   * The payment has no PO yet (payment_info.po_basic_sno is NULL, payment_info.agreement_sno says which agreement): once paid it is recorded as a
--     supplier advance with no PO, which fn_nt_PaymentAdvancesForBills offers against any of that supplier's bills (scope SUPPLIER).
--   * Uses the same applock as the quotation-advance sync (one payment number at a time).
CREATE OR ALTER PROCEDURE dbo.sp_nt_SyncServiceAdvancePayments
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    CREATE TABLE #c (agreement_sno INT, agreement_no VARCHAR(40), vendor_sno INT, com_sno INT, div_sno INT, brn_sno INT, dept_sno INT,
                     adv_type VARCHAR(20), amount DECIMAL(18,2), due_date DATE);

    ;WITH s AS (
        SELECT sa.agreement_sno, sa.agreement_no, av.vendor_sno, sa.com_sno, sa.div_sno, sa.brn_sno, sa.dept_sno, sa.advance_type, sa.advance_amount,
               ROUND(sa.advance_amount * av.share_pct / 100.0, 2) AS share_amt,
               ROW_NUMBER() OVER (PARTITION BY sa.agreement_sno ORDER BY av.sort_order, av.agreement_vendor_sno) AS rn,
               COUNT(*) OVER (PARTITION BY sa.agreement_sno) AS cnt,
               CAST(ISNULL((SELECT MAX(h.created_at) FROM dbo.service_agreement_history h WHERE h.agreement_sno = sa.agreement_sno AND h.action_type = 'APPROVED'), GETDATE()) AS DATE) AS approved_on
        FROM dbo.service_agreement sa
        JOIN dbo.service_agreement_vendor av ON av.agreement_sno = sa.agreement_sno
        WHERE sa.status = 'A' AND sa.is_active = 'Y' AND sa.advance_type IN ('RETURNABLE', 'NON_RETURNABLE') AND sa.advance_amount > 0
    ), t AS (
        SELECT s.*, SUM(CASE WHEN s.rn < s.cnt THEN s.share_amt ELSE 0 END) OVER (PARTITION BY s.agreement_sno) AS others
        FROM s
    )
    INSERT INTO #c
    SELECT t.agreement_sno, t.agreement_no, t.vendor_sno, t.com_sno, t.div_sno, t.brn_sno, t.dept_sno, t.advance_type,
           CASE WHEN t.rn = t.cnt THEN t.advance_amount - t.others ELSE t.share_amt END, t.approved_on
    FROM t
    WHERE NOT EXISTS (SELECT 1 FROM dbo.payment_info x WHERE x.payment_type = 'ADVANCE' AND x.agreement_sno = t.agreement_sno AND x.vendor_sno = t.vendor_sno);
    DELETE FROM #c WHERE amount IS NULL OR amount <= 0;
    IF NOT EXISTS (SELECT 1 FROM #c) RETURN;

    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @lk INT;
        EXEC @lk = sp_getapplock @Resource = N'pay_advance_sync', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 5000;
        IF @lk < 0 BEGIN ROLLBACK TRANSACTION; RETURN; END

        DECLARE @ag INT, @v INT, @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT, @pno VARCHAR(30), @psno INT;
        DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT agreement_sno, vendor_sno FROM #c ORDER BY agreement_sno, vendor_sno;
        OPEN cur; FETCH NEXT FROM cur INTO @ag, @v;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.payment_info WHERE payment_type = 'ADVANCE' AND agreement_sno = @ag AND vendor_sno = @v)
            BEGIN
                SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(payment_no, 6) AS INT)), 0) + 1 FROM dbo.payment_info WITH (UPDLOCK, HOLDLOCK) WHERE payment_no LIKE 'PAY-' + @year + '-%';
                SET @pno = 'PAY-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
                INSERT INTO dbo.payment_info (payment_no, vendor_sno, payment_date, amount, mode, status, remarks, is_active, created_by, created_date, approved_at,
                                              gross_amount, tds_amount, advance_adjusted, note_adjusted, net_paid, com_sno, div_sno, brn_sno, dept_sno,
                                              payment_type, po_basic_sno, adv_stage_no, adv_due_date, agreement_sno)
                SELECT @pno, c.vendor_sno, c.due_date, c.amount, 'NEFT', 'Approved',
                       LEFT(CASE c.adv_type WHEN 'RETURNABLE' THEN 'Returnable advance' ELSE 'Non-returnable advance' END + ' for Service Agreement ' + c.agreement_no, 500),
                       'Y', 'SYSTEM', GETDATE(), GETDATE(), c.amount, 0, 0, 0, c.amount, c.com_sno, c.div_sno, c.brn_sno, c.dept_sno,
                       'ADVANCE', NULL, NULL, c.due_date, c.agreement_sno
                FROM #c c WHERE c.agreement_sno = @ag AND c.vendor_sno = @v;
                SET @psno = SCOPE_IDENTITY();
                INSERT INTO dbo.payment_approval_history (payment_sno, action_type, status_by, comment)
                VALUES (@psno, 'APPROVED', 'SYSTEM', N'Advance due on the approved Service Agreement - waiting in Payment Run');
            END
            FETCH NEXT FROM cur INTO @ag, @v;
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

-- ── sp_nt_GetPaymentEntries ──
-- ── sp_nt_GetPaymentEntries ──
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

    -- sql/178: the advance on an approved Service Agreement (carried on its Service PO) falls due the same way (idempotent; never blocks the list)
    IF @view = 'run' AND @pay IS NULL
    BEGIN TRY
        EXEC dbo.sp_nt_SyncServiceAdvancePayments;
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
    SELECT pi.payment_sno, pi.payment_no, ISNULL(pi.payment_type, 'BILL') AS payment_type, pi.po_basic_sno, pi.adv_stage_no, pi.agreement_sno, sa.agreement_no, pi.vendor_sno, k.company_name AS vendor_name, k.supp_code, k.email AS vendor_email,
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
    LEFT JOIN dbo.service_agreement sa ON sa.agreement_sno = pi.agreement_sno AND pi.payment_type = 'ADVANCE'   -- sql/179: a Service Agreement advance has no PO yet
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
