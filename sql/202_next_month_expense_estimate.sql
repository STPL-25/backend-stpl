-- ============================================================================
-- 202_next_month_expense_estimate.sql
--
-- Dashboard: approximate expense of NEXT calendar month. Read-only, one new procedure, no table changes.
-- Needs sql/153 (dashboard), sql/157 + grn-service sql/96 (statutory dues) and grn-service sql/73 (statutory payments).
--
-- @jsonInput = { "hierarchy": [ {com_sno, div_sno, brn_sno, dept_sno} ] }  - same scope rule as sp_nt_GetBusinessDashboard
--               (empty list sees nothing).
--
-- Result 1: meta (month_start, month_end, no_scope)
-- Result 2: one row per estimate line. category:
--   FIXED        approved Fixed service agreements billing next month (last billed amount incl. GST, else rate x qty)
--   UNFIXED      approved Unfixed service agreements (average of the last 3 billed cycles, else the agreement's approximate rate)
--   STATUTORY    government / utility dues: agreement dues falling next month + open Statutory Payments entries due next month
--   TDS          TDS due next month (incl. deductions not yet copied into the statutory register)
--   PURCHASES    other (non-recurring) purchases: average monthly billed amount of the last 3 full months
--   ENDING       NOT counted - Fixed / Unfixed agreements that end before next month (renew them to keep them in)
--   OWED         NOT part of next month's expense - already owed and unpaid: bills and statutory dues due by next month end
--
-- Rollback: DROP PROCEDURE dbo.sp_nt_GetNextMonthExpenseEstimate;
-- ============================================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetNextMonthExpenseEstimate
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Today DATE = CAST(GETDATE() AS DATE);
    DECLARE @MonthStart DATE = DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1);
    DECLARE @NextStart DATE = DATEADD(MONTH, 1, @MonthStart);
    DECLARE @NextEnd DATE = EOMONTH(@NextStart);

    CREATE TABLE #H (com_sno INT NOT NULL, div_sno INT NULL, brn_sno INT NULL, dept_sno INT NULL);
    INSERT INTO #H (com_sno, div_sno, brn_sno, dept_sno)
    SELECT DISTINCT com_sno, div_sno, brn_sno, dept_sno
    FROM OPENJSON(ISNULL(JSON_QUERY(@jsonInput, '$.hierarchy'), '[]'))
         WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno')
    WHERE com_sno IS NOT NULL;

    CREATE TABLE #L (category VARCHAR(10) NOT NULL, title NVARCHAR(300) NULL, party NVARCHAR(200) NULL, ref_no NVARCHAR(60) NULL,
                     due_date DATE NULL, amount DECIMAL(18,2) NOT NULL, basis NVARCHAR(120) NULL);

    -- ── agreement due dates falling next month (same date rule as the PO sweep / statutory sync) ──
    ;WITH ag AS (
        SELECT sa.agreement_sno, sa.agreement_no, sa.period_start_date AS ps, sa.period_end_date AS pe, sa.po_generation_day AS dd,
               rc.interval_unit AS iu, rc.interval_value AS iv, DATEFROMPARTS(YEAR(sa.period_start_date), MONTH(sa.period_start_date), 1) AS m0,
               sm.service_name, st.service_type_code AS type_code, sa.vendor_sno, sa.status,
               CAST(ROUND(ISNULL(sa.rate_amount, 0) * ISNULL(NULLIF(sa.qty, 0), 1), 2) AS DECIMAL(18,2)) AS rate_total
        FROM dbo.service_agreement sa
        JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
        JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
        JOIN dbo.recurrence_cadence_master rc ON rc.recurrence_cadence_sno = sa.recurrence_cadence_sno
        WHERE sa.is_active = 'Y' AND rc.interval_value > 0 AND sa.period_start_date <= @NextEnd AND sa.period_end_date >= @NextStart
          AND ((st.service_type_code IN ('FIXED_RECURRING', 'VARIABLE_RECURRING') AND sa.status = 'A')
               OR (st.service_type_code = 'STATUTORY' AND sa.status IN ('A', 'X')))
          AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = sa.com_sno AND (h.div_sno IS NULL OR h.div_sno = sa.div_sno)
                      AND (h.brn_sno IS NULL OR h.brn_sno = sa.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = sa.dept_sno))
    ),
    n AS (SELECT TOP (2400) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS k FROM sys.all_columns a CROSS JOIN sys.all_columns b),
    slot AS (
        SELECT ag.*,
               CASE WHEN ag.iu = 'DAY' THEN DATEADD(DAY, n.k * ag.iv, ag.ps)
                    WHEN ag.dd IS NULL THEN DATEADD(MONTH, n.k * ag.iv, ag.ps)
                    ELSE DATEADD(DAY, (CASE WHEN ag.dd > DAY(EOMONTH(DATEADD(MONTH, n.k * ag.iv, ag.m0))) THEN DAY(EOMONTH(DATEADD(MONTH, n.k * ag.iv, ag.m0))) ELSE ag.dd END) - 1,
                                 DATEADD(MONTH, n.k * ag.iv, ag.m0)) END AS due_date
        FROM ag CROSS JOIN n
        WHERE (ag.iu = 'DAY' AND n.k * ag.iv <= DATEDIFF(DAY, ag.ps, ag.pe)) OR (ag.iu = 'MONTH' AND n.k * ag.iv <= DATEDIFF(MONTH, ag.ps, ag.pe))
    )
    SELECT * INTO #Slot FROM slot WHERE due_date BETWEEN @NextStart AND @NextEnd AND due_date BETWEEN ps AND pe;

    -- Fixed / Unfixed
    INSERT INTO #L (category, title, party, ref_no, due_date, amount, basis)
    SELECT CASE s.type_code WHEN 'FIXED_RECURRING' THEN 'FIXED' ELSE 'UNFIXED' END, s.service_name, k.company_name, s.agreement_no, s.due_date,
           CASE WHEN s.type_code = 'FIXED_RECURRING' THEN COALESCE(last1.amount, s.rate_total) ELSE COALESCE(avg3.amount, s.rate_total) END,
           CASE WHEN s.type_code = 'FIXED_RECURRING' THEN CASE WHEN last1.amount IS NULL THEN N'Agreement rate' ELSE N'Last billed amount' END
                WHEN avg3.amount IS NULL THEN N'Approximate rate (never billed)' ELSE CONCAT(N'Average of last ', avg3.cnt, N' bill(s)') END
    FROM #Slot s
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = s.vendor_sno
    OUTER APPLY (SELECT TOP 1 CAST(c.net_cost AS DECIMAL(18,2)) AS amount FROM dbo.service_po_cycle c
                 WHERE c.agreement_sno = s.agreement_sno AND c.net_cost > 0 ORDER BY c.billing_period_start DESC, c.cycle_sno DESC) last1
    OUTER APPLY (SELECT CAST(AVG(x.net_cost) AS DECIMAL(18,2)) AS amount, COUNT(*) AS cnt
                 FROM (SELECT TOP 3 c.net_cost FROM dbo.service_po_cycle c WHERE c.agreement_sno = s.agreement_sno AND c.net_cost > 0
                       ORDER BY c.billing_period_start DESC, c.cycle_sno DESC) x) avg3
    WHERE s.type_code <> 'STATUTORY';

    -- Statutory agreement dues not yet posted to the register (posted / skipped ones are excluded)
    INSERT INTO #L (category, title, party, ref_no, due_date, amount, basis)
    SELECT 'STATUTORY', s.service_name, py.payee_name, s.agreement_no, s.due_date,
           CASE WHEN d.amount_type = 'FIXED' THEN s.rate_total ELSE COALESCE(avg3.amount, s.rate_total) END,
           CASE WHEN d.amount_type = 'FIXED' THEN N'Fixed due' WHEN avg3.amount IS NULL THEN N'Estimate on the agreement'
                ELSE CONCAT(N'Average of last ', avg3.cnt, N' due(s)') END
    FROM #Slot s
    JOIN dbo.service_agreement_statutory_due d ON d.agreement_sno = s.agreement_sno AND d.is_active = 'Y'
    LEFT JOIN dbo.statutory_payee py ON py.payee_sno = d.payee_sno
    OUTER APPLY (SELECT CAST(AVG(x.amount) AS DECIMAL(18,2)) AS amount, COUNT(*) AS cnt
                 FROM (SELECT TOP 3 c.amount FROM dbo.statutory_agreement_cycle c WHERE c.agreement_sno = s.agreement_sno AND c.amount > 0 AND c.status = 'Posted'
                       ORDER BY c.due_date DESC) x) avg3
    WHERE s.type_code = 'STATUTORY'
      AND NOT EXISTS (SELECT 1 FROM dbo.statutory_agreement_cycle c WHERE c.agreement_sno = s.agreement_sno AND c.due_date BETWEEN @NextStart AND @NextEnd);

    -- Statutory dues already raised for next month but still waiting for the amount
    INSERT INTO #L (category, title, party, ref_no, due_date, amount, basis)
    SELECT CASE WHEN c.due_date < @NextStart THEN 'OWED' ELSE 'STATUTORY' END, sm.service_name, py.payee_name, sa.agreement_no, c.due_date,
           CAST(COALESCE(avg3.amount, sa.rate_amount * ISNULL(NULLIF(sa.qty, 0), 1)) AS DECIMAL(18,2)), N'Waiting for the amount - estimate'
    FROM dbo.statutory_agreement_cycle c
    JOIN dbo.service_agreement sa ON sa.agreement_sno = c.agreement_sno AND sa.is_active = 'Y' AND sa.status IN ('A', 'X')
    JOIN dbo.service_agreement_statutory_due d ON d.agreement_sno = c.agreement_sno AND d.is_active = 'Y'
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    LEFT JOIN dbo.statutory_payee py ON py.payee_sno = d.payee_sno
    OUTER APPLY (SELECT CAST(AVG(x.amount) AS DECIMAL(18,2)) AS amount
                 FROM (SELECT TOP 3 y.amount FROM dbo.statutory_agreement_cycle y WHERE y.agreement_sno = c.agreement_sno AND y.amount > 0 AND y.status = 'Posted'
                       ORDER BY y.due_date DESC) x) avg3
    WHERE c.status = 'Waiting' AND c.due_date <= @NextEnd
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = sa.com_sno AND (h.div_sno IS NULL OR h.div_sno = sa.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = sa.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = sa.dept_sno));

    -- Open register entries (TDS / GST / others)
    INSERT INTO #L (category, title, party, ref_no, due_date, amount, basis)
    SELECT CASE WHEN p.due_date < @NextStart THEN 'OWED' WHEN p.kind = 'TDS' THEN 'TDS' ELSE 'STATUTORY' END,
           p.head_name, p.party_name, p.ref_no, p.due_date, p.amount, N'Open on Statutory Payments'
    FROM dbo.statutory_payable p
    WHERE p.status = 'Open' AND (p.due_date IS NULL OR p.due_date <= @NextEnd)
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = p.com_sno AND (h.div_sno IS NULL OR h.div_sno = p.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = p.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = p.dept_sno));

    -- TDS deducted on paid supplier payments that the register has not copied yet (same rule as sp_nt_SyncStatutoryTds)
    INSERT INTO #L (category, title, party, ref_no, due_date, amount, basis)
    SELECT CASE WHEN x.due_date < @NextStart THEN 'OWED' ELSE 'TDS' END, N'TDS u/s ' + d.section_code, k.company_name, d.section_code, x.due_date, d.tds_amount,
           N'Deducted, not yet in the register'
    FROM dbo.tds_deduction d
    JOIN dbo.payment_info p ON p.payment_sno = d.payment_sno
    CROSS APPLY (SELECT CASE WHEN MONTH(p.payment_date) = 3 THEN DATEFROMPARTS(YEAR(p.payment_date), 4, 30)
                             ELSE DATEADD(DAY, 7, EOMONTH(p.payment_date)) END AS due_date) x
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = d.vendor_sno
    WHERE d.tds_amount > 0 AND p.status = 'Processed' AND p.payment_date IS NOT NULL AND x.due_date <= @NextEnd
      AND NOT EXISTS (SELECT 1 FROM dbo.statutory_payable s WHERE s.deduction_sno = d.deduction_sno)
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = p.com_sno AND (h.div_sno IS NULL OR h.div_sno = p.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = p.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = p.dept_sno));

    -- ── other purchases + unpaid bills ───────────────────────────────────────
    SELECT iv.invoice_sno, iv.invoice_no, iv.due_date, iv.invoice_date, ISNULL(iv.invoice_amount, 0) AS amount, k.company_name,
           CASE WHEN po.po_type = 'RECURRING' OR EXISTS (SELECT 1 FROM dbo.service_po_cycle c WHERE c.po_basic_sno = iv.po_basic_sno) THEN 1 ELSE 0 END AS is_recurring,
           ISNULL((SELECT SUM(pad.amount) FROM dbo.invoice_allocation_details ia
                   JOIN dbo.payment_allocation_details pad ON pad.invoice_alloc_sno = ia.invoice_alloc_sno
                   JOIN dbo.payment_info pi ON pi.payment_sno = pad.payment_sno AND ISNULL(pi.is_active, 'Y') = 'Y'
                   WHERE ia.invoice_sno = iv.invoice_sno AND pi.status IN ('Processed', 'Pending Approval', 'Approved')), 0) AS settled
    INTO #Inv
    FROM dbo.invoice_info iv
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = iv.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = iv.vendor_sno
    WHERE ISNULL(iv.is_active, 'Y') = 'Y'
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = iv.com_sno AND (h.div_sno IS NULL OR h.div_sno = iv.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = iv.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = iv.dept_sno));

    INSERT INTO #L (category, title, party, ref_no, due_date, amount, basis)
    SELECT 'PURCHASES', N'Other purchases (non-recurring)', NULL, NULL, NULL, CAST(SUM(amount) / 3.0 AS DECIMAL(18,2)),
           CONCAT(N'Monthly average of ', COUNT(*), N' bill(s), last 3 full months')
    FROM #Inv
    WHERE is_recurring = 0 AND invoice_date >= DATEADD(MONTH, -3, @MonthStart) AND invoice_date < @MonthStart
    HAVING SUM(amount) > 0;

    INSERT INTO #L (category, title, party, ref_no, due_date, amount, basis)
    SELECT 'OWED', N'Unpaid bill', company_name, invoice_no, due_date, CAST(amount - settled AS DECIMAL(18,2)), N'Nothing paid or queued for this part'
    FROM #Inv
    WHERE amount - settled > 0.5 AND (due_date IS NULL OR due_date <= @NextEnd);

    -- Agreements that stop before next month: not counted, listed so a renewal is not forgotten
    INSERT INTO #L (category, title, party, ref_no, due_date, amount, basis)
    SELECT 'ENDING', sm.service_name, k.company_name, sa.agreement_no, sa.period_end_date,
           CAST(ROUND(ISNULL(sa.rate_amount, 0) * ISNULL(NULLIF(sa.qty, 0), 1), 2) AS DECIMAL(18,2)), N'Ends before next month - not counted'
    FROM dbo.service_agreement sa
    JOIN dbo.service_master sm ON sm.service_sno = sa.service_sno
    JOIN dbo.service_type_master st ON st.service_type_sno = sm.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = sa.vendor_sno
    WHERE sa.is_active = 'Y' AND sa.status = 'A' AND st.service_type_code IN ('FIXED_RECURRING', 'VARIABLE_RECURRING')
      AND sa.period_end_date >= @MonthStart AND sa.period_end_date < @NextStart
      AND EXISTS (SELECT 1 FROM #H h WHERE h.com_sno = sa.com_sno AND (h.div_sno IS NULL OR h.div_sno = sa.div_sno)
                  AND (h.brn_sno IS NULL OR h.brn_sno = sa.brn_sno) AND (h.dept_sno IS NULL OR h.dept_sno = sa.dept_sno));

    SELECT @NextStart AS month_start, @NextEnd AS month_end, CASE WHEN EXISTS (SELECT 1 FROM #H) THEN 0 ELSE 1 END AS no_scope;
    SELECT category, title, party, ref_no, due_date, amount, basis FROM #L WHERE amount > 0 ORDER BY category, amount DESC, due_date;
END;
