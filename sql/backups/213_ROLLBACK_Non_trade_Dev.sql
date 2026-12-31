SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 6. gate the Payment hand-off on an Approved Service GRN ─────────────────
-- Identical to sql/133 except the one marked predicate. A Service PO invoice is posted to the Payment list only once its PO
-- has an Approved Service GRN; invoices uploaded earlier simply wait (payable_invoice_sno stays NULL) and are picked up by the
-- next sync, which sp_nt_ApproveServiceGrn runs on final approval and the Payment list runs on every load.
CREATE OR ALTER PROCEDURE dbo.sp_nt_SyncServicePoInvoicesToPayables
    @jsonInput NVARCHAR(MAX) = NULL   -- optional { invoice_sno } to post a single service invoice
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @only INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.invoice_sno') AS INT);

    DECLARE @cand TABLE (
        svc_invoice_sno INT PRIMARY KEY, po_basic_sno INT, vendor_sno INT, vendor_invoice_no VARCHAR(50),
        invoice_date DATE, invoice_amount DECIMAL(18,2), doc_url NVARCHAR(500), remarks VARCHAR(500), uploaded_by VARCHAR(20),
        com_sno INT, div_sno INT, brn_sno INT, dept_sno INT);

    INSERT @cand
    SELECT si.invoice_sno, r.po_basic_sno, COALESCE(si.vendor_sno, po.vendor_sno), LEFT(si.invoice_no, 50),
           si.invoice_date, si.invoice_amount, si.invoice_doc_url, LEFT(si.remarks, 500), LEFT(si.uploaded_by, 20),
           po.com_sno, po.div_sno, po.brn_sno, po.dept_sno
    FROM dbo.service_po_invoice si
    JOIN dbo.service_po_cycle c ON c.cycle_sno = si.cycle_sno AND c.status = 'GENERATED'
    OUTER APPLY (
        -- the cycle's PO for this supplier when there is exactly one; else the cycle's single PO
        SELECT TOP 1 x.po_basic_sno
        FROM dbo.service_po_cycle_vendor x
        WHERE x.cycle_sno = si.cycle_sno AND x.po_basic_sno IS NOT NULL
          AND (si.vendor_sno IS NULL OR x.vendor_sno = si.vendor_sno)
          AND (SELECT COUNT(*) FROM dbo.service_po_cycle_vendor y
               WHERE y.cycle_sno = si.cycle_sno AND y.po_basic_sno IS NOT NULL
                 AND (si.vendor_sno IS NULL OR y.vendor_sno = si.vendor_sno)) = 1
    ) cvm
    CROSS APPLY (SELECT po_basic_sno = COALESCE(si.po_basic_sno, cvm.po_basic_sno, c.po_basic_sno)) r
    JOIN dbo.po_request_info po ON po.po_basic_sno = r.po_basic_sno
    WHERE si.is_active = 'Y' AND si.payable_invoice_sno IS NULL
      AND (@only IS NULL OR si.invoice_sno = @only)
      -- sql/140 GATE: the PO's Service GRN must be approved
      AND EXISTS (SELECT 1 FROM dbo.service_grn g WHERE g.po_basic_sno = r.po_basic_sno AND g.status = 'Approved')
      -- a split cycle whose supplier can't be told apart can't be attributed to one PO
      AND (si.po_basic_sno IS NOT NULL OR cvm.po_basic_sno IS NOT NULL
           OR (SELECT COUNT(*) FROM dbo.service_po_cycle_vendor z WHERE z.cycle_sno = si.cycle_sno) <= 1);

    IF NOT EXISTS (SELECT 1 FROM @cand) RETURN;

    BEGIN TRY
        BEGIN TRANSACTION;
        EXEC sp_getapplock @Resource = 'sync_service_po_invoices', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;

        DECLARE @svc INT, @po INT, @vendor INT, @vno VARCHAR(50), @idate DATE, @amt DECIMAL(18,2), @url NVARCHAR(500),
                @rem VARCHAR(500), @by VARCHAR(20), @com INT, @div INT, @brn INT, @dept INT,
                @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT, @invno VARCHAR(30), @inv INT;

        DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
            SELECT svc_invoice_sno, po_basic_sno, vendor_sno, vendor_invoice_no, invoice_date, invoice_amount, doc_url, remarks, uploaded_by, com_sno, div_sno, brn_sno, dept_sno
            FROM @cand ORDER BY svc_invoice_sno;
        OPEN cur;
        FETCH NEXT FROM cur INTO @svc, @po, @vendor, @vno, @idate, @amt, @url, @rem, @by, @com, @div, @brn, @dept;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            -- skip a PO with no line to allocate against (nothing to pay it to)
            IF EXISTS (SELECT 1 FROM dbo.po_item_details WHERE po_basic_sno = @po AND is_active IN ('1', 'Y'))
            BEGIN
                SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(invoice_no, 6) AS INT)), 0) + 1
                FROM dbo.invoice_info WITH (UPDLOCK, HOLDLOCK) WHERE invoice_no LIKE 'INV-' + @year + '-%';
                SET @invno = 'INV-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

                INSERT dbo.invoice_info (invoice_no, vendor_invoice_no, vendor_sno, po_basic_sno, com_sno, div_sno, brn_sno, dept_sno,
                                         invoice_date, invoice_amount, invoice_file_url, invoice_type, source_type, match_status,
                                         net_payable, remarks, is_active, created_by, created_date)
                VALUES (@invno, @vno, @vendor, @po, @com, @div, @brn, @dept, @idate, @amt, @url, 'SERVICE', 'STANDARD', 'Matched',
                        @amt, @rem, 'Y', @by, GETDATE());
                SET @inv = SCOPE_IDENTITY();

                -- split across the PO's lines pro-rata to net_cost; rounding lands on the first line
                DECLARE @lines TABLE (po_item_sno INT PRIMARY KEY, share DECIMAL(18,2));
                DELETE @lines;
                DECLARE @tot DECIMAL(18,2) = (SELECT SUM(ISNULL(net_cost, 0)) FROM dbo.po_item_details WHERE po_basic_sno = @po AND is_active IN ('1', 'Y'));
                DECLARE @n INT = (SELECT COUNT(*) FROM dbo.po_item_details WHERE po_basic_sno = @po AND is_active IN ('1', 'Y'));
                INSERT @lines
                SELECT po_item_sno, ROUND(CASE WHEN @tot > 0 THEN @amt * ISNULL(net_cost, 0) / @tot ELSE @amt / @n END, 2)
                FROM dbo.po_item_details WHERE po_basic_sno = @po AND is_active IN ('1', 'Y');
                UPDATE @lines SET share = share + (@amt - (SELECT SUM(share) FROM @lines)) WHERE po_item_sno = (SELECT MIN(po_item_sno) FROM @lines);

                INSERT dbo.invoice_allocation_details (invoice_sno, po_item_sno, bucket_type, allocated_amount, matched_qty_ratio,
                                                       hold_amount, release_amount, match_status, created_by, created_date, is_active)
                SELECT @inv, po_item_sno, 'SERVICE', share, 1, 0, share, 'Matched', @by, GETDATE(), 'Y' FROM @lines;

                UPDATE dbo.service_po_invoice SET payable_invoice_sno = @inv WHERE invoice_sno = @svc;
            END
            FETCH NEXT FROM cur INTO @svc, @po, @vendor, @vno, @idate, @amt, @url, @rem, @by, @com, @div, @brn, @dept;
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
-- ── 2. apply a reverse file ─────────────────────────────────────────────────
-- @jsonInput: { batch_sno, uploaded_by, file_name, file_content, hierarchy?, unmatched_count?,
--               lines: [{ batch_item_sno, line_no, status: PAID|PENDING|REJECTED|RETURNED, amount, utr_no?, bank_ref_no?,
--                         debit_date? 'yyyy-mm-dd', credit_at? 'yyyy-mm-dd hh:mm:ss', reason_code?, reason? }] }
-- grn-service matched each line of the file to a line of this run (reverseFile.js); this checks it again and applies it.
-- -> 1: the reverse file row with its counts   2: one row per line - what it was, what it is now, and what happened (result):
--       PAID | UPDATED (new UTR on a paid line) | PENDING | FAILED (back in Payment Run) | UNCHANGED | IGNORED (an older answer) | ERROR
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApplyPaymentReverseFile
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @bsno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.batch_sno') AS INT),
            @by VARCHAR(30) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.uploaded_by'))), ''),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy'),
            @unmatched INT = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.unmatched_count') AS INT), 0),
            @fname NVARCHAR(260), @content NVARCHAR(MAX);
    -- OPENJSON ... WITH: JSON_VALUE would cut the file at 4000 characters
    SELECT @fname = LEFT(NULLIF(LTRIM(RTRIM(f.file_name)), N''), 260), @content = f.file_content
    FROM OPENJSON(@jsonInput) WITH (file_name NVARCHAR(400) '$.file_name', file_content NVARCHAR(MAX) '$.file_content') f;

    IF @by IS NULL THROW 56301, 'uploaded_by is required.', 1;
    IF @bsno IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.payment_batch WHERE batch_sno = @bsno) THROW 56302, 'Payment run not found.', 1;
    IF @hier IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.payment_batch b
        CROSS APPLY OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
        WHERE b.batch_sno = @bsno AND h.com_sno = b.com_sno AND (h.div_sno IS NULL OR h.div_sno = b.div_sno) AND (h.brn_sno IS NULL OR h.brn_sno = b.brn_sno))
        THROW 56303, 'You do not have access to this payment run.', 1;
    IF @fname IS NULL SET @fname = N'reverse file';

    DECLARE @in TABLE (rn INT IDENTITY(1,1), batch_item_sno INT, line_no INT, status VARCHAR(10), amount DECIMAL(18,2), utr_no VARCHAR(40), bank_ref_no VARCHAR(40),
                       debit_date DATE, credit_at DATETIME, reason_code VARCHAR(20), reason NVARCHAR(300));
    INSERT INTO @in (batch_item_sno, line_no, status, amount, utr_no, bank_ref_no, debit_date, credit_at, reason_code, reason)
    SELECT TRY_CAST(j.batch_item_sno AS INT), TRY_CAST(j.line_no AS INT), LEFT(UPPER(LTRIM(RTRIM(j.status))), 10), TRY_CAST(j.amount AS DECIMAL(18,2)),
           LEFT(NULLIF(LTRIM(RTRIM(j.utr_no)), ''), 40), LEFT(NULLIF(LTRIM(RTRIM(j.bank_ref_no)), ''), 40),
           TRY_CAST(j.debit_date AS DATE), TRY_CONVERT(DATETIME, j.credit_at, 120),
           LEFT(NULLIF(LTRIM(RTRIM(j.reason_code)), ''), 20), LEFT(NULLIF(LTRIM(RTRIM(j.reason)), N''), 300)
    FROM OPENJSON(@jsonInput, '$.lines') WITH (
        batch_item_sno NVARCHAR(30) '$.batch_item_sno', line_no NVARCHAR(30) '$.line_no', status NVARCHAR(30) '$.status', amount NVARCHAR(40) '$.amount',
        utr_no NVARCHAR(100) '$.utr_no', bank_ref_no NVARCHAR(100) '$.bank_ref_no', debit_date NVARCHAR(30) '$.debit_date', credit_at NVARCHAR(30) '$.credit_at',
        reason_code NVARCHAR(100) '$.reason_code', reason NVARCHAR(1000) '$.reason') j;

    IF NOT EXISTS (SELECT 1 FROM @in) THROW 56304, 'The reverse file has no line for this payment run.', 1;
    IF EXISTS (SELECT 1 FROM @in WHERE batch_item_sno IS NULL OR status IS NULL OR status NOT IN ('PAID', 'PENDING', 'REJECTED', 'RETURNED'))
        THROW 56305, 'Every line needs a run line and a status of PAID, PENDING, REJECTED or RETURNED.', 1;
    IF EXISTS (SELECT batch_item_sno FROM @in GROUP BY batch_item_sno HAVING COUNT(*) > 1)
        THROW 56306, 'The same payment is in the reverse file more than once.', 1;
    IF EXISTS (SELECT 1 FROM @in x LEFT JOIN dbo.payment_batch_item i ON i.batch_item_sno = x.batch_item_sno AND i.batch_sno = @bsno WHERE i.batch_item_sno IS NULL)
        THROW 56307, 'A line of the reverse file is not a payment of this run.', 1;
    IF EXISTS (SELECT 1 FROM @in x JOIN dbo.payment_batch_item i ON i.batch_item_sno = x.batch_item_sno
               WHERE i.channel <> 'BANK' OR UPPER(ISNULL(i.mode, '')) NOT IN ('NEFT', 'RTGS'))
        THROW 56308, 'Only the NEFT / RTGS transfers of the bank file can have a bank answer.', 1;
    DECLARE @badAmt NVARCHAR(500) = (
        SELECT STRING_AGG(CAST(i.line_no AS VARCHAR(10)), ', ') FROM @in x JOIN dbo.payment_batch_item i ON i.batch_item_sno = x.batch_item_sno
        WHERE x.amount IS NULL OR ABS(x.amount - i.amount) > 0.004);
    IF @badAmt IS NOT NULL
    BEGIN
        DECLARE @badAmtMsg NVARCHAR(700) = N'The amount in the reverse file is not what the run sent, on line(s) ' + @badAmt + N'.';
        THROW 56309, @badAmtMsg, 1;
    END
    IF EXISTS (SELECT 1 FROM @in WHERE status = 'PAID' AND utr_no IS NULL AND bank_ref_no IS NULL)
        THROW 56310, 'A paid line needs its UTR (or the bank''s reference).', 1;

    DECLARE @res TABLE (batch_item_sno INT PRIMARY KEY, payment_sno INT, old_status VARCHAR(10), new_status VARCHAR(10), result VARCHAR(10), message NVARCHAR(400));
    DECLARE @bno VARCHAR(30) = (SELECT batch_no FROM dbo.payment_batch WHERE batch_sno = @bsno), @rf INT, @now DATETIME = GETDATE();

    BEGIN TRANSACTION;
    BEGIN TRY
        -- the same lock as making a run: a payment going back to Payment Run must not be picked by a run being made right now
        DECLARE @lk INT;
        EXEC @lk = sp_getapplock @Resource = N'pay_run_batch', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
        IF @lk < 0 THROW 56311, 'A payment run is being made right now - please upload the reverse file again in a moment.', 1;

        INSERT INTO dbo.payment_reverse_file (batch_sno, file_name, file_content, line_count, unmatched_count, uploaded_by)
        VALUES (@bsno, @fname, @content, (SELECT COUNT(*) FROM @in), @unmatched, @by);
        SET @rf = SCOPE_IDENTITY();

        DECLARE @rn INT = 1, @last INT = (SELECT MAX(rn) FROM @in),
                @bi INT, @st VARCHAR(10), @utr VARCHAR(40), @ref VARCHAR(40), @dd DATE, @ca DATETIME, @rc VARCHAR(20), @rs NVARCHAR(300),
                @cur VARCHAR(10), @curUtr VARCHAR(40), @p INT, @pstatus VARCHAR(20), @pbatch INT, @pno VARCHAR(30), @j INT, @rj INT, @result VARCHAR(10), @msg NVARCHAR(400);
        WHILE @rn <= @last
        BEGIN
            SELECT @bi = batch_item_sno, @st = status, @utr = utr_no, @ref = bank_ref_no, @dd = debit_date, @ca = credit_at, @rc = reason_code, @rs = reason
            FROM @in WHERE rn = @rn;
            SELECT @cur = i.bank_status, @curUtr = i.utr_no, @p = i.payment_sno FROM dbo.payment_batch_item i WITH (UPDLOCK) WHERE i.batch_item_sno = @bi;
            SELECT @pstatus = status, @pbatch = batch_sno, @pno = payment_no, @j = journal_sno FROM dbo.payment_info WITH (UPDLOCK) WHERE payment_sno = @p;
            SELECT @result = NULL, @msg = NULL, @rj = NULL;

            IF @st = 'PAID'
            BEGIN
                IF @cur IS NULL OR @cur = 'PENDING'
                BEGIN
                    UPDATE dbo.payment_batch_item
                    SET bank_status = 'PAID', utr_no = @utr, bank_ref_no = ISNULL(@ref, bank_ref_no), bank_debit_date = @dd, bank_credit_at = @ca,
                        bank_reason_code = NULL, bank_reason = NULL, bank_updated_at = @now, bank_updated_by = @by, reverse_file_sno = @rf
                    WHERE batch_item_sno = @bi;
                    INSERT INTO dbo.payment_approval_history (payment_sno, action_type, status_by, comment)
                    VALUES (@p, 'BANK_PAID', @by, LEFT(N'Bank paid it in ' + @bno + ISNULL(N' · UTR ' + @utr, N'') + ISNULL(N' · ref ' + @ref, N''), 500));
                    SELECT @result = 'PAID', @msg = N'Paid' + ISNULL(N' · UTR ' + @utr, N'');
                END
                ELSE IF @cur = 'PAID'
                BEGIN
                    IF @utr IS NOT NULL AND ISNULL(@curUtr, '') <> @utr
                    BEGIN
                        UPDATE dbo.payment_batch_item
                        SET utr_no = @utr, bank_ref_no = ISNULL(@ref, bank_ref_no), bank_debit_date = ISNULL(@dd, bank_debit_date), bank_credit_at = ISNULL(@ca, bank_credit_at),
                            bank_updated_at = @now, bank_updated_by = @by, reverse_file_sno = @rf
                        WHERE batch_item_sno = @bi;
                        SELECT @result = 'UPDATED', @msg = N'Already paid - UTR changed from ' + ISNULL(@curUtr, N'(none)') + N' to ' + @utr;
                    END
                    ELSE SELECT @result = 'UNCHANGED', @msg = N'Already marked paid';
                END
                ELSE SELECT @result = 'IGNORED', @msg = N'The bank had already ' + LOWER(@cur) + N' it, so it went back to Payment Run - this older answer is not used';
            END
            ELSE IF @st = 'PENDING'
            BEGIN
                IF @cur IS NULL
                BEGIN
                    UPDATE dbo.payment_batch_item
                    SET bank_status = 'PENDING', utr_no = ISNULL(@utr, utr_no), bank_ref_no = ISNULL(@ref, bank_ref_no), bank_debit_date = ISNULL(@dd, bank_debit_date),
                        bank_reason_code = @rc, bank_reason = @rs, bank_updated_at = @now, bank_updated_by = @by, reverse_file_sno = @rf
                    WHERE batch_item_sno = @bi;
                    SELECT @result = 'PENDING', @msg = N'Bank is still processing it';
                END
                ELSE IF @cur = 'PENDING' SELECT @result = 'UNCHANGED', @msg = N'Still pending at the bank';
                ELSE SELECT @result = 'IGNORED', @msg = N'The bank already answered ' + @cur + N' - this older answer is not used';
            END
            ELSE   -- REJECTED / RETURNED: not paid
            BEGIN
                IF @cur IN ('REJECTED', 'RETURNED') SELECT @result = 'UNCHANGED', @msg = N'Already back in Payment Run';
                ELSE IF @pstatus <> 'Processed' OR ISNULL(@pbatch, -1) <> @bsno
                    SELECT @result = 'IGNORED', @msg = N'The payment is no longer paid in this run (now ' + ISNULL(@pstatus, N'?') + N')';
                ELSE IF EXISTS (SELECT 1 FROM dbo.nt_supplier_advance_payment a WHERE a.payment_sno = @p AND a.is_active = 'Y' AND a.adjusted_amount > 0)
                    SELECT @result = 'ERROR', @msg = N'This payment created a supplier advance that a later payment already used - reverse that payment first';
                ELSE
                BEGIN
                    -- 1. reverse its journal (lines swapped), the old one is marked Reversed
                    IF @j IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.acct_journal WHERE journal_sno = @j AND status = 'Posted')
                    BEGIN
                        INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, dept_sno, status, reverses_journal_sno, created_by)
                        SELECT CAST(@now AS DATE), 'PAYMENT_REVERSAL', @p,
                               LEFT(N'Bank ' + LOWER(@st) + N' payment ' + @pno + N' (' + @bno + N')' + ISNULL(N': ' + @rs, N''), 300),
                               com_sno, div_sno, brn_sno, dept_sno, 'Posted', @j, @by
                        FROM dbo.acct_journal WHERE journal_sno = @j;
                        SET @rj = SCOPE_IDENTITY();
                        UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@rj AS VARCHAR(6)), 6) WHERE journal_sno = @rj;
                        INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno, grn_item_sno, qty, subcat_sno, is_suspense)
                        SELECT @rj, head_sno, credit, debit, vendor_sno, grn_item_sno, qty, subcat_sno, is_suspense FROM dbo.acct_journal_line WHERE journal_sno = @j;
                        UPDATE dbo.acct_journal SET status = 'Reversed' WHERE journal_sno = @j;
                    END
                    -- 2. an advance this payment created (none is used yet - checked above) is not real either
                    UPDATE dbo.nt_supplier_advance_payment SET is_active = 'N' WHERE payment_sno = @p AND is_active = 'Y';
                    -- 3. back to Payment Run, with everything it reserved
                    UPDATE dbo.payment_info
                    SET status = 'Approved', batch_sno = NULL, processed_at = NULL, journal_sno = NULL, modified_by = @by, modified_date = @now
                    WHERE payment_sno = @p;
                    INSERT INTO dbo.payment_approval_history (payment_sno, action_type, status_by, comment)
                    VALUES (@p, 'BANK_FAILED', @by, LEFT(N'Bank ' + LOWER(@st) + N' it in ' + @bno + ISNULL(N' · ' + @rc, N'') + ISNULL(N' · ' + @rs, N'') + N'. Back in Payment Run.', 500));
                    UPDATE dbo.payment_batch_item
                    SET bank_status = @st, utr_no = ISNULL(@utr, utr_no), bank_ref_no = ISNULL(@ref, bank_ref_no), bank_debit_date = ISNULL(@dd, bank_debit_date),
                        bank_credit_at = ISNULL(@ca, bank_credit_at), bank_reason_code = @rc, bank_reason = @rs, bank_updated_at = @now, bank_updated_by = @by,
                        reverse_file_sno = @rf, reversal_journal_sno = @rj, returned_to_run = 'Y'
                    WHERE batch_item_sno = @bi;
                    SELECT @result = 'FAILED', @msg = N'Not paid' + ISNULL(N' - ' + @rs, N'') + N'. Back in Payment Run';
                END
            END

            IF @result IN ('PAID', 'UPDATED', 'PENDING', 'FAILED')
                INSERT INTO dbo.payment_bank_event (batch_item_sno, reverse_file_sno, payment_sno, old_status, new_status, utr_no, bank_reason_code, bank_reason, reversal_journal_sno, created_by)
                VALUES (@bi, @rf, @p, @cur, @st, @utr, @rc, @rs, @rj, @by);
            INSERT INTO @res (batch_item_sno, payment_sno, old_status, new_status, result, message)
            VALUES (@bi, @p, @cur, CASE WHEN @result IN ('PAID', 'UPDATED', 'PENDING', 'FAILED') THEN @st ELSE @cur END, @result, @msg);
            SET @rn += 1;
        END

        UPDATE dbo.payment_reverse_file
        SET paid_count = (SELECT COUNT(*) FROM @res WHERE result IN ('PAID', 'UPDATED')),
            failed_count = (SELECT COUNT(*) FROM @res WHERE result = 'FAILED'),
            pending_count = (SELECT COUNT(*) FROM @res WHERE result = 'PENDING'),
            unchanged_count = (SELECT COUNT(*) FROM @res WHERE result IN ('UNCHANGED', 'IGNORED')),
            error_count = (SELECT COUNT(*) FROM @res WHERE result = 'ERROR')
        WHERE reverse_file_sno = @rf;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT r.reverse_file_sno, r.batch_sno, @bno AS batch_no, r.file_name, r.line_count, r.paid_count, r.failed_count, r.pending_count, r.unchanged_count,
           r.error_count, r.unmatched_count, r.uploaded_by, CONVERT(VARCHAR(30), r.uploaded_at, 120) AS uploaded_at
    FROM dbo.payment_reverse_file r WHERE r.reverse_file_sno = @rf;
    SELECT x.batch_item_sno, x.payment_sno, p.payment_no, i.line_no, i.vendor_name, i.amount, x.old_status, x.new_status, x.result, x.message,
           i.utr_no, i.bank_reason_code, i.bank_reason, rj.journal_no AS reversal_journal_no,
           p.status AS payment_status, p.created_by, p.com_sno, p.div_sno, p.brn_sno, p.dept_sno
    FROM @res x
    JOIN dbo.payment_batch_item i ON i.batch_item_sno = x.batch_item_sno
    JOIN dbo.payment_info p ON p.payment_sno = x.payment_sno
    LEFT JOIN dbo.acct_journal rj ON rj.journal_sno = i.reversal_journal_sno
    ORDER BY i.line_no;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_GetGRNsForAssetTags ──
-- ============================================================
-- 59_asset_tags_exclude_perishable.sql   (Non_trade_Dev)
-- GRN Asset Tags: only product lines (prod_sno set) whose subcategory stock type is
-- Regular or Asset get tags. Perishable lines are skipped everywhere
-- (unit count on the GRN list, tag generation, tag listing).
-- Re-runnable.
-- ============================================================

-- approved GRNs with how many taggable units / tags each has
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNsForAssetTags
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.grn_basic_sno,
           'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
           b.po_basic_sno, p.po_df_no AS po_no, k.company_name AS vendor_name,
           CONVERT(VARCHAR(10), b.received_date, 120) AS received_date,
           CONVERT(VARCHAR(30), b.approved_at, 120) AS approved_at,
           b.com_sno, b.div_sno, b.brn_sno, b.dept_sno,
           (SELECT COUNT(*) FROM dbo.grn_item_details gi
             WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y'
               AND gi.prod_sno IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM dbo.product_master pm
                                 JOIN dbo.subcategory_master sc ON sc.subcat_sno = pm.subcat_sno
                                WHERE pm.prod_sno = gi.prod_sno AND sc.subcat_stock_type = 'Perishable')) AS item_count,
           (SELECT ISNULL(SUM(CASE WHEN gi.received_qty - ISNULL(gi.rejected_qty, 0) >= 1
                                   THEN CAST(FLOOR(gi.received_qty - ISNULL(gi.rejected_qty, 0)) AS INT) ELSE 0 END), 0)
              FROM dbo.grn_item_details gi
             WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y'
               AND gi.prod_sno IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM dbo.product_master pm
                                 JOIN dbo.subcategory_master sc ON sc.subcat_sno = pm.subcat_sno
                                WHERE pm.prod_sno = gi.prod_sno AND sc.subcat_stock_type = 'Perishable')) AS unit_count,
           (SELECT COUNT(*) FROM dbo.grn_asset_tags t WHERE t.grn_basic_sno = b.grn_basic_sno AND t.replaces_tag_code IS NULL) AS tag_count
    FROM dbo.grn_basic_info b
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = b.vendor_sno
    WHERE b.is_active = 'Y' AND b.status IN ('Approved', 'Received')
    ORDER BY b.grn_basic_sno DESC;
END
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
    -- POs that arrive on the SAME supplier invoice: [12, 15, ...]. They are merged under @po_basic_sno (the main PO).
    DECLARE @merge          NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.merge_po_snos');

    IF @po_basic_sno IS NULL OR @invoice_no IS NULL
       OR @received_qty IS NULL OR @received_date IS NULL
    BEGIN
        RAISERROR('po_basic_sno, invoice_no, received_qty and received_date are required.', 16, 1);
        RETURN;
    END

    DECLARE @children TABLE (po_basic_sno INT PRIMARY KEY);
    IF @merge IS NOT NULL
        INSERT INTO @children (po_basic_sno)
        SELECT DISTINCT TRY_CAST(j.[value] AS INT)
        FROM OPENJSON(@merge) j
        WHERE TRY_CAST(j.[value] AS INT) IS NOT NULL AND TRY_CAST(j.[value] AS INT) <> @po_basic_sno;

    BEGIN TRY
        BEGIN TRANSACTION;

        IF EXISTS (SELECT 1 FROM @children)
        BEGIN
            DECLARE @mv INT, @mc INT, @md INT, @mb INT, @mdp INT, @mpo VARCHAR(50), @mst CHAR(1), @mact CHAR(1), @mmerged INT, @mamend INT;
            SELECT @mv = vendor_sno, @mc = com_sno, @md = div_sno, @mb = brn_sno, @mdp = dept_sno, @mpo = po_df_no,
                   @mst = status, @mact = is_active, @mmerged = merged_into_po_sno, @mamend = amends_po_sno
            FROM dbo.po_request_info WHERE po_basic_sno = @po_basic_sno;

            IF @mpo IS NULL AND @mv IS NULL
                THROW 53310, 'The main PO was not found.', 1;
            IF @mmerged IS NOT NULL OR @mamend IS NOT NULL
                THROW 53310, 'The main PO is itself merged into another PO or is an amendment PO, so other POs cannot be merged under it.', 1;

            -- every merged PO: same supplier, same company/division/branch/department (one GRN approval route), approved,
            -- not yet received at the gate, not already merged, and not a main PO of its own
            DECLARE @bad NVARCHAR(500);
            SELECT @bad = STRING_AGG(ISNULL(p.po_df_no, CAST(c.po_basic_sno AS VARCHAR(12))), ', ')
            FROM @children c
            LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = c.po_basic_sno
            WHERE p.po_basic_sno IS NULL OR p.is_active <> 'Y' OR p.status <> 'A'
               OR p.vendor_sno IS NULL OR @mv IS NULL OR p.vendor_sno <> @mv
               OR ISNULL(p.com_sno, -1) <> ISNULL(@mc, -1) OR ISNULL(p.div_sno, -1) <> ISNULL(@md, -1)
               OR ISNULL(p.brn_sno, -1) <> ISNULL(@mb, -1) OR ISNULL(p.dept_sno, -1) <> ISNULL(@mdp, -1)
               OR p.merged_into_po_sno IS NOT NULL OR p.amends_po_sno IS NOT NULL
               OR EXISTS (SELECT 1 FROM dbo.nt_gate_entry g WHERE g.po_basic_sno = p.po_basic_sno)
               OR EXISTS (SELECT 1 FROM dbo.po_request_info x WHERE x.merged_into_po_sno = p.po_basic_sno);
            IF @bad IS NOT NULL
            BEGIN
                DECLARE @msg NVARCHAR(2048) = N'These POs cannot be merged under ' + ISNULL(@mpo, CAST(@po_basic_sno AS NVARCHAR(12)))
                    + N': ' + @bad + N'. A merged PO must be approved, from the same supplier and the same company / division / branch / department, with no gate entry yet.';
                THROW 53311, @msg, 1;
            END
        END

        -- Sequential per-year gate no: GE-YYYY-NNNNNN
        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
        DECLARE @seq  INT;

        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(gate_entry_no, 6) AS INT)), 0) + 1
        FROM dbo.nt_gate_entry WITH (UPDLOCK, HOLDLOCK)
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
        DECLARE @gate_entry_sno INT = SCOPE_IDENTITY();

        -- the other POs on this invoice become child POs of the main PO
        UPDATE p SET merged_into_po_sno = @po_basic_sno, merged_gate_entry_sno = @gate_entry_sno
        FROM dbo.po_request_info p JOIN @children c ON c.po_basic_sno = p.po_basic_sno;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT
        g.gate_entry_sno,
        g.gate_entry_no,
        g.status,
        (SELECT STRING_AGG(mc.po_df_no, ', ') WITHIN GROUP (ORDER BY mc.po_basic_sno)
           FROM dbo.po_request_info mc WHERE mc.merged_into_po_sno = g.po_basic_sno) AS merged_po_nos
    FROM dbo.nt_gate_entry g
    WHERE g.gate_entry_sno = @gate_entry_sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateDebitNote
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @grn_basic_sno INT           = JSON_VALUE(@jsonInput, '$.grn_basic_sno');
    DECLARE @remarks       VARCHAR(500)  = JSON_VALUE(@jsonInput, '$.remarks');
    DECLARE @created_by    VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.created_by');
    DECLARE @items         NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.items');

    IF @grn_basic_sno IS NULL
    BEGIN
        RAISERROR('grn_basic_sno is required.', 16, 1);
        RETURN;
    END

    IF @items IS NULL OR NOT EXISTS (SELECT 1 FROM OPENJSON(@items))
    BEGIN
        RAISERROR('At least one item is required.', 16, 1);
        RETURN;
    END

    DECLARE @po_basic_sno INT, @vendor_sno INT, @com_sno INT, @div_sno INT, @brn_sno INT, @dept_sno INT, @gate_entry_sno INT;

    SELECT @po_basic_sno = po_basic_sno, @vendor_sno = vendor_sno,
           @com_sno = com_sno, @div_sno = div_sno, @brn_sno = brn_sno, @dept_sno = dept_sno,
           @gate_entry_sno = gate_entry_sno
    FROM dbo.grn_basic_info
    WHERE grn_basic_sno = @grn_basic_sno AND is_active = 'Y';

    IF @po_basic_sno IS NULL
    BEGIN
        RAISERROR('GRN not found.', 16, 1);
        RETURN;
    END

    DECLARE @po_no VARCHAR(50);
    SELECT @po_no = po_df_no FROM dbo.po_request_info WHERE po_basic_sno = @po_basic_sno;
    IF @po_no IS NULL OR LEN(LTRIM(RTRIM(@po_no))) = 0
        SET @po_no = 'PO' + CAST(@po_basic_sno AS VARCHAR(20));

    DECLARE @vendor_invoice_no VARCHAR(100), @vendor_invoice_date DATE;
    IF @gate_entry_sno IS NOT NULL
        SELECT @vendor_invoice_no = invoice_no, @vendor_invoice_date = invoice_date
        FROM dbo.nt_gate_entry
        WHERE gate_entry_sno = @gate_entry_sno;

    DECLARE @lineItems TABLE (
        grn_item_sno   INT,
        po_item_sno    INT,
        prod_sno       INT,
        prod_name      VARCHAR(255),
        specification  VARCHAR(500),
        unit_name      VARCHAR(50),
        reason_type    VARCHAR(20),
        qty            DECIMAL(18,2),
        unit_price     DECIMAL(18,2),
        remarks        VARCHAR(500)
    );

    INSERT INTO @lineItems (grn_item_sno, po_item_sno, prod_sno, prod_name, specification, unit_name, reason_type, qty, unit_price, remarks)
    SELECT grn_item_sno, po_item_sno, prod_sno, prod_name, specification, unit_name, reason_type, qty, ISNULL(unit_price, 0), remarks
    FROM OPENJSON(@items)
    WITH (
        grn_item_sno   INT           '$.grn_item_sno',
        po_item_sno    INT           '$.po_item_sno',
        prod_sno       INT           '$.prod_sno',
        prod_name      VARCHAR(255)  '$.prod_name',
        specification  VARCHAR(500)  '$.specification',
        unit_name      VARCHAR(50)   '$.unit_name',
        reason_type    VARCHAR(20)   '$.reason_type',
        qty            DECIMAL(18,2) '$.qty',
        unit_price     DECIMAL(18,2) '$.unit_price',
        remarks        VARCHAR(500)  '$.remarks'
    );

    IF EXISTS (SELECT 1 FROM @lineItems WHERE qty IS NULL OR qty <= 0)
    BEGIN
        RAISERROR('Every item requires a quantity greater than 0.', 16, 1);
        RETURN;
    END

    IF EXISTS (SELECT 1 FROM @lineItems WHERE reason_type NOT IN ('Damage', 'Shortage', 'Return'))
    BEGIN
        RAISERROR('reason_type must be Damage, Shortage or Return.', 16, 1);
        RETURN;
    END

    DECLARE @debit_note_sno INT;

    BEGIN TRANSACTION;
    BEGIN TRY
        -- Sequence resets per PO: DN-<po_df_no>-001, DN-<po_df_no>-002, ...
        DECLARE @prefix VARCHAR(56) = 'DN-' + @po_no + '-';
        DECLARE @seq INT;

        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(debit_note_no, 3) AS INT)), 0) + 1
        FROM dbo.debit_note_basic_info
        WHERE po_basic_sno = @po_basic_sno
          AND debit_note_no LIKE @prefix + '%';

        DECLARE @debit_note_no VARCHAR(60) = @prefix + RIGHT('000' + CAST(@seq AS VARCHAR(3)), 3);

        DECLARE @total_qty DECIMAL(18,2), @total_amount DECIMAL(18,2);
        SELECT @total_qty = SUM(qty), @total_amount = SUM(qty * unit_price) FROM @lineItems;

        INSERT INTO dbo.debit_note_basic_info (
            debit_note_no, grn_basic_sno, po_basic_sno, vendor_sno, com_sno, div_sno, brn_sno, dept_sno,
            debit_note_date, total_qty, total_amount, remarks, status, is_active, created_by, created_date,
            vendor_invoice_no, vendor_invoice_date
        )
        VALUES (
            @debit_note_no, @grn_basic_sno, @po_basic_sno, @vendor_sno, @com_sno, @div_sno, @brn_sno, @dept_sno,
            GETDATE(), @total_qty, @total_amount, @remarks, 'Raised', 'Y', @created_by, GETDATE(),
            @vendor_invoice_no, @vendor_invoice_date
        );

        SET @debit_note_sno = SCOPE_IDENTITY();

        INSERT INTO dbo.debit_note_item_details (
            debit_note_sno, grn_item_sno, po_item_sno, prod_sno, prod_name, specification,
            unit_name, reason_type, qty, unit_price, amount, remarks, is_active
        )
        SELECT
            @debit_note_sno, grn_item_sno, po_item_sno, prod_sno, prod_name, specification,
            unit_name, reason_type, qty, unit_price, (qty * unit_price), remarks, 'Y'
        FROM @lineItems;

        INSERT INTO dbo.debit_note_history_data (
            event_type, debit_note_sno, po_basic_sno, grn_basic_sno, remarks, status_by
        )
        VALUES (
            'Debit Note Raised', @debit_note_sno, @po_basic_sno, @grn_basic_sno, @remarks, @created_by
        );

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT
        b.debit_note_sno,
        b.debit_note_no,
        b.grn_basic_sno,
        b.po_basic_sno,
        @po_no                                        AS po_no,
        b.vendor_sno,
        b.vendor_invoice_no,
        CONVERT(VARCHAR(10), b.vendor_invoice_date, 120) AS vendor_invoice_date,
        CONVERT(VARCHAR(10), b.debit_note_date, 120)  AS debit_note_date,
        b.total_qty,
        b.total_amount,
        b.remarks,
        b.status,
        CONVERT(VARCHAR(30), b.created_date, 120) AS created_at
    FROM dbo.debit_note_basic_info b
    WHERE b.debit_note_sno = @debit_note_sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- The debit note list inner-joined the GRN; asset debit notes have none, so LEFT JOIN it and expose the asset ref.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetAllDebitNotes
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @status VARCHAR(20) = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
        SET @status = JSON_VALUE(@jsonInput, '$.status');

    SELECT
        b.debit_note_sno,
        b.debit_note_no,
        b.grn_basic_sno,
        CASE WHEN g.grn_basic_sno IS NULL THEN NULL
             ELSE 'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6) END AS grn_no,
        b.po_basic_sno,
        p.po_df_no                                  AS po_no,
        b.vendor_sno,
        k.company_name                               AS vendor_name,
        c.com_name                                   AS com_name,
        b.vendor_invoice_no,
        CONVERT(VARCHAR(10), b.vendor_invoice_date, 120) AS vendor_invoice_date,
        CONVERT(VARCHAR(10), b.debit_note_date, 120)  AS debit_note_date,
        b.total_qty,
        b.total_amount,
        b.remarks,
        b.status,
        b.created_by                                  AS raised_by,
        CONVERT(VARCHAR(30), b.created_date, 120)      AS created_at,
        b.asset_request_sno,
        ar.request_no                                 AS asset_request_no,
        (
            SELECT
                di.debit_note_item_sno,
                di.grn_item_sno,
                di.po_item_sno,
                di.prod_sno,
                di.prod_name,
                di.specification,
                di.unit_name,
                di.reason_type,
                di.qty,
                di.unit_price,
                di.amount,
                di.remarks
            FROM dbo.debit_note_item_details di
            WHERE di.debit_note_sno = b.debit_note_sno
              AND di.is_active = 'Y'
            FOR JSON PATH
        )                                              AS items
    FROM dbo.debit_note_basic_info b
    LEFT JOIN dbo.grn_basic_info g  ON g.grn_basic_sno = b.grn_basic_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k  ON k.kyc_basic_info_sno = b.vendor_sno
    LEFT JOIN dbo.company_master c  ON c.com_sno = b.com_sno
    LEFT JOIN dbo.nt_asset_requests ar ON ar.asset_req_sno = b.asset_request_sno
    WHERE b.is_active = 'Y'
      AND (@status IS NULL OR b.status = @status)
    ORDER BY b.debit_note_sno DESC;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- 175_amc_warranty_covers.sql   (Non_trade_Dev)
--
-- Service Agreement > "AMC / Warranty" tab.
--   A supplier's quotation line can carry extra covers (Warranty / AMC / Others) - stored per line in
--   supplier_quotation_items.additional_json (sql/144). Once the goods have been received on a GRN and that
--   GRN is APPROVED, every such cover is listed on the Service Agreement screen so the department can see
--   what is still under warranty / AMC, from when, until when, and on what terms.
--
--   sp_nt_GetAmcWarrantyCovers   one row per (PO line x cover), only for lines received on an approved GRN
--
-- How a cover is traced:
--   GRN line -> PO line (grn_item_details.po_item_sno) -> PO (po_request_info: pr_basic_sno + vendor_sno)
--   -> the SELECTED + APPROVED quotation of that PR/supplier -> its line with the same pr_item_sno -> additional_json.
--   (sp_nt_ApproveSupplierQuotation builds the PO lines 1:1 from that quotation, keyed on pr_item_sno.)
--
-- Rules:
--   * "Approved GRN" = status 'Approved', or legacy 'Received' (rows created before the sql/40 approval gate;
--     sql/40 treats those as already approved). Pending / Rejected GRNs show nothing.
--   * Cover starts on the received date of the FIRST approved GRN that received the line (partial
--     deliveries: later GRNs do not restart the period); received_qty is the total across approved GRNs.
--   * ends = start + period (years, halves allowed -> whole months). status: ACTIVE, EXPIRING (<= 30 days
--     left), EXPIRED, or NO_PERIOD when the quotation gave no usable period.
--   * Org scope: @jsonInput { hierarchy: [{com_sno,div_sno,brn_sno}] } on the PO's company/division/branch
--     (same rule as sp_nt_GetServiceGrns). Absent = no filter; the API always sends it ([] = nothing).
--   * Read-only. Dates are returned as plain yyyy-mm-dd strings (no time zone to shift).
-- Rollback: DROP PROCEDURE dbo.sp_nt_GetAmcWarrantyCovers;   Re-runnable.
-- ============================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetAmcWarrantyCovers
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @h NVARCHAR(MAX) = CASE WHEN ISJSON(@jsonInput) = 1 THEN JSON_QUERY(@jsonInput, '$.hierarchy') END;
    DECLARE @today DATE = CAST(GETDATE() AS DATE);

    ;WITH cov AS (
        SELECT
            pid.po_item_sno, pid.po_basic_sno, pid.prod_sno, pid.specification,
            COALESCE(NULLIF(LTRIM(RTRIM(pid.prod_name)), ''), pm.prod_name, sm.service_name) AS product_name,
            po.po_df_no, po.vendor_sno, po.com_sno, po.div_sno, po.brn_sno, po.dept_sno,
            r.grn_basic_sno, r.grn_no, r.grn_created_date, r.received_date, r.approved_at,
            r.grn_count, r.received_qty, r.unit_name,
            c.cover_type, c.label, c.cost_type, c.terms,
            TRY_CAST(c.years AS DECIMAL(9, 2)) AS years_num
        FROM dbo.po_item_details pid
        JOIN dbo.po_request_info po ON po.po_basic_sno = pid.po_basic_sno AND po.is_active = 'Y'
        -- the first approved GRN that received this PO line (+ totals over all approved GRNs)
        CROSS APPLY (
            SELECT TOP 1
                   g.grn_basic_sno, g.grn_no, g.created_date AS grn_created_date, g.received_date, g.approved_at, gi.unit_name,
                   COUNT(*) OVER () AS grn_count,
                   SUM(gi.received_qty) OVER () AS received_qty
            FROM dbo.grn_item_details gi
            JOIN dbo.grn_basic_info g ON g.grn_basic_sno = gi.grn_basic_sno
            WHERE gi.po_item_sno = pid.po_item_sno
              AND gi.is_active = 'Y' AND g.is_active = 'Y'
              AND g.status IN ('Approved', 'Received')
              AND ISNULL(gi.received_qty, 0) > 0
            ORDER BY g.received_date, g.grn_basic_sno
        ) r
        -- the selected, approved quotation this line was ordered from
        CROSS APPLY (
            SELECT TOP 1 qi.additional_json
            FROM dbo.supplier_quotation_info q
            JOIN dbo.supplier_quotation_items qi ON qi.sq_basic_sno = q.sq_basic_sno AND qi.is_active = '1'
            WHERE q.pr_basic_sno = po.pr_basic_sno AND q.vendor_sno = po.vendor_sno
              AND q.status = 'A' AND q.is_selected = '1' AND q.is_active = '1'
              AND qi.pr_item_sno = pid.pr_item_sno
              AND qi.additional_json IS NOT NULL AND ISJSON(qi.additional_json) = 1
            ORDER BY q.sq_basic_sno DESC
        ) sq
        CROSS APPLY OPENJSON(sq.additional_json) WITH (
            cover_type NVARCHAR(20)  '$.type',
            label      NVARCHAR(100) '$.label',
            years      NVARCHAR(20)  '$.years',
            cost_type  NVARCHAR(20)  '$.cost_type',
            terms      NVARCHAR(MAX) '$.terms'
        ) c
        LEFT JOIN dbo.product_master pm ON pm.prod_sno = pid.prod_sno
        LEFT JOIN dbo.service_master sm ON sm.service_sno = pid.service_sno
        WHERE c.cover_type IN ('Warranty', 'AMC', 'Other')
          AND (@h IS NULL
               OR EXISTS (SELECT 1 FROM OPENJSON(@h) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') x
                          WHERE x.com_sno = po.com_sno
                            AND (x.div_sno IS NULL OR x.div_sno = po.div_sno)
                            AND (x.brn_sno IS NULL OR x.brn_sno = po.brn_sno)))
    ),
    dated AS (
        SELECT cov.*,
               CASE WHEN years_num > 0 THEN DATEADD(MONTH, CAST(ROUND(years_num * 12, 0) AS INT), received_date) END AS end_date
        FROM cov
    )
    SELECT
        CONCAT(d.po_item_sno, ':', d.cover_type)                                       AS cover_key,
        d.cover_type,
        CASE WHEN d.cover_type = 'Other' THEN ISNULL(NULLIF(LTRIM(RTRIM(d.label)), ''), 'Other') ELSE d.cover_type END AS cover_name,
        d.years_num                                                                     AS period_years,
        d.cost_type,
        d.terms,
        d.po_basic_sno,
        d.po_df_no                                                                      AS po_no,
        d.po_item_sno,
        d.prod_sno,
        d.product_name,
        d.specification,
        d.vendor_sno,
        k.company_name                                                                  AS vendor_name,
        d.com_sno, d.div_sno, d.brn_sno, d.dept_sno,
        v.com_name, v.brn_name, v.dept_name,
        d.grn_basic_sno,
        'GRN-' + CAST(YEAR(d.grn_created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(d.grn_no AS VARCHAR(6)), 6) AS grn_no,
        d.grn_count,
        d.received_qty,
        d.unit_name,
        CONVERT(VARCHAR(10), d.received_date, 120)                                      AS start_date,
        CONVERT(VARCHAR(10), d.end_date, 120)                                           AS end_date,
        CONVERT(VARCHAR(10), d.approved_at, 120)                                        AS grn_approved_date,
        CASE WHEN d.end_date IS NULL THEN NULL ELSE DATEDIFF(DAY, @today, d.end_date) END AS days_left,
        CASE WHEN d.end_date IS NULL THEN 'NO_PERIOD'
             WHEN d.end_date < @today THEN 'EXPIRED'
             WHEN DATEDIFF(DAY, @today, d.end_date) <= 30 THEN 'EXPIRING'
             ELSE 'ACTIVE' END                                                          AS cover_status
    FROM dated d
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = d.vendor_sno
    LEFT JOIN dbo.vw_ActiveDeptRecords v
           ON v.com_sno = d.com_sno AND v.div_sno = d.div_sno AND v.brn_sno = d.brn_sno AND v.dept_sno = d.dept_sno
    -- still-running covers first (soonest to end on top), expired ones last
    ORDER BY CASE WHEN d.end_date IS NOT NULL AND d.end_date < @today THEN 1 ELSE 0 END,
             CASE WHEN d.end_date IS NULL THEN 1 ELSE 0 END,
             d.end_date, d.po_basic_sno DESC, d.po_item_sno, d.cover_type;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_GetDebitNotesForSupplier: notes without a GRN are shown too ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetDebitNotesForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @kyc_basic_info_sno INT = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');

    SELECT
        b.debit_note_sno,
        b.debit_note_no,
        b.grn_basic_sno,
        'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6) AS grn_no,
        b.po_basic_sno,
        p.po_df_no                                  AS po_no,
        c.com_name                                   AS com_name,
        b.vendor_invoice_no,
        CONVERT(VARCHAR(10), b.vendor_invoice_date, 120) AS vendor_invoice_date,
        CONVERT(VARCHAR(10), b.debit_note_date, 120)  AS debit_note_date,
        b.total_qty,
        b.total_amount,
        b.remarks,
        b.status
    FROM dbo.debit_note_basic_info b
    LEFT JOIN dbo.grn_basic_info g       ON g.grn_basic_sno = b.grn_basic_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.company_master c  ON c.com_sno = b.com_sno
    WHERE b.is_active = 'Y'
      AND b.vendor_sno = @kyc_basic_info_sno
    ORDER BY b.debit_note_sno DESC;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_GetDebitNoteDetailForSupplier: notes without a GRN are shown too ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetDebitNoteDetailForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @kyc_basic_info_sno INT = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');
    DECLARE @debit_note_sno     INT = JSON_VALUE(@jsonInput, '$.debit_note_sno');

    SELECT
        b.debit_note_sno,
        b.debit_note_no,
        b.grn_basic_sno,
        'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6) AS grn_no,
        b.po_basic_sno,
        p.po_df_no                                  AS po_no,
        c.com_name                                   AS com_name,
        b.vendor_invoice_no,
        CONVERT(VARCHAR(10), b.vendor_invoice_date, 120) AS vendor_invoice_date,
        CONVERT(VARCHAR(10), b.debit_note_date, 120)  AS debit_note_date,
        b.total_qty,
        b.total_amount,
        b.remarks,
        b.status,
        (
            SELECT
                di.debit_note_item_sno,
                di.prod_name,
                di.specification,
                di.unit_name,
                di.reason_type,
                di.qty,
                di.unit_price,
                di.amount,
                di.remarks
            FROM dbo.debit_note_item_details di
            WHERE di.debit_note_sno = b.debit_note_sno
              AND di.is_active = 'Y'
            FOR JSON PATH
        )                                              AS items
    FROM dbo.debit_note_basic_info b
    LEFT JOIN dbo.grn_basic_info g       ON g.grn_basic_sno = b.grn_basic_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.company_master c  ON c.com_sno = b.com_sno
    WHERE b.debit_note_sno = @debit_note_sno
      AND b.vendor_sno = @kyc_basic_info_sno
      AND b.is_active = 'Y';
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- What a scanned tag is. Recordsets: 1 tag (no row = unknown tag), 2 issue lines it can be raised against.
-- @jsonInput: { tag_code, hierarchy }
CREATE OR ALTER PROCEDURE dbo.sp_nt_AssetScan
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @tag VARCHAR(30) = UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.tag_code'))));
    DECLARE @h NVARCHAR(MAX) = ISNULL(JSON_QUERY(@jsonInput, '$.hierarchy'), '[]');

    DECLARE @H_ TABLE (com_sno INT, div_sno INT, brn_sno INT);
    INSERT INTO @H_ SELECT com_sno, div_sno, brn_sno FROM OPENJSON(@h) WITH (com_sno INT, div_sno INT, brn_sno INT);

    DECLARE @lines TABLE (sr_item_sno INT, issue_ref VARCHAR(30), item_sno INT, item_code VARCHAR(50), item_name VARCHAR(255),
        uom VARCHAR(20), com_sno INT, div_sno INT, brn_sno INT, dept_sno INT, dept_name NVARCHAR(200), issue_date VARCHAR(19), open_qty DECIMAL(18,2));
    DECLARE @bound INT = (SELECT sr_item_sno FROM dbo.nt_asset_units u WHERE u.tag_code = @tag
        AND (u.is_transferred = 'Y' OR u.replaces_tag IS NOT NULL OR u.replaced_by_tag IS NOT NULL
             OR EXISTS (SELECT 1 FROM dbo.nt_asset_requests q WHERE q.tag_code = u.tag_code AND q.status NOT IN ('Rejected','Cancelled'))));

    IF @bound IS NOT NULL   -- already linked: its own line, at the unit's current location
        INSERT INTO @lines
        SELECT l.sr_item_sno, r.request_no, l.item_sno, i.item_code, i.item_name, i.uom,
               u.com_sno, u.div_sno, u.brn_sno, u.dept_sno, dp.dept_name, CONVERT(VARCHAR(19), r.issued_at, 120), 1
        FROM dbo.nt_asset_units u
        JOIN dbo.nt_stock_request_items l ON l.sr_item_sno = u.sr_item_sno
        JOIN dbo.nt_stock_requests r ON r.request_sno = l.request_sno
        JOIN dbo.nt_inventory_items i ON i.item_sno = l.item_sno
        LEFT JOIN dbo.dept_master dp ON dp.dept_sno = u.dept_sno
        WHERE u.tag_code = @tag;
    ELSE
        INSERT INTO @lines SELECT * FROM dbo.fn_nt_AssetTagLines(@tag);

    DELETE l FROM @lines l WHERE NOT EXISTS (SELECT 1 FROM @H_ h WHERE h.com_sno = l.com_sno
        AND (h.div_sno IS NULL OR h.div_sno = l.div_sno) AND (h.brn_sno IS NULL OR h.brn_sno = l.brn_sno));

    SELECT t.tag_code, t.prod_sno, t.prod_name, pm.prod_code, t.replaces_tag_code,
           'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6) AS grn_no,
           CONVERT(VARCHAR(10), g.received_date, 120) AS grn_date,
           g.vendor_sno AS supplier_sno, k.company_name AS supplier_name,
           COALESCE(NULLIF(pi.agreed_unit_price, 0), NULLIF(gi.received_unit_price, 0), NULLIF(gi.po_unit_price, 0), 0) AS unit_price,
           t.print_count, s.state,
           CAST(CASE WHEN @bound IS NOT NULL THEN 1 ELSE 0 END AS BIT) AS is_linked,
           (SELECT TOP 1 request_no FROM dbo.nt_asset_requests q WHERE (q.tag_code = t.tag_code OR q.replacement_tag_code = t.tag_code)
              AND q.status NOT IN ('Completed','Closed','Rejected','Cancelled','Replaced') ORDER BY q.asset_req_sno DESC) AS open_request_no,
           (SELECT TOP 1 transfer_no FROM dbo.nt_asset_transfers x WHERE x.tag_code = t.tag_code
              AND x.status IN ('Pending Approval','Approved') ORDER BY x.transfer_sno DESC) AS open_transfer_no
    FROM dbo.grn_asset_tags t
    JOIN dbo.grn_basic_info g ON g.grn_basic_sno = t.grn_basic_sno
    JOIN dbo.grn_item_details gi ON gi.grn_item_sno = t.grn_item_sno
    LEFT JOIN dbo.po_item_details pi ON pi.po_item_sno = gi.po_item_sno
    LEFT JOIN dbo.product_master pm ON pm.prod_sno = t.prod_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = g.vendor_sno
    CROSS APPLY dbo.fn_nt_AssetTagState(t.tag_code) s
    WHERE t.tag_code = @tag;

    SELECT * FROM @lines ORDER BY issue_date DESC, sr_item_sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── one payment's invoices: everything an approver needs to decide ──────────
-- @jsonInput: { payment_sno } -> per invoice: dates, PO, taxable value / GST, 2B status, what the invoice may be paid in all, what OTHER
-- payments hold or have paid, what this payment pays, what is left after it, the GST that waits for GSTR-2B, the TDS taken on it by this
-- payment (section / rate / amount) and the invoice as captured at GRN (number, date, amount, file).
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPaymentInvoiceFigures
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @pay INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_sno') AS INT);
    DECLARE @own BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.payment_info WHERE payment_sno = @pay AND status NOT IN ('Rejected', 'Cancelled')) THEN 1 ELSE 0 END;
    SELECT l.invoice_sno, l.invoice_no, l.supplier_invoice_no, i.invoice_amount,
           CAST(i.invoice_amount - t.taxable_eff AS DECIMAL(18,2)) AS gst_amount,
           t.payable_total, CAST(t.paid_all - CASE WHEN @own = 1 THEN l.amount ELSE 0 END AS DECIMAL(18,2)) AS paid_other,
           l.amount AS this_amount,
           CAST(t.payable_total - (t.paid_all - CASE WHEN @own = 1 THEN l.amount ELSE 0 END) - l.amount AS DECIMAL(18,2)) AS balance_after,
           CAST(t.on_hold_2b AS BIT) AS on_hold_2b, t.hold_2b,
           -- (sql/75)
           i.invoice_date, i.due_date, l.po_no, t.taxable_eff AS taxable_value, i.itc_status, i.invoice_file_url, k.gst_no AS supplier_gstin,
           CASE WHEN LEN(ISNULL(LTRIM(RTRIM(k.gst_no)), '')) < 15 THEN 'No GST'
                WHEN ISNULL(i.itc_status, '') IN ('Eligible', 'Ineligible') THEN 'In GSTR-2B'
                WHEN ISNULL(i.payment_hold_override, 'N') = 'Y' THEN 'Hold released by Accounts'
                ELSE 'Not in GSTR-2B' END AS gstr2b_status,
           r.filing_period AS gstr2b_period,
           td.section_code AS tds_section, td.rate_pct AS tds_rate_pct, td.base_amount AS tds_base, td.tds_amount AS tds_this_payment,
           td.section_rate_pct AS tds_section_rate_pct, td.rate_entered_by AS tds_rate_entered_by, CONVERT(VARCHAR(30), td.rate_entered_at, 120) AS tds_rate_entered_at,
           gr.grn_label, gr.grn_invoice_no, gr.grn_invoice_date, gr.grn_invoice_amount, gr.grn_invoice_doc_url, gr.grn_taxable_value
    FROM dbo.fn_nt_PaymentLines(@pay) l
    JOIN dbo.invoice_info i ON i.invoice_sno = l.invoice_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = i.vendor_sno
    LEFT JOIN dbo.gstr2b_row r ON r.row_sno = i.gstr2b_row_sno
    CROSS APPLY (
        SELECT SUM(bp.release_amount) AS payable_total, SUM(bp.settled + bp.reserved) AS paid_all,
               MAX(CAST(bp.on_hold_2b AS INT)) AS on_hold_2b, SUM(bp.hold_2b) AS hold_2b, MAX(bp.taxable_eff) AS taxable_eff
        FROM dbo.invoice_allocation_details a CROSS APPLY dbo.fn_nt_BillPayable(a.invoice_alloc_sno) bp
        WHERE a.invoice_sno = l.invoice_sno AND a.is_active = 'Y'
    ) t
    OUTER APPLY (
        SELECT TOP 1 d.section_code, d.rate_pct, SUM(d.base_amount) OVER () AS base_amount, SUM(d.tds_amount) OVER () AS tds_amount,
               d.section_rate_pct, d.rate_entered_by, d.rate_entered_at
        FROM dbo.tds_deduction d WHERE d.payment_sno = @pay AND d.invoice_sno = l.invoice_sno
    ) td
    OUTER APPLY (
        SELECT TOP 1 'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6) AS grn_label,
               g.doc_ref_no AS grn_invoice_no, g.invoice_date AS grn_invoice_date, g.invoice_amount AS grn_invoice_amount,
               g.invoice_doc_url AS grn_invoice_doc_url, g.invoice_taxable_value AS grn_taxable_value
        FROM dbo.grn_basic_info g
        WHERE g.is_active = 'Y' AND g.vendor_sno = i.vendor_sno
          AND (g.payable_invoice_sno = i.invoice_sno OR dbo.fn_nt_NormInvoiceNo(g.doc_ref_no) = dbo.fn_nt_NormInvoiceNo(i.vendor_invoice_no))
        ORDER BY CASE WHEN g.payable_invoice_sno = i.invoice_sno THEN 0 ELSE 1 END, g.grn_basic_sno
    ) gr
    ORDER BY l.invoice_sno;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_GetCreditNotesForSupplier: notes without a GRN are shown too ──
-- Credit notes now show (and group by) the supplier's invoice, like debit notes do.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetCreditNotesForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @kyc_basic_info_sno INT = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');

    SELECT
        b.credit_note_sno,
        b.credit_note_no,
        b.grn_basic_sno,
        'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6) AS grn_no,
        b.po_basic_sno,
        p.po_df_no                                   AS po_no,
        c.com_name                                   AS com_name,
        k.invoice_no                                 AS vendor_invoice_no,
        CONVERT(VARCHAR(10), ge.invoice_date, 120)   AS vendor_invoice_date,
        CONVERT(VARCHAR(10), b.credit_note_date, 120) AS credit_note_date,
        b.total_qty,
        b.total_amount,
        b.remarks,
        b.status
    FROM dbo.credit_note_basic_info b
    LEFT JOIN dbo.grn_basic_info g       ON g.grn_basic_sno = b.grn_basic_sno
    LEFT JOIN dbo.nt_gate_entry ge  ON ge.gate_entry_sno = g.gate_entry_sno
    LEFT JOIN dbo.fn_nt_SupplierNoteKeys(@kyc_basic_info_sno) k ON k.note_kind = 'CREDIT' AND k.note_sno = b.credit_note_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.company_master c  ON c.com_sno = b.com_sno
    WHERE b.is_active = 'Y'
      AND b.vendor_sno = @kyc_basic_info_sno
    ORDER BY b.credit_note_sno DESC;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_GetCreditNoteDetailForSupplier: notes without a GRN are shown too ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetCreditNoteDetailForSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @kyc_basic_info_sno INT = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');
    DECLARE @credit_note_sno    INT = JSON_VALUE(@jsonInput, '$.credit_note_sno');

    SELECT
        b.credit_note_sno,
        b.credit_note_no,
        b.grn_basic_sno,
        'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6) AS grn_no,
        b.po_basic_sno,
        p.po_df_no                                   AS po_no,
        c.com_name                                   AS com_name,
        k.invoice_no                                 AS vendor_invoice_no,
        CONVERT(VARCHAR(10), ge.invoice_date, 120)   AS vendor_invoice_date,
        CONVERT(VARCHAR(10), b.credit_note_date, 120) AS credit_note_date,
        b.total_qty,
        b.total_amount,
        b.remarks,
        b.status,
        (
            SELECT
                ci.credit_note_item_sno,
                ci.prod_name,
                ci.specification,
                ci.unit_name,
                ci.reason_type,
                ci.qty,
                ci.unit_price,
                ci.amount,
                ci.remarks
            FROM dbo.credit_note_item_details ci
            WHERE ci.credit_note_sno = b.credit_note_sno
              AND ci.is_active = 'Y'
            FOR JSON PATH
        )                                              AS items
    FROM dbo.credit_note_basic_info b
    LEFT JOIN dbo.grn_basic_info g       ON g.grn_basic_sno = b.grn_basic_sno
    LEFT JOIN dbo.nt_gate_entry ge  ON ge.gate_entry_sno = g.gate_entry_sno
    LEFT JOIN dbo.fn_nt_SupplierNoteKeys(@kyc_basic_info_sno) k ON k.note_kind = 'CREDIT' AND k.note_sno = b.credit_note_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.company_master c  ON c.com_sno = b.com_sno
    WHERE b.credit_note_sno = @credit_note_sno
      AND b.vendor_sno = @kyc_basic_info_sno
      AND b.is_active = 'Y';
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 5. Auto debit (shortage) / credit (excess) notes ─────────────────────────
-- @jsonInput: { grn_basic_sno, created_by }
-- Works only on lines with an invoice qty, nothing held for approval, and no notes
-- raised yet. Safe inside the caller's transaction (no transaction of its own).
CREATE OR ALTER PROCEDURE dbo.sp_nt_GRN_RaiseAutoNotes
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @grn_basic_sno INT = JSON_VALUE(@jsonInput, '$.grn_basic_sno');
    DECLARE @created_by VARCHAR(20) = JSON_VALUE(@jsonInput, '$.created_by');

    DECLARE @po_basic_sno INT, @vendor_sno INT, @com INT, @div INT, @brn INT, @dept INT;
    SELECT @po_basic_sno = po_basic_sno, @vendor_sno = vendor_sno,
           @com = com_sno, @div = div_sno, @brn = brn_sno, @dept = dept_sno
    FROM dbo.grn_basic_info WHERE grn_basic_sno = @grn_basic_sno AND is_active = 'Y';
    IF @po_basic_sno IS NULL RETURN;

    DECLARE @lines TABLE (
        grn_item_sno INT, po_item_sno INT, prod_sno INT, prod_name VARCHAR(255), specification VARCHAR(500),
        unit_name VARCHAR(50), shortage DECIMAL(18,2), excess DECIMAL(18,2), unit_price DECIMAL(18,2)
    );

    INSERT INTO @lines
    SELECT gi.grn_item_sno, gi.po_item_sno, gi.prod_sno, gi.prod_name, gi.specification, gi.unit_name,
           CASE WHEN gi.invoice_qty > gi.received_qty THEN gi.invoice_qty - gi.received_qty ELSE 0 END,
           CASE WHEN gi.received_qty > gi.invoice_qty THEN gi.received_qty - gi.invoice_qty ELSE 0 END,
           ISNULL(pi.agreed_unit_price, ISNULL(gi.received_unit_price, 0))
    FROM dbo.grn_item_details gi
    LEFT JOIN dbo.po_item_details pi ON pi.po_item_sno = gi.po_item_sno
    WHERE gi.grn_basic_sno = @grn_basic_sno AND gi.is_active = 'Y'
      AND gi.notes_raised = 'N' AND ISNULL(gi.hold_qty, 0) = 0
      AND gi.invoice_qty IS NOT NULL
      AND (gi.invoice_uom IS NULL OR gi.unit_name IS NULL OR LOWER(LTRIM(RTRIM(gi.invoice_uom))) = LOWER(LTRIM(RTRIM(gi.unit_name))));

    -- refresh the stored shortage / excess (they change when held qty is rejected)
    UPDATE gi SET shortage_qty = l.shortage, excess_qty = l.excess
    FROM dbo.grn_item_details gi JOIN @lines l ON l.grn_item_sno = gi.grn_item_sno;

    DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT, @tq DECIMAL(18,2), @ta DECIMAL(18,2);

    IF EXISTS (SELECT 1 FROM @lines WHERE shortage > 0)
    BEGIN
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(debit_note_no, 6) AS INT)), 0) + 1
        FROM dbo.debit_note_basic_info WHERE debit_note_no LIKE 'DN-' + @year + '-%';
        DECLARE @dn_no VARCHAR(30) = 'DN-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
        SELECT @tq = SUM(shortage), @ta = SUM(shortage * unit_price) FROM @lines WHERE shortage > 0;
        INSERT INTO dbo.debit_note_basic_info (debit_note_no, grn_basic_sno, po_basic_sno, vendor_sno, com_sno, div_sno, brn_sno, dept_sno,
            debit_note_date, total_qty, total_amount, remarks, status, is_active, created_by, created_date)
        VALUES (@dn_no, @grn_basic_sno, @po_basic_sno, @vendor_sno, @com, @div, @brn, @dept,
            GETDATE(), @tq, @ta, 'Auto: received less than supplier invoice qty', 'Raised', 'Y', @created_by, GETDATE());
        DECLARE @dn INT = SCOPE_IDENTITY();
        INSERT INTO dbo.debit_note_item_details (debit_note_sno, grn_item_sno, po_item_sno, prod_sno, prod_name, specification,
            unit_name, reason_type, qty, unit_price, amount, remarks, is_active)
        SELECT @dn, grn_item_sno, po_item_sno, prod_sno, prod_name, specification, unit_name, 'Shortage',
               shortage, unit_price, shortage * unit_price, 'Invoice qty more than received', 'Y'
        FROM @lines WHERE shortage > 0;
        INSERT INTO dbo.debit_note_history_data (event_type, debit_note_sno, po_basic_sno, grn_basic_sno, remarks, status_by)
        VALUES ('Debit Note Raised', @dn, @po_basic_sno, @grn_basic_sno, 'Auto: shortage vs supplier invoice', @created_by);
    END

    IF EXISTS (SELECT 1 FROM @lines WHERE excess > 0)
    BEGIN
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(credit_note_no, 6) AS INT)), 0) + 1
        FROM dbo.credit_note_basic_info WHERE credit_note_no LIKE 'CN-' + @year + '-%';
        DECLARE @cn_no VARCHAR(30) = 'CN-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
        SELECT @tq = SUM(excess), @ta = SUM(excess * unit_price) FROM @lines WHERE excess > 0;
        INSERT INTO dbo.credit_note_basic_info (credit_note_no, grn_basic_sno, po_basic_sno, vendor_sno, com_sno, div_sno, brn_sno, dept_sno,
            credit_note_date, total_qty, total_amount, remarks, status, is_active, created_by, created_date)
        VALUES (@cn_no, @grn_basic_sno, @po_basic_sno, @vendor_sno, @com, @div, @brn, @dept,
            GETDATE(), @tq, @ta, 'Auto: received more than supplier invoice qty (accepted)', 'Raised', 'Y', @created_by, GETDATE());
        DECLARE @cn INT = SCOPE_IDENTITY();
        INSERT INTO dbo.credit_note_item_details (credit_note_sno, grn_item_sno, po_item_sno, prod_sno, prod_name, specification,
            unit_name, reason_type, qty, unit_price, amount, remarks, is_active)
        SELECT @cn, grn_item_sno, po_item_sno, prod_sno, prod_name, specification, unit_name, 'Excess',
               excess, unit_price, excess * unit_price, 'Received more than invoice qty', 'Y'
        FROM @lines WHERE excess > 0;
    END

    UPDATE gi SET notes_raised = 'Y'
    FROM dbo.grn_item_details gi JOIN @lines l ON l.grn_item_sno = gi.grn_item_sno;
END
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
           p.po_df_no AS po_no, k.company_name AS vendor_name, gi.invoice_qty, gi.invoice_uom,
           r.amendment_po_sno, apo.po_df_no AS amendment_po_no
    FROM dbo.nt_grn_excess_requests r
    JOIN dbo.grn_basic_info b ON b.grn_basic_sno = r.grn_basic_sno
    LEFT JOIN dbo.grn_item_details gi ON gi.grn_item_sno = r.grn_item_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = r.po_basic_sno
    LEFT JOIN dbo.po_request_info apo ON apo.po_basic_sno = r.amendment_po_sno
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
    DECLARE @amend_po INT = NULL;

    BEGIN TRANSACTION;
    BEGIN TRY
        IF @action = 'ACCEPT'
        BEGIN
            UPDATE dbo.grn_item_details SET hold_qty = 0, excess_status = 'Accepted' WHERE grn_item_sno = @item;
            UPDATE dbo.nt_grn_excess_requests SET status = 'Accepted', acted_by = @by, acted_at = GETDATE(), remarks = @remarks WHERE excess_sno = @id;
            -- the accepted excess becomes an amendment PO of the PO that owns the line (already received, so it is born Received)
            DECLARE @amendJson NVARCHAR(MAX) = (SELECT @id AS excess_sno, @by AS created_by FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            EXEC dbo.sp_nt_RaiseExcessAmendmentPO @jsonInput = @amendJson, @amend_po_sno = @amend_po OUTPUT;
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

        -- rejecting returns the qty, so the PO's received status may drop back; accepting can complete it
        DECLARE @own_po INT = (SELECT pi.po_basic_sno FROM dbo.grn_item_details gi JOIN dbo.po_item_details pi ON pi.po_item_sno = gi.po_item_sno WHERE gi.grn_item_sno = @item);
        DECLARE @rcvJson NVARCHAR(MAX) = (SELECT ISNULL(@own_po, @po) AS po_basic_sno FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        EXEC dbo.sp_nt_RefreshPoReceiptStatus @jsonInput = @rcvJson;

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
           gi.prod_sno, gi.po_item_sno, gi.warehouse_location_sno, gi.received_unit_price,
           r.amendment_po_sno, apo.po_df_no AS amendment_po_no
    FROM dbo.nt_grn_excess_requests r
    JOIN dbo.grn_basic_info b ON b.grn_basic_sno = r.grn_basic_sno
    JOIN dbo.grn_item_details gi ON gi.grn_item_sno = r.grn_item_sno
    LEFT JOIN dbo.po_request_info apo ON apo.po_basic_sno = r.amendment_po_sno
    WHERE r.excess_sno = @id;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- @jsonInput: { tag_code, sr_item_sno, to_dept_sno, reason, raised_by, raised_by_name, hierarchy }
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateAssetTransfer
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @tag VARCHAR(30) = UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.tag_code')))),
            @sr_item INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.sr_item_sno') AS INT),
            @to INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.to_dept_sno') AS INT),
            @reason VARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.reason'))), ''),
            @by VARCHAR(50) = JSON_VALUE(@jsonInput, '$.raised_by'),
            @by_name VARCHAR(255) = JSON_VALUE(@jsonInput, '$.raised_by_name'),
            @h NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy');
    IF @by IS NULL OR @sr_item IS NULL OR @to IS NULL THROW 53030, 'Choose the asset and where it is going.', 1;
    IF @reason IS NULL THROW 53030, 'A reason is required.', 1;
    DECLARE @id INT;
    BEGIN TRANSACTION;
    DECLARE @com INT, @div INT, @brn INT, @dept INT;
    EXEC dbo.sp_nt_AssetBindTag @tag = @tag, @sr_item = @sr_item, @h = @h, @com = @com OUTPUT, @div = @div OUTPUT, @brn = @brn OUTPUT, @dept = @dept OUTPUT;

    DECLARE @tcom INT, @tdiv INT, @tbrn INT;
    SELECT @tcom = com_sno, @tdiv = div_sno, @tbrn = brn_sno FROM dbo.dept_master WHERE dept_sno = @to AND is_active = 'Y';
    IF @tcom IS NULL THROW 53031, 'The receiving department was not found.', 1;
    IF @tcom <> @com THROW 53031, 'An asset can be transferred only within the same company.', 1;
    IF @to = @dept THROW 53031, 'The asset is already in that department.', 1;

    DECLARE @stage INT, @appr VARCHAR(50);
    SELECT TOP 1 @stage = c.stage_order, @appr = c.approver_ecno FROM dbo.nt_asset_approval_config c
    WHERE c.entity = 'TRANSFER' AND c.is_active = 'Y' AND c.approver_ecno <> @by
      AND (c.dept_sno = @dept OR (c.dept_sno IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.nt_asset_approval_config c2 WHERE c2.entity = 'TRANSFER' AND c2.is_active = 'Y' AND c2.dept_sno = @dept)))
    ORDER BY c.stage_order, c.cfg_sno;
    IF @appr IS NULL THROW 53032, 'No transfer approver is configured other than you. Ask for one to be added.', 1;

    DECLARE @prefix VARCHAR(12) = 'ATR-' + CAST(YEAR(GETDATE()) AS VARCHAR(4)) + '-';
    DECLARE @n INT = (SELECT ISNULL(MAX(TRY_CAST(RIGHT(transfer_no, 4) AS INT)), 0) + 1
                      FROM dbo.nt_asset_transfers WITH (UPDLOCK, HOLDLOCK) WHERE transfer_no LIKE @prefix + '%');
    INSERT INTO dbo.nt_asset_transfers (transfer_no, tag_code, sr_item_sno, item_name, from_com_sno, from_div_sno, from_brn_sno, from_dept_sno,
        to_com_sno, to_div_sno, to_brn_sno, to_dept_sno, reason, status, stage_order, current_approver_ecno, raised_by, raised_by_name)
    SELECT @prefix + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4), @tag, @sr_item, t.prod_name, @com, @div, @brn, @dept,
           @tcom, @tdiv, @tbrn, @to, @reason, 'Pending Approval', @stage, @appr, @by, @by_name
    FROM dbo.grn_asset_tags t WHERE t.tag_code = @tag;
    SET @id = SCOPE_IDENTITY();
    COMMIT TRANSACTION;
    SELECT * FROM dbo.vw_nt_asset_transfers WHERE transfer_sno = @id;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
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
            invoice_qty DECIMAL(18,2), invoice_uom VARCHAR(50), unit_price DECIMAL(18,2), pending_before DECIMAL(18,2), hold DECIMAL(18,2)
        );

        INSERT INTO @lines (po_item_sno, prod_sno, prod_name, specification, ordered_qty, received_qty, rejected_qty,
                            unit_name, condition, hsn_code, remarks, warehouse_location_sno, invoice_qty, invoice_uom, unit_price)
        SELECT po_item_sno, prod_sno, prod_name, specification, ordered_qty, received_qty, ISNULL(rejected_qty, 0),
               unit_name, ISNULL(condition, 'Good'), NULLIF(LTRIM(RTRIM(hsn_code)), ''), remarks, warehouse_location_sno,
               invoice_qty, NULLIF(LTRIM(RTRIM(invoice_uom)), ''), unit_price
        FROM OPENJSON(@items)
        WITH (
            po_item_sno INT '$.po_item_sno', prod_sno INT '$.prod_sno', prod_name VARCHAR(255) '$.prod_name',
            specification VARCHAR(500) '$.specification', ordered_qty DECIMAL(18,2) '$.ordered_qty',
            received_qty DECIMAL(18,2) '$.received_qty', rejected_qty DECIMAL(18,2) '$.rejected_qty',
            unit_name VARCHAR(50) '$.unit_name', condition VARCHAR(20) '$.condition', hsn_code VARCHAR(10) '$.hsn_code',
            remarks VARCHAR(500) '$.remarks', warehouse_location_sno INT '$.warehouse_location_sno',
            invoice_qty DECIMAL(18,2) '$.invoice_qty', invoice_uom VARCHAR(50) '$.invoice_uom', unit_price DECIMAL(18,2) '$.unit_price'
        );

        -- A GRN is raised on the main PO of a gate entry. Its lines may come from POs merged into that main PO
        -- (one supplier invoice covering several POs), but never from an unrelated PO.
        IF EXISTS (
            SELECT 1 FROM @lines l
            JOIN dbo.po_item_details lpi ON lpi.po_item_sno = l.po_item_sno
            JOIN dbo.po_request_info lpo ON lpo.po_basic_sno = lpi.po_basic_sno
            WHERE lpo.po_basic_sno <> @po_basic_sno AND ISNULL(lpo.merged_into_po_sno, 0) <> @po_basic_sno
        )
            THROW 53301, 'A GRN line belongs to a PO that is not part of this gate entry (neither the main PO nor a PO merged into it).', 1;

        -- The GRN rate may be lowered from the PO rate, never raised above it.
        IF EXISTS (
            SELECT 1 FROM @lines l JOIN dbo.po_item_details rpi ON rpi.po_item_sno = l.po_item_sno
            WHERE l.unit_price IS NOT NULL AND rpi.agreed_unit_price IS NOT NULL AND l.unit_price > rpi.agreed_unit_price + 0.005
        )
            THROW 53302, 'The GRN rate cannot be higher than the PO rate - it can only be reduced.', 1;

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
            received_unit_price,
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
            COALESCE(l.unit_price, gpi.agreed_unit_price),
            @created_by, GETDATE(), 'Y'
        FROM @lines l
        LEFT JOIN dbo.po_item_details gpi ON gpi.po_item_sno = l.po_item_sno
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
            SELECT @grn_basic_sno, gi.grn_item_sno, ISNULL(opi.po_basic_sno, @po_basic_sno), gi.po_item_sno, gi.prod_sno, gi.prod_name, gi.unit_name,
                   gi.po_qty, CASE WHEN pb.pending_before < 0 THEN 0 ELSE pb.pending_before END, gi.received_qty, gi.hold_qty, @approver, @created_by
            FROM dbo.grn_item_details gi
            LEFT JOIN dbo.po_item_details opi ON opi.po_item_sno = gi.po_item_sno
            OUTER APPLY (SELECT TOP 1 pending_before FROM @lines l WHERE l.po_item_sno = gi.po_item_sno) pb
            WHERE gi.grn_basic_sno = @grn_basic_sno AND gi.hold_qty > 0;
        END

        INSERT INTO dbo.grn_history_data (
            event_type, po_basic_sno, po_item_sno, grn_basic_sno, gate_entry_sno,
            qty, pending_qty_after, to_status, status_by, remarks
        )
        SELECT 'Item Received', ISNULL(hpi.po_basic_sno, @po_basic_sno), l.po_item_sno, @grn_basic_sno, @gate_entry_sno,
               l.received_qty, (ISNULL(l.ordered_qty, 0) - ISNULL(l.received_qty, 0)), 'Received', @created_by, l.remarks
        FROM @lines l
        LEFT JOIN dbo.po_item_details hpi ON hpi.po_item_sno = l.po_item_sno;

        INSERT INTO dbo.grn_history_data (event_type, po_basic_sno, grn_basic_sno, gate_entry_sno, to_status, status_by, remarks)
        VALUES ('GRN Created', @po_basic_sno, @grn_basic_sno, @gate_entry_sno, 'Received', @created_by, @remarks);

        -- debit (shortage) / credit (excess) notes for every line with nothing held
        DECLARE @noteJson NVARCHAR(MAX) = (SELECT @grn_basic_sno AS grn_basic_sno, @created_by AS created_by FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        EXEC dbo.sp_nt_GRN_RaiseAutoNotes @jsonInput = @noteJson;

        -- the main PO and every PO merged into it are marked Received (or Partially Received) from what this GRN took in
        DECLARE @rcvJson NVARCHAR(MAX) = (SELECT @po_basic_sno AS po_basic_sno FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        EXEC dbo.sp_nt_RefreshPoReceiptStatus @jsonInput = @rcvJson;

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
           n.total_qty, n.total_amount, n.remarks, n.vendor_invoice_no,
           CASE WHEN g.grn_basic_sno IS NULL THEN NULL
                ELSE 'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6) END AS grn_no,
           ar.request_no AS asset_request_no,
           CASE WHEN n.is_active <> 'Y' THEN 'Revoked' WHEN pa.payment_sno IS NOT NULL THEN 'Used' ELSE 'Open' END AS status,
           p.payment_no AS used_in_payment,
           n.created_by, CONVERT(VARCHAR(19), n.created_date, 120) AS created_at,
           n.revoked_by, CONVERT(VARCHAR(19), n.revoked_at, 120) AS revoked_at, n.revoke_reason
    FROM n
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = n.vendor_sno
    LEFT JOIN dbo.company_master cm ON cm.com_sno = n.com_sno
    LEFT JOIN dbo.branch_master b ON b.brn_sno = n.brn_sno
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
                gi.excess_status,
                (SELECT TOP 1 sp.po_df_no FROM dbo.po_item_details spi JOIN dbo.po_request_info sp ON sp.po_basic_sno = spi.po_basic_sno
                  WHERE spi.po_item_sno = gi.po_item_sno) AS source_po_no,
                (SELECT TOP 1 ap.po_df_no FROM dbo.nt_grn_excess_requests er JOIN dbo.po_request_info ap ON ap.po_basic_sno = er.amendment_po_sno
                  WHERE er.grn_item_sno = gi.grn_item_sno AND er.amendment_po_sno IS NOT NULL ORDER BY er.excess_sno DESC) AS amendment_po_no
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
-- ============================================================
-- Company/Division/Branch access scoping for grn-service list endpoints.
-- Database: Non_trade_Dev (MSSQL)
--
-- Companion to backend-stpl/sql/78_hierarchy_scope_wiring.sql — same
-- convention: an optional @HierarchyJson (or jsonInput.hierarchy for procs
-- that already take a single JSON blob) array of {com_sno, div_sno,
-- brn_sno}. NULL/absent = unfiltered (kept for internal/ops callers that
-- intentionally want everything). The Node layer always sends an actual
-- array — '[]' for an ecno with no assigned hierarchy — never omits it, so
-- the fail-closed "sees nothing until granted" default lives in
-- grn-service/src/middleware/hierarchyScope.js, not here.
--
-- sp_nt_GetStockSummary already had this (grn-service/sql/29_inventory_
-- stock_level_reference.sql) — needed no SQL change, only Node wiring.
-- This file extends the same pattern to the other org-scoped list procs:
-- GRN (grn_basic_info has com/div/brn), Inventory items (nt_inventory_items
-- has com/div/brn) and Stock Requests (nt_stock_requests has com/div/brn).
-- Each proc pulled fresh via OBJECT_DEFINITION() before editing, per
-- backend-stpl's established convention — the on-disk files these are
-- based on had already drifted from live in prior sessions.
-- ============================================================

-- ── sp_nt_GetAllGRNs ─────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetAllGRNs
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @status VARCHAR(20) = NULL;
    DECLARE @HierarchyJson NVARCHAR(MAX) = NULL;
    IF @jsonInput IS NOT NULL AND LEN(LTRIM(RTRIM(@jsonInput))) > 0
    BEGIN
        SET @status = JSON_VALUE(@jsonInput, '$.status');
        SET @HierarchyJson = JSON_QUERY(@jsonInput, '$.hierarchy');
    END

    SELECT
        b.grn_basic_sno,
        'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
        b.gate_entry_sno,
        ge.gate_entry_no,
        b.po_basic_sno,
        p.po_df_no                                 AS po_no,
        b.vendor_sno,
        k.company_name                              AS vendor_name,
        CONVERT(VARCHAR(10), b.received_date, 120)  AS received_date,
        b.doc_ref_no,
        b.vehicle_no,
        b.challan_no,
        b.remarks,
        b.status,
        b.com_sno, b.div_sno, b.brn_sno, b.dept_sno,
        b.created_by                                AS received_by_name,
        CONVERT(VARCHAR(30), b.created_date, 120)    AS created_at,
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
                gi.warehouse_location_name
            FROM dbo.grn_item_details gi
            WHERE gi.grn_basic_sno = b.grn_basic_sno
              AND gi.is_active = 'Y'
            FOR JSON PATH
        )                                            AS items
    FROM dbo.grn_basic_info b
    LEFT JOIN dbo.nt_gate_entry ge   ON ge.gate_entry_sno = b.gate_entry_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k  ON k.kyc_basic_info_sno = b.vendor_sno
    WHERE b.is_active = 'Y'
      AND (@status IS NULL OR b.status = @status)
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
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- @jsonInput: { note_type: DEBIT|CREDIT, vendor_sno, brn_sno, amount, reason, invoice_no?, created_by, hierarchy }
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateSupplierNote
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @type VARCHAR(6) = UPPER(JSON_VALUE(@jsonInput, '$.note_type')),
            @vendor INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @brn INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT),
            @amount DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.amount') AS DECIMAL(18,2)),
            @reason VARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.reason'))), ''),
            @inv VARCHAR(100) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.invoice_no'))), ''),
            @by VARCHAR(20) = LEFT(JSON_VALUE(@jsonInput, '$.created_by'), 20);
    IF @type NOT IN ('DEBIT','CREDIT') THROW 53040, 'Choose a debit note or a credit note.', 1;
    IF @vendor IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.kyc_basic_info WHERE kyc_basic_info_sno = @vendor AND is_active = 'Y' AND status = 'A')
        THROW 53040, 'Choose the supplier.', 1;
    IF @amount IS NULL OR @amount <= 0 THROW 53040, 'Enter an amount greater than 0.', 1;
    IF @reason IS NULL THROW 53040, 'A reason is required.', 1;

    DECLARE @com INT, @div INT;
    SELECT @com = com_sno, @div = div_sno FROM dbo.branch_master WHERE brn_sno = @brn;
    IF @com IS NULL OR NOT EXISTS (SELECT 1 FROM OPENJSON(@jsonInput, '$.hierarchy') WITH (com_sno INT, div_sno INT, brn_sno INT) h
            WHERE h.com_sno = @com AND (h.div_sno IS NULL OR h.div_sno = @div) AND (h.brn_sno IS NULL OR h.brn_sno = @brn))
        THROW 53041, 'Choose a branch you have access to.', 1;

    DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT, @no VARCHAR(30), @id INT;
    BEGIN TRANSACTION;
    IF @type = 'DEBIT'
    BEGIN
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(debit_note_no, 6) AS INT)), 0) + 1
        FROM dbo.debit_note_basic_info WITH (UPDLOCK, HOLDLOCK) WHERE debit_note_no LIKE 'DN-' + @year + '-%';
        SET @no = 'DN-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
        INSERT INTO dbo.debit_note_basic_info (debit_note_no, grn_basic_sno, po_basic_sno, vendor_sno, com_sno, div_sno, brn_sno, dept_sno,
            debit_note_date, total_qty, total_amount, remarks, status, is_active, created_by, created_date, vendor_invoice_no)
        VALUES (@no, NULL, NULL, @vendor, @com, @div, @brn, NULL, GETDATE(), 1, @amount, @reason, 'Raised', 'Y', @by, GETDATE(), @inv);
        SET @id = SCOPE_IDENTITY();
        INSERT INTO dbo.debit_note_item_details (debit_note_sno, prod_name, reason_type, qty, unit_price, amount, remarks, is_active)
        VALUES (@id, LEFT(@reason, 255), 'Manual', 1, @amount, @amount, @reason, 'Y');
        INSERT INTO dbo.debit_note_history_data (event_type, debit_note_sno, po_basic_sno, grn_basic_sno, remarks, status_by)
        VALUES ('Debit Note Raised', @id, NULL, NULL, @reason, @by);
    END
    ELSE
    BEGIN
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(credit_note_no, 6) AS INT)), 0) + 1
        FROM dbo.credit_note_basic_info WITH (UPDLOCK, HOLDLOCK) WHERE credit_note_no LIKE 'CN-' + @year + '-%';
        SET @no = 'CN-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
        INSERT INTO dbo.credit_note_basic_info (credit_note_no, grn_basic_sno, po_basic_sno, vendor_sno, com_sno, div_sno, brn_sno, dept_sno,
            credit_note_date, total_qty, total_amount, remarks, status, is_active, created_by, created_date)
        VALUES (@no, NULL, NULL, @vendor, @com, @div, @brn, NULL, GETDATE(), 1, @amount,
            LEFT(ISNULL('Invoice ' + @inv + ' - ', '') + @reason, 500), 'Raised', 'Y', @by, GETDATE());
        SET @id = SCOPE_IDENTITY();
        INSERT INTO dbo.credit_note_item_details (credit_note_sno, prod_name, reason_type, qty, unit_price, amount, remarks, is_active)
        VALUES (@id, LEFT(@reason, 255), 'Manual', 1, @amount, @amount, @reason, 'Y');
    END
    COMMIT TRANSACTION;
    SELECT @type AS note_type, @id AS note_sno, @no AS note_no, @vendor AS vendor_sno, @com AS com_sno, @div AS div_sno, @brn AS brn_sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- Creates an RFQ with its lines and one rfq_supplier row per invited supplier. E-mailing is done by the caller
-- (sp_nt_GetRfqEmailPayload gives it everything it needs; sp_nt_SetRfqEmailStatus records the outcome).
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateRfq
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF ISJSON(@jsonInput) <> 1 THROW 53100, N'Invalid JSON input.', 1;

    DECLARE @pr_basic_sno INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.pr_basic_sno') AS INT),
            @pr_no        VARCHAR(50)   = NULLIF(JSON_VALUE(@jsonInput, '$.pr_no'), ''),
            @split_group  INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.split_group') AS INT),
            @com_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT),
            @div_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT),
            @brn_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT),
            @dept_sno     INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT),
            @due          DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.response_due_date') AS DATE),
            @notes        NVARCHAR(1000) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.notes'))), ''),
            @created_by   VARCHAR(20)   = NULLIF(JSON_VALUE(@jsonInput, '$.created_by'), ''),
            @rfq_sno      INT;

    IF @pr_basic_sno IS NULL THROW 53101, N'pr_basic_sno is required.', 1;
    IF @created_by IS NULL   THROW 53102, N'created_by is required.', 1;
    IF @due IS NULL          THROW 53103, N'Response due date is required.', 1;
    IF @due < CAST(GETDATE() AS DATE) THROW 53104, N'Response due date cannot be in the past.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.pr_basic_info WHERE pr_basic_sno = @pr_basic_sno) THROW 53105, N'Purchase requisition not found.', 1;

    DECLARE @vendors TABLE (vendor_sno INT PRIMARY KEY);
    INSERT INTO @vendors (vendor_sno)
    SELECT DISTINCT TRY_CAST([value] AS INT) FROM OPENJSON(@jsonInput, '$.vendor_snos') WHERE TRY_CAST([value] AS INT) IS NOT NULL;
    IF NOT EXISTS (SELECT 1 FROM @vendors) THROW 53106, N'Select at least one supplier.', 1;
    IF EXISTS (SELECT 1 FROM @vendors v WHERE NOT EXISTS (
            SELECT 1 FROM dbo.kyc_basic_info k WHERE k.kyc_basic_info_sno = v.vendor_sno AND k.status = 'A' AND ISNULL(k.is_active, 'Y') = 'Y'))
        THROW 53107, N'One or more of the selected suppliers is not an approved supplier.', 1;

    DECLARE @items TABLE (pr_item_sno INT, prod_sno INT, specification NVARCHAR(1000), qty DECIMAL(18,4), unit INT);
    INSERT INTO @items (pr_item_sno, prod_sno, specification, qty, unit)
    SELECT pr_item_sno, prod_sno, specification, qty, unit
    FROM OPENJSON(@jsonInput, '$.items')
    WITH (pr_item_sno INT '$.pr_item_sno', prod_sno INT '$.prod_sno', specification NVARCHAR(1000) '$.specification',
          qty DECIMAL(18,4) '$.qty', unit INT '$.unit');
    IF NOT EXISTS (SELECT 1 FROM @items) THROW 53108, N'Select at least one item to request a quotation for.', 1;
    IF EXISTS (SELECT 1 FROM @items i WHERE i.qty IS NULL OR i.qty <= 0
                  OR (i.prod_sno IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.pr_item_details p WHERE p.pr_item_sno = i.pr_item_sno AND p.service_sno IS NOT NULL)))
        THROW 53109, N'Every item needs a product or service and a quantity above zero.', 1;

    BEGIN TRAN;

    INSERT INTO dbo.rfq_info (pr_basic_sno, pr_no, split_group, com_sno, div_sno, brn_sno, dept_sno, response_due_date, notes, status, created_by)
    VALUES (@pr_basic_sno, @pr_no, @split_group, @com_sno, @div_sno, @brn_sno, @dept_sno, @due, @notes, 'O', @created_by);
    SET @rfq_sno = SCOPE_IDENTITY();

    UPDATE dbo.rfq_info SET rfq_no = 'RFQ-' + RIGHT('00000' + CAST(@rfq_sno AS VARCHAR(10)), 5) WHERE rfq_sno = @rfq_sno;

    INSERT INTO dbo.rfq_item (rfq_sno, pr_item_sno, prod_sno, specification, qty, unit)
    SELECT @rfq_sno, pr_item_sno, prod_sno, LEFT(specification, 200), qty, unit FROM @items;

    INSERT INTO dbo.rfq_supplier (rfq_sno, vendor_sno, status)
    SELECT @rfq_sno, vendor_sno, 'PENDING' FROM @vendors;

    INSERT INTO dbo.rfq_supplier_log (rfq_sno, rfq_supplier_sno, event_type, event_by, event_note)
    SELECT @rfq_sno, rs.rfq_supplier_sno, 'CREATED', @created_by, N'RFQ raised'
    FROM dbo.rfq_supplier rs WHERE rs.rfq_sno = @rfq_sno;

    COMMIT;

    SELECT rfq_sno, rfq_no FROM dbo.rfq_info WHERE rfq_sno = @rfq_sno;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_GetGRNApprovals ──
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNApprovals
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @appr VARCHAR(30) = NULLIF(JSON_VALUE(@jsonInput, '$.approver_ecno'), ''),
            @grn INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.grn_basic_sno') AS INT),
            @view VARCHAR(10) = LOWER(ISNULL(NULLIF(JSON_VALUE(@jsonInput, '$.view'), ''), 'mine')),
            @ecno VARCHAR(30) = NULLIF(JSON_VALUE(@jsonInput, '$.ecno'), ''),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy'),
            @limit INT = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.limit') AS INT), 300);
    DECLARE @me VARCHAR(30) = ISNULL(@ecno, @appr);

    SELECT TOP (@limit)
           b.grn_basic_sno,
           'GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6) AS grn_no,
           b.po_basic_sno, p.po_df_no AS po_no, b.vendor_sno, k.company_name AS vendor_name,
           CONVERT(VARCHAR(10), b.received_date, 120) AS received_date,
           b.status, b.current_approver_id, b.created_by, CONVERT(VARCHAR(30), b.created_date, 120) AS created_at,
           b.com_sno, b.div_sno, b.brn_sno, b.dept_sno,
           ge.gate_entry_no, b.doc_ref_no, CONVERT(VARCHAR(10), b.invoice_date, 120) AS invoice_date,
           b.invoice_amount, b.invoice_doc_url, b.vehicle_no, b.challan_no, b.remarks,
           (SELECT COUNT(*) FROM dbo.grn_item_details gi WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y') AS item_count,
           (SELECT ISNULL(SUM(gi.received_qty), 0) FROM dbo.grn_item_details gi WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y') AS total_received_qty,
           CASE WHEN @view = 'all' AND @grn IS NULL THEN NULL ELSE
             (SELECT gi.grn_item_sno, gi.prod_name, gi.specification, gi.po_qty AS ordered_qty, gi.received_qty, gi.rejected_qty,
                     gi.unit_name, gi.condition, gi.hsn_code, gi.remarks, gi.warehouse_location_name,
                     gi.invoice_qty, gi.invoice_uom, gi.shortage_qty, gi.excess_qty, gi.hold_qty, gi.excess_status
              FROM dbo.grn_item_details gi WHERE gi.grn_basic_sno = b.grn_basic_sno AND gi.is_active = 'Y'
              FOR JSON PATH) END AS items,
           CASE b.status WHEN 'Pending Approval' THEN 'P' WHEN 'Approved' THEN 'A' WHEN 'Rejected' THEN 'R' ELSE NULL END AS bucket,
           CAST(CASE WHEN b.status = 'Pending Approval' AND @me IS NOT NULL AND b.current_approver_id = @me THEN 1 ELSE 0 END AS BIT) AS awaiting_me,
           CASE WHEN b.status = 'Pending Approval' AND @me IS NOT NULL AND b.current_approver_id = @me THEN 'P' ELSE md.decision END AS my_bucket,
           CONVERT(VARCHAR(30), b.approved_at, 120) AS approved_at,
           CASE WHEN @grn IS NOT NULL THEN
             (SELECT TOP 1 ws.stage_order_json FROM dbo.workflow_stage ws
              WHERE ws.workflow_types_id = b.workflow_types_id AND ws.is_active = 'Y' ORDER BY ws.stage_id DESC) END AS stage_order_json
    FROM dbo.grn_basic_info b
    LEFT JOIN dbo.nt_gate_entry ge ON ge.gate_entry_sno = b.gate_entry_sno
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = b.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = b.vendor_sno
    -- sql/112: this user's latest approve / reject on the GRN
    OUTER APPLY (SELECT TOP 1 CASE h.action_type WHEN 'APPROVED' THEN 'A' ELSE 'R' END AS decision
                 FROM dbo.grn_approval_history h
                 WHERE h.grn_basic_sno = b.grn_basic_sno AND h.status_by = @me AND h.action_type IN ('APPROVED', 'REJECTED')
                 ORDER BY h.history_sno DESC) md
    WHERE b.is_active = 'Y'
      AND ((@grn IS NOT NULL AND b.grn_basic_sno = @grn)
        OR (@grn IS NULL AND @view <> 'all' AND b.status = 'Pending Approval' AND (@appr IS NULL OR b.current_approver_id = @appr))
        OR (@grn IS NULL AND @view = 'all' AND @ecno IS NOT NULL AND b.status IN ('Pending Approval', 'Approved', 'Rejected')
            -- sql/112: waiting on @ecno, or approved / rejected by @ecno - nobody else's GRNs
            AND ((b.status = 'Pending Approval' AND b.current_approver_id = @ecno) OR md.decision IS NOT NULL)))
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
-- ============================================================
-- Perishable stock: auto-issue off GRN like Asset, plus an
-- "Expiry Stock" signal on the Inventory Stock page.
-- Database: Non_trade_Dev (MSSQL)
--
-- Requires backend-stpl/sql/77_subcategory_perishable_type.sql to have run
-- first (adds subcat_stock_type = 'Perishable' and subcategory_master.
-- perishable_days).
--
-- Both procedures below are reproduced from their live OBJECT_DEFINITION()
-- (not from the on-disk 22_nonregular_direct_issue.sql / 29_inventory_
-- stock_level_reference.sql copies, which had already drifted from live).
-- Only the marked lines change.
-- ============================================================

-- ============================================================
-- sp_nt_AutoCreateStockIssueFromGRN
-- Change: the auto-create-Pending-request fast path (previously gated on
-- @stock_type = 'Asset' only) now also fires for 'Perishable'. No
-- change needed anywhere else — sp_nt_IssueStockRequest already supports
-- issuing part of a request now and the remainder later (Pending ->
-- Partially Issued -> Issued), so Perishable inherits that for free.
-- ============================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_AutoCreateStockIssueFromGRN
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_item_sno   INT           = JSON_VALUE(@jsonInput, '$.po_item_sno');
    DECLARE @item_sno      INT           = JSON_VALUE(@jsonInput, '$.item_sno');
    DECLARE @qty           DECIMAL(18,2) = JSON_VALUE(@jsonInput, '$.qty');
    DECLARE @grn_basic_sno INT           = JSON_VALUE(@jsonInput, '$.grn_basic_sno');
    DECLARE @grn_no        VARCHAR(30)   = JSON_VALUE(@jsonInput, '$.grn_no');
    DECLARE @created_by    VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.created_by');

    IF @po_item_sno IS NULL OR @item_sno IS NULL OR @qty IS NULL OR @qty <= 0
        RETURN;

    -- Resolve PR origin + the product's subcategory stock type in one hop.
    DECLARE @pr_item_sno    INT,
            @pr_basic_sno   INT,
            @pr_no          VARCHAR(20),
            @requester_ecno VARCHAR(20),
            @com_sno        INT, @div_sno INT, @brn_sno INT, @dept_sno INT,
            @stock_type     VARCHAR(20);

    SELECT
        @pr_item_sno    = pid.pr_item_sno,
        @pr_basic_sno   = pb.pr_basic_sno,
        @pr_no          = pb.pr_no,
        @requester_ecno = pb.created_by,
        @com_sno        = pb.com_sno,
        @div_sno        = pb.div_sno,
        @brn_sno        = pb.brn_sno,
        @dept_sno       = pb.dept_sno,
        @stock_type     = scm.subcat_stock_type
    FROM dbo.po_item_details poid
    JOIN dbo.pr_item_details pid ON pid.pr_item_sno = poid.pr_item_sno
    JOIN dbo.pr_basic_info pb    ON pb.pr_basic_sno = pid.pr_basic_sno
    LEFT JOIN dbo.product_master pm     ON pm.prod_sno   = pid.prod_sno
    LEFT JOIN dbo.subcategory_master scm ON scm.subcat_sno = pm.subcat_sno
    WHERE poid.po_item_sno = @po_item_sno;

    -- Not PR-traceable (e.g. a direct/Store PO line) -> nothing to create,
    -- nothing to notify.
    IF @pr_item_sno IS NULL
        RETURN;

    -- Idempotency: this exact Asset/Perishable GRN line already
    -- produced a request (a retried GRN post). Nothing new to create or
    -- (re-)notify.
    IF @stock_type IN ('Asset', 'Perishable') AND EXISTS (
        SELECT 1
        FROM dbo.nt_stock_request_items sri
        JOIN dbo.nt_stock_requests sr ON sr.request_sno = sri.request_sno
        WHERE sr.grn_basic_sno = @grn_basic_sno AND sri.po_item_sno = @po_item_sno
    )
        RETURN;

    DECLARE @requester_name VARCHAR(255);
    SELECT @requester_name = ename FROM dbo.vw_verified_employees WHERE ecno = @requester_ecno;

    DECLARE @item_code VARCHAR(50), @item_name VARCHAR(255), @uom VARCHAR(20);
    SELECT @item_code = item_code, @item_name = item_name, @uom = uom
    FROM dbo.nt_inventory_items WHERE item_sno = @item_sno;

    DECLARE @request_sno INT, @request_no VARCHAR(30);

    -- Asset AND Perishable: auto-create the directly-issuable Pending
    -- request so the requester never has to raise a manual Store
    -- Requisition. (Perishable added here; Asset behavior unchanged.)
    IF @stock_type IN ('Asset', 'Perishable')
    BEGIN
        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));

        BEGIN TRANSACTION;
        BEGIN TRY
            DECLARE @seq INT;
            SELECT @seq = ISNULL(MAX(CAST(RIGHT(request_no, 4) AS INT)), 0) + 1
            FROM dbo.nt_stock_requests WITH (UPDLOCK, HOLDLOCK)
            WHERE request_no LIKE 'SR-' + @year + '-%';

            SET @request_no = 'SR-' + @year + '-' + RIGHT('0000' + CAST(@seq AS VARCHAR(4)), 4);

            INSERT INTO dbo.nt_stock_requests (
                request_no, requested_by, requested_name, purpose, status,
                source_type, pr_basic_sno, pr_no, grn_basic_sno,
                com_sno, div_sno, brn_sno, dept_sno, created_at
            )
            VALUES (
                @request_no, @requester_ecno, @requester_name,
                'Auto: GRN receipt for ' + @stock_type + ' item, PR ' + ISNULL(@pr_no, ''), 'Pending',
                'Auto-GRN', @pr_basic_sno, @pr_no, @grn_basic_sno,
                @com_sno, @div_sno, @brn_sno, @dept_sno, GETDATE()
            );

            SET @request_sno = SCOPE_IDENTITY();

            INSERT INTO dbo.nt_stock_request_items (
                request_sno, item_sno, item_code, item_name, uom,
                requested_qty, issued_qty, line_status, pr_item_sno, po_item_sno
            )
            VALUES (
                @request_sno, @item_sno, @item_code, @item_name, @uom,
                @qty, 0, 'Pending', @pr_item_sno, @po_item_sno
            );

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END

    -- Always returned when PR-traceable, so the caller can notify the
    -- requester regardless of stock type. request_sno/request_no are only
    -- non-NULL when the auto-create above just ran.
    SELECT
        @requester_ecno AS requester_ecno,
        @requester_name AS requester_name,
        @pr_no          AS pr_no,
        @pr_basic_sno   AS pr_basic_sno,
        @stock_type     AS stock_type,
        @item_name      AS item_name,
        @uom            AS uom,
        @qty            AS qty,
        @request_sno    AS request_sno,
        @request_no     AS request_no;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- { payment_snos: [..], created_by } -> the group row
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreatePaymentGroup
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @by VARCHAR(30) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.created_by'))), '');
    DECLARE @sel TABLE (payment_sno INT PRIMARY KEY);
    INSERT INTO @sel SELECT DISTINCT TRY_CAST(value AS INT) FROM OPENJSON(@jsonInput, '$.payment_snos');
    IF @by IS NULL THROW 57300, 'created_by is required.', 1;
    IF EXISTS (SELECT 1 FROM @sel WHERE payment_sno IS NULL) OR (SELECT COUNT(*) FROM @sel) < 2
        THROW 57301, 'A payment group needs at least two payments.', 1;

    IF (SELECT COUNT(*) FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno AND pi.is_active = 'Y') <> (SELECT COUNT(*) FROM @sel)
        THROW 57302, 'One of the payments was not found.', 1;
    IF EXISTS (SELECT 1 FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno WHERE pi.status NOT IN ('Pending Approval', 'Approved') OR pi.batch_sno IS NOT NULL)
        THROW 57303, 'Only payments that are waiting for approval or for the payment run can be grouped.', 1;
    IF EXISTS (SELECT 1 FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno WHERE pi.group_sno IS NOT NULL)
        THROW 57304, 'A payment is already in a group.', 1;
    IF (SELECT COUNT(*) FROM (SELECT DISTINCT ISNULL(pi.com_sno, -1) c, ISNULL(pi.div_sno, -1) d, ISNULL(pi.brn_sno, -1) b
                              FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno) x) > 1
        THROW 57305, 'A payment group covers one company, division and branch.', 1;

    DECLARE @gsno INT, @gno VARCHAR(30), @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT;
    DECLARE @own_tran BIT = IIF(@@TRANCOUNT = 0, 1, 0);
    BEGIN TRY
        IF @own_tran = 1 BEGIN TRANSACTION;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(group_no, 6) AS INT)), 0) + 1 FROM dbo.payment_group WITH (UPDLOCK, HOLDLOCK) WHERE group_no LIKE 'PG-' + @year + '-%';
        SET @gno = 'PG-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
        INSERT INTO dbo.payment_group (group_no, com_sno, div_sno, brn_sno, payment_count, total_amount, created_by)
        SELECT @gno, MIN(pi.com_sno), MIN(pi.div_sno), MIN(pi.brn_sno), COUNT(*), SUM(ISNULL(pi.net_paid, pi.amount)), @by
        FROM @sel s JOIN dbo.payment_info pi ON pi.payment_sno = s.payment_sno;
        SET @gsno = SCOPE_IDENTITY();
        UPDATE pi SET group_sno = @gsno FROM dbo.payment_info pi JOIN @sel s ON s.payment_sno = pi.payment_sno WHERE pi.group_sno IS NULL;
        IF @own_tran = 1 COMMIT;
    END TRY
    BEGIN CATCH
        IF @own_tran = 1 AND @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH

    SELECT group_sno, group_no, com_sno, div_sno, brn_sno, payment_count, total_amount, created_by, created_date
    FROM dbo.payment_group WHERE group_sno = @gsno;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── create ──────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateSpecialAgreement
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @com_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT),
                @div_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT),
                @brn_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT),
                @dept_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT),
                @type VARCHAR(10) = UPPER(JSON_VALUE(@jsonInput, '$.agreement_type')),
                @vendor_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
                @start DATE = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_start_date') AS DATE),
                @end DATE = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_end_date') AS DATE),
                @doc NVARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.agreement_doc_url'))), ''),
                @remarks NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks'),
                @terms NVARCHAR(MAX) = JSON_VALUE(@jsonInput, '$.terms_conditions'),
                @created_by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.created_by'),
                @items NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.items');

        IF @com_sno IS NULL OR @div_sno IS NULL OR @brn_sno IS NULL OR @dept_sno IS NULL OR @vendor_sno IS NULL OR @created_by IS NULL
            THROW 58310, 'com_sno, div_sno, brn_sno, dept_sno, vendor_sno and created_by are required.', 1;
        IF @type IS NULL OR @type NOT IN ('FIXED', 'UNFIXED')
            THROW 58311, 'agreement_type must be FIXED or UNFIXED.', 1;
        IF @start IS NULL OR @end IS NULL OR @end < @start
            THROW 58312, 'A valid period is required, and it cannot end before it starts.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.kyc_basic_info WHERE kyc_basic_info_sno = @vendor_sno AND status = 'A' AND is_active = 'Y')
            THROW 58313, 'The supplier must be an approved (KYC) supplier.', 1;

        EXEC dbo.sp_nt_ValidateSpecialAgreementItems @items_json = @items, @agreement_type = @type, @vendor_sno = @vendor_sno,
             @start = @start, @end = @end, @exclude_sno = NULL;

        DECLARE @wf INT, @first_approver VARCHAR(30);
        SELECT @wf = wt.workflow_types_id
        FROM dbo.workflow_types wt
        JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
        WHERE wt.com_sno = @com_sno AND wt.div_sno = @div_sno AND wt.brn_sno = @brn_sno AND wt.dept_sno = @dept_sno
          AND awm.entity_type = dbo.fn_resolve_approval_entity('SpecialAgreement', @type)
          AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage s WHERE s.workflow_types_id = wt.workflow_types_id AND s.is_active = 'Y');
        IF @wf IS NULL
            THROW 58314, 'No Special Agreement workflow is configured for this company/division/branch/department - ask an admin to set one up under Approval Workflows.', 1;

        SELECT TOP 1 @first_approver = JSON_VALUE(s.stage_order_json, '$[0].approver_ecno')
        FROM dbo.workflow_stage s WHERE s.workflow_types_id = @wf AND s.is_active = 'Y';
        IF @first_approver IS NULL
            THROW 58315, 'The Special Agreement workflow has no approver on its first stage.', 1;

        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(agreement_no, 4) AS INT)), 0) + 1
        FROM dbo.special_agreement WITH (UPDLOCK, HOLDLOCK) WHERE agreement_no LIKE 'SPA-' + @year + '-%';
        DECLARE @no VARCHAR(30) = 'SPA-' + @year + '-' + RIGHT('0000' + CAST(@seq AS VARCHAR(4)), 4);

        INSERT INTO dbo.special_agreement (agreement_no, com_sno, div_sno, brn_sno, dept_sno, agreement_type, vendor_sno,
               period_start_date, period_end_date, agreement_doc_url, remarks, terms_conditions,
               workflow_types_id, current_approver_id, status, created_by)
        VALUES (@no, @com_sno, @div_sno, @brn_sno, @dept_sno, @type, @vendor_sno, @start, @end, @doc, @remarks, @terms,
               @wf, @first_approver, 'P', @created_by);
        DECLARE @sno INT = SCOPE_IDENTITY();

        INSERT INTO dbo.special_agreement_item (special_agreement_sno, prod_sno, rate_amount, max_qty, remarks, version_no)
        SELECT @sno, TRY_CAST(JSON_VALUE(j.value, '$.prod_sno') AS INT),
               CASE WHEN @type = 'FIXED' THEN TRY_CAST(JSON_VALUE(j.value, '$.rate_amount') AS DECIMAL(18,2)) END,
               TRY_CAST(JSON_VALUE(j.value, '$.max_qty') AS DECIMAL(18,4)), JSON_VALUE(j.value, '$.remarks'), 1
        FROM OPENJSON(@items) j;

        INSERT INTO dbo.special_agreement_history (special_agreement_sno, action_type, status_by, version_no)
        VALUES (@sno, 'SUBMITTED', @created_by, 1);

        COMMIT TRANSACTION;
        SELECT @sno AS special_agreement_sno, @no AS agreement_no, 'SUCCESS' AS result, @first_approver AS next_approver;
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
-- ── sp_nt_CreateAssetRequest: only from a scanned GRN tag ──
-- ── sp_nt_CreateAssetRequest ──────────────────────────────────────────────
-- @jsonInput: { request_type, sr_item_sno, qty, reason, raised_by, raised_by_name, supplier_sno?,
--               payment_applicable?, est_amount?, service_mode?, service_vendor?, expected_return_date? }
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateAssetRequest
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @type      VARCHAR(10)   = UPPER(JSON_VALUE(@jsonInput, '$.request_type'));
    DECLARE @sr_item   INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.sr_item_sno') AS INT);
    DECLARE @qty       DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.qty') AS DECIMAL(18,2));
    DECLARE @reason    VARCHAR(500)  = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.reason'))), '');
    DECLARE @by        VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.raised_by');
    DECLARE @by_name   VARCHAR(255)  = JSON_VALUE(@jsonInput, '$.raised_by_name');
    DECLARE @supplier  INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.supplier_sno') AS INT);
    DECLARE @pay       CHAR(1)       = UPPER(LEFT(JSON_VALUE(@jsonInput, '$.payment_applicable'), 1));
    DECLARE @est       DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.est_amount') AS DECIMAL(18,2));
    DECLARE @mode      VARCHAR(10)   = UPPER(JSON_VALUE(@jsonInput, '$.service_mode'));
    DECLARE @svc_vendor VARCHAR(255) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.service_vendor'))), '');
    DECLARE @exp_ret   DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.expected_return_date') AS DATE);

    IF @type NOT IN ('RETURN','SERVICE')  THROW 53001, 'request_type must be RETURN or SERVICE.', 1;
    IF @sr_item IS NULL OR @by IS NULL     THROW 53001, 'sr_item_sno and raised_by are required.', 1;
    IF @qty IS NULL OR @qty <= 0           THROW 53001, 'Quantity must be greater than 0.', 1;
    IF @reason IS NULL                      THROW 53001, 'A reason is required.', 1;
    IF @type = 'SERVICE'
    BEGIN
        IF @mode NOT IN ('OUTPASS','INSTORE') THROW 53001, 'Choose a service location: Outpass (outside) or In-store.', 1;
        IF @pay  NOT IN ('Y','N')              THROW 53001, 'Say whether payment is applicable (Yes / No).', 1;
        IF @pay = 'Y' AND (@est IS NULL OR @est <= 0) THROW 53001, 'Enter the estimated amount when payment is applicable.', 1;
        IF @mode = 'OUTPASS' AND @svc_vendor IS NULL  THROW 53001, 'Enter the repair vendor the item is going to.', 1;
    END
    ELSE SET @mode = NULL;

    DECLARE @tag VARCHAR(30) = UPPER(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.tag_code'))), ''));
    DECLARE @h NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy');
    IF @tag IS NULL THROW 53020, 'Scan the asset tag on the item first.', 1;
    IF @qty <> 1 THROW 53001, 'One tag is one unit: raise one request per scanned item.', 1;

    DECLARE @is_store BIT = 0;
    IF EXISTS (
        SELECT 1 FROM dbo.nt_user_permissions_json up
        CROSS APPLY OPENJSON(up.screens_json) WITH (screen_id INT '$.screen_id') s
        JOIN dbo.screens sc ON sc.screen_id = s.screen_id
        WHERE up.ecno = @by AND sc.comp IN ('StoreIssuePage', 'StockIssuePage')
    ) SET @is_store = 1;

    DECLARE @asset_req_sno INT;

    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @stock_req INT, @issue_ref VARCHAR(30), @item_sno INT, @item_code VARCHAR(50), @item_name VARCHAR(255), @uom VARCHAR(20),
                @com INT, @div INT, @brn INT, @dept INT, @issued DECIMAL(18,2), @prod INT;

        SELECT @stock_req = r.request_sno, @issue_ref = r.request_no, @item_sno = l.item_sno,
               @item_code = i.item_code, @item_name = i.item_name, @uom = i.uom, @prod = i.prod_sno,
               @com = r.com_sno, @div = r.div_sno, @brn = r.brn_sno, @dept = r.dept_sno, @issued = l.issued_qty
        FROM dbo.nt_stock_request_items l WITH (UPDLOCK, HOLDLOCK)
        JOIN dbo.nt_stock_requests r  ON r.request_sno = l.request_sno
        JOIN dbo.nt_inventory_items i ON i.item_sno = l.item_sno
        JOIN dbo.product_master p     ON p.prod_sno = i.prod_sno
        JOIN dbo.subcategory_master sc ON sc.subcat_sno = p.subcat_sno AND sc.subcat_stock_type = 'Asset'
        WHERE l.sr_item_sno = @sr_item AND l.issued_qty > 0;

        IF @stock_req IS NULL THROW 53002, 'This item is not an issued asset.', 1;

        -- links the tag to this issue line and gives the unit's current location (it may have been transferred)
        EXEC dbo.sp_nt_AssetBindTag @tag = @tag, @sr_item = @sr_item, @h = @h, @com = @com OUTPUT, @div = @div OUTPUT, @brn = @brn OUTPUT, @dept = @dept OUTPUT;
        -- the supplier is the one this very unit was bought from
        SELECT @supplier = ISNULL(g.vendor_sno, @supplier)
        FROM dbo.grn_asset_tags t JOIN dbo.grn_basic_info g ON g.grn_basic_sno = t.grn_basic_sno WHERE t.tag_code = @tag;

        DECLARE @reserved DECIMAL(18,2);
        SELECT @reserved = ISNULL(SUM(CASE WHEN not_coming = 'Y' OR (request_type = 'RETURN' AND status NOT IN ('Rejected','Cancelled','Replaced')) THEN qty
                                           WHEN request_type = 'SERVICE' AND status NOT IN ('Rejected','Cancelled','Completed') THEN qty END), 0)
        FROM dbo.nt_asset_requests WHERE sr_item_sno = @sr_item;

        IF @qty > @issued - @reserved
            THROW 53003, 'Quantity exceeds what is currently in use for this asset (some is already returned or in service).', 1;

        -- Default supplier for debit notes: given, else the supplier of the most recent GRN of this product.
        IF @supplier IS NULL
            SELECT TOP 1 @supplier = g.vendor_sno
            FROM dbo.grn_item_details gi
            JOIN dbo.grn_basic_info g ON g.grn_basic_sno = gi.grn_basic_sno AND g.is_active = 'Y'
            WHERE gi.prod_sno = @prod AND g.vendor_sno IS NOT NULL
            ORDER BY g.grn_basic_sno DESC;

        IF @type = 'RETURN' AND @supplier IS NULL
            THROW 53004, 'No supplier found for this product — choose the supplier the item is being returned to.', 1;

        -- Approval chain: DEPT stage(s) first when raised by the store, then the type's own chain.
        DECLARE @chain TABLE (seq INT IDENTITY(1,1), phase VARCHAR(5), stage_name VARCHAR(100), approver VARCHAR(50));
        IF @is_store = 1
        BEGIN
            INSERT INTO @chain (phase, stage_name, approver)
            SELECT 'DEPT', stage_name, approver_ecno FROM dbo.nt_asset_approval_config
            WHERE entity = 'DEPT' AND is_active = 'Y'
              AND (dept_sno = @dept OR (dept_sno IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.nt_asset_approval_config c2 WHERE c2.entity = 'DEPT' AND c2.is_active = 'Y' AND c2.dept_sno = @dept)))
            ORDER BY stage_order;
            IF NOT EXISTS (SELECT 1 FROM @chain) THROW 53005, 'No department approver configured (nt_asset_approval_config, entity DEPT).', 1;
        END
        INSERT INTO @chain (phase, stage_name, approver)
        SELECT 'MAIN', stage_name, approver_ecno FROM dbo.nt_asset_approval_config
        WHERE entity = @type AND is_active = 'Y'
          AND (dept_sno = @dept OR (dept_sno IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.nt_asset_approval_config c2 WHERE c2.entity = @type AND c2.is_active = 'Y' AND c2.dept_sno = @dept)))
        ORDER BY stage_order;
        IF NOT EXISTS (SELECT 1 FROM @chain WHERE phase = 'MAIN')
            THROW 53005, 'No approver configured for this request type (nt_asset_approval_config).', 1;

        -- sql/118: nobody approves their own request - their stages are left out of the chain.
        DELETE FROM @chain WHERE approver = @by;
        IF NOT EXISTS (SELECT 1 FROM @chain)
            THROW 53005, 'You are the only approver configured for this request. Ask for another approver to be added.', 1;
        DECLARE @first_seq INT = (SELECT MIN(seq) FROM @chain);

        DECLARE @yr VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
        DECLARE @prefix VARCHAR(12) = CASE WHEN @type = 'RETURN' THEN 'ARR-' ELSE 'ASV-' END + @yr + '-';
        DECLARE @n INT;
        SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(request_no, 4) AS INT)), 0) + 1
        FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE request_no LIKE @prefix + '%';
        DECLARE @request_no VARCHAR(30) = @prefix + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4);

        DECLARE @dc_no VARCHAR(30) = NULL;
        IF @mode = 'OUTPASS'
        BEGIN
            DECLARE @dcp VARCHAR(12) = 'DC-' + @yr + '-';
            SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(dc_no, 4) AS INT)), 0) + 1
            FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE dc_no LIKE @dcp + '%';
            SET @dc_no = @dcp + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4);
        END

        DECLARE @first_phase VARCHAR(5), @first_appr VARCHAR(50);
        SELECT TOP 1 @first_phase = phase, @first_appr = approver FROM @chain ORDER BY seq;

        INSERT INTO dbo.nt_asset_requests (
            request_no, request_type, sr_item_sno, stock_request_sno, issue_ref, item_sno, item_code, item_name, uom,
            qty, reason, raised_by, raised_by_name, raised_role, com_sno, div_sno, brn_sno, dept_sno,
            status, current_approver_ecno, supplier_sno, payment_applicable, est_amount, service_mode, service_vendor,
            expected_return_date, dc_no, dc_date, tag_code
        )
        VALUES (
            @request_no, @type, @sr_item, @stock_req, @issue_ref, @item_sno, @item_code, @item_name, @uom,
            @qty, @reason, @by, @by_name, CASE WHEN @is_store = 1 THEN 'STORE' ELSE 'DEPT' END, @com, @div, @brn, @dept,
            CASE WHEN @first_phase = 'DEPT' THEN 'Pending Dept Approval' ELSE 'Pending Approval' END,
            @first_appr, @supplier, CASE WHEN @type = 'SERVICE' THEN @pay END, @est, @mode, @svc_vendor,
            @exp_ret, @dc_no, CASE WHEN @dc_no IS NOT NULL THEN GETDATE() END, @tag
        );
        SET @asset_req_sno = SCOPE_IDENTITY();

        INSERT INTO dbo.nt_asset_request_approvals (asset_req_sno, seq, phase, stage_name, approver_ecno, status)
        SELECT @asset_req_sno, seq, phase, stage_name, approver, CASE WHEN seq = @first_seq THEN 'Pending' ELSE 'Waiting' END
        FROM @chain;

        INSERT INTO dbo.nt_asset_request_history (asset_req_sno, event, remarks, by_ecno)
        VALUES (@asset_req_sno,
                CASE WHEN @type = 'RETURN' THEN 'Return requested' ELSE 'Service requested' END
                  + CASE WHEN @is_store = 1 THEN ' by Store In-charge' ELSE ' by Department' END,
                @reason, @by);
        INSERT INTO dbo.nt_asset_request_history (asset_req_sno, event, remarks, by_ecno) VALUES (@asset_req_sno, 'Asset tag scanned', @tag, @by);
        IF @dc_no IS NOT NULL
            INSERT INTO dbo.nt_asset_request_history (asset_req_sno, event, remarks, by_ecno)
            VALUES (@asset_req_sno, 'Delivery Challan created', @dc_no, @by);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT * FROM dbo.vw_nt_asset_requests WHERE asset_req_sno = @asset_req_sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_AssetRequestAction: scan checks, replacement, will-not-come-back ──
-- ── sp_nt_AssetRequestAction ──────────────────────────────────────────────
-- @jsonInput: { asset_req_sno, action, by, remarks?, unit_price?, result?, technician?, dc_no? }
-- actions: APPROVE REJECT CANCEL RAISE_RETURN_ORDER GATE_OUT GATE_IN START_SERVICE COMPLETE_SERVICE
--          RAISE_DEBIT_NOTE RESERVICE
CREATE OR ALTER PROCEDURE dbo.sp_nt_AssetRequestAction
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @id      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.asset_req_sno') AS INT);
    DECLARE @action  VARCHAR(30)   = UPPER(JSON_VALUE(@jsonInput, '$.action'));
    DECLARE @by      VARCHAR(50)   = JSON_VALUE(@jsonInput, '$.by');
    DECLARE @remarks VARCHAR(500)  = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.remarks'))), '');
    DECLARE @price   DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.unit_price') AS DECIMAL(18,2));
    DECLARE @result  VARCHAR(10)   = UPPER(JSON_VALUE(@jsonInput, '$.result'));
    DECLARE @tech    VARCHAR(255)  = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.technician'))), '');
    DECLARE @dc_in   VARCHAR(30)   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.dc_no'))), '');

    IF @id IS NULL OR @action IS NULL OR @by IS NULL THROW 53010, 'asset_req_sno, action and by are required.', 1;

    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @type VARCHAR(10), @status VARCHAR(30), @mode VARCHAR(10), @raised_by VARCHAR(50), @qty DECIMAL(18,2),
                @dc_no VARCHAR(30), @supplier INT, @request_no VARCHAR(30), @item_sno INT, @item_name VARCHAR(255),
                @uom VARCHAR(20), @com INT, @div INT, @brn INT, @dept INT, @cycle INT;
        DECLARE @tag VARCHAR(30), @new_tag VARCHAR(30),
                @scan VARCHAR(30) = UPPER(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.scan_tag'))), '')),
                @not_coming BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.not_coming') IN ('1','true') THEN 1 ELSE 0 END;

        SELECT @type = request_type, @status = status, @mode = service_mode, @raised_by = raised_by, @qty = qty,
               @dc_no = dc_no, @supplier = supplier_sno, @request_no = request_no, @item_sno = item_sno,
               @item_name = item_name, @uom = uom, @com = com_sno, @div = div_sno, @brn = brn_sno, @dept = dept_sno,
               @cycle = cycle_no, @tag = tag_code, @new_tag = replacement_tag_code
        FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE asset_req_sno = @id;

        IF @type IS NULL THROW 53011, 'Asset request not found.', 1;

        DECLARE @yr VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @n INT, @pfx VARCHAR(12);
        DECLARE @event VARCHAR(60) = NULL;

        -- the same item must be in hand: scan it when it leaves and when it comes back (older requests have no tag)
        IF @tag IS NOT NULL AND (@action IN ('GATE_OUT','GATE_IN') OR (@action = 'COMPLETE_SERVICE' AND @status = 'In Progress'))
           AND (@scan IS NULL OR @scan <> @tag)
            THROW 53015, 'Scan the tag on this item: it must be the same asset as on the request.', 1;
        IF @new_tag IS NOT NULL AND @action IN ('GATE_IN','COMPLETE_SERVICE','RAISE_DEBIT_NOTE','RESERVICE','GATE_OUT')
            THROW 53012, 'A replacement tag is waiting. Print it, stick it on the new item and scan it to finish.', 1;

        IF @action = 'EXPECT_REPLACEMENT'
        BEGIN
            IF NOT (@type = 'RETURN' AND @status = 'Goods Returned') THROW 53012, 'A replacement can only be awaited after the goods are returned.', 1;
            UPDATE dbo.nt_asset_requests SET status = 'Awaiting Replacement', updated_at = GETDATE() WHERE asset_req_sno = @id;
            SET @event = 'Waiting for the supplier to send a replacement';
        END
        ELSE IF @action = 'CREATE_REPLACEMENT'
        BEGIN
            IF NOT ((@type = 'RETURN' AND @status = 'Awaiting Replacement')
                 OR (@type = 'SERVICE' AND @status IN ('At Vendor','In Progress','QC Failed','Debit Note Raised')))
                THROW 53012, 'A replacement cannot be tagged at this stage.', 1;
            IF @new_tag IS NOT NULL THROW 53012, 'The replacement tag already exists.', 1;
            EXEC dbo.sp_nt_AssetMakeReplacementTag @old = @tag, @by = @by, @new = @new_tag OUTPUT;
            UPDATE dbo.nt_asset_requests SET replacement_tag_code = @new_tag, updated_at = GETDATE() WHERE asset_req_sno = @id;
            SET @event = 'Replacement tag ' + @new_tag + ' created';
        END
        ELSE IF @action = 'CONFIRM_REPLACEMENT'
        BEGIN
            IF @new_tag IS NULL OR @status IN ('Completed','Closed','Replaced','Rejected','Cancelled') THROW 53012, 'No replacement is waiting on this request.', 1;
            IF @scan IS NULL OR @scan <> @new_tag THROW 53015, 'Scan the new replacement tag stuck on the item.', 1;
            IF NOT EXISTS (SELECT 1 FROM dbo.grn_asset_tags WHERE tag_code = @new_tag AND print_count > 0)
                THROW 53015, 'Print the replacement tag first.', 1;
            INSERT INTO dbo.nt_asset_units (tag_code, sr_item_sno, com_sno, div_sno, brn_sno, dept_sno, is_transferred, replaces_tag)
            SELECT @new_tag, sr_item_sno, com_sno, div_sno, brn_sno, dept_sno, is_transferred, tag_code FROM dbo.nt_asset_units WHERE tag_code = @tag;
            UPDATE dbo.nt_asset_units SET replaced_by_tag = @new_tag, updated_at = GETDATE() WHERE tag_code = @tag;
            UPDATE dbo.nt_asset_requests
            SET status = CASE WHEN @type = 'RETURN' THEN 'Replaced' ELSE 'Completed' END,
                qc_result = CASE WHEN @type = 'SERVICE' THEN 'OK' ELSE qc_result END,
                completed_at = GETDATE(), updated_at = GETDATE()
            WHERE asset_req_sno = @id;
            SET @event = 'Replacement ' + @new_tag + ' received in place of ' + @tag;
        END
        ELSE IF @action IN ('APPROVE','REJECT')
        BEGIN
            IF @status NOT IN ('Pending Dept Approval','Pending Approval') THROW 53012, 'This request is not awaiting approval.', 1;
            DECLARE @cur INT, @cur_phase VARCHAR(5);
            SELECT TOP 1 @cur = approval_sno, @cur_phase = phase
            FROM dbo.nt_asset_request_approvals WHERE asset_req_sno = @id AND status = 'Pending' ORDER BY seq;
            IF @cur IS NULL THROW 53012, 'No pending approval stage.', 1;
            IF NOT EXISTS (SELECT 1 FROM dbo.nt_asset_request_approvals WHERE approval_sno = @cur AND approver_ecno = @by)
                THROW 53013, 'You are not the current approver of this request.', 1;

            IF @action = 'REJECT'
            BEGIN
                IF @remarks IS NULL THROW 53014, 'A reason is required to reject.', 1;
                UPDATE dbo.nt_asset_request_approvals SET status = 'Rejected', acted_by = @by, acted_at = GETDATE(), remarks = @remarks WHERE approval_sno = @cur;
                UPDATE dbo.nt_asset_request_approvals SET status = 'Skipped' WHERE asset_req_sno = @id AND status = 'Waiting';
                UPDATE dbo.nt_asset_requests SET status = 'Rejected', current_approver_ecno = NULL, reject_reason = @remarks, updated_at = GETDATE() WHERE asset_req_sno = @id;
                SET @event = 'Rejected';
            END
            ELSE
            BEGIN
                UPDATE dbo.nt_asset_request_approvals SET status = 'Approved', acted_by = @by, acted_at = GETDATE(), remarks = @remarks WHERE approval_sno = @cur;
                DECLARE @next INT, @next_phase VARCHAR(5), @next_appr VARCHAR(50);
                SELECT TOP 1 @next = approval_sno, @next_phase = phase, @next_appr = approver_ecno
                FROM dbo.nt_asset_request_approvals WHERE asset_req_sno = @id AND status = 'Waiting' ORDER BY seq;
                IF @next IS NULL
                    UPDATE dbo.nt_asset_requests SET status = 'Approved', current_approver_ecno = NULL, updated_at = GETDATE() WHERE asset_req_sno = @id;
                ELSE
                BEGIN
                    UPDATE dbo.nt_asset_request_approvals SET status = 'Pending' WHERE approval_sno = @next;
                    UPDATE dbo.nt_asset_requests
                    SET status = CASE WHEN @next_phase = 'DEPT' THEN 'Pending Dept Approval' ELSE 'Pending Approval' END,
                        current_approver_ecno = @next_appr, updated_at = GETDATE()
                    WHERE asset_req_sno = @id;
                END
                SET @event = CASE WHEN @cur_phase = 'DEPT' THEN 'Department approved' ELSE 'Approved' END;
            END
        END
        ELSE IF @action = 'CANCEL'
        BEGIN
            IF @status NOT IN ('Pending Dept Approval','Pending Approval') THROW 53012, 'Only a request still awaiting approval can be cancelled.', 1;
            IF @raised_by <> @by THROW 53013, 'Only the person who raised the request can cancel it.', 1;
            UPDATE dbo.nt_asset_request_approvals SET status = 'Skipped' WHERE asset_req_sno = @id AND status IN ('Waiting','Pending');
            UPDATE dbo.nt_asset_requests SET status = 'Cancelled', current_approver_ecno = NULL, updated_at = GETDATE() WHERE asset_req_sno = @id;
            SET @event = 'Cancelled';
        END
        ELSE IF @action = 'RAISE_RETURN_ORDER'
        BEGIN
            IF @type <> 'RETURN' OR @status <> 'Approved' THROW 53012, 'A Return Order can only be raised for an approved return request.', 1;
            SET @pfx = 'RO-' + @yr + '-';
            SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(return_order_no, 4) AS INT)), 0) + 1
            FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE return_order_no LIKE @pfx + '%';
            UPDATE dbo.nt_asset_requests
            SET status = 'Return Order Raised', return_order_no = @pfx + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4),
                return_order_date = GETDATE(), updated_at = GETDATE()
            WHERE asset_req_sno = @id;
            SET @event = 'Return Order raised';
        END
        ELSE IF @action = 'GATE_OUT'
        BEGIN
            IF NOT ((@type = 'RETURN' AND @status = 'Return Order Raised') OR (@type = 'SERVICE' AND @mode = 'OUTPASS' AND @status = 'Approved'))
                THROW 53012, 'Gate pass OUT is not allowed at this stage.', 1;
            SET @pfx = 'GPO-' + @yr + '-';
            SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(gate_out_no, 4) AS INT)), 0) + 1
            FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE gate_out_no LIKE @pfx + '%';
            DECLARE @gpo VARCHAR(30) = @pfx + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4);
            IF @dc_no IS NULL
            BEGIN
                DECLARE @dcp VARCHAR(12) = 'DC-' + @yr + '-';
                SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(dc_no, 4) AS INT)), 0) + 1
                FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE dc_no LIKE @dcp + '%';
                SET @dc_no = @dcp + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4);
            END
            UPDATE dbo.nt_asset_requests
            SET status = CASE WHEN @type = 'RETURN' THEN 'Goods Returned' ELSE 'At Vendor' END,
                gate_out_no = @gpo, gate_out_at = GETDATE(), dc_no = @dc_no, dc_date = ISNULL(dc_date, GETDATE()), updated_at = GETDATE()
            WHERE asset_req_sno = @id;
            SET @event = 'Gate pass OUT ' + @gpo + ' (DC ' + @dc_no + ')';
        END
        ELSE IF @action = 'GATE_IN'
        BEGIN
            IF NOT (@type = 'SERVICE' AND @mode = 'OUTPASS' AND @status = 'At Vendor') THROW 53012, 'Gate pass IN is not allowed at this stage.', 1;
            IF @dc_in IS NULL OR @dc_in <> @dc_no THROW 53015, 'Enter the same DC number that went out with the item.', 1;
            SET @pfx = 'GPI-' + @yr + '-';
            SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(gate_in_no, 4) AS INT)), 0) + 1
            FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE gate_in_no LIKE @pfx + '%';
            DECLARE @gpi VARCHAR(30) = @pfx + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4);
            UPDATE dbo.nt_asset_requests SET status = 'Received', gate_in_no = @gpi, gate_in_at = GETDATE(), updated_at = GETDATE() WHERE asset_req_sno = @id;
            SET @event = 'Gate pass IN ' + @gpi + ' (DC ' + @dc_no + ')';
        END
        ELSE IF @action = 'START_SERVICE'
        BEGIN
            IF NOT (@type = 'SERVICE' AND @mode = 'INSTORE' AND @status = 'Approved') THROW 53012, 'In-store service can only start on an approved in-store request.', 1;
            UPDATE dbo.nt_asset_requests SET status = 'In Progress', service_vendor = ISNULL(@tech, service_vendor), updated_at = GETDATE() WHERE asset_req_sno = @id;
            SET @event = 'In-store service started';
        END
        ELSE IF @action = 'COMPLETE_SERVICE'
        BEGIN
            IF @type <> 'SERVICE' OR @status NOT IN ('In Progress','Received') THROW 53012, 'Service cannot be completed at this stage.', 1;
            IF @result NOT IN ('OK','NOT_OK') THROW 53016, 'Choose the result: OK or NOT_OK.', 1;
            IF @result = 'NOT_OK' AND @remarks IS NULL THROW 53014, 'Enter what is wrong when the result is not OK.', 1;
            IF @status = 'In Progress'
            BEGIN
                IF @result = 'OK'
                    UPDATE dbo.nt_asset_requests SET status = 'Completed', qc_result = 'OK', completed_at = GETDATE(), updated_at = GETDATE() WHERE asset_req_sno = @id;
                ELSE
                    UPDATE dbo.nt_asset_requests SET rework_count = rework_count + 1, qc_result = 'NOT_OK', updated_at = GETDATE() WHERE asset_req_sno = @id;
                SET @event = CASE WHEN @result = 'OK' THEN 'Service completed OK' ELSE 'Service check NOT OK — re-service' END;
            END
            ELSE
            BEGIN
                SET @pfx = 'SGRN-' + @yr + '-';
                SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(service_receipt_no, 4) AS INT)), 0) + 1
                FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE service_receipt_no LIKE @pfx + '%';
                UPDATE dbo.nt_asset_requests
                SET service_receipt_no = @pfx + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4), qc_result = @result,
                    status = CASE WHEN @result = 'OK' THEN 'Completed' ELSE 'QC Failed' END,
                    completed_at = CASE WHEN @result = 'OK' THEN GETDATE() END, updated_at = GETDATE()
                WHERE asset_req_sno = @id;
                SET @event = CASE WHEN @result = 'OK' THEN 'GRN against DC — quality OK, back to Assets' ELSE 'GRN against DC — quality NOT OK' END;
            END
        END
        ELSE IF @action = 'RAISE_DEBIT_NOTE'
        BEGIN
            IF @not_coming = 1 AND @type = 'SERVICE' AND @status NOT IN ('At Vendor','In Progress','Received','QC Failed','Debit Note Raised')
                THROW 53012, 'The item cannot be written off at this stage.', 1;
            IF @status = 'Debit Note Raised' AND @not_coming = 1
            BEGIN
                UPDATE dbo.nt_asset_requests SET status = 'Closed', not_coming = 'Y', completed_at = GETDATE(), updated_at = GETDATE() WHERE asset_req_sno = @id;
                SET @event = 'Item will not come back (debit note already raised)';
            END
            ELSE
            BEGIN
            IF NOT ((@type = 'RETURN' AND @status IN ('Goods Returned','Awaiting Replacement')) OR (@type = 'SERVICE' AND (@status = 'QC Failed' OR @not_coming = 1)))
                THROW 53012, 'A debit note can only be raised after goods are returned, or after a failed quality check.', 1;
            IF @supplier IS NULL THROW 53004, 'No supplier on this request — cannot raise a debit note.', 1;
            IF ISNULL(@price, 0) <= 0   -- what this unit was bought for, else the item cost
                SELECT @price = COALESCE(NULLIF(pi.agreed_unit_price, 0), NULLIF(gi.received_unit_price, 0), NULLIF(gi.po_unit_price, 0))
                FROM dbo.grn_asset_tags t JOIN dbo.grn_item_details gi ON gi.grn_item_sno = t.grn_item_sno
                LEFT JOIN dbo.po_item_details pi ON pi.po_item_sno = gi.po_item_sno WHERE t.tag_code = @tag;
            IF ISNULL(@price, 0) <= 0 SELECT @price = cost_price FROM dbo.nt_inventory_items WHERE item_sno = @item_sno;
            IF ISNULL(@price, 0) <= 0 THROW 53017, 'Enter the unit price for the debit note.', 1;

            DECLARE @prefix VARCHAR(70) = 'DN-' + @request_no + '-';
            DECLARE @seq INT;
            SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(debit_note_no, 3) AS INT)), 0) + 1
            FROM dbo.debit_note_basic_info WITH (UPDLOCK, HOLDLOCK) WHERE debit_note_no LIKE @prefix + '%';
            DECLARE @dn_no VARCHAR(60) = @prefix + RIGHT('000' + CAST(@seq AS VARCHAR(3)), 3);
            DECLARE @prod_sno INT, @prod_name VARCHAR(255);
            SELECT @prod_sno = prod_sno, @prod_name = item_name FROM dbo.nt_inventory_items WHERE item_sno = @item_sno;

            INSERT INTO dbo.debit_note_basic_info (
                debit_note_no, grn_basic_sno, po_basic_sno, vendor_sno, com_sno, div_sno, brn_sno, dept_sno,
                debit_note_date, total_qty, total_amount, remarks, status, is_active, created_by, created_date, asset_request_sno
            )
            VALUES (
                @dn_no, NULL, NULL, @supplier, @com, @div, @brn, @dept,
                GETDATE(), @qty, @qty * @price,
                LEFT(ISNULL(@remarks, CASE WHEN @type = 'RETURN' THEN 'Asset returned to supplier' ELSE 'Service quality check failed' END), 500),
                'Raised', 'Y', LEFT(@by, 20), GETDATE(), @id
            );
            DECLARE @dn INT = SCOPE_IDENTITY();

            INSERT INTO dbo.debit_note_item_details (debit_note_sno, prod_sno, prod_name, unit_name, reason_type, qty, unit_price, amount, remarks, is_active)
            VALUES (@dn, @prod_sno, @item_name, @uom, CASE WHEN @type = 'RETURN' THEN 'Return' ELSE 'Damage' END, @qty, @price, @qty * @price, @remarks, 'Y');

            INSERT INTO dbo.debit_note_history_data (event_type, debit_note_sno, po_basic_sno, grn_basic_sno, remarks, status_by)
            VALUES ('Debit Note Raised', @dn, NULL, NULL, @remarks, @by);

            UPDATE dbo.nt_asset_requests
            SET debit_note_sno = @dn,
                status = CASE WHEN @type = 'RETURN' OR @not_coming = 1 THEN 'Closed' ELSE 'Debit Note Raised' END,
                not_coming = CASE WHEN @not_coming = 1 THEN 'Y' ELSE not_coming END,
                completed_at = CASE WHEN @type = 'RETURN' OR @not_coming = 1 THEN GETDATE() ELSE completed_at END,
                updated_at = GETDATE()
            WHERE asset_req_sno = @id;
            SET @event = 'Debit Note ' + @dn_no + ' raised';
            END
        END
        ELSE IF @action = 'RESERVICE'
        BEGIN
            IF NOT (@type = 'SERVICE' AND @status = 'Debit Note Raised') THROW 53012, 'Re-service is offered after a debit note on a failed service.', 1;
            DECLARE @dcp2 VARCHAR(12) = 'DC-' + @yr + '-', @new_dc VARCHAR(30) = NULL;
            IF @mode = 'OUTPASS'
            BEGIN
                SELECT @n = ISNULL(MAX(TRY_CAST(RIGHT(dc_no, 4) AS INT)), 0) + 1
                FROM dbo.nt_asset_requests WITH (UPDLOCK, HOLDLOCK) WHERE dc_no LIKE @dcp2 + '%';
                SET @new_dc = @dcp2 + RIGHT('0000' + CAST(@n AS VARCHAR(4)), 4);
            END
            UPDATE dbo.nt_asset_requests
            SET status = 'Approved', cycle_no = cycle_no + 1, qc_result = NULL, service_receipt_no = NULL,
                gate_out_no = NULL, gate_out_at = NULL, gate_in_no = NULL, gate_in_at = NULL,
                dc_no = ISNULL(@new_dc, dc_no), dc_date = CASE WHEN @new_dc IS NOT NULL THEN GETDATE() ELSE dc_date END,
                updated_at = GETDATE()
            WHERE asset_req_sno = @id;
            SET @event = 'Re-service started (cycle ' + CAST(@cycle + 1 AS VARCHAR(5)) + ')';
        END
        ELSE THROW 53010, 'Unknown action.', 1;

        INSERT INTO dbo.nt_asset_request_history (asset_req_sno, event, remarks, by_ecno) VALUES (@id, @event, @remarks, @by);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT * FROM dbo.vw_nt_asset_requests WHERE asset_req_sno = @id;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- sp_nt_CreateVendorBillConsolidation — ties already-created invoices
-- together under one header.
-- @jsonInput: { vendor_sno, period_from?, period_to?, invoice_snos:[..], created_by }
-- Guards: every invoice must be this supplier's, active, not yet
-- consolidated, and all must share com/div/brn/dept (one approval route).
-- ============================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateVendorBillConsolidation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @vendor_sno  INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
    DECLARE @from        DATE = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_from') AS DATE);
    DECLARE @to          DATE = TRY_CAST(JSON_VALUE(@jsonInput, '$.period_to') AS DATE);
    DECLARE @created_by  VARCHAR(50) = JSON_VALUE(@jsonInput, '$.created_by');

    IF @vendor_sno IS NULL THROW 61101, 'vendor_sno is required.', 1;

    DECLARE @ids TABLE (invoice_sno INT PRIMARY KEY);
    INSERT INTO @ids (invoice_sno)
    SELECT DISTINCT TRY_CAST([value] AS INT) FROM OPENJSON(@jsonInput, '$.invoice_snos')
    WHERE TRY_CAST([value] AS INT) IS NOT NULL;

    IF NOT EXISTS (SELECT 1 FROM @ids) THROW 61102, 'At least one invoice is required.', 1;

    IF EXISTS (
        SELECT 1 FROM @ids x
        LEFT JOIN dbo.invoice_info i ON i.invoice_sno = x.invoice_sno
        WHERE i.invoice_sno IS NULL OR i.is_active <> 'Y' OR i.vendor_sno <> @vendor_sno OR i.consolidation_sno IS NOT NULL
    ) THROW 61103, 'Every invoice must be an active invoice of this supplier that is not already in a consolidated bill.', 1;

    IF (SELECT COUNT(*) FROM (
            SELECT DISTINCT i.com_sno, i.div_sno, i.brn_sno, i.dept_sno
            FROM @ids x JOIN dbo.invoice_info i ON i.invoice_sno = x.invoice_sno) o) > 1
        THROW 61104, 'Bills of different company / division / branch / department cannot be consolidated together (they follow different payment approvals).', 1;

    BEGIN TRAN;

    -- one number at a time; the unique index is the backstop
    DECLARE @lock INT;
    EXEC @lock = sp_getapplock @Resource = 'vendor_bill_consolidation_no', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
    IF @lock < 0 THROW 61105, 'Could not get the bill-number lock. Try again.', 1;

    DECLARE @yr VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
    DECLARE @seq INT = ISNULL((
        SELECT MAX(TRY_CAST(RIGHT(consolidation_no, 6) AS INT))
        FROM dbo.vendor_bill_consolidation WHERE consolidation_no LIKE 'VBC-' + @yr + '-%'), 0) + 1;
    DECLARE @no VARCHAR(30) = 'VBC-' + @yr + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

    DECLARE @com INT, @div INT, @brn INT, @dept INT;
    SELECT TOP 1 @com = i.com_sno, @div = i.div_sno, @brn = i.brn_sno, @dept = i.dept_sno
    FROM @ids x JOIN dbo.invoice_info i ON i.invoice_sno = x.invoice_sno;

    INSERT INTO dbo.vendor_bill_consolidation
        (consolidation_no, vendor_sno, com_sno, div_sno, brn_sno, dept_sno, period_from, period_to, created_by)
    VALUES (@no, @vendor_sno, @com, @div, @brn, @dept, @from, @to, @created_by);
    DECLARE @sno INT = SCOPE_IDENTITY();

    UPDATE i SET consolidation_sno = @sno
    FROM dbo.invoice_info i JOIN @ids x ON x.invoice_sno = i.invoice_sno;

    UPDATE dbo.vendor_bill_consolidation
    SET total_amount = t.amt, invoice_count = t.cnt
    FROM (SELECT SUM(i.invoice_amount) amt, COUNT(*) cnt
          FROM dbo.invoice_info i WHERE i.consolidation_sno = @sno) t
    WHERE consolidation_sno = @sno;

    COMMIT;

    SELECT consolidation_sno, consolidation_no, vendor_sno, total_amount, invoice_count
    FROM dbo.vendor_bill_consolidation WHERE consolidation_sno = @sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── post a GRN's journal (incremental, idempotent) ──────────────────────────
-- @jsonInput: { grn_basic_sno, created_by }
-- Only posts for an Approved (or legacy 'Received') GRN. Returns the journal row, or nothing if no new qty.
CREATE OR ALTER PROCEDURE dbo.sp_nt_PostGRNJournal
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @grn INT = JSON_VALUE(@jsonInput, '$.grn_basic_sno'),
            @by  VARCHAR(30) = JSON_VALUE(@jsonInput, '$.created_by');

    DECLARE @status VARCHAR(20), @grn_no INT, @rdate DATE, @vendor INT, @created DATE,
            @com INT, @div INT, @brn INT, @dept INT;
    SELECT @status = status, @grn_no = grn_no, @rdate = received_date, @vendor = vendor_sno, @created = created_date,
           @com = com_sno, @div = div_sno, @brn = brn_sno, @dept = dept_sno
    FROM dbo.grn_basic_info WHERE grn_basic_sno = @grn AND is_active = 'Y';

    IF @status IS NULL THROW 53301, 'GRN not found.', 1;
    IF @status NOT IN ('Approved', 'Received') THROW 53302, 'A journal is posted only for an approved GRN.', 1;

    DECLARE @inv INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'INVENTORY'),
            @exp INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'PURCHASE_EXPENSE'),
            @sus INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'SUSPENSE'),
            @grni INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'GRNI');
    IF @inv IS NULL OR @sus IS NULL OR @grni IS NULL OR @exp IS NULL THROW 53303, 'System account heads are missing.', 1;

    -- lines with qty not yet journalled
    DECLARE @new TABLE (grn_item_sno INT, subcat_sno INT, head_sno INT, is_suspense BIT, qty DECIMAL(18,4), amount DECIMAL(18,2));
    INSERT INTO @new (grn_item_sno, subcat_sno, head_sno, is_suspense, qty, amount)
    SELECT x.grn_item_sno, x.subcat_sno,
           ISNULL(x.mapped_head, @sus), CASE WHEN x.mapped_head IS NULL THEN 1 ELSE 0 END,
           x.delta_qty, ROUND(x.delta_qty * x.rate, 2)
    FROM (
        SELECT gi.grn_item_sno, pm.subcat_sno, COALESCE(pm.account_head_sno, sc.subcat_account_head_sno) AS mapped_head,   -- product head first, then sub-category
               (ISNULL(gi.received_qty, 0) - ISNULL(gi.rejected_qty, 0) - ISNULL(gi.hold_qty, 0))
                 - ISNULL((SELECT SUM(jl.qty) FROM dbo.acct_journal_line jl
                           JOIN dbo.acct_journal j ON j.journal_sno = jl.journal_sno AND j.status = 'Posted'
                           WHERE jl.grn_item_sno = gi.grn_item_sno AND jl.debit > 0), 0) AS delta_qty,
               ISNULL(pi.agreed_unit_price, ISNULL(gi.po_unit_price, 0)) * (1 - ISNULL(pi.discount_pct, 0) / 100.0) AS rate
        FROM dbo.grn_item_details gi
        LEFT JOIN dbo.po_item_details pi ON pi.po_item_sno = gi.po_item_sno
        LEFT JOIN dbo.product_master pm ON pm.prod_sno = gi.prod_sno
        LEFT JOIN dbo.subcategory_master sc ON sc.subcat_sno = pm.subcat_sno
        WHERE gi.grn_basic_sno = @grn AND gi.is_active = 'Y'
    ) x
    WHERE x.delta_qty > 0;

    IF NOT EXISTS (SELECT 1 FROM @new WHERE amount > 0)
    BEGIN
        SELECT CAST(NULL AS INT) AS journal_sno, CAST(0 AS DECIMAL(18,2)) AS total_amount, CAST(0 AS BIT) AS has_suspense;
        RETURN;
    END

    DECLARE @journal INT, @total DECIMAL(18,2) = (SELECT SUM(amount) FROM @new WHERE amount > 0);
    DECLARE @label VARCHAR(30) = 'GRN-' + CAST(YEAR(@created) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(@grn_no AS VARCHAR(6)), 6);

    BEGIN TRANSACTION;
    BEGIN TRY
        INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, dept_sno, created_by)
        VALUES (@rdate, 'GRN', @grn, N'Goods received ' + @label, @com, @div, @brn, @dept, @by);
        SET @journal = SCOPE_IDENTITY();
        UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@journal AS VARCHAR(6)), 6) WHERE journal_sno = @journal;

        -- Dr: one line per GRN item (keeps the per-line qty trail)
        INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno, grn_item_sno, qty, subcat_sno, is_suspense)
        SELECT @journal, head_sno, amount, 0, @vendor, grn_item_sno, qty, subcat_sno, is_suspense
        FROM @new WHERE amount > 0;

        -- Cr: GRNI Clearing for the total
        INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno)
        VALUES (@journal, @grni, 0, @total, @vendor);

        IF (SELECT SUM(debit) - SUM(credit) FROM dbo.acct_journal_line WHERE journal_sno = @journal) <> 0
            THROW 53304, 'Journal is not balanced.', 1;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT @journal AS journal_sno, @total AS total_amount,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM @new WHERE is_suspense = 1 AND amount > 0) THEN 1 ELSE 0 END AS BIT) AS has_suspense;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 3. sp_nt_RaiseExcessAmendmentPO ──────────────────────────────────────────
-- @jsonInput: { excess_sno, created_by } — called by sp_nt_DecideGRNExcess when the excess is ACCEPTED, inside its
-- transaction. Raises (or tops up) the amendment PO of the PO that owns the GRN line, for the excess qty.
-- Returns the amendment PO through @amend_po_sno (no result set, so the caller's own SELECT stays first).
CREATE OR ALTER PROCEDURE dbo.sp_nt_RaiseExcessAmendmentPO
    @jsonInput NVARCHAR(MAX),
    @amend_po_sno INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.excess_sno') AS INT),
            @by VARCHAR(50) = JSON_VALUE(@jsonInput, '$.created_by');
    SET @amend_po_sno = NULL;

    DECLARE @grn INT, @gitem INT, @qty DECIMAL(18,2);
    SELECT @grn = grn_basic_sno, @gitem = grn_item_sno, @qty = excess_qty
    FROM dbo.nt_grn_excess_requests WHERE excess_sno = @id;
    IF @grn IS NULL OR @qty IS NULL OR @qty <= 0 RETURN;

    DECLARE @pitem INT = (SELECT po_item_sno FROM dbo.grn_item_details WHERE grn_item_sno = @gitem);
    IF @pitem IS NULL RETURN;
    DECLARE @orig INT = (SELECT po_basic_sno FROM dbo.po_item_details WHERE po_item_sno = @pitem);
    IF @orig IS NULL RETURN;

    DECLARE @grn_label VARCHAR(30) = (SELECT 'GRN-' + CAST(YEAR(created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(grn_no AS VARCHAR(6)), 6)
                                      FROM dbo.grn_basic_info WHERE grn_basic_sno = @grn);

    -- one amendment PO per original PO per GRN: further accepted excess lines of the same GRN are added to it
    SELECT TOP 1 @amend_po_sno = po_basic_sno
    FROM dbo.po_request_info WHERE amends_po_sno = @orig AND amend_grn_basic_sno = @grn AND is_active = 'Y'
    ORDER BY po_basic_sno;

    IF @amend_po_sno IS NULL
    BEGIN
        DECLARE @n INT = ISNULL((SELECT MAX(amendment_no) FROM dbo.po_request_info WHERE amends_po_sno = @orig), 0) + 1;
        INSERT INTO dbo.po_request_info (
            vendor_sno, brn_sno, dept_sno, com_sno, div_sno, budget_sno, budget_code, pr_basic_sno,
            po_date, required_date, priority_sno, purpose, terms_conditions, delivery_address,
            is_active, workflow_types_id, current_approver_id, status, po_df_no, split_pr_no,
            po_type, is_retrospective, amends_po_sno, amendment_no, amend_grn_basic_sno, receipt_status, received_at
        )
        SELECT
            vendor_sno, brn_sno, dept_sno, com_sno, div_sno, budget_sno, budget_code, pr_basic_sno,
            CAST(GETDATE() AS DATE), CAST(GETDATE() AS DATE), priority_sno,
            LEFT('Amendment ' + CAST(@n AS VARCHAR(5)) + ' of ' + ISNULL(po_df_no, '') + ' - excess qty received on ' + ISNULL(@grn_label, 'GRN'), 200),
            terms_conditions, delivery_address,
            'Y', workflow_types_id, NULL, 'A',
            LEFT(ISNULL(po_df_no, 'PO' + CAST(po_basic_sno AS VARCHAR(10))), 44) + '-A' + CAST(@n AS VARCHAR(4)),
            split_pr_no, 'ONE_TIME', 1, po_basic_sno, @n, @grn, 'Received', GETDATE()
        FROM dbo.po_request_info WHERE po_basic_sno = @orig;
        SET @amend_po_sno = SCOPE_IDENTITY();
    END

    IF NOT EXISTS (SELECT 1 FROM dbo.po_item_details WHERE po_basic_sno = @amend_po_sno AND amends_po_item_sno = @pitem)
        INSERT INTO dbo.po_item_details (
            po_basic_sno, pr_item_sno, prod_sno, prod_name, budget_sno, specification, qty, unit, unit_name,
            agreed_unit_price, total_cost, discount_pct, tax_pct, net_cost, remarks,
            created_by, created_date, is_active, split_pr_no, po_section, service_sno, amends_po_item_sno
        )
        SELECT
            @amend_po_sno, pr_item_sno, prod_sno, prod_name, budget_sno, specification, @qty, unit, unit_name,
            agreed_unit_price,
            CASE WHEN ISNULL(qty, 0) > 0 THEN ROUND(total_cost * @qty / qty, 2) ELSE 0 END,   -- same price / GST as the original line
            discount_pct, tax_pct,
            CASE WHEN ISNULL(qty, 0) > 0 THEN ROUND(net_cost * @qty / qty, 2) ELSE 0 END,
            LEFT('Excess received on ' + ISNULL(@grn_label, 'GRN') + ' (accepted)', 200),
            @by, GETDATE(), 'Y', split_pr_no, po_section, service_sno, po_item_sno
        FROM dbo.po_item_details WHERE po_item_sno = @pitem;

    UPDATE dbo.nt_grn_excess_requests SET amendment_po_sno = @amend_po_sno WHERE excess_sno = @id;

    INSERT INTO dbo.grn_history_data (event_type, po_basic_sno, po_item_sno, grn_basic_sno, qty, to_status, status_by, remarks)
    VALUES ('Amendment PO Raised', @orig, @pitem, @grn, @qty, 'Amendment PO',
            @by, 'PO ' + ISNULL((SELECT po_df_no FROM dbo.po_request_info WHERE po_basic_sno = @amend_po_sno), '') + ' raised for the accepted excess qty');
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- =====================================================================================================================
-- 105_advance_tds.sql   (Non_trade_Dev, re-runnable)
--
-- Request 2026-12-03: "in payment page if advance add tds also".
-- An advance saved on the Payment page (sql/104) can now carry TDS, chosen the way it is on a bill: a TDS section, and optionally a typed rate
-- (blank = the section's own rate for this supplier, with its thresholds; a typed rate is applied as it is, sql/85). TDS base = the advance amount.
--   net paid = advance amount - TDS + added lines - taken-off lines.
--
--  * sp_nt_ReleaseAdvancePayment  takes { tds_section?, tds_rate? }; the preview returns the TDS figures; the save writes payment_info.tds_amount,
--    a tds_deduction row (invoice_sno NULL; rate_entered_by/at when a rate was typed) and a payment_adjustment 'TDS' row - exactly what a bill payment
--    writes, so a reject / cancel (sp_nt_ReversePaymentReservation) frees it again and Statutory Payments (sp_nt_SyncStatutoryTds) picks it up once paid.
--  * sp_nt_CreatePaymentBatch     an ADVANCE with TDS posts Dr Advance to Suppliers (net + TDS) / Cr TDS Payable (TDS) / Cr Bank (net), and the supplier
--    advance it records is net + TDS (the whole amount the supplier is credited).
--  * sp_nt_GetPaymentActivity     the approval screen's adjustment list names the advance's TDS ("194C @ 2%").
--  * sp_nt_GetPaymentAdjustments  an advance still waiting for approval / payment shows net + TDS (what it will be recorded as).
-- Not changed: a later BILL payment still works out its own TDS. TDS already held on an advance is NOT credited against the bill's TDS (see the note
-- in the chat summary) - the payer can lower the typed rate on the bill.
-- Rollback: sql/backups/advance_tds_2026-12-03_ROLLBACK.sql
-- =====================================================================================================================

-- ── save a due advance as a payment -> approval workflow ──────────────────────────────────────────────────────────────────────
-- @jsonInput: { advance_due_sno, amount?, lines?: [{ kind: ADD|LESS|DEBIT|CREDIT, description, amount }], remarks?, created_by, preview?,
--               tds_section?, tds_rate?, change_reason? }
-- (106) An amount different from what the agreement / PO says is due (up or down) needs change_reason - refused without it (55060). The agreed amount
--   and the reason are kept on the payment (payment_info.advance_agreed_amount / advance_change_reason) so the approver sees the change.
--   A preview does not need the reason (the screen asks for the TDS figure before the reason is typed).
-- (105) TDS on the advance: tds_section ('' / missing = no TDS) and an optional typed tds_rate % (blank = the section's own rate, with its thresholds).
--   TDS base = the advance amount. net paid = amount - TDS + added lines - taken-off lines. The deduction is recorded in tds_deduction (no invoice)
--   and payment_adjustment 'TDS' like a bill's, so the approval screen, Statutory Payments and a reject / cancel (which frees it) work unchanged.
-- amount defaults to what is due and may be edited up or down. The payment is created 'Pending Approval' and submitted to the Payment workflow of
-- the PO's / agreement's department (auto-approved only when that department has none, like any payment). preview = 1 returns the figures only.
CREATE OR ALTER PROCEDURE dbo.sp_nt_ReleaseAdvancePayment
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @due INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_due_sno') AS INT),
            @amount DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.amount') AS DECIMAL(18,2)),
            @by VARCHAR(20) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.created_by'))), ''),
            @rem NVARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.remarks'))), ''),
            @chg NVARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.change_reason'))), ''),            -- (106)
            @lineJson NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.lines'),
            @tsec VARCHAR(10) = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.tds_section')))), ''),            -- (105)
            @trate_txt NVARCHAR(30) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.tds_rate'))), ''),
            @trate DECIMAL(6,3) = TRY_CAST(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.tds_rate'))), '') AS DECIMAL(6,3)),
            @preview BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.preview') IN ('1', 'true') THEN 1 ELSE 0 END;
    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END, @in_tran BIT = 0;
    IF @due IS NULL OR @by IS NULL THROW 55050, 'advance_due_sno and created_by are required.', 1;

    DECLARE @lines TABLE (line_no INT, line_kind VARCHAR(10), description NVARCHAR(200), amount DECIMAL(18,2));
    DECLARE @v INT, @st VARCHAR(12), @stype VARCHAR(10), @po INT, @stage INT, @ag INT, @com INT, @div INT, @brn INT, @dept INT, @due_amt DECIMAL(18,2),
            @due_date DATE, @desc NVARCHAR(500), @ok BIT = 0, @psno INT, @pno VARCHAR(30);

    BEGIN TRY
        IF @preview = 0
        BEGIN
            IF @own_tran = 1 BEGIN TRANSACTION; ELSE SAVE TRANSACTION pay_release_advance;
            SET @in_tran = 1;
        END

        SELECT @v = vendor_sno FROM dbo.payment_advance_due WHERE advance_due_sno = @due;
        IF @v IS NULL THROW 55051, 'This advance is not on the list any more. Refresh the Payment page.', 1;

        -- the same per-supplier lock a bill payment takes: one save per supplier at a time
        IF @in_tran = 1
        BEGIN
            DECLARE @lockName NVARCHAR(100) = N'pay_release_vendor_' + CAST(@v AS NVARCHAR(12)), @lk INT;
            EXEC @lk = sp_getapplock @Resource = @lockName, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
            IF @lk < 0 THROW 55023, 'Another payment for this supplier is being saved right now - please try again in a moment.', 1;
        END

        SELECT @st = status, @stype = source_type, @po = po_basic_sno, @stage = adv_stage_no, @ag = agreement_sno, @com = com_sno, @div = div_sno,
               @brn = brn_sno, @dept = dept_sno, @due_amt = amount, @due_date = due_date, @desc = description
        FROM dbo.payment_advance_due WITH (UPDLOCK) WHERE advance_due_sno = @due;
        IF @st <> 'DUE' THROW 55052, 'This advance has already been saved for payment (or was dismissed). Refresh the Payment page.', 1;

        IF @stype = 'PO' SET @ok = CASE WHEN EXISTS (SELECT 1 FROM dbo.po_request_info WHERE po_basic_sno = @po AND status = 'A' AND is_active = 'Y') THEN 1 ELSE 0 END;
        ELSE SET @ok = CASE WHEN EXISTS (SELECT 1 FROM dbo.service_agreement WHERE agreement_sno = @ag AND status = 'A' AND is_active = 'Y') THEN 1 ELSE 0 END;
        IF @ok = 0 THROW 55053, 'The PO / agreement behind this advance is no longer approved, so the advance cannot be paid.', 1;

        IF @amount IS NULL SET @amount = @due_amt;
        IF @amount <= 0 THROW 55054, 'Enter the advance amount - it must be more than zero.', 1;
        -- (106) a changed amount must say why; the approver sees the agreed amount, the new one and this reason
        DECLARE @changed BIT = CASE WHEN ABS(@amount - @due_amt) > 0.005 THEN 1 ELSE 0 END;
        IF @changed = 1 AND @preview = 0 AND @chg IS NULL
        BEGIN
            DECLARE @chgMsg NVARCHAR(400) = N'The advance amount (' + FORMAT(@amount, 'N2') + N') is different from the ' + FORMAT(@due_amt, 'N2') + N' on the '
                + CASE WHEN @stype = 'PO' THEN N'PO' ELSE N'agreement' END + N' - give the reason for the change.';
            THROW 55060, @chgMsg, 1;
        END

        IF @lineJson IS NOT NULL
            INSERT INTO @lines (line_no, line_kind, description, amount)
            SELECT TRY_CAST(j.[key] AS INT) + 1, UPPER(LTRIM(RTRIM(JSON_VALUE(j.value, '$.kind')))), LEFT(LTRIM(RTRIM(JSON_VALUE(j.value, '$.description'))), 200),
                   TRY_CAST(JSON_VALUE(j.value, '$.amount') AS DECIMAL(18,2))
            FROM OPENJSON(@lineJson) j;
        IF EXISTS (SELECT 1 FROM @lines WHERE line_kind IS NULL OR line_kind NOT IN ('ADD', 'LESS', 'DEBIT', 'CREDIT') OR amount IS NULL OR amount <= 0 OR NULLIF(description, N'') IS NULL)
            THROW 55019, 'Each extra line needs a type (add, less, debit note or credit note), a description and an amount above zero.', 1;
        DECLARE @lineAdd DECIMAL(18,2) = ISNULL((SELECT SUM(amount) FROM @lines WHERE line_kind IN ('ADD', 'CREDIT')), 0),
                @lineLess DECIMAL(18,2) = ISNULL((SELECT SUM(amount) FROM @lines WHERE line_kind IN ('LESS', 'DEBIT')), 0);
        -- (105) TDS on the advance. A typed rate is simply applied (as on a bill, sql/85); the section's own rate keeps its thresholds.
        DECLARE @tds DECIMAL(18,2) = 0, @trate_used DECIMAL(6,3) = NULL, @tsec_rate DECIMAL(6,3) = NULL, @ttaxable DECIMAL(18,2) = NULL, @tfy INT = NULL,
                @pdate DATE = CAST(GETDATE() AS DATE);
        IF @trate_txt IS NOT NULL AND (@trate IS NULL OR @trate < 0 OR @trate > 100) THROW 55040, 'The TDS rate must be between 0 and 100 percent.', 1;
        IF @tsec IS NULL AND @trate IS NOT NULL THROW 55057, 'Choose the TDS section for the rate you typed - or clear the rate.', 1;
        IF @tsec IS NOT NULL
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.tds_section_master WHERE section_code = @tsec AND is_active = 'Y') THROW 55058, 'Unknown or switched-off TDS section.', 1;
            EXEC dbo.sp_nt_CalcTDS @vendor_sno = @v, @section = @tsec, @base = @amount, @on_date = @pdate,
                 @tds = @tds OUTPUT, @rate = @trate_used OUTPUT, @taxable = @ttaxable OUTPUT, @fy = @tfy OUTPUT;
            SET @tsec_rate = @trate_used;   -- the section's own rate for this supplier, before any typed rate
            IF @trate IS NOT NULL BEGIN SET @trate_used = @trate; SET @ttaxable = @amount; SET @tds = ROUND(@amount * @trate / 100.0, 0); END
        END

        DECLARE @net DECIMAL(18,2) = @amount - @tds + @lineAdd - @lineLess;
        IF @net <= 0 THROW 55055, 'After TDS and the lines nothing is left to pay - the advance must stay above zero.', 1;

        IF @preview = 1
        BEGIN
            SELECT @amount AS gross_amount, @tds AS tds_amount, CAST(0 AS DECIMAL(18,2)) AS advance_adjusted,
                   CAST(0 AS DECIMAL(18,2)) AS debit_notes, CAST(0 AS DECIMAL(18,2)) AS credit_notes, @net AS net_paid, @lineAdd AS line_add, @lineLess AS line_less,
                   @tsec AS tds_section, @trate_used AS tds_rate_pct, @tsec_rate AS tds_section_rate_pct, @ttaxable AS tds_taxable,
                   CAST(CASE WHEN @tsec IS NOT NULL AND @trate IS NOT NULL THEN 1 ELSE 0 END AS BIT) AS tds_rate_entered;
            RETURN;
        END

        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(payment_no, 6) AS INT)), 0) + 1 FROM dbo.payment_info WITH (UPDLOCK, HOLDLOCK) WHERE payment_no LIKE 'PAY-' + @year + '-%';
        SET @pno = 'PAY-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

        INSERT INTO dbo.payment_info (payment_no, vendor_sno, payment_date, amount, mode, status, remarks, is_active, created_by, created_date,
                                      gross_amount, tds_amount, advance_adjusted, note_adjusted, net_paid, com_sno, div_sno, brn_sno, dept_sno,
                                      payment_type, po_basic_sno, adv_stage_no, adv_due_date, agreement_sno, advance_agreed_amount, advance_change_reason)
        VALUES (@pno, @v, CAST(GETDATE() AS DATE), @amount, 'NEFT', 'Pending Approval', LEFT(ISNULL(@desc, N'Advance') + ISNULL(N' - ' + @rem, N''), 500), 'Y', @by, GETDATE(),
                @amount, @tds, 0, @lineLess - @lineAdd, @net, @com, @div, @brn, @dept,
                'ADVANCE', @po, @stage, @due_date, @ag, @due_amt, CASE WHEN @changed = 1 THEN @chg END);
        SET @psno = SCOPE_IDENTITY();

        INSERT INTO dbo.payment_extra_line (payment_sno, line_no, line_kind, description, amount, created_by)
        SELECT @psno, line_no, line_kind, description, amount, @by FROM @lines;
        -- (105) the TDS held back: its deduction record (no invoice) and the adjustment line the approval screen lists
        IF @tsec IS NOT NULL AND @tfy IS NOT NULL
            INSERT INTO dbo.tds_deduction (vendor_sno, section_code, fin_year, invoice_sno, payment_sno, base_amount, base_deducted, rate_pct, tds_amount,
                                           section_rate_pct, rate_entered_by, rate_entered_at)
            VALUES (@v, @tsec, @tfy, NULL, @psno, @amount, ISNULL(@ttaxable, 0), ISNULL(@trate_used, 0), @tds,
                    @tsec_rate, CASE WHEN @trate IS NOT NULL THEN @by END, CASE WHEN @trate IS NOT NULL THEN GETDATE() END);
        IF @tds > 0 INSERT INTO dbo.payment_adjustment (payment_sno, adj_type, ref_sno, invoice_sno, amount) VALUES (@psno, 'TDS', NULL, NULL, @tds);
        UPDATE dbo.payment_advance_due SET status = 'IN_PAYMENT', payment_sno = @psno WHERE advance_due_sno = @due;

        DECLARE @sub NVARCHAR(200) = (SELECT @psno AS payment_sno, @by AS created_by FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        EXEC dbo.sp_nt_SubmitPaymentForApproval @jsonInput = @sub, @silent = 1;

        IF @own_tran = 1 COMMIT TRANSACTION;
        SELECT p.payment_sno, p.payment_no, p.vendor_sno, @amount AS gross_amount, @tds AS tds_amount, CAST(0 AS DECIMAL(18,2)) AS advance_adjusted,
               CAST(0 AS DECIMAL(18,2)) AS debit_notes, CAST(0 AS DECIMAL(18,2)) AS credit_notes, @net AS net_paid, CAST(NULL AS INT) AS journal_sno, 'SUCCESS' AS result,
               p.com_sno, p.div_sno, p.brn_sno, p.dept_sno,
               p.status, p.current_approver_id, p.created_by, CAST(CASE WHEN p.status = 'Approved' THEN 1 ELSE 0 END AS BIT) AS is_final,
               @lineAdd AS line_add, @lineLess AS line_less, p.advance_agreed_amount, p.advance_change_reason
        FROM dbo.payment_info p WHERE p.payment_sno = @psno;
    END TRY
    BEGIN CATCH
        IF @in_tran = 1 AND @own_tran = 1
        BEGIN
            IF XACT_STATE() <> 0 ROLLBACK TRAN;
        END
        ELSE IF @in_tran = 1 AND XACT_STATE() = 1
        BEGIN
            ROLLBACK TRAN pay_release_advance;
        END;
        THROW;
    END CATCH
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── book an invoice ─────────────────────────────────────────────────────────
-- @jsonInput: { invoice_sno, taxable_value, cgst_amount?, sgst_amount?, igst_amount?, supplier_gstin?, tds_section_code?, booked_by, preview? }
-- intra-state -> igst must be 0; inter-state -> cgst and sgst must be 0. taxable + tax must equal invoice_amount (+-1.00).
-- preview=true computes and returns the lines without saving.
CREATE OR ALTER PROCEDURE dbo.sp_nt_BookInvoiceGST
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @inv INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.invoice_sno') AS INT),
            @taxable DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.taxable_value') AS DECIMAL(18,2)),
            @cgst DECIMAL(18,2) = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.cgst_amount') AS DECIMAL(18,2)), 0),
            @sgst DECIMAL(18,2) = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.sgst_amount') AS DECIMAL(18,2)), 0),
            @igst DECIMAL(18,2) = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.igst_amount') AS DECIMAL(18,2)), 0),
            @gstin VARCHAR(20) = NULLIF(JSON_VALUE(@jsonInput, '$.supplier_gstin'), ''),
            @tds VARCHAR(10) = NULLIF(JSON_VALUE(@jsonInput, '$.tds_section_code'), ''),
            @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.booked_by'),
            @preview BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.preview') IN ('1', 'true') THEN 1 ELSE 0 END;

    IF @inv IS NULL OR @taxable IS NULL OR @by IS NULL THROW 53401, 'invoice_sno, taxable_value and booked_by are required.', 1;
    IF @taxable < 0 OR @cgst < 0 OR @sgst < 0 OR @igst < 0 THROW 53402, 'Amounts cannot be negative.', 1;

    DECLARE @vendor INT, @amount DECIMAL(18,2), @com INT, @div INT, @brn INT, @dept INT, @idate DATE, @vno VARCHAR(50),
            @booked INT, @active CHAR(1), @inv_no VARCHAR(30);
    SELECT @vendor = vendor_sno, @amount = invoice_amount, @com = com_sno, @div = div_sno, @brn = brn_sno, @dept = dept_sno,
           @idate = invoice_date, @vno = vendor_invoice_no, @booked = gst_journal_sno, @active = is_active, @inv_no = invoice_no
    FROM dbo.invoice_info WHERE invoice_sno = @inv;
    IF @active IS NULL THROW 53403, 'Invoice not found.', 1;
    IF @active <> 'Y' THROW 53404, 'Invoice is inactive.', 1;
    IF @booked IS NOT NULL THROW 53405, 'This invoice is already booked.', 1;
    IF @vendor IS NULL THROW 53406, 'Invoice has no supplier.', 1;

    -- intra / inter state from the two GSTINs (same rule as the quotation screen)
    DECLARE @intra BIT = (SELECT is_intrastate FROM dbo.fn_nt_QuotationSupplyInfo(@vendor, @com));
    IF @intra IS NULL THROW 53407, 'Cannot tell intra/inter-state: the supplier GSTIN or our company GSTIN is missing.', 1;
    IF @intra = 1 AND @igst <> 0 THROW 53408, 'Intra-state supply: use CGST + SGST, not IGST.', 1;
    IF @intra = 0 AND (@cgst <> 0 OR @sgst <> 0) THROW 53409, 'Inter-state supply: use IGST, not CGST/SGST.', 1;
    IF @intra = 1 AND @cgst <> @sgst THROW 53410, 'CGST and SGST must be equal.', 1;

    DECLARE @tax DECIMAL(18,2) = @cgst + @sgst + @igst;
    IF ABS((@taxable + @tax) - @amount) > 1.00 THROW 53411, 'Taxable value + GST must equal the invoice amount (within Rs 1).', 1;

    -- GRN value available to clear, per allocated GRN line
    DECLARE @avail TABLE (grn_item_sno INT PRIMARY KEY, avail DECIMAL(18,2));
    INSERT INTO @avail (grn_item_sno, avail)
    SELECT g.grn_item_sno,
           ISNULL((SELECT SUM(l.debit) FROM dbo.acct_journal_line l JOIN dbo.acct_journal j ON j.journal_sno = l.journal_sno AND j.status = 'Posted'
                   WHERE l.grn_item_sno = g.grn_item_sno AND l.debit > 0), 0)
         - ISNULL((SELECT SUM(c.amount) FROM dbo.acct_grni_clearing c WHERE c.grn_item_sno = g.grn_item_sno), 0)
    FROM (SELECT DISTINCT grn_item_sno FROM dbo.invoice_allocation_details
          WHERE invoice_sno = @inv AND is_active = 'Y' AND grn_item_sno IS NOT NULL) g;
    DELETE FROM @avail WHERE avail <= 0;

    DECLARE @availTotal DECIMAL(18,2) = ISNULL((SELECT SUM(avail) FROM @avail), 0),
            @tolPct DECIMAL(9,4) = ISNULL((SELECT TRY_CAST(setting_value AS DECIMAL(9,4)) FROM dbo.acct_setting WHERE setting_key = 'PPV_TOLERANCE_PCT'), 1),
            @clear DECIMAL(18,2), @ppv DECIMAL(18,2) = 0, @excess DECIMAL(18,2) = 0, @flag BIT = 0;
    DECLARE @diff DECIMAL(18,2) = @taxable - @availTotal;

    IF @availTotal > 0 AND ABS(@diff) <= ROUND(@availTotal * @tolPct / 100.0, 2)
    BEGIN SET @clear = @availTotal; SET @ppv = @diff; END                       -- within tolerance: variance account absorbs it
    ELSE IF @diff > 0
    BEGIN SET @clear = @availTotal; SET @excess = @diff; SET @flag = 1; END      -- billed above received value, beyond tolerance
    ELSE
    BEGIN SET @clear = @taxable; SET @flag = 1; END                              -- billed below received value: remainder stays in GRNI

    DECLARE @h_grni INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'GRNI'),
            @h_pay  INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'SUPPLIER_PAYABLE'),
            @h_cg   INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'INPUT_CGST'),
            @h_sg   INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'INPUT_SGST'),
            @h_ig   INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'INPUT_IGST'),
            @h_ppv  INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'PPV'),
            @h_sus  INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'SUSPENSE');
    IF @h_grni IS NULL OR @h_pay IS NULL OR @h_cg IS NULL OR @h_sg IS NULL OR @h_ig IS NULL OR @h_ppv IS NULL OR @h_sus IS NULL
        THROW 53412, 'System account heads are missing.', 1;

    DECLARE @lines TABLE (head_sno INT, debit DECIMAL(18,2), credit DECIMAL(18,2), is_suspense BIT);
    IF @clear > 0   INSERT INTO @lines VALUES (@h_grni, @clear, 0, 0);
    IF @cgst > 0    INSERT INTO @lines VALUES (@h_cg, @cgst, 0, 0);
    IF @sgst > 0    INSERT INTO @lines VALUES (@h_sg, @sgst, 0, 0);
    IF @igst > 0    INSERT INTO @lines VALUES (@h_ig, @igst, 0, 0);
    IF @ppv > 0     INSERT INTO @lines VALUES (@h_ppv, @ppv, 0, 0);
    IF @ppv < 0     INSERT INTO @lines VALUES (@h_ppv, 0, -@ppv, 0);
    IF @excess > 0  INSERT INTO @lines VALUES (@h_sus, @excess, 0, 1);
    INSERT INTO @lines VALUES (@h_pay, 0, @taxable + @tax, 0);

    IF (SELECT SUM(debit) - SUM(credit) FROM @lines) <> 0 THROW 53413, 'Invoice journal is not balanced.', 1;

    IF @preview = 1
    BEGIN
        SELECT @intra AS is_intrastate, @availTotal AS grn_value_available, @clear AS grni_cleared, @ppv AS price_variance,
               @excess AS excess_to_suspense, @flag AS variance_flag, @taxable + @tax AS payable;
        SELECT h.head_code, h.head_name, l.debit, l.credit FROM @lines l JOIN dbo.acct_account_head h ON h.head_sno = l.head_sno;
        RETURN;
    END

    DECLARE @journal INT;
    BEGIN TRANSACTION;
    BEGIN TRY
        INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, dept_sno, created_by)
        VALUES (ISNULL(@idate, CAST(GETDATE() AS DATE)), 'INVOICE', @inv, N'Invoice ' + ISNULL(@vno, @inv_no) + N' booked', @com, @div, @brn, @dept, @by);
        SET @journal = SCOPE_IDENTITY();
        UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@journal AS VARCHAR(6)), 6) WHERE journal_sno = @journal;

        INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno, is_suspense)
        SELECT @journal, head_sno, debit, credit, @vendor, is_suspense FROM @lines;

        -- record how much of each GRN line this invoice cleared (proportional to what was available)
        IF @clear > 0 AND @availTotal > 0
            INSERT INTO dbo.acct_grni_clearing (grn_item_sno, invoice_sno, amount)
            SELECT grn_item_sno, @inv, ROUND(avail * (CASE WHEN @clear > @availTotal THEN @availTotal ELSE @clear END) / @availTotal, 2)
            FROM @avail;

        UPDATE dbo.invoice_info SET
            supplier_gstin = ISNULL(@gstin, (SELECT gst_no FROM dbo.kyc_basic_info WHERE kyc_basic_info_sno = @vendor)),
            taxable_value = @taxable, cgst_amount = @cgst, sgst_amount = @sgst, igst_amount = @igst, is_intrastate = @intra,
            itc_status = CASE WHEN itc_status IN ('Eligible', 'Ineligible') THEN itc_status ELSE 'Pending 2B' END, tds_section_code = @tds, gst_journal_sno = @journal, gst_booked_at = GETDATE(),
            price_variance_flag = @flag, modified_by = @by, modified_date = GETDATE()
        WHERE invoice_sno = @inv;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT @inv AS invoice_sno, @journal AS journal_sno, @intra AS is_intrastate, @clear AS grni_cleared, @ppv AS price_variance,
           @excess AS excess_to_suspense, @flag AS variance_flag, @taxable + @tax AS payable,
           (SELECT itc_status FROM dbo.invoice_info WHERE invoice_sno = @inv) AS itc_status;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_CreateServiceAgreement ──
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
        -- sql/177: optional advance paid to the supplier (Fixed / Unfixed only)
        DECLARE @advance_type   VARCHAR(20)   = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.advance_type')))), '');
        DECLARE @advance_amount DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.advance_amount') AS DECIMAL(18,2));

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

        -- sql/177: advance = Returnable (a deposit the supplier gives back) or Non-Returnable (adjusted/kept). Optional; a Statutory due has none.
        IF @is_statutory = 1
            SELECT @advance_type = NULL, @advance_amount = NULL;
        ELSE
        BEGIN
            IF @advance_type IS NOT NULL AND @advance_type NOT IN ('RETURNABLE', 'NON_RETURNABLE')
                THROW 58113, 'advance_type must be RETURNABLE or NON_RETURNABLE.', 1;
            IF @advance_type IS NULL
                SET @advance_amount = NULL;
            ELSE IF @advance_amount IS NULL OR @advance_amount <= 0
                THROW 58114, 'advance_amount must be a positive amount when an advance type is chosen.', 1;
        END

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
            advance_type, advance_amount,
            workflow_types_id, current_approver_id, status, is_active, created_by
        )
        VALUES (
            @agreement_no, @com_sno, @div_sno, @brn_sno, @dept_sno, @service_sno, @vendor_sno,
            @qty, @rate_amount, @rate_uom_sno, @recurrence_cadence_sno, @po_generation_day, @notify_days_before,
            @period_start_date, @period_end_date, @agreement_doc_url, @remarks, @terms_conditions, @ceiling_amount,
            @advance_type, @advance_amount,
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
CREATE OR ALTER PROCEDURE dbo.sp_nt_DirectIssueServicePO
    @jsonInput NVARCHAR(MAX),
    @silent BIT = 0,
    @out_result VARCHAR(30) = NULL OUTPUT,
    @out_po_basic_sno INT = NULL OUTPUT,
    @out_po_no VARCHAR(50) = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        DECLARE @com_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        DECLARE @div_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        DECLARE @brn_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        DECLARE @dept_sno     INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        DECLARE @vendor_sno   INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
        DECLARE @pr_basic_sno INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.pr_basic_sno') AS INT);
        DECLARE @pr_item_sno  INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.pr_item_sno') AS INT);
        DECLARE @service_sno  INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.service_sno') AS INT);
        DECLARE @qty          DECIMAL(18,4) = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.qty') AS DECIMAL(18,4)), 1);
        DECLARE @uom_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.uom_sno') AS INT);
        DECLARE @unit_price   DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.unit_price') AS DECIMAL(18,2));
        DECLARE @required_date DATE         = TRY_CAST(JSON_VALUE(@jsonInput, '$.required_date') AS DATE);
        DECLARE @purpose      VARCHAR(200)  = JSON_VALUE(@jsonInput, '$.purpose');
        DECLARE @issued_by    VARCHAR(20)   = ISNULL(JSON_VALUE(@jsonInput, '$.issued_by'), 'SYSTEM');

        IF @com_sno IS NULL OR @div_sno IS NULL OR @brn_sno IS NULL OR @dept_sno IS NULL
            OR @vendor_sno IS NULL OR @pr_basic_sno IS NULL OR @service_sno IS NULL OR @unit_price IS NULL
            THROW 58201, 'com_sno, div_sno, brn_sno, dept_sno, vendor_sno, pr_basic_sno, service_sno and unit_price are required.', 1;

        DECLARE @service_type_sno INT;
        SELECT @service_type_sno = service_type_sno FROM dbo.service_master WHERE service_sno = @service_sno AND is_active = 'Y';
        IF @service_type_sno IS NULL
            THROW 58202, 'Unknown or inactive service_sno.', 1;

        DECLARE @net_cost DECIMAL(18,4) = @qty * @unit_price;

        BEGIN TRANSACTION;

        DECLARE @po_year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
        DECLARE @po_seq  INT;
        SELECT @po_seq = ISNULL(MAX(TRY_CAST(RIGHT(po_df_no, 4) AS INT)), 0) + 1
        FROM dbo.po_request_info WITH (UPDLOCK, HOLDLOCK)
        WHERE po_df_no LIKE 'SVO-' + @po_year + '-%';
        DECLARE @po_no VARCHAR(50) = 'SVO-' + @po_year + '-' + RIGHT('0000' + CAST(@po_seq AS VARCHAR(4)), 4);

        INSERT INTO dbo.po_request_info (
            vendor_sno, brn_sno, dept_sno, com_sno, div_sno, budget_sno, budget_code, pr_basic_sno,
            po_date, required_date, purpose, terms_conditions, delivery_address,
            is_active, workflow_types_id, current_approver_id, status, po_df_no, service_type_sno
        )
        VALUES (
            @vendor_sno, @brn_sno, @dept_sno, @com_sno, @div_sno, NULL, NULL, @pr_basic_sno,
            CAST(GETDATE() AS DATE), ISNULL(@required_date, CAST(GETDATE() AS DATE)), @purpose, dbo.fn_nt_DefaultTermsText(@com_sno, @div_sno, @brn_sno, @dept_sno), NULL,
            'Y', NULL, NULL, 'A', @po_no, @service_type_sno
        );
        DECLARE @po_basic_sno INT = SCOPE_IDENTITY();

        INSERT INTO dbo.po_item_details (
            po_basic_sno, pr_item_sno, service_sno, prod_name, specification,
            qty, unit, unit_name, agreed_unit_price, total_cost, discount_pct, tax_pct, net_cost,
            remarks, po_section, created_by, created_date, is_active
        )
        SELECT
            @po_basic_sno, @pr_item_sno, @service_sno, sm.service_name, '',
            @qty, @uom_sno, um.uom_name, @unit_price, @net_cost, 0, 0, @net_cost,
            @purpose, 'SERVICE', @issued_by, GETDATE(), '1'
        FROM dbo.service_master sm
        LEFT JOIN dbo.uom_master um ON um.uom_sno = @uom_sno
        WHERE sm.service_sno = @service_sno;

        INSERT INTO dbo.po_history_data (po_basic_sno, action_type, status_by, comment, is_active)
        VALUES (@po_basic_sno, 'AUTO_ISSUED', @issued_by, N'Direct-issued from an approved Service Agreement, no separate PO approval required.', 'Y');

        COMMIT TRANSACTION;

        SET @out_result = 'SUCCESS';
        SET @out_po_basic_sno = @po_basic_sno;
        SET @out_po_no = @po_no;

        IF @silent = 0
            SELECT 'SUCCESS' AS result, @po_basic_sno AS po_basic_sno, @po_no AS po_no;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SET @out_result = 'ERROR';
        THROW;
    END CATCH
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 2. a payment's invoice lines, with the receipt dates ────────────────────
-- One row per payment x invoice: what the payment pays on it, and when the goods came in (gate entry / approved GRN of the
-- invoice's PO). @payment_sno NULL = every payment. Rejected / cancelled payments are read from the archive.
CREATE OR ALTER FUNCTION dbo.fn_nt_PaymentLines (@payment_sno INT)
RETURNS TABLE
AS
RETURN
(
    WITH alloc AS (
        SELECT pad.payment_sno, pad.invoice_alloc_sno, pad.amount FROM dbo.payment_allocation_details pad
        WHERE @payment_sno IS NULL OR pad.payment_sno = @payment_sno
        UNION ALL
        SELECT a.payment_sno, a.invoice_alloc_sno, a.amount FROM dbo.payment_allocation_archive a
        WHERE @payment_sno IS NULL OR a.payment_sno = @payment_sno
    ),
    per_inv AS (
        SELECT a.payment_sno, i.invoice_sno, i.invoice_no, i.vendor_invoice_no, i.po_basic_sno, i.invoice_date, i.due_date,
               SUM(a.amount) AS amount, MIN(iad.bucket_type) AS bucket_type
        FROM alloc a
        JOIN dbo.invoice_allocation_details iad ON iad.invoice_alloc_sno = a.invoice_alloc_sno
        JOIN dbo.invoice_info i ON i.invoice_sno = iad.invoice_sno
        GROUP BY a.payment_sno, i.invoice_sno, i.invoice_no, i.vendor_invoice_no, i.po_basic_sno, i.invoice_date, i.due_date
    )
    SELECT x.payment_sno, x.invoice_sno, x.invoice_no, x.vendor_invoice_no AS supplier_invoice_no, x.po_basic_sno, p.po_df_no AS po_no,
           x.invoice_date, x.due_date AS agreed_due_date, x.amount, x.bucket_type,
           ge.gate_entry_nos, ge.gate_entry_date, g.grn_nos, g.grn_date,
           CAST(CASE WHEN ge.gate_entry_date IS NULL THEN g.grn_date
                     WHEN g.grn_date IS NULL THEN ge.gate_entry_date
                     WHEN ge.gate_entry_date <= g.grn_date THEN ge.gate_entry_date ELSE g.grn_date END AS DATE) AS received_date
    FROM per_inv x
    LEFT JOIN dbo.po_request_info p ON p.po_basic_sno = x.po_basic_sno
    OUTER APPLY (
        SELECT STRING_AGG(e.gate_entry_no, ', ') WITHIN GROUP (ORDER BY e.gate_entry_sno) AS gate_entry_nos, MIN(e.received_date) AS gate_entry_date
        FROM dbo.nt_gate_entry e WHERE e.po_basic_sno = x.po_basic_sno
    ) ge
    OUTER APPLY (
        SELECT STRING_AGG('GRN-' + CAST(YEAR(b.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(b.grn_no AS VARCHAR(6)), 6), ', ')
                   WITHIN GROUP (ORDER BY b.grn_basic_sno) AS grn_nos,
               MIN(b.received_date) AS grn_date
        FROM dbo.grn_basic_info b WHERE b.po_basic_sno = x.po_basic_sno AND b.is_active = 'Y' AND b.status IN ('Approved', 'Received')
    ) g
);
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 7. Inventory sync: held qty is not stock yet ─────────────────────────────
-- rejected_qty is returned as (rejected + held) so the service's received - rejected
-- net excludes qty still awaiting approval. Accepting it posts the held qty separately.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNItemsForInventorySync
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @grn_basic_sno INT = JSON_VALUE(@jsonInput, '$.grn_basic_sno');

    SELECT
        gi.grn_item_sno, gi.grn_basic_sno, gi.po_item_sno, gi.prod_sno, gi.prod_name,
        gi.unit_name, gi.received_qty, (ISNULL(gi.rejected_qty, 0) + ISNULL(gi.hold_qty, 0)) AS rejected_qty,
        gi.warehouse_location_sno,
        gi.inventory_sync_status, gi.received_unit_price,
        gb.com_sno, gb.div_sno, gb.brn_sno, gb.dept_sno, gb.created_by,
        gb.received_date,
        'GRN-' + CAST(YEAR(gb.created_date) AS VARCHAR(4)) + '-'
            + RIGHT('000000' + CAST(gb.grn_no AS VARCHAR(6)), 6) AS grn_no
    FROM dbo.grn_item_details gi
    JOIN dbo.grn_basic_info gb ON gb.grn_basic_sno = gi.grn_basic_sno
    WHERE gi.grn_basic_sno = @grn_basic_sno;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetGRNItemForInventorySync
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @grn_item_sno INT = JSON_VALUE(@jsonInput, '$.grn_item_sno');

    SELECT
        gi.grn_item_sno, gi.grn_basic_sno, gi.po_item_sno, gi.prod_sno, gi.prod_name,
        gi.unit_name, gi.received_qty, (ISNULL(gi.rejected_qty, 0) + ISNULL(gi.hold_qty, 0)) AS rejected_qty,
        gi.warehouse_location_sno,
        gi.inventory_sync_status, gi.received_unit_price,
        gb.com_sno, gb.div_sno, gb.brn_sno, gb.dept_sno, gb.created_by,
        gb.received_date,
        'GRN-' + CAST(YEAR(gb.created_date) AS VARCHAR(4)) + '-'
            + RIGHT('000000' + CAST(gb.grn_no AS VARCHAR(6)), 6) AS grn_no
    FROM dbo.grn_item_details gi
    JOIN dbo.grn_basic_info gb ON gb.grn_basic_sno = gi.grn_basic_sno
    WHERE gi.grn_item_sno = @grn_item_sno;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 4. Service PO cycle: approve (next approver = next stage whose condition is met) ──
-- ── sp_nt_ApproveServicePoCycle ──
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

        -- sql/181: the next approver is the next stage whose condition is met (a stage whose rule is not met is skipped; a rule that
        -- cannot be evaluated keeps the stage). The stages are the workflow's own, not what the client sent (that is only the fallback).
        DECLARE @next_current_approver VARCHAR(30);
        DECLARE @cond_json NVARCHAR(MAX) = (
            SELECT TOP 1 ws.stage_order_json FROM dbo.workflow_stage ws
            JOIN dbo.service_po_cycle t ON t.workflow_types_id = ws.workflow_types_id
            WHERE t.cycle_sno = @cycle_sno AND ws.is_active = 'Y' ORDER BY ws.stage_id DESC);
        IF @cond_json IS NULL OR ISJSON(@cond_json) = 0 SET @cond_json = @approval_stages;
        DECLARE @cond_cur INT = (SELECT MIN(CAST(j.[key] AS INT)) FROM OPENJSON(@cond_json) j WHERE JSON_VALUE(j.[value], '$.approver_ecno') = @approved_by);
        DECLARE @cond_ctx NVARCHAR(MAX) = (SELECT context_json FROM dbo.fn_service_po_cycle_approval_context(@cycle_sno));
        DECLARE @cond_next INT = CASE WHEN @cond_cur IS NULL THEN NULL ELSE dbo.fn_approval_next_seq(@cond_json, @cond_cur, @cond_ctx) END;
        IF @cond_next IS NOT NULL
            SELECT @next_current_approver = JSON_VALUE(j.[value], '$.approver_ecno') FROM OPENJSON(@cond_json) j WHERE CAST(j.[key] AS INT) = @cond_next;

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
            -- sql/177: the agreement's advance goes onto every PO raised for it; with several suppliers each PO carries its share
            -- (the last supplier takes the rounding remainder, so the shares always add back to the agreement's advance).
            DECLARE @adv_type VARCHAR(20), @adv_amount DECIMAL(18,2), @adv_assigned DECIMAL(18,2) = 0, @cv_adv DECIMAL(18,2), @last_cv_sno INT;

            SELECT @agreement_sno = spc.agreement_sno, @pr_basic_sno = spc.pr_basic_sno, @qty = spc.qty,
                   @discount_pct = ISNULL(spc.discount_pct, 0), @gst_pct = ISNULL(spc.gst_pct, 0),
                   @com_sno = spc.com_sno, @div_sno = spc.div_sno, @brn_sno = spc.brn_sno, @dept_sno = spc.dept_sno
            FROM dbo.service_po_cycle spc
            WHERE spc.cycle_sno = @cycle_sno;

            SELECT @service_sno = sa.service_sno, @rate_uom_sno = sa.rate_uom_sno,
                   @agreement_no = sa.agreement_no, @period_end = sa.period_end_date,
                   @service_name = sm.service_name, @service_type_sno = sm.service_type_sno,
                   @adv_type = sa.advance_type, @adv_amount = sa.advance_amount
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

            SELECT @last_cv_sno = MAX(cycle_vendor_sno) FROM dbo.service_po_cycle_vendor WHERE cycle_sno = @cycle_sno;

            OPEN po_cur;
            FETCH NEXT FROM po_cur INTO @cv_sno, @cv_vendor, @cv_rate, @cv_net, @cv_pct;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                SELECT @po_seq = ISNULL(MAX(TRY_CAST(RIGHT(po_df_no, 4) AS INT)), 0) + 1
                FROM dbo.po_request_info WITH (UPDLOCK, HOLDLOCK)
                WHERE po_df_no LIKE 'SVO-' + @po_year + '-%';
                SET @new_po_no = 'SVO-' + @po_year + '-' + RIGHT('0000' + CAST(@po_seq AS VARCHAR(4)), 4);

                SET @cv_adv = CASE WHEN @adv_type IS NULL OR @adv_amount IS NULL THEN NULL
                                   WHEN @cv_sno = @last_cv_sno THEN @adv_amount - @adv_assigned
                                   ELSE ROUND(@adv_amount * @cv_pct / 100.0, 2) END;
                IF @cv_adv IS NOT NULL AND @cv_adv <= 0 SET @cv_adv = NULL;
                SET @adv_assigned = @adv_assigned + ISNULL(@cv_adv, 0);

                INSERT INTO dbo.po_request_info (
                    vendor_sno, brn_sno, dept_sno, com_sno, div_sno, budget_sno, budget_code, pr_basic_sno,
                    po_date, required_date, purpose, terms_conditions, delivery_address,
                    is_active, workflow_types_id, current_approver_id, status, po_df_no, service_type_sno,
                    advance_type, advance_amount
                )
                VALUES (
                    @cv_vendor, @brn_sno, @dept_sno, @com_sno, @div_sno, NULL, NULL, @pr_basic_sno,
                    CAST(GETDATE() AS DATE), @period_end,
                    N'Recurring service PO — Agreement ' + @agreement_no + N' (' + @service_name + N')'
                        + CASE WHEN @supplier_count > 1
                               THEN N' — ' + CONVERT(NVARCHAR(12), CAST(@cv_pct AS DECIMAL(9,2))) + N'% share'
                               ELSE N'' END,
                    dbo.fn_nt_DefaultTermsText(@com_sno, @div_sno, @brn_sno, @dept_sno), NULL,
                    'Y', NULL, NULL, 'A', @new_po_no, @service_type_sno,
                    CASE WHEN @cv_adv IS NULL THEN NULL ELSE @adv_type END, @cv_adv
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
                               po.terms_conditions, po.advance_type, po.advance_amount,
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
-- Admin-facing worklist: every GRN line that threw when it tried to post to
-- inventory and hasn't been resynced since.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetUnsyncedGRNInventoryItems
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        gi.grn_item_sno, gi.prod_sno, gi.prod_name, gi.received_qty, gi.rejected_qty,
        (ISNULL(gi.received_qty, 0) - ISNULL(gi.rejected_qty, 0)) AS net_qty,
        gi.inventory_sync_status, gi.inventory_sync_error, gi.created_date,
        gb.grn_basic_sno,
        'GRN-' + CAST(YEAR(gb.created_date) AS VARCHAR(4)) + '-'
            + RIGHT('000000' + CAST(gb.grn_no AS VARCHAR(6)), 6) AS grn_no,
        gb.com_sno, gb.div_sno, gb.brn_sno
    FROM dbo.grn_item_details gi
    JOIN dbo.grn_basic_info gb ON gb.grn_basic_sno = gi.grn_basic_sno
    WHERE gi.inventory_sync_status = 'Failed'
    ORDER BY gi.grn_item_sno DESC;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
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

    -- which payments
    -- sql/113: view = 'all' (the Pending / Approved / Rejected / Cancelled lists) is personal: payments waiting on @ecno, or that @ecno approved /
    -- rejected / cancelled - not everything the caller created or can see through their company / division / branch. my_bucket = the list it is on for @ecno.
    SELECT TOP (@limit) pi.payment_sno,
           CASE WHEN @view = 'created' THEN CASE pi.status WHEN 'Pending Approval' THEN 'P' WHEN 'Approved' THEN 'A' WHEN 'Processed' THEN 'A' WHEN 'Rejected' THEN 'R' WHEN 'Cancelled' THEN 'C' END   -- sql/114: the list a payment I SAVED is on
                WHEN aw.awaiting = 1 THEN 'P' ELSE md.decision END AS my_bucket
    INTO #p
    FROM dbo.payment_info pi
    OUTER APPLY (SELECT CASE WHEN pi.status = 'Pending Approval'
                                 AND ( pi.current_approver_id = @ecno
                                    OR EXISTS (SELECT 1 FROM dbo.approval_instance a2 CROSS APPLY OPENJSON(a2.stages_json) st      -- (66) an overdue alternate
                                               WHERE a2.entity_type = 'Payment' AND a2.entity_ref_id = pi.payment_sno AND a2.status = 'P'
                                                 AND st.[key] = CAST(a2.current_seq AS NVARCHAR(10))
                                                 AND EXISTS (SELECT 1 FROM OPENJSON(st.value, '$.alternates') al WHERE al.value COLLATE DATABASE_DEFAULT = @ecno)
                                                 AND DATEDIFF(MINUTE, a2.current_since, GETDATE()) >= ISNULL(TRY_CAST(JSON_VALUE(st.value, '$.escalation_hours') AS INT), 24) * 60)) THEN 1 ELSE 0 END AS awaiting) aw
    OUTER APPLY (SELECT TOP 1 CASE h.action_type WHEN 'APPROVED' THEN 'A' WHEN 'REJECTED' THEN 'R' ELSE 'C' END AS decision
                 FROM dbo.payment_approval_history h
                 WHERE h.payment_sno = pi.payment_sno AND h.status_by = @ecno AND h.action_type IN ('APPROVED', 'REJECTED', 'CANCELLED')
                 ORDER BY h.history_sno DESC) md
    WHERE pi.is_active = 'Y'
      AND ( (@pay IS NOT NULL AND pi.payment_sno = @pay)
         OR (@pay IS NULL AND ( (@view = 'run'  AND pi.status = 'Approved' AND pi.batch_sno IS NULL)
                             OR (@view = 'mine' AND aw.awaiting = 1)
                             OR (@view = 'all' AND (aw.awaiting = 1 OR md.decision IS NOT NULL))
                             OR (@view = 'created' AND pi.created_by = @ecno)) ) )   -- sql/114: the payments the caller saved (Payment page lists)
      AND (@status IS NULL OR pi.status = @status)
      AND (@vendor IS NULL OR pi.vendor_sno = @vendor)
      AND (@comf IS NULL OR pi.com_sno = @comf)
      AND (@view = 'mine' OR (@view IN ('all', 'created') AND @pay IS NULL) OR @hier IS NULL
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
           #p.my_bucket,   -- sql/113
           pi.batch_sno, b.batch_no,
           pi.gross_amount, pi.tds_amount, pi.advance_adjusted, pi.note_adjusted, ISNULL(pi.net_paid, pi.amount) AS net_paid, pi.amount,
           pi.advance_agreed_amount, pi.advance_change_reason,   -- (106) an advance: what the agreement / PO says, and why the amount was changed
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

SET QUOTED_IDENTIFIER OFF;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateStockRequest
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @requested_by   VARCHAR(50)  = JSON_VALUE(@jsonInput, '$.requested_by');
    DECLARE @requested_name VARCHAR(255) = JSON_VALUE(@jsonInput, '$.requested_name');
    DECLARE @department     VARCHAR(100) = JSON_VALUE(@jsonInput, '$.department');
    DECLARE @purpose        VARCHAR(500) = JSON_VALUE(@jsonInput, '$.purpose');
    DECLARE @com_sno        INT          = JSON_VALUE(@jsonInput, '$.com_sno');
    DECLARE @div_sno        INT          = JSON_VALUE(@jsonInput, '$.div_sno');
    DECLARE @brn_sno        INT          = JSON_VALUE(@jsonInput, '$.brn_sno');
    DECLARE @dept_sno       INT          = JSON_VALUE(@jsonInput, '$.dept_sno');

    IF @requested_by IS NULL
    BEGIN
        RAISERROR('requested_by is required.', 16, 1);
        RETURN;
    END

    DECLARE @items TABLE (
        item_sno      INT,
        quantity      DECIMAL(18,2),
        remarks       VARCHAR(255)
    );

    INSERT INTO @items (item_sno, quantity, remarks)
    SELECT item_sno, quantity, remarks
    FROM OPENJSON(@jsonInput, '$.items')
    WITH (
        item_sno INT            '$.item_sno',
        quantity DECIMAL(18,2)  '$.quantity',
        remarks  VARCHAR(255)   '$.remarks'
    );

    IF NOT EXISTS (SELECT 1 FROM @items)
    BEGIN
        RAISERROR('At least one item is required.', 16, 1);
        RETURN;
    END

    IF EXISTS (SELECT 1 FROM @items WHERE item_sno IS NULL OR quantity IS NULL OR quantity <= 0)
    BEGIN
        RAISERROR('Every item needs an item_sno and a quantity greater than zero.', 16, 1);
        RETURN;
    END

    IF EXISTS (
        SELECT 1 FROM @items t
        LEFT JOIN dbo.nt_inventory_items i ON i.item_sno = t.item_sno
        WHERE i.item_sno IS NULL OR i.status <> 'Active'
    )
    BEGIN
        RAISERROR('One or more items do not exist or are not Active.', 16, 1);
        RETURN;
    END

    -- Org scope comes from the stock being requested, not from the caller.
    IF (
        SELECT COUNT(*) FROM (
            SELECT DISTINCT i.com_sno, i.div_sno, i.brn_sno
            FROM @items t
            JOIN dbo.nt_inventory_items i ON i.item_sno = t.item_sno
        ) b
    ) > 1
    BEGIN
        RAISERROR('All items in one requisition must belong to the same company, division and branch. Raise a separate requisition for each.', 16, 1);
        RETURN;
    END

    SELECT
        @com_sno  = ISNULL(MAX(i.com_sno), @com_sno),
        @div_sno  = ISNULL(MAX(i.div_sno), @div_sno),
        @brn_sno  = ISNULL(MAX(i.brn_sno), @brn_sno),
        @dept_sno = ISNULL(
                        CASE WHEN COUNT(DISTINCT ISNULL(i.dept_sno, -1)) = 1 THEN MAX(i.dept_sno) END,
                        @dept_sno)
    FROM @items t
    JOIN dbo.nt_inventory_items i ON i.item_sno = t.item_sno;

    DECLARE @request_sno INT;
    DECLARE @request_no  VARCHAR(30);
    DECLARE @year        VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));

    BEGIN TRANSACTION;
    BEGIN TRY
        -- Next sequence for the year (serialised by the transaction + UPDLOCK)
        DECLARE @seq INT;
        SELECT @seq = ISNULL(MAX(CAST(RIGHT(request_no, 4) AS INT)), 0) + 1
        FROM dbo.nt_stock_requests WITH (UPDLOCK, HOLDLOCK)
        WHERE request_no LIKE 'SR-' + @year + '-%';

        SET @request_no = 'SR-' + @year + '-' + RIGHT('0000' + CAST(@seq AS VARCHAR(4)), 4);

        INSERT INTO dbo.nt_stock_requests (
            request_no, requested_by, requested_name, department, purpose,
            status, com_sno, div_sno, brn_sno, dept_sno, created_at
        )
        VALUES (
            @request_no, @requested_by, @requested_name, @department, @purpose,
            'Pending', @com_sno, @div_sno, @brn_sno, @dept_sno, GETDATE()
        );

        SET @request_sno = SCOPE_IDENTITY();

        INSERT INTO dbo.nt_stock_request_items (
            request_sno, item_sno, item_code, item_name, uom,
            requested_qty, issued_qty, line_status, remarks
        )
        SELECT
            @request_sno, t.item_sno, i.item_code, i.item_name, i.uom,
            t.quantity, 0, 'Pending', t.remarks
        FROM @items t
        JOIN dbo.nt_inventory_items i ON i.item_sno = t.item_sno;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT
        r.request_sno, r.request_no, r.requested_by, r.requested_name, r.department,
        r.purpose, r.status, r.com_sno, r.div_sno, r.brn_sno, r.dept_sno,
        (SELECT COUNT(*) FROM dbo.nt_stock_request_items WHERE request_sno = r.request_sno) AS item_count,
        CONVERT(VARCHAR(30), r.created_at, 120) AS created_at
    FROM dbo.nt_stock_requests r
    WHERE r.request_sno = @request_sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── sp_nt_CreatePaymentBatch ──
-- ── 8. the run: no alert e-mail any more, per-invoice snapshot, gross / TDS / advance / notes on each item ──
-- ── 5. a run refuses a portal supplier's payment ──
-- ── 3. the run: pay what today's fund covers ────────────────────────────────
-- @jsonInput: { payment_snos: [..in the order they should appear in the file], fund_plan_amount, created_by, payment_date?, hierarchy?,
--               payment_bank_sno? }   (payment_bank_sno: the account to pay from; default = the company's default / only account)
-- Marks the payments 'Processed', snapshots the payee bank details, and posts each payment's journal. -> batch row, items.
-- (104) the journal also carries the payment's lines (payment_extra_line): LESS / DEBIT like a debit note, ADD / CREDIT like a credit note.
-- (105) an ADVANCE with TDS posts Dr Advance (net + TDS) / Cr TDS Payable / Cr Bank, and the supplier advance it records is net + TDS.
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
        DECLARE @ptype VARCHAR(10), @advsno INT, @p INT, @pn VARCHAR(30), @pv INT, @gross DECIMAL(18,2), @tds DECIMAL(18,2), @adv DECIMAL(18,2), @net DECIMAL(18,2), @dn DECIMAL(18,2), @cn DECIMAL(18,2),
                @jc INT, @jd INT, @jb INT, @jdp INT, @j INT;
        DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT payment_sno FROM @sel ORDER BY line_no;
        OPEN cur; FETCH NEXT FROM cur INTO @p;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SELECT @pn = payment_no, @pv = vendor_sno, @gross = ISNULL(gross_amount, amount), @tds = ISNULL(tds_amount, 0), @adv = ISNULL(advance_adjusted, 0),
                   @net = ISNULL(net_paid, amount), @jc = com_sno, @jd = div_sno, @jb = brn_sno, @jdp = dept_sno, @ptype = ISNULL(payment_type, 'BILL')
            FROM dbo.payment_info WHERE payment_sno = @p;
            SELECT @dn = ISNULL(SUM(CASE WHEN adj_type = 'DEBIT_NOTE' THEN amount END), 0), @cn = ISNULL(SUM(CASE WHEN adj_type = 'CREDIT_NOTE' THEN amount END), 0)
            FROM dbo.payment_adjustment WHERE payment_sno = @p;
            SELECT @dn = @dn + ISNULL(SUM(CASE WHEN line_kind IN ('LESS', 'DEBIT') THEN amount END), 0), @cn = @cn + ISNULL(SUM(CASE WHEN line_kind IN ('ADD', 'CREDIT') THEN amount END), 0)
            FROM dbo.payment_extra_line WHERE payment_sno = @p;   -- (104)

            INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, dept_sno, created_by)
            VALUES (@vdate, 'PAYMENT', @p, N'Payment ' + @pn, @jc, @jd, @jb, @jdp, @by);
            SET @j = SCOPE_IDENTITY();
            UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@j AS VARCHAR(6)), 6) WHERE journal_sno = @j;

            DELETE FROM @jl;
            IF @ptype = 'ADVANCE'
            BEGIN   -- sql/178 (as sql/69): an advance paid to the supplier is Dr Advance to Suppliers / Cr Bank - it is netted against the PO's bills later
                -- (105) TDS on the advance: the supplier is credited the whole advance (net paid + TDS held back), the TDS is owed to the department
                INSERT INTO @jl VALUES (@h_adv, @net + @tds, 0);
                IF @tds > 0 INSERT INTO @jl VALUES (@h_tds, 0, @tds);
                INSERT INTO @jl VALUES (@h_bank, 0, @net);
            END
            ELSE
            BEGIN
            INSERT INTO @jl VALUES (@h_pay, @gross + @cn, 0);
            IF @tds > 0 INSERT INTO @jl VALUES (@h_tds, 0, @tds);
            IF @adv > 0 INSERT INTO @jl VALUES (@h_adv, 0, @adv);
            IF @net > 0 INSERT INTO @jl VALUES (@h_bank, 0, @net);
            IF @dn > 0  INSERT INTO @jl VALUES (@h_dn, 0, @dn);
            IF @cn > 0  BEGIN INSERT INTO @jl VALUES (@h_dn, @cn, 0); INSERT INTO @jl VALUES (@h_pay, 0, @cn); END
            END
            IF (SELECT SUM(debit) - SUM(credit) FROM @jl) <> 0 THROW 56109, 'Payment journal is not balanced.', 1;
            INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno) SELECT @j, head_sno, debit, credit, @pv FROM @jl;
            UPDATE dbo.payment_info SET journal_sno = @j WHERE payment_sno = @p;

            IF @ptype = 'ADVANCE'
            BEGIN   -- sql/178 (as sql/69): the money is out - it is now a supplier advance that the PO's bill payments net off
                INSERT INTO dbo.nt_supplier_advance_payment (vendor_sno, po_basic_sno, paid_date, amount, mode, reference_no, remarks, journal_sno, payment_sno, created_by)
                SELECT vendor_sno, po_basic_sno, @vdate, ISNULL(net_paid, amount) + ISNULL(tds_amount, 0), mode, @pn, remarks, @j, payment_sno, @by FROM dbo.payment_info WHERE payment_sno = @p;   -- (105) + the TDS held back
                SET @advsno = SCOPE_IDENTITY();
                UPDATE dbo.nt_supplier_advance_payment SET advance_no = 'ADV-' + RIGHT('000000' + CAST(@advsno AS VARCHAR(6)), 6) WHERE advance_sno = @advsno;
            END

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
-- ── 3. file the GRN ─────────────────────────────────────────────────────────
-- @jsonInput: { po_basic_sno, received_date, remarks, entered_by }
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateServiceGrn
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @own BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END, @sp BIT = 0;   -- own the transaction only when the caller has none
    BEGIN TRY
        DECLARE @po INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.po_basic_sno') AS INT),
                @received DATE = TRY_CAST(JSON_VALUE(@jsonInput, '$.received_date') AS DATE),
                @remarks NVARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks'),
                @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.entered_by');

        IF @po IS NULL OR @by IS NULL THROW 58301, 'po_basic_sno and entered_by are required.', 1;
        IF @received IS NULL THROW 58304, 'received_date is required.', 1;
        IF @received > CAST(GETDATE() AS DATE) THROW 58308, 'The received date cannot be in the future.', 1;

        DECLARE @cycle INT, @agreement INT, @vendor INT, @com INT, @div INT, @brn INT, @dept INT;
        SELECT @com = com_sno, @div = div_sno, @brn = brn_sno, @dept = dept_sno, @vendor = vendor_sno
        FROM dbo.po_request_info WHERE po_basic_sno = @po;
        IF @@ROWCOUNT = 0 THROW 58305, 'PO not found.', 1;

        SELECT TOP 1 @cycle = c.cycle_sno, @agreement = c.agreement_sno
        FROM dbo.service_po_cycle c
        WHERE c.status = 'GENERATED'
          AND (c.po_basic_sno = @po OR EXISTS (SELECT 1 FROM dbo.service_po_cycle_vendor v WHERE v.cycle_sno = c.cycle_sno AND v.po_basic_sno = @po))
        ORDER BY c.cycle_sno DESC;
        IF @cycle IS NULL THROW 58305, 'This PO is not an issued Service Agreement PO.', 1;

        IF @vendor IS NULL
            SELECT @vendor = COALESCE((SELECT TOP 1 v.vendor_sno FROM dbo.service_po_cycle_vendor v WHERE v.cycle_sno = @cycle AND v.po_basic_sno = @po),
                                      (SELECT sa.vendor_sno FROM dbo.service_agreement sa WHERE sa.agreement_sno = @agreement));

        IF @dept IS NULL THROW 58309, 'This PO has no department; a Service GRN is filed under the PO''s department.', 1;

        -- the PO's department workflow: first approver of stage 1
        DECLARE @wf INT, @first VARCHAR(30);
        SELECT TOP 1 @wf = wt.workflow_types_id
        FROM dbo.workflow_types wt
        JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id AND awm.is_active = 'Y'
        WHERE wt.is_active = 'Y' AND awm.entity_type = 'ServiceGRN'
          AND wt.com_sno = @com AND wt.div_sno = @div AND wt.brn_sno = @brn AND wt.dept_sno = @dept
        ORDER BY wt.workflow_types_id DESC;
        IF @wf IS NOT NULL
            SELECT TOP 1 @first = JSON_VALUE(j.[value], '$.approver_ecno')
            FROM dbo.workflow_stage ws
            CROSS APPLY OPENJSON(ws.stage_order_json) j
            WHERE ws.workflow_types_id = @wf AND ws.is_active = 'Y'
            ORDER BY CAST(j.[key] AS INT);
        IF @wf IS NULL OR @first IS NULL
            THROW 58320, 'No Service GRN approval workflow is configured for this company/division/branch/department. Add a ''ServiceGRN'' workflow on the Approval Workflows screen first.', 1;

        IF @own = 1 BEGIN TRANSACTION; ELSE BEGIN SAVE TRANSACTION sgrn_create; SET @sp = 1; END

        IF EXISTS (SELECT 1 FROM dbo.service_grn WITH (UPDLOCK, HOLDLOCK) WHERE po_basic_sno = @po AND status IN ('Pending Approval', 'Approved'))
            THROW 58307, 'A GRN already exists for this PO.', 1;

        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(grn_no, 4) AS INT)), 0) + 1
        FROM dbo.service_grn WITH (UPDLOCK, HOLDLOCK) WHERE grn_no LIKE 'SGRN-' + @year + '-%';
        DECLARE @grn_no VARCHAR(30) = 'SGRN-' + @year + '-' + RIGHT('0000' + CAST(@seq AS VARCHAR(4)), 4);

        INSERT dbo.service_grn (grn_no, po_basic_sno, cycle_sno, agreement_sno, vendor_sno, com_sno, div_sno, brn_sno, dept_sno,
                                received_date, remarks, status, workflow_types_id, stage_idx, current_approver_id, entered_by)
        VALUES (@grn_no, @po, @cycle, @agreement, @vendor, @com, @div, @brn, @dept,
                @received, @remarks, 'Pending Approval', @wf, 0, @first, @by);
        DECLARE @grn INT = SCOPE_IDENTITY();

        INSERT dbo.service_grn_history (grn_sno, action_type, status_by, comment)
        VALUES (@grn, 'SUBMITTED', @by, N'Filed for approval to ' + @first);

        IF @own = 1 COMMIT TRANSACTION;

        SELECT @grn AS grn_sno, @grn_no AS grn_no, @first AS current_approver_id, @dept AS dept_sno, 'SUCCESS' AS result;
    END TRY
    BEGIN CATCH
        IF @own = 1 AND @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        ELSE IF @sp = 1 AND XACT_STATE() = 1 ROLLBACK TRANSACTION sgrn_create;
        THROW;
    END CATCH
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_InsertVendorDrivenPurchaseRequest
    @jsonInput NVARCHAR(MAX),
    @pr_no     VARCHAR(20) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- ------------------------------------------------------------------
    -- 1. Parse input JSON
    -- ------------------------------------------------------------------
    DECLARE
        @com_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.com_sno') AS INT),
        @div_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.div_sno') AS INT),
        @brn_sno            INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.brn_sno') AS INT),
        @dept_sno           INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.dept_sno') AS INT),
        @reg_date           DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.req_date') AS DATE),
        @required_date      DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.required_date') AS DATE),
        @priority_sno       INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.priority_sno') AS INT),
        @purpose            NVARCHAR(500) = NULLIF(JSON_VALUE(@jsonInput, '$.basicInfo.purpose'), ''),
        @vendor_sno         INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.vendor_sno') AS INT),
        @payment_cycle_days INT           = COALESCE(TRY_CAST(JSON_VALUE(@jsonInput, '$.basicInfo.payment_cycle_days') AS INT), 15),
        @attachment         NVARCHAR(500) = NULLIF(JSON_VALUE(@jsonInput, '$.basicInfo.attachment'), ''),
        @lr_no              VARCHAR(50)   = LEFT(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.basicInfo.lr_no'))), ''), 50),
        @created_by         VARCHAR(20)   = NULLIF(JSON_VALUE(@jsonInput, '$.basicInfo.created_by'), ''),
        @items              NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.items'),

        @workflow_types_id  INT,
        @workflow_id        INT,
        @first_approver     VARCHAR(20),
        @pr_basic_sno       INT,
        @financial_year     VARCHAR(10),
        @sequence_number    INT,
        @items_inserted     INT;

    DECLARE @insertedItems TABLE
    (
        pr_item_sno    INT,
        item_rate      DECIMAL(18,4),
        gst_pct        DECIMAL(5,2),
        discount_pct   DECIMAL(5,2),
        taxable_amount DECIMAL(18,2),
        gst_amount     DECIMAL(18,2)
    );

    -- ------------------------------------------------------------------
    -- 2. Validate input
    -- ------------------------------------------------------------------
    IF ISJSON(@jsonInput) <> 1
        THROW 59001, 'Invalid vendor-driven requisition payload.', 1;

    IF @com_sno IS NULL OR @div_sno IS NULL OR @brn_sno IS NULL OR @dept_sno IS NULL
       OR @reg_date IS NULL OR @required_date IS NULL OR @priority_sno IS NULL
       OR @vendor_sno IS NULL OR @created_by IS NULL
        THROW 59002, 'Company, division, branch, department, dates, priority, supplier and creator are required.', 1;

    IF @payment_cycle_days < 1 OR @payment_cycle_days > 365
        THROW 59003, 'payment_cycle_days must be between 1 and 365.', 1;

    IF @items IS NULL OR NOT EXISTS (SELECT 1 FROM OPENJSON(@items))
        THROW 59004, 'At least one vendor-driven item is required.', 1;

    IF @attachment IS NULL
        THROW 59009, 'A verification document (bill/receipt) for the requisition is required.', 1;

    IF EXISTS (
        SELECT 1
        FROM OPENJSON(@items)
        WHERE (TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL AND TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT) IS NULL)
           OR TRY_CAST(JSON_VALUE(value, '$.unit_sno') AS INT) IS NULL
           OR TRY_CAST(JSON_VALUE(value, '$.qty') AS DECIMAL(18,4)) IS NULL
           OR TRY_CAST(JSON_VALUE(value, '$.qty') AS DECIMAL(18,4)) <= 0
           OR TRY_CAST(JSON_VALUE(value, '$.rate') AS DECIMAL(18,4)) IS NULL
           OR TRY_CAST(JSON_VALUE(value, '$.rate') AS DECIMAL(18,4)) < 0
           OR (
                JSON_VALUE(value, '$.discount_pct') IS NOT NULL
                AND (
                    TRY_CAST(JSON_VALUE(value, '$.discount_pct') AS DECIMAL(5,2)) IS NULL
                    OR TRY_CAST(JSON_VALUE(value, '$.discount_pct') AS DECIMAL(5,2)) < 0
                    OR TRY_CAST(JSON_VALUE(value, '$.discount_pct') AS DECIMAL(5,2)) > 100
                )
              )
    )
        THROW 59005, 'Every vendor-driven item requires product, unit, positive quantity, rate, and (if present) a discount_pct between 0 and 100.', 1;

    -- ------------------------------------------------------------------
    -- 3. Resolve approval workflow
    -- ------------------------------------------------------------------
    SELECT
        @workflow_id       = wt.workflow_id,
        @workflow_types_id = wt.workflow_types_id
    FROM dbo.workflow_types wt
    INNER JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
    WHERE wt.com_sno  = @com_sno
      AND wt.div_sno  = @div_sno
      AND wt.brn_sno  = @brn_sno
      AND wt.dept_sno = @dept_sno
      AND awm.entity_type = dbo.fn_resolve_approval_entity('PurchaseRequisition', 'VENDOR_DRIVEN')
      AND wt.is_active = 'Y' AND awm.is_active = 'Y'
          AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y');

    IF @workflow_types_id IS NULL
        THROW 59006, 'No VendorDrivenPurchaseRequisition workflow is configured for this organisation scope.', 1;

    SELECT @first_approver = JSON_VALUE(stage_member.value, '$.approver_ecno')
    FROM dbo.vw_workflow_stages ws
    CROSS APPLY OPENJSON(ws.stages_json) stage_group
    CROSS APPLY OPENJSON(JSON_VALUE(stage_group.value, '$.stage_order_json')) stage_member
    WHERE ws.workflow_types_id = @workflow_types_id
      AND stage_group.[key]  = '0'
      AND stage_member.[key] = '0';

    IF @first_approver IS NULL
        THROW 59007, 'The VendorDrivenPurchaseRequisition workflow has no first approver.', 1;

    -- ------------------------------------------------------------------
    -- 4. Create the requisition
    -- ------------------------------------------------------------------
    BEGIN TRANSACTION;
    BEGIN TRY

        SET @financial_year = dbo.fn_GetFinancialYear(GETDATE());

        SELECT @sequence_number = ISNULL(MAX(TRY_CAST(RIGHT(pr_no, 4) AS INT)), 0) + 1
        FROM dbo.pr_basic_info WITH (UPDLOCK, HOLDLOCK)
        WHERE pr_no LIKE 'VPR' + @financial_year + '-%';

        SET @pr_no = 'VPR' + @financial_year + '-' + RIGHT('0000' + CAST(@sequence_number AS VARCHAR(4)), 4);

        INSERT INTO dbo.pr_basic_info
        (
            pr_no, com_sno, div_sno, brn_sno, dept_sno, reg_date, required_date,
            priority_sno, purpose, request_mode, vendor_sno, payment_cycle_days,
            is_active, created_by, created_date, workflow_types_id, current_approver_id, status
        )
        VALUES
        (
            @pr_no, @com_sno, @div_sno, @brn_sno, @dept_sno, @reg_date, @required_date,
            @priority_sno, @purpose, 'VENDOR_DRIVEN', @vendor_sno, @payment_cycle_days,
            'Y', @created_by, GETDATE(), @workflow_types_id, @first_approver, 'P'
        );

        SET @pr_basic_sno = SCOPE_IDENTITY();

        INSERT INTO dbo.pr_item_details
        (
            pr_no, pr_basic_sno, prod_sno, qty, unit, est_cost, total_cost,
            remarks, specification, item_type, service_sno, is_active,
            created_by, created_date, item_description, item_rate, gst_pct,
            discount_pct, taxable_amount, gst_amount
        )
        OUTPUT
            inserted.pr_item_sno, inserted.item_rate, inserted.gst_pct,
            inserted.discount_pct, inserted.taxable_amount, inserted.gst_amount
        INTO @insertedItems
        SELECT
            @pr_no,
            @pr_basic_sno,
            TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT),
            TRY_CAST(JSON_VALUE(value, '$.qty') AS DECIMAL(18,4)),
            TRY_CAST(JSON_VALUE(value, '$.unit_sno') AS INT),
            TRY_CAST(JSON_VALUE(value, '$.rate') AS DECIMAL(18,4)),
            t.taxable_amount + g2.gst_amount,
            NULLIF(JSON_VALUE(value, '$.remarks'), ''),
            NULLIF(JSON_VALUE(value, '$.specification'), ''),
            'vendor_driven',
            CASE WHEN TRY_CAST(JSON_VALUE(value, '$.prod_sno') AS INT) IS NULL THEN TRY_CAST(NULLIF(JSON_VALUE(value, '$.service_sno'), '') AS INT) END,
            'Y',
            @created_by,
            GETDATE(),
            NULLIF(JSON_VALUE(value, '$.prod_name'), ''),
            TRY_CAST(JSON_VALUE(value, '$.rate') AS DECIMAL(18,4)),
            base.gst_pct_val,
            base.disc_pct,
            t.taxable_amount,
            g2.gst_amount
        FROM OPENJSON(@items)
        CROSS APPLY (
            SELECT
                gross       = TRY_CAST(JSON_VALUE(value, '$.qty') AS DECIMAL(18,4))
                              * TRY_CAST(JSON_VALUE(value, '$.rate') AS DECIMAL(18,4)),
                disc_pct    = COALESCE(TRY_CAST(JSON_VALUE(value, '$.discount_pct') AS DECIMAL(5,2)), 0),
                gst_pct_val = COALESCE(TRY_CAST(JSON_VALUE(value, '$.gst_pct') AS DECIMAL(5,2)), 0)
        ) base
        CROSS APPLY (
            SELECT taxable_amount = ROUND(base.gross * (1 - base.disc_pct / 100), 2)
        ) t
        CROSS APPLY (
            SELECT gst_amount = ROUND(t.taxable_amount * base.gst_pct_val / 100, 2)
        ) g2;

        SET @items_inserted = @@ROWCOUNT;
        IF @items_inserted = 0
            THROW 59008, 'No vendor-driven items were inserted.', 1;

        INSERT INTO dbo.pr_vendor_driven_info (pr_basic_sno, vendor_sno, payment_cycle_days, attachment, lr_no, created_by, created_date)
        VALUES (@pr_basic_sno, @vendor_sno, @payment_cycle_days, @attachment, @lr_no, @created_by, GETDATE());

        INSERT INTO dbo.pr_vendor_driven_item_details (pr_item_sno, item_rate, gst_pct, discount_pct, taxable_amount, gst_amount)
        SELECT pr_item_sno, item_rate, gst_pct, discount_pct, taxable_amount, gst_amount
        FROM @insertedItems;

        COMMIT TRANSACTION;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    -- ------------------------------------------------------------------
    -- 5. Return result
    -- ------------------------------------------------------------------
    SELECT
        @pr_basic_sno   AS pr_basic_sno,
        @pr_no          AS pr_no,
        @items_inserted AS items_inserted,
        'SUCCESS'       AS result;

END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 5. record an online payment ─────────────────────────────────────────────
-- { stat_snos: [..], txn_mode, txn_id, txn_date?, remarks?, recorded_by, hierarchy? } -> recordsets: batch, items
-- The ticked amounts were paid on their payee's portal. One kind, one company/division/branch and ONE online payee per record
-- (one challan / transaction). They become Paid under an SO-yyyy-nnnnnn record; TDS posts Dr TDS Payable / Cr Bank.
CREATE OR ALTER PROCEDURE dbo.sp_nt_RecordStatutoryOnlinePayment
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @list NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.stat_snos'), @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.recorded_by'),
            @mode VARCHAR(20) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.txn_mode'))), ''),
            @tid VARCHAR(100) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.txn_id'))), ''),
            @tdate DATE = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.txn_date') AS DATE), CAST(GETDATE() AS DATE)),
            @rem NVARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.remarks'))), ''),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy');
    IF @by IS NULL THROW 57247, 'recorded_by is required.', 1;
    SET @mode = CASE UPPER(@mode) WHEN 'NET BANKING' THEN 'Net Banking' WHEN 'UPI' THEN 'UPI' WHEN 'DEBIT CARD' THEN 'Debit Card' WHEN 'CREDIT CARD' THEN 'Credit Card'
                                  WHEN 'NEFT/RTGS' THEN 'NEFT/RTGS' WHEN 'OTHER' THEN 'Other' END;
    IF @mode IS NULL THROW 57248, 'Choose how it was paid: Net Banking, UPI, Debit Card, Credit Card, NEFT/RTGS or Other.', 1;
    IF @tid IS NULL THROW 57249, 'Enter the challan / transaction number.', 1;
    IF @tid LIKE '%[^A-Za-z0-9._/-]%' COLLATE Latin1_General_BIN2 THROW 57249, 'The challan / transaction number can only have letters, digits and . _ / -', 1;
    IF @tdate > CAST(GETDATE() AS DATE) THROW 57250, 'The payment date cannot be in the future.', 1;
    DECLARE @sel TABLE (line_no INT, stat_sno INT PRIMARY KEY);
    INSERT INTO @sel SELECT MIN(TRY_CAST(j.[key] AS INT) + 1), TRY_CAST(j.value AS INT) FROM OPENJSON(@list) j GROUP BY TRY_CAST(j.value AS INT);
    IF NOT EXISTS (SELECT 1 FROM @sel) OR EXISTS (SELECT 1 FROM @sel WHERE stat_sno IS NULL) THROW 57251, 'Select at least one amount.', 1;

    DECLARE @h_tds INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'TDS_PAYABLE'),
            @h_bank INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'BANK');
    DECLARE @bsno INT, @bno VARCHAR(30);
    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @lk INT;
        EXEC @lk = sp_getapplock @Resource = N'stat_online_pay', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
        IF @lk < 0 THROW 57252, 'Another statutory payment is being recorded right now - please try again in a moment.', 1;

        DECLARE @bad NVARCHAR(500) = (SELECT STRING_AGG(CAST(x.stat_sno AS VARCHAR(12)), ', ')
            FROM @sel x LEFT JOIN dbo.statutory_payable s WITH (UPDLOCK, HOLDLOCK) ON s.stat_sno = x.stat_sno
            WHERE s.stat_sno IS NULL OR s.status <> 'Open');
        IF @bad IS NOT NULL
        BEGIN
            DECLARE @badMsg NVARCHAR(700) = N'No longer open (already paid or cancelled): ' + @bad + N'. Refresh the list.';
            THROW 57253, @badMsg, 1;
        END
        IF @hier IS NOT NULL AND EXISTS (
            SELECT 1 FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno
            WHERE NOT EXISTS (SELECT 1 FROM OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                              WHERE h.com_sno = s.com_sno AND (h.div_sno IS NULL OR h.div_sno = s.div_sno) AND (h.brn_sno IS NULL OR h.brn_sno = s.brn_sno)))
            THROW 57254, 'You do not have access to one or more of the selected amounts.', 1;
        IF (SELECT COUNT(DISTINCT s.kind) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno) > 1
            THROW 57255, 'One payment covers one kind at a time (TDS, GST or other) - record each from its own tab.', 1;
        IF (SELECT COUNT(*) FROM (SELECT DISTINCT ISNULL(s.com_sno, -1) c, ISNULL(s.div_sno, -1) d, ISNULL(s.brn_sno, -1) b
                                  FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno) q) > 1
            THROW 57256, 'One payment covers one company, division and branch at a time - untick amounts from the other scope.', 1;

        -- the payee of each amount: the one chosen on it, else the kind's default for the company (the same choice as the bank-file run)
        DECLARE @res TABLE (stat_sno INT PRIMARY KEY, payee_sno INT NULL);
        INSERT INTO @res
        SELECT x.stat_sno, COALESCE(
            (SELECT y.payee_sno FROM dbo.statutory_payee y WHERE y.payee_sno = s.payee_sno AND y.is_active = 'Y'),
            (SELECT TOP 1 y.payee_sno FROM dbo.statutory_payee y WHERE y.kind = s.kind AND y.is_active = 'Y' AND (y.com_sno = s.com_sno OR y.com_sno IS NULL)
             ORDER BY CASE WHEN y.com_sno = s.com_sno THEN 0 ELSE 1 END, CASE WHEN y.is_default = 'Y' THEN 0 ELSE 1 END, y.payee_sno))
        FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno;
        IF EXISTS (SELECT 1 FROM @res WHERE payee_sno IS NULL)
            THROW 57257, N'No payee is set up for this kind. Add one under "Payees", then try again.', 1;
        DECLARE @bankPayees NVARCHAR(400) = (SELECT STRING_AGG(q.payee_name, N', ') FROM (
            SELECT DISTINCT y.payee_name FROM @res r JOIN dbo.statutory_payee y ON y.payee_sno = r.payee_sno WHERE y.pay_via_portal <> 'Y') q);
        IF @bankPayees IS NOT NULL
        BEGIN
            DECLARE @bankMsg NVARCHAR(600) = @bankPayees + N' is paid by bank account - pay those amounts with "Pay & generate file".';
            THROW 57258, @bankMsg, 1;
        END
        IF (SELECT COUNT(DISTINCT payee_sno) FROM @res) > 1
            THROW 57259, 'One online payment pays one payee - tick the amounts of one payee at a time.', 1;
        DECLARE @dup VARCHAR(30) = (SELECT TOP 1 batch_no FROM dbo.statutory_batch WHERE txn_id = @tid);
        IF @dup IS NOT NULL
        BEGIN
            DECLARE @dupMsg NVARCHAR(300) = N'This challan / transaction number is already recorded (' + @dup + N').';
            THROW 57260, @dupMsg, 1;
        END

        DECLARE @payee INT = (SELECT TOP 1 payee_sno FROM @res), @pname NVARCHAR(150), @purl NVARCHAR(500);
        SELECT @pname = payment_portal_name, @purl = payment_portal_url FROM dbo.statutory_payee WHERE payee_sno = @payee;
        DECLARE @kind VARCHAR(5) = (SELECT TOP 1 s.kind FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno),
                @com INT = (SELECT MIN(s.com_sno) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno),
                @div INT = (SELECT MIN(s.div_sno) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno),
                @brn INT = (SELECT MIN(s.brn_sno) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno),
                @total DECIMAL(18,2) = (SELECT SUM(s.amount) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno);

        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(batch_no, 6) AS INT)), 0) + 1 FROM dbo.statutory_batch WITH (UPDLOCK, HOLDLOCK) WHERE batch_no LIKE 'SO-' + @year + '-%';
        SET @bno = 'SO-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

        INSERT INTO dbo.statutory_batch (batch_no, batch_date, kind, com_sno, div_sno, brn_sno, total_amount, item_count, status, created_by,
                                         pay_channel, payee_sno, portal_name, portal_url, txn_mode, txn_id, txn_date, remarks)
        VALUES (@bno, @tdate, @kind, @com, @div, @brn, @total, (SELECT COUNT(*) FROM @sel), 'Recorded', @by,
                'ONLINE', @payee, @pname, @purl, @mode, @tid, @tdate, @rem);
        SET @bsno = SCOPE_IDENTITY();

        INSERT INTO dbo.statutory_batch_item (batch_sno, stat_sno, line_no, amount, mode, payee_name, account_no, ifsc, bank_name, branch_name, reference_no, head_name, period_label)
        SELECT @bsno, s.stat_sno, ROW_NUMBER() OVER (ORDER BY x.line_no), s.amount, @mode, y.payee_name, NULL, NULL, NULL, NULL,
               ISNULL(s.ref_no, y.reference_no), s.head_name, s.period_label
        FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno JOIN @res r ON r.stat_sno = s.stat_sno JOIN dbo.statutory_payee y ON y.payee_sno = r.payee_sno;

        UPDATE s SET status = 'Paid', batch_sno = @bsno, paid_at = CAST(@tdate AS DATETIME), payee_sno = r.payee_sno
        FROM dbo.statutory_payable s JOIN @res r ON r.stat_sno = s.stat_sno;

        -- TDS paid out: Dr TDS Payable / Cr Bank (as a bank-file run)
        IF @kind = 'TDS'
        BEGIN
            IF @h_tds IS NULL OR @h_bank IS NULL THROW 57242, 'System account heads are missing.', 1;
            INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, created_by)
            VALUES (@tdate, 'STAT_BATCH', @bsno, LEFT(N'TDS paid online ' + @bno + N' (' + @mode + N' ' + @tid + N')', 200), @com, @div, @brn, @by);
            DECLARE @j INT = SCOPE_IDENTITY();
            UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@j AS VARCHAR(6)), 6) WHERE journal_sno = @j;
            INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit) VALUES (@j, @h_tds, @total, 0), (@j, @h_bank, 0, @total);
            UPDATE dbo.statutory_batch SET journal_sno = @j WHERE batch_sno = @bsno;
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT * FROM dbo.statutory_batch WHERE batch_sno = @bsno;
    SELECT i.*, s.kind, s.com_sno, s.div_sno, s.brn_sno FROM dbo.statutory_batch_item i JOIN dbo.statutory_payable s ON s.stat_sno = i.stat_sno WHERE i.batch_sno = @bsno ORDER BY i.line_no;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── GRN invoice -> payable invoice ──────────────────────────────────────────
-- Posts the invoice captured on an approved GRN to the Payment list (idempotent; the Payment list runs it on every load and GRN
-- approval can run it for one GRN).  A supplier invoice number already on the books (same supplier) is only linked, never doubled.
-- The invoice amount is spread over the GRN's PO lines in proportion to the value received; the release amount per line follows
-- sp_nt_MatchInvoiceBucket's rule (received / ordered).  Taxable value: the one typed on the GRN, else worked back from the PO
-- lines' GST % (only when they carry one) - without it the invoice cannot be split, so nothing of it is payable before 2B.
CREATE OR ALTER PROCEDURE dbo.sp_nt_SyncGrnInvoicesToPayables
    @jsonInput NVARCHAR(MAX) = NULL   -- optional { grn_basic_sno }
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @only INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.grn_basic_sno') AS INT);
    DECLARE @from DATE = TRY_CAST((SELECT setting_value FROM dbo.nt_payment_run_setting WHERE setting_key = 'GRN_AUTO_INVOICE_FROM') AS DATE);
    IF @from IS NULL RETURN;

    DECLARE @cand TABLE (grn_basic_sno INT PRIMARY KEY);
    INSERT @cand
    SELECT g.grn_basic_sno
    FROM dbo.grn_basic_info g
    JOIN dbo.po_request_info po ON po.po_basic_sno = g.po_basic_sno
    WHERE g.is_active = 'Y' AND g.status IN ('Approved', 'Received') AND g.payable_invoice_sno IS NULL
      AND CAST(ISNULL(g.approved_at, g.created_date) AS DATE) >= @from
      AND NULLIF(LTRIM(RTRIM(g.doc_ref_no)), '') IS NOT NULL AND g.invoice_date IS NOT NULL AND ISNULL(g.invoice_amount, 0) > 0
      AND COALESCE(g.vendor_sno, po.vendor_sno) IS NOT NULL
      AND (@only IS NULL OR g.grn_basic_sno = @only);
    IF NOT EXISTS (SELECT 1 FROM @cand) RETURN;

    DECLARE @own BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        IF @own = 1 BEGIN TRANSACTION; ELSE SAVE TRANSACTION sync_grn_inv;
        EXEC sp_getapplock @Resource = 'sync_grn_invoices', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;

        DECLARE @g INT, @po INT, @vendor INT, @vno VARCHAR(100), @idate DATE, @amt DECIMAL(18,2), @url VARCHAR(500), @tx DECIMAL(18,2), @by VARCHAR(20),
                @com INT, @div INT, @brn INT, @dept INT, @inv INT, @invno VARCHAR(30), @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT,
                @grnlabel VARCHAR(40);
        DECLARE @lines TABLE (po_item_sno INT PRIMARY KEY, bucket VARCHAR(20), w DECIMAL(24,6), tax_pct DECIMAL(9,4), share DECIMAL(18,2), ratio DECIMAL(18,6));
        DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT grn_basic_sno FROM @cand ORDER BY grn_basic_sno;
        OPEN cur; FETCH NEXT FROM cur INTO @g;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @po = NULL;
            SELECT @po = g.po_basic_sno, @vendor = COALESCE(g.vendor_sno, po.vendor_sno), @vno = g.doc_ref_no, @idate = g.invoice_date, @amt = g.invoice_amount,
                   @url = g.invoice_doc_url, @tx = g.invoice_taxable_value, @by = LEFT(g.created_by, 20),
                   @com = po.com_sno, @div = po.div_sno, @brn = po.brn_sno, @dept = po.dept_sno,
                   @grnlabel = 'GRN-' + CAST(YEAR(g.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(g.grn_no AS VARCHAR(6)), 6)
            FROM dbo.grn_basic_info g JOIN dbo.po_request_info po ON po.po_basic_sno = g.po_basic_sno
            WHERE g.grn_basic_sno = @g AND g.payable_invoice_sno IS NULL;

            IF @po IS NOT NULL
            BEGIN
                SET @inv = (SELECT TOP 1 i.invoice_sno FROM dbo.invoice_info i
                            WHERE i.is_active = 'Y' AND i.vendor_sno = @vendor AND dbo.fn_nt_NormInvoiceNo(i.vendor_invoice_no) = dbo.fn_nt_NormInvoiceNo(@vno)
                            ORDER BY i.invoice_sno);
                IF @inv IS NOT NULL
                    UPDATE dbo.grn_basic_info SET payable_invoice_sno = @inv WHERE grn_basic_sno = @g;      -- already on the books: link only
                ELSE
                BEGIN
                    DELETE @lines;
                    INSERT @lines (po_item_sno, bucket, w, tax_pct)
                    SELECT pid.po_item_sno, MIN(ISNULL(pid.po_section, 'MATERIAL')),
                           SUM((ISNULL(gi.received_qty, 0) - ISNULL(gi.rejected_qty, 0)) * ISNULL(pid.agreed_unit_price, 0) * (1 - ISNULL(pid.discount_pct, 0) / 100.0)),
                           MAX(ISNULL(pid.tax_pct, 0))
                    FROM dbo.grn_item_details gi JOIN dbo.po_item_details pid ON pid.po_item_sno = gi.po_item_sno
                    WHERE gi.grn_basic_sno = @g AND gi.is_active = 'Y' AND pid.is_active IN ('Y', '1')
                    GROUP BY pid.po_item_sno;

                    IF EXISTS (SELECT 1 FROM @lines)
                    BEGIN
                        DECLARE @wt DECIMAL(24,6) = (SELECT SUM(w) FROM @lines), @n INT = (SELECT COUNT(*) FROM @lines), @pct DECIMAL(9,4);
                        UPDATE @lines SET share = ROUND(CASE WHEN @wt > 0 THEN @amt * w / @wt ELSE @amt / @n END, 2);
                        UPDATE @lines SET share = share + (@amt - (SELECT SUM(share) FROM @lines))
                        WHERE po_item_sno = (SELECT TOP 1 po_item_sno FROM @lines ORDER BY share DESC, po_item_sno);

                        -- taxable value: typed on the GRN, else worked back from the PO lines' GST % (blank when they carry none)
                        IF @tx IS NULL OR @tx <= 0 OR @tx > @amt
                        BEGIN
                            SET @pct = CASE WHEN @wt > 0 THEN (SELECT SUM(w * tax_pct) FROM @lines) / @wt ELSE (SELECT AVG(tax_pct) FROM @lines) END;
                            SET @tx = CASE WHEN @pct > 0 THEN ROUND(@amt / (1 + @pct / 100.0), 2) ELSE NULL END;
                        END

                        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(invoice_no, 6) AS INT)), 0) + 1
                        FROM dbo.invoice_info WITH (UPDLOCK, HOLDLOCK) WHERE invoice_no LIKE 'INV-' + @year + '-%';
                        SET @invno = 'INV-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

                        INSERT dbo.invoice_info (invoice_no, vendor_invoice_no, vendor_sno, po_basic_sno, com_sno, div_sno, brn_sno, dept_sno,
                                                 invoice_date, invoice_amount, taxable_value, invoice_file_url, invoice_type, source_type, match_status,
                                                 remarks, is_active, created_by, created_date)
                        VALUES (@invno, LEFT(@vno, 50), @vendor, @po, @com, @div, @brn, @dept, @idate, @amt, @tx, @url,
                                CASE WHEN (SELECT COUNT(DISTINCT bucket) FROM @lines) > 1 THEN 'COMPOSITE' WHEN EXISTS (SELECT 1 FROM @lines WHERE bucket = 'SERVICE') THEN 'SERVICE' ELSE 'MATERIAL' END,
                                'STANDARD', 'Allocated', LEFT('Created from ' + @grnlabel + ' invoice details', 500), 'Y', ISNULL(@by, 'SYSTEM'), GETDATE());
                        SET @inv = SCOPE_IDENTITY();
                        -- sql/116: the bill of a GRN approved on / after BILL_HO_RECEIPT_FROM is paid only once HO has received it (Send Bills to HO -> Receive Bills)
                        UPDATE dbo.invoice_info SET ho_status = 'To send'
                         WHERE invoice_sno = @inv
                           AND EXISTS (SELECT 1 FROM dbo.nt_payment_run_setting s CROSS JOIN dbo.grn_basic_info gg
                                       WHERE s.setting_key = 'BILL_HO_RECEIPT_FROM' AND TRY_CAST(NULLIF(LTRIM(RTRIM(s.setting_value)), '') AS DATE) IS NOT NULL
                                         AND gg.grn_basic_sno = @g
                                         AND CAST(ISNULL(gg.approved_at, gg.created_date) AS DATE) >= TRY_CAST(s.setting_value AS DATE));

                        -- release = allocated x received / ordered (same rule as sp_nt_MatchInvoiceBucket)
                        UPDATE l SET ratio = CASE WHEN ISNULL(pid.qty, 0) = 0 THEN 0
                                                  ELSE CASE WHEN rc.received_qty / pid.qty > 1 THEN 1.0 ELSE rc.received_qty / pid.qty END END
                        FROM @lines l JOIN dbo.po_item_details pid ON pid.po_item_sno = l.po_item_sno
                        CROSS APPLY (SELECT CAST(ISNULL(SUM(gi.received_qty - ISNULL(gi.rejected_qty, 0)), 0) AS DECIMAL(18,6)) AS received_qty
                                     FROM dbo.grn_item_details gi WHERE gi.po_item_sno = pid.po_item_sno AND gi.is_active = 'Y') rc;

                        INSERT dbo.invoice_allocation_details (invoice_sno, po_item_sno, bucket_type, allocated_amount, matched_qty_ratio, hold_amount, release_amount,
                                                               match_status, created_by, created_date, is_active)
                        SELECT @inv, po_item_sno, bucket, share, ratio, ROUND(share * (1 - ratio), 2), ROUND(share * ratio, 2),
                               CASE WHEN ratio >= 0.999999 THEN 'Matched' ELSE 'Partial' END, ISNULL(@by, 'SYSTEM'), GETDATE(), 'Y'
                        FROM @lines;

                        UPDATE dbo.invoice_info
                           SET net_payable = ISNULL((SELECT SUM(release_amount) FROM dbo.invoice_allocation_details WHERE invoice_sno = @inv AND is_active = 'Y'), 0),
                               match_status = CASE WHEN EXISTS (SELECT 1 FROM dbo.invoice_allocation_details WHERE invoice_sno = @inv AND is_active = 'Y' AND match_status <> 'Matched')
                                                   THEN 'PartialRelease' ELSE 'Matched' END
                         WHERE invoice_sno = @inv;
                        UPDATE dbo.grn_basic_info SET payable_invoice_sno = @inv WHERE grn_basic_sno = @g;
                    END
                END
            END
            FETCH NEXT FROM cur INTO @g;
        END
        CLOSE cur; DEALLOCATE cur;

        IF @own = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @own = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF @own = 0 AND XACT_STATE() = 1 ROLLBACK TRANSACTION sync_grn_inv;
        THROW;
    END CATCH
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── Unpaid GST: only bills whose invoice is still out of 2B are noted ──
-- ── unpaid GST: note it, and move it to Payment Run once 2B has the invoice ──
-- A bill whose taxable value is fully paid but whose GST is still unpaid is "unpaid GST" (it was held because the invoice was not in
-- GSTR-2B).  Nothing is paid for it until a 2B upload has the invoice (or Accounts releases the hold): then the unpaid GST becomes an
-- already approved payment of that supplier (no TDS - it is only GST) and waits in Payment Run next to the other approved payments.
-- Called after a payment's final approval, after every 2B upload / confirm / hold release, and from the Unpaid GST screen.
-- @jsonInput: { vendor_sno?, by?, release? (default 1; 0 = only refresh the register) } -> the payments created
CREATE OR ALTER PROCEDURE dbo.sp_nt_ReleaseGstAfter2b
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @v INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @by VARCHAR(20) = ISNULL(LEFT(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.by'))), ''), 20), 'SYSTEM'),
            @release BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.release') IN ('0', 'false') THEN 0 ELSE 1 END,
            @own BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
    DECLARE @res TABLE (payment_sno INT, payment_no VARCHAR(30), vendor_sno INT, net_paid DECIMAL(18,2), com_sno INT, div_sno INT, brn_sno INT, dept_sno INT, invoice_nos NVARCHAR(400));

    -- 1. note every bill whose taxable part is paid (payment approved) and whose GST is still unpaid
    INSERT INTO dbo.payment_gst_pending (invoice_alloc_sno, invoice_sno, vendor_sno, gst_amount)
    SELECT iad.invoice_alloc_sno, iad.invoice_sno, i.vendor_sno, bp.outstanding
    FROM dbo.invoice_allocation_details iad
    JOIN dbo.invoice_info i ON i.invoice_sno = iad.invoice_sno AND i.is_active = 'Y'
    CROSS APPLY dbo.fn_nt_BillPayable(iad.invoice_alloc_sno) bp
    CROSS APPLY (SELECT ISNULL(SUM(pad.amount), 0) AS paid_final
                 FROM dbo.payment_allocation_details pad JOIN dbo.payment_info py ON py.payment_sno = pad.payment_sno
                 WHERE pad.invoice_alloc_sno = iad.invoice_alloc_sno AND py.status NOT IN ('Pending Approval', 'Rejected', 'Cancelled')) fin
    WHERE iad.is_active = 'Y' AND i.vendor_sno IS NOT NULL AND bp.taxable_known = 1 AND bp.on_hold_2b = 1 AND bp.gst_part > 0.01
      AND fin.paid_final > 0 AND fin.paid_final >= bp.taxable_part - 0.01 AND bp.outstanding > 0.01
      AND (@v IS NULL OR i.vendor_sno = @v)
      AND NOT EXISTS (SELECT 1 FROM dbo.payment_gst_pending x WHERE x.invoice_alloc_sno = iad.invoice_alloc_sno);

    -- 2. a release that was rejected / cancelled before it was paid is handed back: the GST is an ordinary open balance on the Payment screen again
    UPDATE g SET status = 'Closed', closed_at = GETDATE()
    FROM dbo.payment_gst_pending g JOIN dbo.payment_info p ON p.payment_sno = g.released_payment_sno
    WHERE g.status = 'Released' AND p.status IN ('Rejected', 'Cancelled') AND (@v IS NULL OR g.vendor_sno = @v);

    -- 3. the GST was paid some other way (through the Payment screen once 2B had it)
    UPDATE g SET status = 'Closed', closed_at = GETDATE()
    FROM dbo.payment_gst_pending g CROSS APPLY dbo.fn_nt_BillPayable(g.invoice_alloc_sno) bp
    WHERE g.status = 'Awaiting 2B' AND bp.outstanding <= 0.01 AND (@v IS NULL OR g.vendor_sno = @v);

    IF @release = 1
    BEGIN
        DECLARE @vs TABLE (vendor_sno INT PRIMARY KEY);
        INSERT @vs
        SELECT DISTINCT g.vendor_sno
        FROM dbo.payment_gst_pending g
        JOIN dbo.invoice_info i ON i.invoice_sno = g.invoice_sno AND i.is_active = 'Y'
        CROSS APPLY dbo.fn_nt_BillPayable(g.invoice_alloc_sno) bp
        WHERE g.status = 'Awaiting 2B' AND bp.on_hold_2b = 0 AND bp.outstanding > 0.01 AND (@v IS NULL OR g.vendor_sno = @v);

        DECLARE @cv INT, @mode VARCHAR(10), @bank VARCHAR(100), @com INT, @div INT, @brn INT, @dept INT, @gross DECIMAL(18,2), @psno INT, @pno VARCHAR(30),
                @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT, @lockName NVARCHAR(100), @lk INT, @invnos NVARCHAR(400);
        DECLARE @lines TABLE (pending_sno INT, invoice_alloc_sno INT, amount DECIMAL(18,2));
        DECLARE vc CURSOR LOCAL FAST_FORWARD FOR SELECT vendor_sno FROM @vs ORDER BY vendor_sno;
        OPEN vc; FETCH NEXT FROM vc INTO @cv;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            BEGIN TRY
                IF @own = 1 BEGIN TRANSACTION; ELSE SAVE TRANSACTION rel_gst;
                SET @lockName = N'pay_release_vendor_' + CAST(@cv AS NVARCHAR(12));
                EXEC @lk = sp_getapplock @Resource = @lockName, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;
                IF @lk < 0 THROW 55023, 'Another payment for this supplier is being saved right now.', 1;

                DELETE @lines;
                INSERT @lines
                SELECT g.pending_sno, g.invoice_alloc_sno, bp.outstanding
                FROM dbo.payment_gst_pending g
                JOIN dbo.invoice_info i ON i.invoice_sno = g.invoice_sno AND i.is_active = 'Y'
                CROSS APPLY dbo.fn_nt_BillPayable(g.invoice_alloc_sno) bp
                WHERE g.status = 'Awaiting 2B' AND g.vendor_sno = @cv AND bp.on_hold_2b = 0 AND bp.outstanding > 0.01;

                IF EXISTS (SELECT 1 FROM @lines)
                BEGIN
                    SET @mode = NULL; SET @bank = NULL; SET @com = NULL; SET @div = NULL; SET @brn = NULL; SET @dept = NULL;
                    -- how the supplier was paid before, and the organisation of that payment
                    SELECT TOP 1 @mode = p.mode, @bank = p.bank_account, @com = p.com_sno, @div = p.div_sno, @brn = p.brn_sno, @dept = p.dept_sno
                    FROM dbo.payment_allocation_details pad
                    JOIN dbo.payment_info p ON p.payment_sno = pad.payment_sno
                    WHERE pad.invoice_alloc_sno IN (SELECT invoice_alloc_sno FROM @lines) AND p.status NOT IN ('Pending Approval', 'Rejected', 'Cancelled')
                    ORDER BY p.payment_sno DESC;
                    IF @com IS NULL
                        SELECT TOP 1 @com = IIF(i.com_sno IS NULL, po.com_sno, i.com_sno), @div = IIF(i.com_sno IS NULL, po.div_sno, i.div_sno),
                                     @brn = IIF(i.com_sno IS NULL, po.brn_sno, i.brn_sno), @dept = IIF(i.com_sno IS NULL, po.dept_sno, i.dept_sno)
                        FROM @lines l JOIN dbo.invoice_allocation_details iad ON iad.invoice_alloc_sno = l.invoice_alloc_sno
                        JOIN dbo.invoice_info i ON i.invoice_sno = iad.invoice_sno LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = i.po_basic_sno
                        ORDER BY l.invoice_alloc_sno;
                    SET @mode = ISNULL(@mode, 'NEFT');
                    SELECT @gross = SUM(amount) FROM @lines;
                    SET @invnos = (SELECT STRING_AGG(x.invoice_no, ', ') FROM (SELECT DISTINCT i.invoice_no FROM @lines l
                                   JOIN dbo.invoice_allocation_details iad ON iad.invoice_alloc_sno = l.invoice_alloc_sno JOIN dbo.invoice_info i ON i.invoice_sno = iad.invoice_sno) x);

                    SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(payment_no, 6) AS INT)), 0) + 1 FROM dbo.payment_info WITH (UPDLOCK, HOLDLOCK) WHERE payment_no LIKE 'PAY-' + @year + '-%';
                    SET @pno = 'PAY-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
                    INSERT INTO dbo.payment_info (payment_no, vendor_sno, payment_date, amount, mode, bank_account, status, remarks, is_active, created_by, created_date,
                                                  gross_amount, tds_amount, advance_adjusted, note_adjusted, net_paid, com_sno, div_sno, brn_sno, dept_sno, approved_at, payment_type)
                    VALUES (@pno, @cv, CAST(GETDATE() AS DATE), @gross, @mode, @bank, 'Approved', LEFT(N'GST released - invoice now in GSTR-2B: ' + ISNULL(@invnos, N''), 500), 'Y', @by, GETDATE(),
                            @gross, 0, 0, 0, @gross, @com, @div, @brn, @dept, GETDATE(), 'BILL');
                    SET @psno = SCOPE_IDENTITY();
                    INSERT INTO dbo.payment_allocation_details (payment_sno, invoice_alloc_sno, amount, created_date) SELECT @psno, invoice_alloc_sno, amount, GETDATE() FROM @lines;
                    INSERT INTO dbo.payment_approval_history (payment_sno, action_type, status_by, comment)
                    VALUES (@psno, 'AUTO_APPROVED', @by, N'The unpaid GST of ' + ISNULL(@invnos, N'') + N' was approved with the payment of its invoice; GSTR-2B now has the invoice');
                    UPDATE g SET status = 'Released', released_payment_sno = @psno, released_at = GETDATE()
                    FROM dbo.payment_gst_pending g JOIN @lines l ON l.pending_sno = g.pending_sno;
                    INSERT @res VALUES (@psno, @pno, @cv, @gross, @com, @div, @brn, @dept, @invnos);
                END
                IF @own = 1 COMMIT TRANSACTION;
            END TRY
            BEGIN CATCH
                IF @own = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
                ELSE IF @own = 0 AND XACT_STATE() = 1 ROLLBACK TRANSACTION rel_gst;
                IF @own = 0 THROW;
            END CATCH
            FETCH NEXT FROM vc INTO @cv;
        END
        CLOSE vc; DEALLOCATE vc;
        SELECT payment_sno, payment_no, vendor_sno, net_paid, com_sno, div_sno, brn_sno, dept_sno, invoice_nos FROM @res ORDER BY payment_sno;
    END
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateVendorDrivenPOFromPR
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE
        @pr_basic_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.pr_basic_sno') AS INT),
        @created_by VARCHAR(20) = NULLIF(JSON_VALUE(@jsonInput, '$.created_by'), ''),
        @vendor_sno INT,
        @com_sno INT,
        @div_sno INT,
        @brn_sno INT,
        @dept_sno INT,
        @required_date DATE,
        @purpose NVARCHAR(500),
        @workflow_types_id INT,
        @po_basic_sno INT,
        @po_no VARCHAR(50),
        @sequence_number INT;

    IF @pr_basic_sno IS NULL OR @created_by IS NULL
        THROW 59020, 'pr_basic_sno and created_by are required.', 1;

    SELECT
        @vendor_sno = pvd.vendor_sno,
        @com_sno = p.com_sno,
        @div_sno = p.div_sno,
        @brn_sno = p.brn_sno,
        @dept_sno = p.dept_sno,
        @required_date = p.required_date,
        @purpose = p.purpose,
        @workflow_types_id = p.workflow_types_id
    FROM dbo.pr_basic_info p WITH (UPDLOCK, HOLDLOCK)
    INNER JOIN dbo.pr_vendor_driven_info pvd ON pvd.pr_basic_sno = p.pr_basic_sno
    WHERE p.pr_basic_sno = @pr_basic_sno
      AND p.request_mode = 'VENDOR_DRIVEN'
      AND p.status = 'A'
      AND p.is_active = 'Y';

    IF @vendor_sno IS NULL
        THROW 59021, 'Vendor-driven PR not found or not finally approved.', 1;

    BEGIN TRANSACTION;
    BEGIN TRY
        SELECT @po_basic_sno = po_basic_sno, @po_no = po_df_no
        FROM dbo.po_request_info WITH (UPDLOCK, HOLDLOCK)
        WHERE pr_basic_sno = @pr_basic_sno
          AND vendor_sno = @vendor_sno
          AND is_active = 'Y';

        IF @po_basic_sno IS NULL
        BEGIN
            SELECT @sequence_number = ISNULL(MAX(TRY_CAST(RIGHT(po_df_no, 4) AS INT)), 0) + 1
            FROM dbo.po_request_info WITH (UPDLOCK, HOLDLOCK)
            WHERE po_df_no LIKE 'VPO-' + CAST(YEAR(GETDATE()) AS VARCHAR(4)) + '-%';

            SET @po_no = 'VPO-' + CAST(YEAR(GETDATE()) AS VARCHAR(4)) + '-'
                + RIGHT('0000' + CAST(@sequence_number AS VARCHAR(4)), 4);

            INSERT INTO dbo.po_request_info (
                vendor_sno, brn_sno, dept_sno, com_sno, div_sno, pr_basic_sno,
                po_date, required_date, purpose, terms_conditions, is_active, workflow_types_id,
                current_approver_id, status, po_df_no
            )
            VALUES (
                @vendor_sno, @brn_sno, @dept_sno, @com_sno, @div_sno, @pr_basic_sno,
                CAST(GETDATE() AS DATE), @required_date, @purpose, dbo.fn_nt_DefaultTermsText(@com_sno, @div_sno, @brn_sno, @dept_sno), 'Y', @workflow_types_id,
                NULL, 'A', @po_no
            );

            SET @po_basic_sno = SCOPE_IDENTITY();

            INSERT INTO dbo.po_item_details (
                po_basic_sno, pr_item_sno, prod_sno, prod_name, specification,
                qty, unit, unit_name, agreed_unit_price, total_cost, discount_pct,
                tax_pct, net_cost, remarks, po_section, service_sno, created_by, created_date, is_active
            )
            SELECT
                @po_basic_sno,
                pid.pr_item_sno,
                pid.prod_sno,
                COALESCE(pid.item_description, product.prod_name, vdsvc.service_name),
                pid.specification,
                pid.qty,
                pid.unit,
                uom.uom_name,
                pvid.item_rate,
                pvid.taxable_amount,
                pvid.discount_pct,
                pvid.gst_pct,
                pid.total_cost,
                pid.remarks,
                CASE WHEN pid.prod_sno IS NULL AND pid.service_sno IS NOT NULL THEN 'SERVICE' ELSE 'MATERIAL' END,
                CASE WHEN pid.prod_sno IS NULL THEN pid.service_sno END,
                @created_by,
                GETDATE(),
                '1'
            FROM dbo.pr_item_details pid
            INNER JOIN dbo.pr_vendor_driven_item_details pvid ON pvid.pr_item_sno = pid.pr_item_sno
            LEFT JOIN dbo.product_master product ON product.prod_sno = pid.prod_sno
            LEFT JOIN dbo.service_master vdsvc ON vdsvc.service_sno = pid.service_sno
            LEFT JOIN dbo.uom_master uom ON uom.uom_sno = pid.unit
            WHERE pid.pr_basic_sno = @pr_basic_sno
              AND pid.is_active = 'Y';

            IF @@ROWCOUNT = 0
                THROW 59022, 'Vendor-driven PR has no active item lines.', 1;
        END

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT
        @po_basic_sno AS po_basic_sno,
        @po_no AS po_no,
        'SUCCESS' AS result,
        CONVERT(VARCHAR(10), po.po_date, 120) AS po_date,
        CONVERT(VARCHAR(10), po.required_date, 120) AS required_date,
        po.purpose,
        po.vendor_sno,
        k.company_name,
        k.email,
        (
            SELECT
                poi.prod_name,
                poi.qty,
                poi.unit_name,
                poi.agreed_unit_price AS rate,
                poi.discount_pct,
                poi.tax_pct AS gst_pct,
                poi.net_cost AS total_amount
            FROM dbo.po_item_details poi
            WHERE poi.po_basic_sno = @po_basic_sno
              AND poi.is_active = '1'
            FOR JSON PATH
        ) AS items
    FROM dbo.po_request_info po
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = po.vendor_sno
    WHERE po.po_basic_sno = @po_basic_sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- { vendor_sno, po_basic_sno?, amount, paid_date, mode?, reference_no?, remarks?, created_by }
CREATE OR ALTER PROCEDURE dbo.sp_nt_RecordSupplierAdvance
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @v INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @po INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.po_basic_sno') AS INT),
            @amt DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.amount') AS DECIMAL(18,2)),
            @dt DATE = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.paid_date') AS DATE), CAST(GETDATE() AS DATE)),
            @mode VARCHAR(10) = JSON_VALUE(@jsonInput, '$.mode'), @ref VARCHAR(100) = JSON_VALUE(@jsonInput, '$.reference_no'),
            @rem VARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks'), @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.created_by');
    IF @v IS NULL OR @amt IS NULL OR @amt <= 0 OR @by IS NULL THROW 53520, 'vendor_sno, a positive amount and created_by are required.', 1;
    IF @po IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.po_request_info WHERE po_basic_sno = @po AND vendor_sno = @v)
        THROW 53521, 'That PO does not belong to this supplier.', 1;

    DECLARE @h_adv INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'ADVANCE_SUPPLIER'),
            @h_bank INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'BANK'), @adv INT, @j INT;
    IF @h_adv IS NULL OR @h_bank IS NULL THROW 53522, 'System account heads are missing.', 1;
    DECLARE @com INT, @div INT, @brn INT, @dept INT;
    SELECT @com = com_sno, @div = div_sno, @brn = brn_sno, @dept = dept_sno FROM dbo.po_request_info WHERE po_basic_sno = @po;

    BEGIN TRANSACTION;
    BEGIN TRY
        INSERT INTO dbo.nt_supplier_advance_payment (vendor_sno, po_basic_sno, paid_date, amount, mode, reference_no, remarks, created_by)
        VALUES (@v, @po, @dt, @amt, @mode, @ref, @rem, @by);
        SET @adv = SCOPE_IDENTITY();
        UPDATE dbo.nt_supplier_advance_payment SET advance_no = 'ADV-' + RIGHT('000000' + CAST(@adv AS VARCHAR(6)), 6) WHERE advance_sno = @adv;

        INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, dept_sno, created_by)
        VALUES (@dt, 'ADVANCE', @adv, N'Advance paid to supplier', @com, @div, @brn, @dept, @by);
        SET @j = SCOPE_IDENTITY();
        UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@j AS VARCHAR(6)), 6) WHERE journal_sno = @j;
        INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno) VALUES (@j, @h_adv, @amt, 0, @v), (@j, @h_bank, 0, @amt, @v);
        UPDATE dbo.nt_supplier_advance_payment SET journal_sno = @j WHERE advance_sno = @adv;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
    SELECT advance_sno, advance_no, amount, amount - adjusted_amount AS balance FROM dbo.nt_supplier_advance_payment WHERE advance_sno = @adv;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── changed procedures (the live text of 2026-12-02 plus the lines marked (104)) ──────────────────────────────────────────────────────

-- ============================================================
-- 85_tds_typed_rate_no_thresholds.sql   (Non_trade_Dev, re-runnable)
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
-- (104) payment lines: @jsonInput.lines = [{ kind: 'ADD'|'LESS'|'DEBIT'|'CREDIT', description, amount }] - free lines on the payment. net = gross - TDS - advance
--   - debit notes + credit notes + ADD/CREDIT lines - LESS/DEBIT lines; payment_info.note_adjusted carries notes AND lines. Summary / saved row return line_add, line_less.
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
            @gstDefer BIT = CASE WHEN JSON_VALUE(@jsonInput, '$.defer_gst') IN ('1', 'true') THEN 1 ELSE 0 END,
            @lineJson NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.lines');
    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END, @in_tran BIT = 0;

    IF @rev IS NULL AND (@v IS NULL OR @mode IS NULL OR @by IS NULL OR @allocJson IS NULL) THROW 55011, 'vendor_sno, mode, created_by and allocations are required.', 1;
    IF @rev IS NOT NULL AND (@revBy IS NULL OR @allocJson IS NULL) THROW 55011, 'revised_by and allocations are required to change a payment.', 1;
    IF @rev IS NOT NULL SET @preview = 0;

    DECLARE @alloc TABLE (invoice_alloc_sno INT, amount DECIMAL(18,2));
    DECLARE @adv TABLE (advance_sno INT, amount DECIMAL(18,2));
    DECLARE @notes TABLE (note_type VARCHAR(6), note_sno INT, amount DECIMAL(18,2), note_no VARCHAR(60));
    DECLARE @lines TABLE (line_no INT, line_kind VARCHAR(10), description NVARCHAR(200), amount DECIMAL(18,2));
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
            INSERT INTO @lines (line_no, line_kind, description, amount) SELECT line_no, line_kind, description, amount FROM dbo.payment_extra_line WHERE payment_sno = @rev;   -- (104) the lines stay as saved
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
            IF @lineJson IS NOT NULL   -- (104)
                INSERT INTO @lines (line_no, line_kind, description, amount)
                SELECT TRY_CAST(j.[key] AS INT) + 1, UPPER(LTRIM(RTRIM(JSON_VALUE(j.value, '$.kind')))), LEFT(LTRIM(RTRIM(JSON_VALUE(j.value, '$.description'))), 200),
                       TRY_CAST(JSON_VALUE(j.value, '$.amount') AS DECIMAL(18,2))
                FROM OPENJSON(@lineJson) j;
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

        -- sql/116: a bill whose paper invoice has not reached HO yet cannot be paid (Send Bills to HO -> Receive Bills)
        IF EXISTS (SELECT 1 FROM @alloc a CROSS APPLY dbo.fn_nt_BillPayable(a.invoice_alloc_sno) bp WHERE bp.ho_blocked = 1)
        BEGIN
            DECLARE @hoMsg NVARCHAR(900) = (
                SELECT N'Not payable yet - HO has not received the bill: ' + STRING_AGG(inv.invoice_no + N' (' + ISNULL(bp.ho_status, N'') + N')', N'; ')
                FROM @alloc a CROSS APPLY dbo.fn_nt_BillPayable(a.invoice_alloc_sno) bp
                JOIN dbo.invoice_info inv ON inv.invoice_sno = bp.invoice_sno
                WHERE bp.ho_blocked = 1);
            THROW 56446, @hoMsg, 1;
        END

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

        -- (104) payment lines
        IF EXISTS (SELECT 1 FROM @lines WHERE line_kind IS NULL OR line_kind NOT IN ('ADD', 'LESS', 'DEBIT', 'CREDIT') OR amount IS NULL OR amount <= 0 OR NULLIF(description, N'') IS NULL)
            THROW 55019, 'Each extra line needs a type (add, less, debit note or credit note), a description and an amount above zero.', 1;
        DECLARE @lineAdd DECIMAL(18,2) = ISNULL((SELECT SUM(amount) FROM @lines WHERE line_kind IN ('ADD', 'CREDIT')), 0),
                @lineLess DECIMAL(18,2) = ISNULL((SELECT SUM(amount) FROM @lines WHERE line_kind IN ('LESS', 'DEBIT')), 0);

        DECLARE @net DECIMAL(18,2) = @gross - @tds - @advTotal - @dn + @cn + @lineAdd - @lineLess;
        IF @net < 0 THROW 55018, 'Debit notes, deductions and advances exceed what is payable - nothing to pay.', 1;

        IF @preview = 1
        BEGIN
            SELECT @gross AS gross_amount, @tds AS tds_amount, @advTotal AS advance_adjusted, @dn AS debit_notes, @cn AS credit_notes, @net AS net_paid, @lineAdd AS line_add, @lineLess AS line_less;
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
                    @gross, @tds, @advTotal, (@dn + @lineLess) - (@cn + @lineAdd), @net, @com, @div, @brn, @dept);
            SET @psno = SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            UPDATE dbo.payment_info SET amount = @gross, gross_amount = @gross, tds_amount = @tds, advance_adjusted = @advTotal, note_adjusted = (@dn + @lineLess) - (@cn + @lineAdd),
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
        IF @rev IS NULL   -- (104) the lines of a new payment
            INSERT INTO dbo.payment_extra_line (payment_sno, line_no, line_kind, description, amount, created_by) SELECT @psno, line_no, line_kind, description, amount, @by FROM @lines;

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
               p.status, p.current_approver_id, p.created_by, CAST(CASE WHEN p.status = 'Approved' THEN 1 ELSE 0 END AS BIT) AS is_final,
               @lineAdd AS line_add, @lineLess AS line_less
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
-- ============================================================
-- Bill Status Report: PR / PO / GRN / Payment / Recurring (Fixed, Unfixed) / Statutory, each as its own list, with the current status, why it is
-- pending, which login it is waiting on, and who rejected it and why.
--
-- sp_nt_GetBillStatusReport @Ecno, @Stage ('PR' | 'PO' | 'GRN' | 'PAY' | 'REC' | 'STAT'), @HierarchyJson
--   Result 1: { allowed }  - the screen's View permission (staff by ecno, non-staff by login id).
--   Result 2: rows (only when allowed). Every stage returns the same columns.
--
-- Access: a row is returned only when a @HierarchyJson grant covers its company / division / branch /
-- department (NULL on the grant = the whole parent). NULL or '[]' returns nothing (fail closed).
--
-- Read only. Also registers screen BillStatusReportPage and grants View to KTM1148; everyone else is
-- granted on the Role Approval screen.
-- Re-runnable. Rollback: backups/bill_status_report_ROLLBACK.sql
-- ============================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBillStatusReport
    @Ecno          VARCHAR(50),
    @Stage         VARCHAR(10),
    @HierarchyJson NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @screens NVARCHAR(MAX), @allowed BIT = 0;
    SELECT TOP 1 @screens = screens_json
    FROM dbo.nt_user_permissions_json
    WHERE is_active = 'Y' AND (ecno = @Ecno OR (ecno IS NULL AND login_id = @Ecno))
    ORDER BY CASE WHEN ecno = @Ecno THEN 0 ELSE 1 END, user_perm_json_sno DESC;

    IF EXISTS (SELECT 1
               FROM OPENJSON(@screens) WITH (screen_id INT '$.screen_id', permissions NVARCHAR(MAX) '$.permissions' AS JSON) s
               JOIN dbo.screens sc ON sc.screen_id = s.screen_id AND sc.comp = 'BillStatusReportPage'
               CROSS APPLY OPENJSON(s.permissions) p
               WHERE TRY_CAST(p.value AS INT) = 2)
        SET @allowed = 1;

    SELECT @allowed AS allowed;
    IF @allowed = 0 RETURN;

    CREATE TABLE #h (com_sno INT, div_sno INT, brn_sno INT, dept_sno INT);
    INSERT INTO #h
    SELECT com_sno, div_sno, brn_sno, dept_sno
    FROM OPENJSON(ISNULL(@HierarchyJson, N'[]'))
         WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno');

    CREATE TABLE #r (
        row_key          VARCHAR(60),
        doc_type         VARCHAR(30),
        doc_no           NVARCHAR(100),
        ref_no           NVARCHAR(200),
        doc_date         DATETIME,
        com_sno          INT, div_sno INT, brn_sno INT, dept_sno INT,
        party_name       NVARCHAR(250),
        amount           DECIMAL(18,2),
        status_group     VARCHAR(12),      -- Pending | Completed | Rejected | Cancelled
        current_status   NVARCHAR(150),
        pending_login    VARCHAR(50),      -- NULL when it waits on a team / outside party rather than one login
        pending_name     NVARCHAR(200),
        pending_reason   NVARCHAR(1000),
        pending_since    DATETIME,
        rejected_by      VARCHAR(50),
        rejected_on      DATETIME,
        reject_reason    NVARCHAR(1000),
        created_by       VARCHAR(50)
    );

    -- ── PR ──────────────────────────────────────────────────────────────────────
    IF @Stage = 'PR'
    INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                    status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                    rejected_by, rejected_on, reject_reason, created_by)
    SELECT CONCAT('PR-', p.pr_basic_sno), 'Purchase Requisition', p.pr_no, p.purpose, p.created_date,
           p.com_sno, p.div_sno, p.brn_sno, p.dept_sno, k.company_name,
           (SELECT SUM(i.total_cost) FROM dbo.pr_item_details i WHERE i.pr_basic_sno = p.pr_basic_sno AND i.is_active = 'Y'),
           CASE p.status WHEN 'A' THEN 'Completed' WHEN 'R' THEN 'Rejected' ELSE 'Pending' END,
           CASE WHEN p.status = 'A' THEN N'PR approved' WHEN p.status = 'R' THEN N'PR rejected'
                WHEN ai.awaiting_requester = 1 THEN N'Sent back to requester' ELSE N'PR approval pending' END,
           CASE WHEN p.status = 'P' THEN CASE WHEN ai.awaiting_requester = 1 THEN p.created_by ELSE p.current_approver_id END END,
           NULL,
           CASE WHEN p.status <> 'P' THEN NULL
                WHEN ai.awaiting_requester = 1 THEN CONCAT(N'Sent back for correction', N': ' + NULLIF(sb.comments, N''))
                WHEN p.current_approver_id IS NULL THEN N'No approver is assigned - check the approval workflow for this department'
                ELSE CONCAT(N'Waiting for approval', N' (stage ' + CAST(ai.current_seq + 1 AS NVARCHAR(10)) + N')') END,
           CASE WHEN p.status = 'P' THEN COALESCE(ai.current_since, p.modified_date, p.created_date) END,
           rj.status_by, rj.status_date, rj.commends, p.created_by
    FROM dbo.pr_basic_info p
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = p.vendor_sno
    OUTER APPLY (SELECT TOP 1 a.instance_id, a.current_seq, a.current_since, a.awaiting_requester FROM dbo.approval_instance a
                 WHERE a.entity_type = 'PurchaseRequisition' AND a.entity_ref_id = p.pr_basic_sno ORDER BY a.instance_id DESC) ai
    OUTER APPLY (SELECT TOP 1 l.comments FROM dbo.approval_action_log l
                 WHERE l.instance_id = ai.instance_id AND l.action = 'SEND_BACK' ORDER BY l.log_id DESC) sb
    OUTER APPLY (SELECT TOP 1 h.status_by, h.status_date, h.commends FROM dbo.pr_history_data h
                 WHERE h.pr_basic_sno = p.pr_basic_sno AND h.status = 'R' AND p.status = 'R' ORDER BY h.pr_history_sno DESC) rj
    WHERE p.is_active = 'Y';

    -- ── PO: requisitions waiting for a quotation, quotation approvals, then the orders themselves ─────────
    IF @Stage = 'PO'
    BEGIN
        -- one row per requisition bucket (a PR split into groups is quoted bucket by bucket)
        SELECT x.pr_basic_sno,
               CASE WHEN x.grp IS NOT NULL AND COUNT(*) OVER (PARTITION BY x.pr_basic_sno) > 1
                    THEN CONCAT(x.pr_no, '/', x.grp) ELSE x.pr_no END AS split_pr_no
        INTO #split
        FROM (SELECT DISTINCT p.pr_basic_sno, p.pr_no, i.[group] AS grp
              FROM dbo.pr_basic_info p
              JOIN dbo.pr_item_details i ON i.pr_basic_sno = p.pr_basic_sno AND i.is_active = 'Y'
              WHERE p.is_active = 'Y' AND p.status = 'A') x;

        -- approved requisition, nothing quoted or ordered yet
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno,
                        status_group, current_status, pending_name, pending_reason, pending_since, created_by)
        SELECT CONCAT('PRQ-', s.split_pr_no), 'Awaiting Quotation', s.split_pr_no, p.purpose, p.created_date,
               p.com_sno, p.div_sno, p.brn_sno, p.dept_sno,
               'Pending', N'PR approved, no quotation yet', N'Purchase Team',
               N'PR is approved; supplier quotation has not been entered', COALESCE(p.modified_date, p.created_date), p.created_by
        FROM #split s
        JOIN dbo.pr_basic_info p ON p.pr_basic_sno = s.pr_basic_sno
        WHERE NOT EXISTS (SELECT 1 FROM dbo.supplier_quotation_info q WHERE q.pr_basic_sno = s.pr_basic_sno AND q.is_active = '1'
                            AND (q.pr_no = s.split_pr_no OR q.pr_no IS NULL))
          AND NOT EXISTS (SELECT 1 FROM dbo.po_request_info o WHERE o.pr_basic_sno = s.pr_basic_sno AND o.is_active = 'Y'
                            AND (o.split_pr_no = s.split_pr_no OR o.split_pr_no IS NULL));

        -- quoted but no PO yet: the one quotation that says where the requisition stands
        ;WITH q AS (
            SELECT q.*,
                   ROW_NUMBER() OVER (PARTITION BY q.pr_basic_sno, q.pr_no
                                      ORDER BY CASE WHEN q.status = 'P' AND q.approver_ecno IS NOT NULL THEN 1
                                                    WHEN q.status = 'P' THEN 2 ELSE 3 END, q.sq_basic_sno DESC) AS rn,
                   MAX(CASE WHEN q.status = 'A' THEN 1 ELSE 0 END) OVER (PARTITION BY q.pr_basic_sno, q.pr_no) AS has_approved
            FROM dbo.supplier_quotation_info q
            WHERE q.is_active = '1'
        )
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                        rejected_by, reject_reason, created_by)
        SELECT CONCAT('SQ-', q.sq_basic_sno), 'Quotation / PO Approval', COALESCE(q.pr_no, p.pr_no), q.quotation_ref_no, q.created_date,
               p.com_sno, p.div_sno, p.brn_sno, p.dept_sno, k.company_name,
               (SELECT SUM(i.total_amount) FROM dbo.supplier_quotation_items i WHERE i.sq_basic_sno = q.sq_basic_sno AND i.is_active = '1'),
               CASE q.status WHEN 'R' THEN 'Rejected' ELSE 'Pending' END,
               CASE WHEN q.status = 'R' THEN N'Quotation rejected'
                    WHEN q.approver_ecno IS NOT NULL THEN N'PO approval pending'
                    ELSE N'Quotation entered, not sent for approval' END,
               CASE WHEN q.status = 'P' THEN q.approver_ecno END,
               CASE WHEN q.status = 'P' AND q.approver_ecno IS NULL THEN N'Purchase Team' END,
               CASE WHEN q.status <> 'P' THEN NULL
                    WHEN q.approver_ecno IS NOT NULL THEN N'Selected quotation is waiting for approval'
                    ELSE N'No quotation has been selected yet' END,
               CASE WHEN q.status = 'P' THEN COALESCE(q.modifed_date, q.created_date) END,
               rj.status_by, rj.comment, q.created_by
        FROM q
        JOIN dbo.pr_basic_info p ON p.pr_basic_sno = q.pr_basic_sno AND p.is_active = 'Y'
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = q.vendor_sno
        OUTER APPLY (SELECT TOP 1 h.status_by, h.comment FROM dbo.supplier_quotation_history h
                     WHERE h.sq_basic_sno = q.sq_basic_sno AND h.action_type = 'REJECTED' AND q.status = 'R'
                     ORDER BY h.sq_history_sno DESC) rj
        WHERE q.rn = 1 AND q.has_approved = 0 AND q.status IN ('P', 'R');

        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                        rejected_by, reject_reason, created_by)
        SELECT CONCAT('PO-', o.po_basic_sno), 'Purchase Order', o.po_df_no, COALESCE(o.split_pr_no, p.pr_no), o.po_date,
               o.com_sno, o.div_sno, o.brn_sno, o.dept_sno, k.company_name,
               (SELECT SUM(i.net_cost) FROM dbo.po_item_details i WHERE i.po_basic_sno = o.po_basic_sno AND i.is_active IN ('Y', '1')),
               CASE WHEN o.status = 'R' THEN 'Rejected'
                    WHEN o.status = 'A' AND (o.merged_into_po_sno IS NOT NULL OR o.receipt_status = 'Received') THEN 'Completed'
                    ELSE 'Pending' END,
               CASE WHEN o.status = 'R' THEN N'PO rejected'
                    WHEN o.status = 'P' THEN N'PO approval pending'
                    WHEN o.merged_into_po_sno IS NOT NULL THEN CONCAT(N'Merged into ', m.po_df_no)
                    WHEN o.receipt_status = 'Received' THEN N'Goods fully received'
                    WHEN o.receipt_status = 'Partially Received' THEN N'Partially received'
                    ELSE N'PO approved, goods not received' END,
               CASE WHEN o.status = 'P' THEN o.current_approver_id END,
               CASE WHEN o.status = 'A' AND o.merged_into_po_sno IS NULL AND ISNULL(o.receipt_status, 'Open') <> 'Received' THEN N'Supplier' END,
               CASE WHEN o.status = 'P' THEN N'Waiting for PO approval'
                    WHEN o.status <> 'A' OR o.merged_into_po_sno IS NOT NULL OR o.receipt_status = 'Received' THEN NULL
                    WHEN o.receipt_status = 'Partially Received' THEN N'Balance quantity is yet to be delivered'
                    ELSE CONCAT(N'Delivery awaited', N' (supplier response: ' + NULLIF(o.supplier_ack_status, '') + N')') END,
               CASE WHEN o.status = 'P' OR (o.status = 'A' AND o.merged_into_po_sno IS NULL AND ISNULL(o.receipt_status, 'Open') <> 'Received')
                    THEN o.po_date END,
               rj.status_by, rj.comment, NULL
        FROM dbo.po_request_info o
        LEFT JOIN dbo.pr_basic_info p ON p.pr_basic_sno = o.pr_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = o.vendor_sno
        LEFT JOIN dbo.po_request_info m ON m.po_basic_sno = o.merged_into_po_sno
        OUTER APPLY (SELECT TOP 1 h.status_by, h.comment FROM dbo.po_history_data h
                     WHERE h.po_basic_sno = o.po_basic_sno AND h.status = 'R' AND o.status = 'R' ORDER BY h.po_history_sno DESC) rj
        WHERE o.is_active = 'Y';
    END

    -- ── GRN ─────────────────────────────────────────────────────────────────────
    IF @Stage = 'GRN'
    BEGIN
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_login, pending_reason, pending_since,
                        rejected_by, rejected_on, reject_reason, created_by)
        SELECT CONCAT('GRN-', g.grn_basic_sno), 'GRN',
               CONCAT('GRN-', YEAR(g.created_date), '-', RIGHT(CONCAT('000000', g.grn_no), 6)), o.po_df_no, g.created_date,
               g.com_sno, g.div_sno, g.brn_sno, g.dept_sno, k.company_name,
               COALESCE(g.invoice_amount, (SELECT SUM(i.total_grn_cost) FROM dbo.grn_item_details i WHERE i.grn_basic_sno = g.grn_basic_sno AND i.is_active = 'Y')),
               CASE WHEN g.status = 'Rejected' THEN 'Rejected' WHEN g.status IN ('Approved', 'Received') THEN 'Completed' ELSE 'Pending' END,
               CASE WHEN g.status = 'Pending Approval' THEN N'GRN approval pending' ELSE g.status END,
               CASE WHEN g.status = 'Pending Approval' THEN g.current_approver_id END,
               CASE WHEN g.status = 'Pending Approval' THEN N'Waiting for GRN approval'
                    WHEN g.status NOT IN ('Approved', 'Received', 'Rejected') THEN N'GRN not yet submitted for approval' END,
               CASE WHEN g.status NOT IN ('Approved', 'Received', 'Rejected') THEN COALESCE(g.modified_date, g.created_date) END,
               rj.status_by, rj.created_at, rj.comment, g.created_by
        FROM dbo.grn_basic_info g
        LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = g.po_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = g.vendor_sno
        OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.grn_approval_history h
                     WHERE h.grn_basic_sno = g.grn_basic_sno AND h.action_type = 'REJECTED' AND g.status = 'Rejected'
                     ORDER BY h.history_sno DESC) rj
        WHERE g.is_active = 'Y';

        -- goods are at the gate but no GRN has been raised
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name,
                        status_group, current_status, pending_name, pending_reason, pending_since, created_by)
        SELECT CONCAT('GE-', e.gate_entry_sno), 'Gate Entry', e.gate_entry_no, o.po_df_no, e.created_at,
               o.com_sno, o.div_sno, o.brn_sno, o.dept_sno, k.company_name,
               'Pending', N'Gate entry done, GRN not raised', N'Stores', N'GRN has not been raised for this delivery', e.created_at, e.created_by
        FROM dbo.nt_gate_entry e
        JOIN dbo.po_request_info o ON o.po_basic_sno = e.po_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = o.vendor_sno
        WHERE e.status = 'In'
          AND NOT EXISTS (SELECT 1 FROM dbo.grn_basic_info g WHERE g.gate_entry_sno = e.gate_entry_sno AND g.is_active = 'Y');

        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name,
                        status_group, current_status, pending_login, pending_reason, pending_since,
                        rejected_by, rejected_on, reject_reason, created_by)
        SELECT CONCAT('SGRN-', g.grn_sno), 'Service GRN', CAST(g.grn_no AS NVARCHAR(100)), o.po_df_no, g.created_at,
               g.com_sno, g.div_sno, g.brn_sno, g.dept_sno, k.company_name,
               CASE g.status WHEN 'Rejected' THEN 'Rejected' WHEN 'Approved' THEN 'Completed' ELSE 'Pending' END,
               CASE g.status WHEN 'Pending Approval' THEN N'Service GRN approval pending' ELSE g.status END,
               CASE WHEN g.status = 'Pending Approval' THEN g.current_approver_id END,
               CASE WHEN g.status = 'Pending Approval' THEN N'Waiting for department approval' END,
               CASE WHEN g.status = 'Pending Approval' THEN g.created_at END,
               rj.status_by, rj.created_at, rj.comment, g.entered_by
        FROM dbo.service_grn g
        LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = g.po_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = g.vendor_sno
        OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.service_grn_history h
                     WHERE h.grn_sno = g.grn_sno AND h.action_type = 'REJECTED' AND g.status = 'Rejected'
                     ORDER BY h.history_sno DESC) rj;
    END

    -- ── Payment: every payment, then every bill that still has money not in any payment ───────────────────
    IF @Stage = 'PAY'
    BEGIN
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                        rejected_by, rejected_on, reject_reason, created_by)
        SELECT CONCAT('PAY-', p.payment_sno), CASE WHEN p.payment_type = 'ADVANCE' THEN 'Advance Payment' ELSE 'Payment' END,
               p.payment_no,
               COALESCE((SELECT STRING_AGG(CAST(d.invoice_no AS NVARCHAR(MAX)), ', ')
                         FROM (SELECT DISTINCT i.invoice_no
                               FROM dbo.payment_allocation_details a
                               JOIN dbo.invoice_allocation_details ia ON ia.invoice_alloc_sno = a.invoice_alloc_sno
                               JOIN dbo.invoice_info i ON i.invoice_sno = ia.invoice_sno
                               WHERE a.payment_sno = p.payment_sno) d),
                        o.po_df_no),
               p.created_date, p.com_sno, p.div_sno, p.brn_sno, p.dept_sno, k.company_name, COALESCE(p.net_paid, p.amount),
               CASE WHEN p.status = 'Cancelled' THEN 'Cancelled'
                    WHEN p.status = 'Rejected' OR bk.failed = 1 THEN 'Rejected'
                    WHEN p.status = 'Processed' AND ISNULL(bi.bank_status, '') <> 'PENDING' THEN 'Completed'
                    ELSE 'Pending' END,
               CASE WHEN p.status = 'Cancelled' THEN N'Cancelled'
                    WHEN p.status = 'Rejected' THEN N'Payment rejected'
                    WHEN bk.failed = 1 THEN N'Bank failed the payment'
                    WHEN p.status = 'Pending Approval' THEN N'Payment approval pending'
                    WHEN bi.bank_status = 'PENDING' THEN N'In process at the bank'
                    WHEN p.status = 'Approved' THEN N'Approved, not yet paid'
                    WHEN bi.bank_status = 'PAID' THEN N'Paid (bank confirmed)'
                    WHEN p.batch_sno IS NOT NULL THEN N'Sent to bank, no bank confirmation recorded'
                    ELSE N'Paid' END,
               CASE WHEN p.status = 'Pending Approval' THEN p.current_approver_id END,
               CASE WHEN p.status = 'Approved' THEN N'Accounts'
                    WHEN p.status = 'Processed' AND bi.bank_status = 'PENDING' THEN N'Bank' END,
               CASE WHEN p.status = 'Pending Approval' THEN N'Waiting for payment approval'
                    WHEN p.status = 'Approved' AND bk.failed = 1 THEN N'Failed at the bank - pay again or correct the details'
                    WHEN p.status = 'Approved' AND bi.bank_status = 'PENDING' THEN N'Bank has not completed it yet'
                    WHEN p.status = 'Approved' THEN N'Approved; waiting to be included in a payment run'
                    WHEN p.status = 'Processed' AND bi.bank_status = 'PENDING' THEN N'Bank has not completed it yet' END,
               CASE p.status WHEN 'Pending Approval' THEN COALESCE(ai.current_since, p.created_date) WHEN 'Approved' THEN p.approved_at END,
               CASE WHEN bk.failed = 1 THEN 'BANK' ELSE rj.status_by END,
               CASE WHEN bk.failed = 1 THEN bi.bank_updated_at ELSE rj.created_at END,
               CASE WHEN bk.failed = 1 THEN bi.bank_reason ELSE rj.comment END,
               p.created_by
        FROM dbo.payment_info p
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = p.vendor_sno
        LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = p.po_basic_sno
        OUTER APPLY (SELECT TOP 1 x.bank_status, x.bank_reason, x.bank_updated_at FROM dbo.payment_batch_item x
                     WHERE x.payment_sno = p.payment_sno ORDER BY x.batch_item_sno DESC) bi
        CROSS APPLY (SELECT CASE WHEN bi.bank_status IN ('REJECTED', 'RETURNED') THEN 1 ELSE 0 END AS failed) bk
        OUTER APPLY (SELECT TOP 1 a.current_since FROM dbo.approval_instance a
                     WHERE a.entity_type = 'Payment' AND a.entity_ref_id = p.payment_sno ORDER BY a.instance_id DESC) ai
        OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.payment_approval_history h
                     WHERE h.payment_sno = p.payment_sno AND h.action_type IN ('REJECTED', 'CANCELLED')
                       AND p.status IN ('Rejected', 'Cancelled')
                     ORDER BY h.history_sno DESC) rj
        WHERE p.is_active = 'Y';

        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_name, pending_reason, pending_since,
                        rejected_by, rejected_on, reject_reason, created_by)
        SELECT CONCAT('BILL-', i.invoice_sno), 'Bill not in payment', i.invoice_no,
               CONCAT_WS(' / ', NULLIF(i.vendor_invoice_no, ''), o.po_df_no), i.created_date,
               COALESCE(i.com_sno, o.com_sno), COALESCE(i.div_sno, o.div_sno), COALESCE(i.brn_sno, o.brn_sno), COALESCE(i.dept_sno, o.dept_sno),
               k.company_name,
               CASE WHEN a.lines = 0 THEN i.invoice_amount ELSE a.released + a.held - u.used END,
               CASE WHEN i.ho_status = 'Returned' THEN 'Rejected' ELSE 'Pending' END,
               CASE WHEN i.ho_status = 'Returned' THEN N'Returned by HO'
                    WHEN i.ho_status = 'To send' THEN N'Bill not sent to HO'
                    WHEN i.ho_status = 'Sent' THEN N'Sent to HO, not received'
                    WHEN a.lines = 0 THEN N'Bill not matched'
                    WHEN a.released - u.used <= 1 THEN N'Amount on hold'
                    WHEN u.used > 0 THEN N'Balance not yet paid'
                    ELSE N'Payment not raised' END,
               CASE WHEN i.ho_status IN ('To send', 'Returned') THEN N'Stores'
                    WHEN i.ho_status = 'Sent' THEN N'Head Office' ELSE N'Accounts' END,
               CASE WHEN i.ho_status = 'Returned' THEN N'HO returned the bill; it has to be sent again'
                    WHEN i.ho_status = 'To send' THEN N'Payable only after the bill is sent to and received by HO'
                    WHEN i.ho_status = 'Sent' THEN N'HO has not marked the bill as received'
                    WHEN a.lines = 0 THEN N'Bill is not yet matched with a GRN / service entry'
                    WHEN a.released - u.used <= 1 THEN CONCAT(N'Held: ', CAST(a.held AS DECIMAL(18,2)), N' (received quantity or value does not match the bill)')
                    ELSE CONCAT(N'No payment has been raised for ', CAST(a.released - u.used AS DECIMAL(18,2)),
                                N'; held: ' + NULLIF(CAST(CAST(a.held AS DECIMAL(18,2)) AS NVARCHAR(30)), N'0.00')) END,
               i.created_date,
               ho.acted_by, ho.acted_at, ho.acted_remarks, i.created_by
        FROM dbo.invoice_info i
        LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = i.po_basic_sno
        LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = i.vendor_sno
        CROSS APPLY (SELECT COUNT(*) AS lines, ISNULL(SUM(x.release_amount), 0) AS released, ISNULL(SUM(x.hold_amount), 0) AS held
                     FROM dbo.invoice_allocation_details x WHERE x.invoice_sno = i.invoice_sno AND x.is_active = 'Y') a
        CROSS APPLY (SELECT ISNULL(SUM(pa.amount), 0) AS used
                     FROM dbo.payment_allocation_details pa
                     JOIN dbo.invoice_allocation_details x ON x.invoice_alloc_sno = pa.invoice_alloc_sno
                     JOIN dbo.payment_info p ON p.payment_sno = pa.payment_sno
                     WHERE x.invoice_sno = i.invoice_sno AND p.is_active = 'Y' AND p.status NOT IN ('Cancelled', 'Rejected')) u
        OUTER APPLY (SELECT TOP 1 d.acted_by, d.acted_at, d.acted_remarks FROM dbo.invoice_ho_dispatch_item d
                     WHERE d.invoice_sno = i.invoice_sno AND i.ho_status = 'Returned' ORDER BY d.item_sno DESC) ho
        WHERE i.is_active = 'Y'
          AND (a.lines = 0 OR a.released - u.used > 1 OR a.held > 1);
    END

    -- ── Agreements: Fixed / Unfixed recurring (REC) and statutory dues (STAT). The old loan agreements stay hidden. ──
    IF @Stage IN ('REC', 'STAT')
    INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                    status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                    rejected_by, rejected_on, reject_reason, created_by)
    SELECT CONCAT('AGR-', a.agreement_sno),
           CASE t.service_type_code WHEN 'FIXED_RECURRING' THEN 'Fixed Agreement' WHEN 'VARIABLE_RECURRING' THEN 'Unfixed Agreement'
                ELSE 'Statutory Agreement' END,
           a.agreement_no, m.service_name, a.created_at, a.com_sno, a.div_sno, a.brn_sno, a.dept_sno, k.company_name,
           CASE WHEN t.service_type_code <> 'VARIABLE_RECURRING' THEN a.rate_amount * a.qty END,
           CASE a.status WHEN 'P' THEN 'Pending' WHEN 'R' THEN 'Rejected' ELSE 'Completed' END,
           CASE a.status WHEN 'P' THEN N'Agreement approval pending' WHEN 'R' THEN N'Agreement rejected'
                WHEN 'X' THEN N'Agreement expired' ELSE N'Agreement approved' END,
           CASE WHEN a.status = 'P' THEN a.current_approver_id END,
           CASE WHEN a.status = 'P' AND a.current_approver_id IS NULL THEN N'Requester' END,
           CASE WHEN a.status <> 'P' THEN NULL
                WHEN last.action_type = 'SENT_BACK' THEN CONCAT(N'Sent back', N': ' + NULLIF(last.comment, N''))
                ELSE N'Waiting for agreement approval' END,
           CASE WHEN a.status = 'P' THEN COALESCE(last.created_at, a.created_at) END,
           rj.status_by, rj.created_at, rj.comment, a.created_by
    FROM dbo.service_agreement a
    JOIN dbo.service_master m ON m.service_sno = a.service_sno
    JOIN dbo.service_type_master t ON t.service_type_sno = m.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = a.vendor_sno
    OUTER APPLY (SELECT TOP 1 h.action_type, h.comment, h.created_at FROM dbo.service_agreement_history h
                 WHERE h.agreement_sno = a.agreement_sno ORDER BY h.history_sno DESC) last
    OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.service_agreement_history h
                 WHERE h.agreement_sno = a.agreement_sno AND h.action_type = 'REJECTED' AND a.status = 'R'
                 ORDER BY h.history_sno DESC) rj
    WHERE a.is_active = 'Y'
      AND ((@Stage = 'REC' AND t.service_type_code IN ('FIXED_RECURRING', 'VARIABLE_RECURRING'))
        OR (@Stage = 'STAT' AND t.service_type_code = 'STATUTORY'
            AND NOT EXISTS (SELECT 1 FROM dbo.service_agreement_statutory l WHERE l.agreement_sno = a.agreement_sno AND l.facility_type IS NOT NULL)));

    -- each billing period of a Fixed / Unfixed agreement, up to its Service PO
    IF @Stage = 'REC'
    INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                    status_group, current_status, pending_login, pending_name, pending_reason, pending_since,
                    rejected_by, rejected_on, reject_reason, created_by)
    SELECT CONCAT('CYC-', c.cycle_sno),
           CASE t.service_type_code WHEN 'FIXED_RECURRING' THEN 'Fixed Period' ELSE 'Unfixed Period' END,
           CONCAT(a.agreement_no, N' / ', FORMAT(c.billing_period_start, 'MMM yyyy')),
           CONCAT_WS(N' / ', m.service_name, o.po_df_no), c.created_at, c.com_sno, c.div_sno, c.brn_sno, c.dept_sno,
           COALESCE((SELECT STRING_AGG(CAST(kv.company_name AS NVARCHAR(MAX)), ', ')
                     FROM dbo.service_po_cycle_vendor v JOIN dbo.kyc_basic_info kv ON kv.kyc_basic_info_sno = v.vendor_sno
                     WHERE v.cycle_sno = c.cycle_sno), k.company_name),
           c.net_cost,
           CASE c.status WHEN 'GENERATED' THEN 'Completed' WHEN 'REJECTED' THEN 'Rejected' ELSE 'Pending' END,
           CASE c.status WHEN 'GENERATED' THEN N'Service PO generated' WHEN 'REJECTED' THEN N'Service PO rejected'
                WHEN 'PENDING_APPROVAL' THEN N'Service PO approval pending'
                WHEN 'PENDING_ENTRY' THEN CASE t.service_type_code WHEN 'FIXED_RECURRING' THEN N'Invoice not uploaded' ELSE N'Amount not entered' END
                ELSE c.status END,
           CASE WHEN c.status = 'PENDING_APPROVAL' THEN c.current_approver_id END,
           CASE WHEN c.status = 'PENDING_ENTRY' THEN N'User department' END,
           CASE c.status WHEN 'PENDING_APPROVAL' THEN N'Waiting for Service PO approval'
                WHEN 'PENDING_ENTRY' THEN CASE t.service_type_code WHEN 'FIXED_RECURRING' THEN N'Supplier invoice is yet to be uploaded'
                                          ELSE N'Amount for this period is yet to be entered' END END,
           CASE WHEN c.status IN ('PENDING_APPROVAL', 'PENDING_ENTRY') THEN COALESCE(c.entered_at, c.created_at) END,
           rj.status_by, rj.created_at, rj.comment, c.entered_by
    FROM dbo.service_po_cycle c
    JOIN dbo.service_agreement a ON a.agreement_sno = c.agreement_sno
    JOIN dbo.service_master m ON m.service_sno = a.service_sno
    JOIN dbo.service_type_master t ON t.service_type_sno = m.service_type_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = a.vendor_sno
    LEFT JOIN dbo.po_request_info o ON o.po_basic_sno = c.po_basic_sno
    OUTER APPLY (SELECT TOP 1 h.status_by, h.created_at, h.comment FROM dbo.service_po_cycle_history h
                 WHERE h.cycle_sno = c.cycle_sno AND h.action_type = 'REJECTED' AND c.status = 'REJECTED'
                 ORDER BY h.history_sno DESC) rj
    WHERE a.is_active = 'Y' AND t.service_type_code IN ('FIXED_RECURRING', 'VARIABLE_RECURRING');

    -- statutory amounts to pay, and agreement due dates still waiting for their amount
    IF @Stage = 'STAT'
    BEGIN
        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, party_name, amount,
                        status_group, current_status, pending_name, pending_reason, pending_since, reject_reason, created_by)
        SELECT CONCAT('STP-', s.stat_sno), CASE s.kind WHEN 'OTHER' THEN 'Other Statutory' ELSE s.kind END,
               CONCAT_WS(N' / ', s.head_name, s.period_label), CONCAT_WS(N' / ', s.ref_no, p.payment_no, b.batch_no),
               s.created_at, s.com_sno, s.div_sno, s.brn_sno, s.dept_sno, COALESCE(y.payee_name, s.party_name), s.amount,
               CASE s.status WHEN 'Open' THEN 'Pending' WHEN 'Cancelled' THEN 'Cancelled' ELSE 'Completed' END,
               CASE WHEN s.status = 'Open' AND s.due_date < CAST(GETDATE() AS DATE) THEN N'Overdue, not paid'
                    WHEN s.status = 'Open' THEN N'Not paid' ELSE s.status END,
               CASE WHEN s.status = 'Open' THEN N'Accounts' END,
               CASE WHEN s.status = 'Open' THEN CONCAT(N'Not yet included in a statutory payment', N'; due ' + CONVERT(NVARCHAR(10), s.due_date, 105)) END,
               CASE WHEN s.status = 'Open' THEN s.created_at END,
               s.cancel_reason, s.created_by
        FROM dbo.statutory_payable s
        LEFT JOIN dbo.statutory_payee y ON y.payee_sno = s.payee_sno
        LEFT JOIN dbo.statutory_batch b ON b.batch_sno = s.batch_sno
        LEFT JOIN dbo.payment_info p ON p.payment_sno = s.payment_sno;

        INSERT INTO #r (row_key, doc_type, doc_no, ref_no, doc_date, com_sno, div_sno, brn_sno, dept_sno, amount,
                        status_group, current_status, pending_name, pending_reason, pending_since, reject_reason, created_by)
        SELECT CONCAT('SAC-', c.cycle_sno), 'Statutory Due', CONCAT_WS(N' / ', m.service_name, c.period_label), a.agreement_no,
               c.created_at, a.com_sno, a.div_sno, a.brn_sno, a.dept_sno, COALESCE(c.amount, a.rate_amount * a.qty),
               CASE c.status WHEN 'Waiting' THEN 'Pending' ELSE 'Cancelled' END,
               CASE c.status WHEN 'Waiting' THEN N'Amount not entered' ELSE N'Skipped' END,
               CASE WHEN c.status = 'Waiting' THEN N'Accounts' END,
               CASE WHEN c.status = 'Waiting' THEN CONCAT(N'Amount for this due date is yet to be entered', N'; due ' + CONVERT(NVARCHAR(10), c.due_date, 105)) END,
               CASE WHEN c.status = 'Waiting' THEN c.created_at END,
               c.skip_reason, a.created_by
        FROM dbo.statutory_agreement_cycle c
        JOIN dbo.service_agreement a ON a.agreement_sno = c.agreement_sno AND a.is_active = 'Y'
        JOIN dbo.service_master m ON m.service_sno = a.service_sno
        WHERE c.status IN ('Waiting', 'Skipped');   -- a Posted due is already an amount above
    END

    -- ── access filter + names ──────────────────────────────────────────────────
    DELETE r FROM #r r
    WHERE NOT EXISTS (SELECT 1 FROM #h h
                      WHERE h.com_sno = r.com_sno
                        AND (h.div_sno IS NULL OR h.div_sno = r.div_sno)
                        AND (h.brn_sno IS NULL OR h.brn_sno = r.brn_sno)
                        AND (h.dept_sno IS NULL OR h.dept_sno = r.dept_sno));

    CREATE TABLE #people (id VARCHAR(50) COLLATE DATABASE_DEFAULT, name NVARCHAR(200));
    INSERT INTO #people SELECT ecno, MAX(ename) FROM dbo.vw_verified_employees GROUP BY ecno;
    INSERT INTO #people SELECT n.login_id, n.full_name FROM dbo.nt_nonstaff_login n
    WHERE NOT EXISTS (SELECT 1 FROM #people p WHERE p.id = n.login_id COLLATE DATABASE_DEFAULT);

    SELECT r.row_key, r.doc_type, r.doc_no, r.ref_no, CONVERT(VARCHAR(19), r.doc_date, 120) AS doc_date,
           org.com_name, org.div_name, org.brn_name, CASE WHEN r.dept_sno IS NOT NULL THEN org.dept_name END AS dept_name,
           r.party_name, r.amount, r.status_group, r.current_status,
           r.pending_login, COALESCE(pp.name, r.pending_name) AS pending_name, r.pending_reason,
           CONVERT(VARCHAR(19), r.pending_since, 120) AS pending_since,
           CASE WHEN r.status_group = 'Pending' THEN DATEDIFF(DAY, r.pending_since, GETDATE()) END AS pending_days,
           r.rejected_by, COALESCE(rp.name, r.rejected_by) AS rejected_by_name,
           CONVERT(VARCHAR(19), r.rejected_on, 120) AS rejected_on, r.reject_reason,
           r.created_by, cp.name AS created_by_name
    FROM #r r
    OUTER APPLY (SELECT TOP 1 v.com_name, v.div_name, v.brn_name, v.dept_name FROM dbo.vw_ActiveDeptRecords v
                 WHERE v.brn_sno = r.brn_sno AND (r.dept_sno IS NULL OR v.dept_sno = r.dept_sno)) org
    LEFT JOIN #people pp ON pp.id = r.pending_login COLLATE DATABASE_DEFAULT
    LEFT JOIN #people rp ON rp.id = r.rejected_by COLLATE DATABASE_DEFAULT
    LEFT JOIN #people cp ON cp.id = r.created_by COLLATE DATABASE_DEFAULT
    ORDER BY r.doc_date DESC, r.row_key;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 2. record a payment made on the supplier's portal ───────────────────────
-- @jsonInput: { payment_sno, txn_mode, txn_id, txn_date?, amount_paid, discount_amount?, remarks?, recorded_by, hierarchy? }
-- The payment must be 'Approved', belong to a supplier with pay_via_portal = 'Y', and amount_paid + discount_amount = its net amount.
-- It becomes 'Processed' (no run, no file) and its journal is posted like a run's: Dr Supplier Payable, Cr TDS / advances / notes,
-- Cr Bank for what was paid and Cr Purchases / Consumables Expense for the discount.
CREATE OR ALTER PROCEDURE dbo.sp_nt_RecordPortalPayment
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @pay INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_sno') AS INT),
            @mode VARCHAR(20) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.txn_mode'))), ''),
            @tid VARCHAR(100) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.txn_id'))), ''),
            @tdate DATE = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.txn_date') AS DATE), CAST(GETDATE() AS DATE)),
            @paid DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.amount_paid') AS DECIMAL(18,2)),
            @disc DECIMAL(18,2) = ISNULL(TRY_CAST(NULLIF(JSON_VALUE(@jsonInput, '$.discount_amount'), '') AS DECIMAL(18,2)), 0),
            @rem NVARCHAR(500) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.remarks'))), ''),
            @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.recorded_by'),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy');
    IF @by IS NULL THROW 56300, 'recorded_by is required.', 1;
    IF @pay IS NULL THROW 56301, 'Payment not found.', 1;
    SET @mode = CASE UPPER(@mode) WHEN 'UPI' THEN 'UPI' WHEN 'CREDIT CARD' THEN 'Credit Card' WHEN 'DEBIT CARD' THEN 'Debit Card'
                                  WHEN 'NET BANKING' THEN 'Net Banking' WHEN 'WALLET' THEN 'Wallet' WHEN 'OTHER' THEN 'Other' END;
    IF @mode IS NULL THROW 56302, 'Choose how it was paid: UPI, Credit Card, Debit Card, Net Banking, Wallet or Other.', 1;
    IF @tid IS NULL THROW 56303, 'The transaction id is required.', 1;
    IF @tid LIKE '%[^A-Za-z0-9._/-]%' COLLATE Latin1_General_BIN2 THROW 56303, 'The transaction id can only have letters, digits and . _ / -', 1;
    IF @paid IS NULL OR @paid < 0 THROW 56304, 'Enter the amount paid.', 1;
    IF @disc < 0 THROW 56304, 'The discount cannot be negative.', 1;
    IF @tdate > CAST(GETDATE() AS DATE) THROW 56305, 'The transaction date cannot be in the future.', 1;

    DECLARE @net DECIMAL(18,2), @status VARCHAR(20), @batch INT, @vendor INT, @portal CHAR(1), @pname NVARCHAR(100), @pn VARCHAR(30);
    DECLARE @gross DECIMAL(18,2), @tds DECIMAL(18,2), @adv DECIMAL(18,2), @dn DECIMAL(18,2), @cn DECIMAL(18,2),
            @jc INT, @jd INT, @jb INT, @jdp INT, @j INT;
    DECLARE @h_pay INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'SUPPLIER_PAYABLE'),
            @h_tds INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'TDS_PAYABLE'),
            @h_adv INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'ADVANCE_SUPPLIER'),
            @h_bank INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'BANK'),
            @h_dn INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'DN_ADJ'),
            @h_disc INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'PURCHASE_EXPENSE');
    IF @h_pay IS NULL OR @h_tds IS NULL OR @h_adv IS NULL OR @h_bank IS NULL OR @h_dn IS NULL OR @h_disc IS NULL THROW 56108, 'System account heads are missing.', 1;

    BEGIN TRANSACTION;
    BEGIN TRY
        SELECT @net = ISNULL(p.net_paid, p.amount), @status = p.status, @batch = p.batch_sno, @vendor = p.vendor_sno, @pn = p.payment_no,
               @gross = ISNULL(p.gross_amount, p.amount), @tds = ISNULL(p.tds_amount, 0), @adv = ISNULL(p.advance_adjusted, 0),
               @jc = p.com_sno, @jd = p.div_sno, @jb = p.brn_sno, @jdp = p.dept_sno
        FROM dbo.payment_info p WITH (UPDLOCK, HOLDLOCK) WHERE p.payment_sno = @pay AND p.is_active = 'Y';
        IF @status IS NULL THROW 56301, 'Payment not found.', 1;
        IF @hier IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM dbo.payment_info pi WHERE pi.payment_sno = @pay AND EXISTS (
                SELECT 1 FROM OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                WHERE h.com_sno = pi.com_sno AND (h.div_sno IS NULL OR h.div_sno = pi.div_sno) AND (h.brn_sno IS NULL OR h.brn_sno = pi.brn_sno)))
            THROW 56110, 'You do not have access to this payment.', 1;
        IF @status <> 'Approved' OR @batch IS NOT NULL THROW 56306, 'This payment is not waiting for payment (it is not approved, or it was already paid).', 1;
        SELECT @portal = k.pay_via_portal, @pname = k.payment_portal_name FROM dbo.kyc_basic_info k WHERE k.kyc_basic_info_sno = @vendor;
        IF ISNULL(@portal, 'N') <> 'Y' THROW 56307, 'This supplier is not paid on a portal - pay it in a payment run.', 1;
        IF @net <= 0 THROW 56307, 'Nothing to pay out on this payment - the advances and notes settle it; pay it in a payment run.', 1;
        IF ABS(@paid + @disc - @net) > 0.005
        BEGIN
            DECLARE @mm NVARCHAR(300) = N'Amount paid + discount must equal the net amount of ' + FORMAT(@net, 'N2') + N' (now ' + FORMAT(@paid + @disc, 'N2') + N').';
            THROW 56308, @mm, 1;
        END
        IF EXISTS (SELECT 1 FROM dbo.payment_portal_txn WHERE txn_mode = @mode AND txn_id = @tid)
            THROW 56309, 'This transaction id is already recorded against another payment.', 1;

        INSERT INTO dbo.payment_portal_txn (payment_sno, portal_name, txn_mode, txn_id, txn_date, amount_paid, discount_amount, remarks, recorded_by)
        VALUES (@pay, @pname, @mode, @tid, @tdate, @paid, @disc, @rem, @by);

        UPDATE dbo.payment_info SET status = 'Processed', processed_at = GETDATE(), payment_date = @tdate, reference_no = @tid,
               modified_by = @by, modified_date = GETDATE()
        WHERE payment_sno = @pay;
        INSERT INTO dbo.payment_approval_history (payment_sno, action_type, status_by, comment)
        VALUES (@pay, 'PAID', @by, LEFT(N'Paid on ' + ISNULL(@pname, N'the supplier portal') + N' by ' + @mode + N', transaction ' + @tid
                                         + CASE WHEN @disc > 0 THEN N', discount ' + FORMAT(@disc, 'N2') ELSE N'' END, 500));

        SELECT @dn = ISNULL(SUM(CASE WHEN adj_type = 'DEBIT_NOTE' THEN amount END), 0), @cn = ISNULL(SUM(CASE WHEN adj_type = 'CREDIT_NOTE' THEN amount END), 0)
        FROM dbo.payment_adjustment WHERE payment_sno = @pay;
        DECLARE @jl TABLE (head_sno INT, debit DECIMAL(18,2), credit DECIMAL(18,2));
        INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, dept_sno, created_by)
        VALUES (@tdate, 'PAYMENT', @pay, N'Payment ' + @pn + N' (portal)', @jc, @jd, @jb, @jdp, @by);
        SET @j = SCOPE_IDENTITY();
        UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@j AS VARCHAR(6)), 6) WHERE journal_sno = @j;
        INSERT INTO @jl VALUES (@h_pay, @gross + @cn, 0);
        IF @tds > 0  INSERT INTO @jl VALUES (@h_tds, 0, @tds);
        IF @adv > 0  INSERT INTO @jl VALUES (@h_adv, 0, @adv);
        IF @paid > 0 INSERT INTO @jl VALUES (@h_bank, 0, @paid);
        IF @disc > 0 INSERT INTO @jl VALUES (@h_disc, 0, @disc);
        IF @dn > 0   INSERT INTO @jl VALUES (@h_dn, 0, @dn);
        IF @cn > 0   BEGIN INSERT INTO @jl VALUES (@h_dn, @cn, 0); INSERT INTO @jl VALUES (@h_pay, 0, @cn); END
        IF (SELECT SUM(debit) - SUM(credit) FROM @jl) <> 0 THROW 56109, 'Payment journal is not balanced.', 1;
        INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno) SELECT @j, head_sno, debit, credit, @vendor FROM @jl;
        UPDATE dbo.payment_info SET journal_sno = @j WHERE payment_sno = @pay;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT t.txn_sno, t.payment_sno, @pn AS payment_no, @vendor AS vendor_sno, @net AS net_paid, t.txn_mode, t.txn_id, t.txn_date, t.amount_paid, t.discount_amount,
           @jc AS com_sno, @jd AS div_sno, @jb AS brn_sno, @jdp AS dept_sno
    FROM dbo.payment_portal_txn t WHERE t.payment_sno = @pay;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreatePOFromQuotation
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @pr_basic_sno       INT            = CAST(JSON_VALUE(@jsonInput, '$.pr_basic_sno') AS INT);
        DECLARE @vendor_sno         INT            = CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
        DECLARE @com_sno            INT            = CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
        DECLARE @div_sno            INT            = CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
        DECLARE @brn_sno            INT            = CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
        DECLARE @dept_sno           INT            = CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
        DECLARE @budget_sno         INT            = CAST(JSON_VALUE(@jsonInput, '$.budget_sno') AS INT);
        DECLARE @budget_code        VARCHAR(20)    = LEFT(ISNULL(JSON_VALUE(@jsonInput, '$.budget_code'), ''), 20);
        DECLARE @priority_sno       INT            = CAST(JSON_VALUE(@jsonInput, '$.priority_sno') AS INT);
        DECLARE @po_date            DATE           = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.po_date') AS DATE), CAST(GETDATE() AS DATE));
        DECLARE @required_date      DATE           = TRY_CAST(JSON_VALUE(@jsonInput, '$.required_date') AS DATE);
        DECLARE @purpose            VARCHAR(200)   = LEFT(ISNULL(JSON_VALUE(@jsonInput, '$.purpose'), ''), 200);
        DECLARE @terms_conditions   VARCHAR(MAX)   = JSON_VALUE(@jsonInput, '$.terms_conditions');
        DECLARE @delivery_address   VARCHAR(500)   = LEFT(ISNULL(JSON_VALUE(@jsonInput, '$.delivery_address'), ''), 500);
        DECLARE @split_pr_no        NVARCHAR(30)   = JSON_VALUE(@jsonInput, '$.split_pr_no');
        DECLARE @created_by         VARCHAR(20)    = JSON_VALUE(@jsonInput, '$.created_by');

        IF @pr_basic_sno IS NULL OR @vendor_sno IS NULL
            THROW 51001, 'pr_basic_sno and vendor_sno are required.', 1;

        DECLARE @pr_no VARCHAR(30);
        SELECT @pr_no = pr_no FROM pr_basic_info WHERE pr_basic_sno = @pr_basic_sno;
        IF @pr_no IS NULL
            THROW 51002, 'pr_no not found in pr_basic_info for given pr_basic_sno.', 1;

        IF @split_pr_no IS NULL SET @split_pr_no = @pr_no;

        -- No terms supplied (or blank) -> fall back to the scope's T&C master text.
        IF NULLIF(LTRIM(RTRIM(@terms_conditions)), '') IS NULL
            SET @terms_conditions = dbo.fn_nt_DefaultTermsText(@com_sno, @div_sno, @brn_sno, @dept_sno);

        IF NOT EXISTS (SELECT 1 FROM OPENJSON(@jsonInput, '$.items'))
            THROW 51003, 'No items found in JSON.', 1;

        INSERT INTO po_request_info (
            vendor_sno, brn_sno, dept_sno, com_sno, div_sno,
            budget_sno, budget_code, pr_basic_sno,
            po_date, required_date,
            priority_sno, purpose, terms_conditions, delivery_address,
            is_active, workflow_types_id, current_approver_id,
            status, po_df_no, split_pr_no
        )
        VALUES (
            @vendor_sno, @brn_sno, @dept_sno, @com_sno, @div_sno,
            @budget_sno, @budget_code, @pr_basic_sno,
            @po_date, @required_date,
            @priority_sno, @purpose, @terms_conditions, @delivery_address,
            'Y', 0, '0',
            'A', NULL, @split_pr_no
        );

        DECLARE @po_basic_sno INT = SCOPE_IDENTITY();
        DECLARE @po_no VARCHAR(30) = 'PO-' + CAST(YEAR(@po_date) AS VARCHAR(4)) + '-' + RIGHT('0000' + CAST(@po_basic_sno AS VARCHAR(10)), 4);

        UPDATE po_request_info SET po_df_no = @po_no WHERE po_basic_sno = @po_basic_sno;

        INSERT INTO po_item_details (
            po_basic_sno, pr_item_sno, prod_sno, service_sno, po_section, prod_name,
            budget_sno, specification,
            qty, unit, unit_name,
            agreed_unit_price, total_cost,
            discount_pct, tax_pct, net_cost,
            remarks,
            created_by, created_date,
            is_active, split_pr_no
        )
        SELECT
            @po_basic_sno,
            TRY_CAST(JSON_VALUE(item.value, '$.pr_item_sno') AS INT),
            TRY_CAST(JSON_VALUE(item.value, '$.prod_sno') AS INT),
            svl.service_sno,
            CASE WHEN svl.service_sno IS NOT NULL AND TRY_CAST(JSON_VALUE(item.value, '$.prod_sno') AS INT) IS NULL THEN 'SERVICE' END,
            LEFT(JSON_VALUE(item.value, '$.prod_name'), 200),
            @budget_sno,
            LEFT(ISNULL(JSON_VALUE(item.value, '$.specification'), ''), 200),
            TRY_CAST(JSON_VALUE(item.value, '$.qty') AS DECIMAL(18,4)),
            TRY_CAST(JSON_VALUE(item.value, '$.unit') AS INT),
            LEFT(JSON_VALUE(item.value, '$.unit_name'), 200),
            TRY_CAST(JSON_VALUE(item.value, '$.unit_price') AS DECIMAL(18,4)),
            ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.qty') AS DECIMAL(18,4)), 0)
                * ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.unit_price') AS DECIMAL(18,4)), 0),
            ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.discount_pct') AS DECIMAL(18,4)), 0),
            ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.tax_pct') AS DECIMAL(18,4)), 0),
            ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.total_amount') AS DECIMAL(18,4)),
                   ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.qty') AS DECIMAL(18,4)), 0)
                       * ISNULL(TRY_CAST(JSON_VALUE(item.value, '$.unit_price') AS DECIMAL(18,4)), 0)),
            LEFT(ISNULL(JSON_VALUE(item.value, '$.remarks'), ''), 200),
            @created_by, GETDATE(),
            'Y', @split_pr_no
        FROM OPENJSON(@jsonInput, '$.items') AS item
        LEFT JOIN dbo.pr_item_details svl
               ON svl.pr_item_sno = TRY_CAST(JSON_VALUE(item.value, '$.pr_item_sno') AS INT) AND svl.service_sno IS NOT NULL;

        COMMIT TRANSACTION;

        SELECT
            @po_basic_sno AS po_basic_sno,
            @po_no        AS po_no,
            @pr_no        AS pr_no,
            @vendor_sno   AS vendor_sno,
            'SUCCESS'     AS result;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

        SELECT
            ERROR_NUMBER()  AS ErrorNumber,
            ERROR_MESSAGE() AS ErrorMessage,
            ERROR_LINE()    AS ErrorLine,
            'FAILED'        AS result;
    END CATCH
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 4. the bank-file run: refuses online payees ─────────────────────────────
-- { stat_snos: [..], payment_date?, payment_bank_sno?, created_by, hierarchy? } -> recordsets: batch, items
-- One kind, one company/division/branch per file. Needs a payee on every amount, and that payee must be paid by bank account.
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateStatutoryBatch
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @list NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.stat_snos'), @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.created_by'),
            @vdate DATE = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_date') AS DATE), CAST(GETDATE() AS DATE)),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy'), @bank_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_bank_sno') AS INT);
    IF @by IS NULL THROW 57230, 'created_by is required.', 1;
    DECLARE @sel TABLE (line_no INT, stat_sno INT PRIMARY KEY);
    INSERT INTO @sel SELECT MIN(TRY_CAST(j.[key] AS INT) + 1), TRY_CAST(j.value AS INT) FROM OPENJSON(@list) j GROUP BY TRY_CAST(j.value AS INT);
    IF NOT EXISTS (SELECT 1 FROM @sel) OR EXISTS (SELECT 1 FROM @sel WHERE stat_sno IS NULL) THROW 57231, 'Select at least one amount.', 1;

    DECLARE @h_tds INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'TDS_PAYABLE'),
            @h_bank INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'BANK');
    DECLARE @bsno INT, @bno VARCHAR(30);
    BEGIN TRANSACTION;
    BEGIN TRY
        DECLARE @lk INT;
        EXEC @lk = sp_getapplock @Resource = N'pay_run_batch', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;   -- the same lock as a supplier run: one file number at a time
        IF @lk < 0 THROW 57232, 'Another payment run is being created right now - please try again in a moment.', 1;

        DECLARE @bad NVARCHAR(500) = (SELECT STRING_AGG(CAST(x.stat_sno AS VARCHAR(12)), ', ')
            FROM @sel x LEFT JOIN dbo.statutory_payable s WITH (UPDLOCK, HOLDLOCK) ON s.stat_sno = x.stat_sno
            WHERE s.stat_sno IS NULL OR s.status <> 'Open');
        IF @bad IS NOT NULL
        BEGIN
            DECLARE @badMsg NVARCHAR(700) = N'No longer open (already paid or cancelled): ' + @bad + N'. Refresh the list.';
            THROW 57233, @badMsg, 1;
        END
        IF @hier IS NOT NULL AND EXISTS (
            SELECT 1 FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno
            WHERE NOT EXISTS (SELECT 1 FROM OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno') h
                              WHERE h.com_sno = s.com_sno AND (h.div_sno IS NULL OR h.div_sno = s.div_sno) AND (h.brn_sno IS NULL OR h.brn_sno = s.brn_sno)))
            THROW 57234, 'You do not have access to one or more of the selected amounts.', 1;
        IF (SELECT COUNT(DISTINCT s.kind) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno) > 1
            THROW 57235, 'A statutory file holds one kind at a time (TDS, GST or other) - pay each from its own tab.', 1;
        IF (SELECT COUNT(*) FROM (SELECT DISTINCT ISNULL(s.com_sno, -1) c, ISNULL(s.div_sno, -1) d, ISNULL(s.brn_sno, -1) b
                                  FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno) q) > 1
            THROW 57236, 'A payment file covers one company, division and branch at a time - untick amounts from the other scope.', 1;

        -- every amount needs its payee's bank account: the one chosen on it, else the kind's default for the company
        DECLARE @res TABLE (stat_sno INT PRIMARY KEY, payee_sno INT NULL);
        INSERT INTO @res
        SELECT x.stat_sno, COALESCE(
            (SELECT y.payee_sno FROM dbo.statutory_payee y WHERE y.payee_sno = s.payee_sno AND y.is_active = 'Y'),
            (SELECT TOP 1 y.payee_sno FROM dbo.statutory_payee y WHERE y.kind = s.kind AND y.is_active = 'Y' AND (y.com_sno = s.com_sno OR y.com_sno IS NULL)
             ORDER BY CASE WHEN y.com_sno = s.com_sno THEN 0 ELSE 1 END, CASE WHEN y.is_default = 'Y' THEN 0 ELSE 1 END, y.payee_sno))
        FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno;
        IF EXISTS (SELECT 1 FROM @res WHERE payee_sno IS NULL)
            THROW 57237, N'No payee (bank account to pay) is set up for this kind. Add one under "Payees", then run again.', 1;
        -- a payee paid online has no bank account: its amounts are paid on the portal and recorded, never put in a file
        DECLARE @online NVARCHAR(400) = (SELECT STRING_AGG(q.payee_name, N', ') FROM (
            SELECT DISTINCT y.payee_name FROM @res r JOIN dbo.statutory_payee y ON y.payee_sno = r.payee_sno WHERE y.pay_via_portal = 'Y') q);
        IF @online IS NOT NULL
        BEGIN
            DECLARE @onlineMsg NVARCHAR(600) = @online + N' is paid online, not by bank file. Untick those amounts, or pay them on the portal and use "Record online payment".';
            THROW 57246, @onlineMsg, 1;
        END

        DECLARE @kind VARCHAR(5) = (SELECT TOP 1 s.kind FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno),
                @com INT = (SELECT MIN(s.com_sno) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno),
                @div INT = (SELECT MIN(s.div_sno) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno),
                @brn INT = (SELECT MIN(s.brn_sno) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno),
                @total DECIMAL(18,2) = (SELECT SUM(s.amount) FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno);

        -- the sender: which of the company's bank accounts pays (same rules as a supplier run)
        DECLARE @pb INT = NULL;
        IF @bank_sno IS NOT NULL
        BEGIN
            SELECT @pb = payment_bank_sno FROM dbo.payment_bank_master WHERE payment_bank_sno = @bank_sno AND is_active = 'Y' AND com_sno = @com AND div_sno = @div AND brn_sno = @brn;
            IF @pb IS NULL THROW 57238, N'The chosen bank account is not available for this company/division/branch (or it was switched off). Choose another.', 1;
        END
        ELSE
        BEGIN
            SELECT @pb = payment_bank_sno FROM dbo.payment_bank_master WHERE is_active = 'Y' AND com_sno = @com AND div_sno = @div AND brn_sno = @brn AND is_default = 'Y';
            IF @pb IS NULL
            BEGIN
                DECLARE @n_banks INT = (SELECT COUNT(*) FROM dbo.payment_bank_master WHERE is_active = 'Y' AND com_sno = @com AND div_sno = @div AND brn_sno = @brn);
                IF @n_banks = 0 THROW 57239, N'No bank account is set up for this company/division/branch. Add one in Masters > Payment Bank, then run again.', 1;
                IF @n_banks > 1 THROW 57240, N'This company/division/branch has more than one bank account - choose which one this run is paid from.', 1;
                SELECT @pb = payment_bank_sno FROM dbo.payment_bank_master WHERE is_active = 'Y' AND com_sno = @com AND div_sno = @div AND brn_sno = @brn;
            END
        END
        DECLARE @pb_type VARCHAR(20), @pb_prefix VARCHAR(30), @pb_client VARCHAR(30), @pb_file_code INT, @pb_bank NVARCHAR(100), @pb_acno VARCHAR(30);
        SELECT @pb_type = file_type, @pb_prefix = file_prefix, @pb_client = client_code, @pb_file_code = file_code, @pb_bank = bank_name, @pb_acno = ac_number
        FROM dbo.payment_bank_master WHERE payment_bank_sno = @pb;
        IF @pb_type <> 'BANK_UPLOAD' THROW 57241, N'This bank account has a payment file type the run cannot write yet.', 1;

        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(batch_no, 6) AS INT)), 0) + 1 FROM dbo.statutory_batch WITH (UPDLOCK, HOLDLOCK) WHERE batch_no LIKE 'SB-' + @year + '-%';
        SET @bno = 'SB-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

        -- file name from the shared daily register so it never repeats a supplier run's name
        DECLARE @base VARCHAR(120) = @pb_prefix + '_' + @pb_client + '_' + @pb_client
                                     + RIGHT('0' + CAST(DAY(@vdate) AS VARCHAR(2)), 2) + RIGHT('0' + CAST(MONTH(@vdate) AS VARCHAR(2)), 2),
                @fseq INT, @fname VARCHAR(200), @fcs BIGINT;
        SELECT @fseq = ISNULL(MAX(file_no) + 1, @pb_file_code) FROM dbo.payment_file_creation_no WITH (UPDLOCK, HOLDLOCK)
        WHERE file_prefix = @pb_prefix AND client_code = @pb_client AND file_date = @vdate;
        IF @fseq < @pb_file_code SET @fseq = @pb_file_code;
        SET @fname = @base + '.' + CAST(@fseq AS VARCHAR(10));
        INSERT INTO dbo.payment_file_creation_no (payment_bank_sno, file_prefix, client_code, file_date, file_no, file_name, created_by)
        VALUES (@pb, @pb_prefix, @pb_client, @vdate, @fseq, @fname, @by);
        SET @fcs = SCOPE_IDENTITY();

        INSERT INTO dbo.statutory_batch (batch_no, batch_date, kind, com_sno, div_sno, brn_sno, total_amount, item_count, payment_bank_sno, file_creation_sno, file_name, file_no,
                                         file_type, sender_client_code, sender_bank_name, sender_account_no, created_by, pay_channel)
        VALUES (@bno, @vdate, @kind, @com, @div, @brn, @total, (SELECT COUNT(*) FROM @sel), @pb, @fcs, @fname, @fseq, @pb_type, @pb_client, @pb_bank, @pb_acno, @by, 'BANK_FILE');
        SET @bsno = SCOPE_IDENTITY();

        INSERT INTO dbo.statutory_batch_item (batch_sno, stat_sno, line_no, amount, mode, payee_name, account_no, ifsc, bank_name, branch_name, reference_no, head_name, period_label)
        SELECT @bsno, s.stat_sno, ROW_NUMBER() OVER (ORDER BY x.line_no), s.amount, y.pay_mode, y.payee_name, y.ac_number, y.ifsc, y.bank_name, y.branch_name,
               ISNULL(s.ref_no, y.reference_no), s.head_name, s.period_label
        FROM @sel x JOIN dbo.statutory_payable s ON s.stat_sno = x.stat_sno JOIN @res r ON r.stat_sno = s.stat_sno JOIN dbo.statutory_payee y ON y.payee_sno = r.payee_sno;

        UPDATE s SET status = 'Paid', batch_sno = @bsno, paid_at = GETDATE(), payee_sno = r.payee_sno
        FROM dbo.statutory_payable s JOIN @res r ON r.stat_sno = s.stat_sno;
        -- (the register's batch_sno stays NULL: it is for supplier runs; this file is linked from statutory_batch.file_creation_sno)

        -- TDS paid out: Dr TDS Payable / Cr Bank
        IF @kind = 'TDS'
        BEGIN
            IF @h_tds IS NULL OR @h_bank IS NULL THROW 57242, 'System account heads are missing.', 1;
            INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, created_by)
            VALUES (@vdate, 'STAT_BATCH', @bsno, N'TDS remitted ' + @bno, @com, @div, @brn, @by);
            DECLARE @j INT = SCOPE_IDENTITY();
            UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@j AS VARCHAR(6)), 6) WHERE journal_sno = @j;
            INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit) VALUES (@j, @h_tds, @total, 0), (@j, @h_bank, 0, @total);
            UPDATE dbo.statutory_batch SET journal_sno = @j WHERE batch_sno = @bsno;
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT * FROM dbo.statutory_batch WHERE batch_sno = @bsno;
    SELECT i.*, s.kind, s.com_sno, s.div_sno, s.brn_sno FROM dbo.statutory_batch_item i JOIN dbo.statutory_payable s ON s.stat_sno = i.stat_sno WHERE i.batch_sno = @bsno ORDER BY i.line_no;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 5. Send Bills to HO: the list ──────────────────────────────────────────
-- @jsonInput: { view?: 'to_send' (default; waiting + returned) | 'sent' (on the way) | 'received', hierarchy?, limit?, days? (received look-back, 90) }
-- Result 1: the bills of the view (one per bill, with its latest dispatch).  Result 2: the counts for the page header.
-- Runs the GRN -> bill sync first, so a GRN approved a moment ago is already in the list.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBillsToSend
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @view VARCHAR(10) = ISNULL(NULLIF(JSON_VALUE(@jsonInput, '$.view'), ''), 'to_send'),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy'),
            @limit INT = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.limit') AS INT), 500),
            @days INT = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.days') AS INT), 90);
    IF @view NOT IN ('to_send', 'sent', 'received') THROW 56447, 'view must be to_send, sent or received.', 1;

    BEGIN TRY
        EXEC dbo.sp_nt_SyncGrnInvoicesToPayables;
    END TRY
    BEGIN CATCH
        -- a sync problem must never take the list down
    END CATCH

    DECLARE @H TABLE (com_sno INT, div_sno INT, brn_sno INT);
    IF @hier IS NOT NULL
        INSERT @H SELECT com_sno, div_sno, brn_sno FROM OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno');

    SELECT i.invoice_sno, i.invoice_no AS bill_no, i.vendor_invoice_no AS supplier_invoice_no, i.invoice_date, i.invoice_amount, i.invoice_file_url,
           i.vendor_sno, k.company_name AS vendor_name, po.po_df_no AS po_no, i.ho_status,
           g.grn_basic_sno, g.grn_no, g.grn_label, g.received_date AS grn_date, g.approved_at AS grn_approved_at,
           COALESCE(i.com_sno, po.com_sno) AS com_sno, COALESCE(i.div_sno, po.div_sno) AS div_sno, COALESCE(i.brn_sno, po.brn_sno) AS brn_sno,
           cm.com_name, dm.div_name, bm.brn_name,
           li.item_sno, li.dispatch_sno, li.dispatch_no, li.sent_by, li.sent_at, li.sent_via, li.docket_no,
           li.item_status, li.acted_by, li.acted_at, li.acted_remarks
    INTO #b
    FROM dbo.invoice_info i
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = i.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = i.vendor_sno
    LEFT JOIN dbo.company_master cm ON cm.com_sno = COALESCE(i.com_sno, po.com_sno)
    LEFT JOIN dbo.division_master dm ON dm.div_sno = COALESCE(i.div_sno, po.div_sno)
    LEFT JOIN dbo.branch_master bm ON bm.brn_sno = COALESCE(i.brn_sno, po.brn_sno)
    OUTER APPLY (SELECT TOP 1 gx.grn_basic_sno, gx.grn_no, gx.received_date, gx.approved_at,
                        'GRN-' + CAST(YEAR(gx.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(gx.grn_no AS VARCHAR(6)), 6) AS grn_label
                 FROM dbo.grn_basic_info gx
                 WHERE gx.payable_invoice_sno = i.invoice_sno AND gx.is_active = 'Y'
                 ORDER BY gx.grn_basic_sno) g
    OUTER APPLY (SELECT TOP 1 it.item_sno, it.status AS item_status, it.acted_by, it.acted_at, it.acted_remarks,
                        d.dispatch_sno, d.dispatch_no, d.sent_by, d.sent_at, d.sent_via, d.docket_no
                 FROM dbo.invoice_ho_dispatch_item it JOIN dbo.invoice_ho_dispatch d ON d.dispatch_sno = it.dispatch_sno
                 WHERE it.invoice_sno = i.invoice_sno
                 ORDER BY it.item_sno DESC) li
    WHERE i.is_active = 'Y' AND i.ho_status IS NOT NULL
      AND (i.ho_status <> 'Received' OR li.acted_at >= DATEADD(DAY, -@days, GETDATE()))
      AND (@hier IS NULL OR EXISTS (SELECT 1 FROM @H h
                                    WHERE h.com_sno = COALESCE(i.com_sno, po.com_sno)
                                      AND (h.div_sno IS NULL OR h.div_sno = COALESCE(i.div_sno, po.div_sno))
                                      AND (h.brn_sno IS NULL OR h.brn_sno = COALESCE(i.brn_sno, po.brn_sno))));

    SELECT TOP (@limit) * FROM #b
    WHERE (@view = 'to_send'  AND ho_status IN ('To send', 'Returned'))
       OR (@view = 'sent'     AND ho_status = 'Sent')
       OR (@view = 'received' AND ho_status = 'Received')
    ORDER BY CASE WHEN @view = 'received' THEN acted_at END DESC,
             CASE WHEN @view <> 'received' THEN ISNULL(grn_approved_at, invoice_date) END ASC, invoice_sno;

    SELECT ISNULL(SUM(CASE WHEN ho_status IN ('To send', 'Returned') THEN 1 ELSE 0 END), 0) AS to_send,
           ISNULL(SUM(CASE WHEN ho_status = 'Returned' THEN 1 ELSE 0 END), 0) AS returned,
           ISNULL(SUM(CASE WHEN ho_status = 'Sent' THEN 1 ELSE 0 END), 0) AS sent,
           ISNULL(SUM(CASE WHEN ho_status = 'Received' THEN 1 ELSE 0 END), 0) AS received,
           CAST(ISNULL(SUM(CASE WHEN ho_status IN ('To send', 'Returned') THEN invoice_amount END), 0) AS DECIMAL(18,2)) AS to_send_amount,
           CAST(ISNULL(SUM(CASE WHEN ho_status = 'Sent' THEN invoice_amount END), 0) AS DECIMAL(18,2)) AS sent_amount
    FROM #b;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 6. Send Bills to HO: send the ticked bills as one dispatch ─────────────
-- @jsonInput: { invoice_snos: [..], sent_by, sent_via?, docket_no?, remarks?, hierarchy? }  -> one row { dispatch_sno, dispatch_no, bills_sent }
-- Only bills that are 'To send' / 'Returned' and inside the caller's org scope; all or nothing.
CREATE OR ALTER PROCEDURE dbo.sp_nt_SendBillsToHo
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @by VARCHAR(20) = LEFT(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.sent_by'))), ''), 20),
            @via VARCHAR(30) = LEFT(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.sent_via'))), ''), 30),
            @docket VARCHAR(60) = LEFT(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.docket_no'))), ''), 60),
            @remarks NVARCHAR(300) = LEFT(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.remarks'))), ''), 300),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy');
    IF @by IS NULL THROW 56440, 'Who is sending the bills is required.', 1;

    DECLARE @pick TABLE (invoice_sno INT PRIMARY KEY);
    INSERT @pick SELECT DISTINCT invoice_sno FROM OPENJSON(@jsonInput, '$.invoice_snos') WITH (invoice_sno INT '$') WHERE invoice_sno IS NOT NULL;
    IF NOT EXISTS (SELECT 1 FROM @pick) THROW 56441, 'Select at least one bill to send.', 1;
    IF (SELECT COUNT(*) FROM @pick) > 200 THROW 56442, 'Send at most 200 bills in one dispatch.', 1;

    DECLARE @H TABLE (com_sno INT, div_sno INT, brn_sno INT);
    IF @hier IS NOT NULL
        INSERT @H SELECT com_sno, div_sno, brn_sno FROM OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno');

    DECLARE @chk TABLE (invoice_sno INT, invoice_no VARCHAR(30), problem NVARCHAR(40));
    INSERT @chk
    SELECT p.invoice_sno, i.invoice_no,
           CASE WHEN i.invoice_sno IS NULL OR i.is_active <> 'Y' THEN N'unknown'
                WHEN @hier IS NOT NULL AND NOT EXISTS (SELECT 1 FROM @H h
                                                       WHERE h.com_sno = COALESCE(i.com_sno, po.com_sno)
                                                         AND (h.div_sno IS NULL OR h.div_sno = COALESCE(i.div_sno, po.div_sno))
                                                         AND (h.brn_sno IS NULL OR h.brn_sno = COALESCE(i.brn_sno, po.brn_sno))) THEN N'outside your access'
                WHEN i.ho_status IN ('To send', 'Returned') THEN NULL
                WHEN i.ho_status IS NULL THEN N'does not go through HO'
                ELSE N'already ' + LOWER(i.ho_status) END
    FROM @pick p
    LEFT JOIN dbo.invoice_info i ON i.invoice_sno = p.invoice_sno
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = i.po_basic_sno;
    IF EXISTS (SELECT 1 FROM @chk WHERE problem IS NOT NULL)
    BEGIN
        DECLARE @msg NVARCHAR(900) = N'These bills cannot be sent: ' +
            (SELECT STRING_AGG(ISNULL(invoice_no, CAST(invoice_sno AS NVARCHAR(12))) + N' - ' + problem, N'; ') FROM @chk WHERE problem IS NOT NULL);
        THROW 56443, @msg, 1;
    END

    DECLARE @own BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END, @dsno INT, @dno VARCHAR(20), @n INT,
            @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT;
    BEGIN TRY
        IF @own = 1 BEGIN TRANSACTION; ELSE SAVE TRANSACTION send_bills_ho;
        EXEC sp_getapplock @Resource = 'bill_ho_dispatch', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 15000;

        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(dispatch_no, 6) AS INT)), 0) + 1 FROM dbo.invoice_ho_dispatch WHERE dispatch_no LIKE 'BHO-' + @year + '-%';
        SET @dno = 'BHO-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
        INSERT dbo.invoice_ho_dispatch (dispatch_no, sent_by, sent_at, sent_via, docket_no, remarks) VALUES (@dno, @by, GETDATE(), @via, @docket, @remarks);
        SET @dsno = SCOPE_IDENTITY();

        -- the claim: a bill is taken only while it is still waiting, so two people sending the same bill at once cannot both succeed
        UPDATE i SET ho_status = 'Sent'
        FROM dbo.invoice_info i JOIN @pick p ON p.invoice_sno = i.invoice_sno
        WHERE i.ho_status IN ('To send', 'Returned');
        SET @n = @@ROWCOUNT;
        IF @n <> (SELECT COUNT(*) FROM @pick) THROW 56444, 'Some of these bills were sent by someone else a moment ago - refresh the list and try again.', 1;

        INSERT dbo.invoice_ho_dispatch_item (dispatch_sno, invoice_sno, grn_basic_sno, status)
        SELECT @dsno, p.invoice_sno,
               (SELECT TOP 1 g.grn_basic_sno FROM dbo.grn_basic_info g WHERE g.payable_invoice_sno = p.invoice_sno AND g.is_active = 'Y' ORDER BY g.grn_basic_sno),
               'Sent'
        FROM @pick p;

        IF @own = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @own = 1 AND XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        ELSE IF @own = 0 AND XACT_STATE() = 1 ROLLBACK TRANSACTION send_bills_ho;
        THROW;
    END CATCH

    SELECT @dsno AS dispatch_sno, @dno AS dispatch_no, @n AS bills_sent;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 7. Receive Bills: the list ─────────────────────────────────────────────
-- @jsonInput: { view?: 'pending' (default; on the way to HO) | 'received' | 'returned', hierarchy?, limit?, days? (look-back for received / returned, 90) }
-- Result 1: one row per bill in a dispatch (grouped by dispatch_no on screen).  Result 2: the counts for the page header.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBillsToReceive
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @view VARCHAR(10) = ISNULL(NULLIF(JSON_VALUE(@jsonInput, '$.view'), ''), 'pending'),
            @hier NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.hierarchy'),
            @limit INT = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.limit') AS INT), 500),
            @days INT = ISNULL(TRY_CAST(JSON_VALUE(@jsonInput, '$.days') AS INT), 90);
    IF @view NOT IN ('pending', 'received', 'returned') THROW 56447, 'view must be pending, received or returned.', 1;

    DECLARE @H TABLE (com_sno INT, div_sno INT, brn_sno INT);
    IF @hier IS NOT NULL
        INSERT @H SELECT com_sno, div_sno, brn_sno FROM OPENJSON(@hier) WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno');

    SELECT it.item_sno, it.status AS item_status, it.acted_by, it.acted_at, it.acted_remarks,
           d.dispatch_sno, d.dispatch_no, d.sent_by, d.sent_at, d.sent_via, d.docket_no, d.remarks AS dispatch_remarks,
           DATEDIFF(DAY, d.sent_at, ISNULL(it.acted_at, GETDATE())) AS days_in_transit,
           i.invoice_sno, i.invoice_no AS bill_no, i.vendor_invoice_no AS supplier_invoice_no, i.invoice_date, i.invoice_amount, i.invoice_file_url, i.ho_status,
           i.vendor_sno, k.company_name AS vendor_name, po.po_df_no AS po_no,
           g.grn_basic_sno, g.grn_label, g.received_date AS grn_date,
           COALESCE(i.com_sno, po.com_sno) AS com_sno, COALESCE(i.div_sno, po.div_sno) AS div_sno, COALESCE(i.brn_sno, po.brn_sno) AS brn_sno,
           cm.com_name, dm.div_name, bm.brn_name
    INTO #r
    FROM dbo.invoice_ho_dispatch_item it
    JOIN dbo.invoice_ho_dispatch d ON d.dispatch_sno = it.dispatch_sno
    JOIN dbo.invoice_info i ON i.invoice_sno = it.invoice_sno AND i.is_active = 'Y'
    LEFT JOIN dbo.po_request_info po ON po.po_basic_sno = i.po_basic_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = i.vendor_sno
    LEFT JOIN dbo.company_master cm ON cm.com_sno = COALESCE(i.com_sno, po.com_sno)
    LEFT JOIN dbo.division_master dm ON dm.div_sno = COALESCE(i.div_sno, po.div_sno)
    LEFT JOIN dbo.branch_master bm ON bm.brn_sno = COALESCE(i.brn_sno, po.brn_sno)
    OUTER APPLY (SELECT TOP 1 gx.grn_basic_sno, gx.received_date,
                        'GRN-' + CAST(YEAR(gx.created_date) AS VARCHAR(4)) + '-' + RIGHT('000000' + CAST(gx.grn_no AS VARCHAR(6)), 6) AS grn_label
                 FROM dbo.grn_basic_info gx
                 WHERE gx.grn_basic_sno = it.grn_basic_sno OR (it.grn_basic_sno IS NULL AND gx.payable_invoice_sno = i.invoice_sno)
                 ORDER BY gx.grn_basic_sno) g
    WHERE (it.status = 'Sent' OR it.acted_at >= DATEADD(DAY, -@days, GETDATE()))
      AND (@hier IS NULL OR EXISTS (SELECT 1 FROM @H h
                                    WHERE h.com_sno = COALESCE(i.com_sno, po.com_sno)
                                      AND (h.div_sno IS NULL OR h.div_sno = COALESCE(i.div_sno, po.div_sno))
                                      AND (h.brn_sno IS NULL OR h.brn_sno = COALESCE(i.brn_sno, po.brn_sno))));

    SELECT TOP (@limit) * FROM #r
    WHERE (@view = 'pending'  AND item_status = 'Sent')
       OR (@view = 'received' AND item_status = 'Received')
       OR (@view = 'returned' AND item_status = 'Returned')
    ORDER BY CASE WHEN @view = 'pending' THEN sent_at END ASC, CASE WHEN @view <> 'pending' THEN acted_at END DESC, dispatch_sno, item_sno;

    SELECT ISNULL(SUM(CASE WHEN item_status = 'Sent' THEN 1 ELSE 0 END), 0) AS pending,
           ISNULL(SUM(CASE WHEN item_status = 'Received' THEN 1 ELSE 0 END), 0) AS received,
           ISNULL(SUM(CASE WHEN item_status = 'Returned' THEN 1 ELSE 0 END), 0) AS returned,
           CAST(ISNULL(SUM(CASE WHEN item_status = 'Sent' THEN invoice_amount END), 0) AS DECIMAL(18,2)) AS pending_amount,
           ISNULL(COUNT(DISTINCT CASE WHEN item_status = 'Sent' THEN dispatch_sno END), 0) AS pending_dispatches
    FROM #r;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateInvoice
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @vendor_invoice_no VARCHAR(50)  = JSON_VALUE(@jsonInput, '$.vendor_invoice_no');
    DECLARE @vendor_sno        INT          = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
    DECLARE @po_basic_sno      INT          = TRY_CAST(JSON_VALUE(@jsonInput, '$.po_basic_sno') AS INT);
    DECLARE @com_sno           INT          = TRY_CAST(JSON_VALUE(@jsonInput, '$.com_sno') AS INT);
    DECLARE @div_sno           INT          = TRY_CAST(JSON_VALUE(@jsonInput, '$.div_sno') AS INT);
    DECLARE @brn_sno           INT          = TRY_CAST(JSON_VALUE(@jsonInput, '$.brn_sno') AS INT);
    DECLARE @dept_sno          INT          = TRY_CAST(JSON_VALUE(@jsonInput, '$.dept_sno') AS INT);
    DECLARE @invoice_date      DATE         = TRY_CAST(JSON_VALUE(@jsonInput, '$.invoice_date') AS DATE);
    DECLARE @due_date          DATE         = TRY_CAST(JSON_VALUE(@jsonInput, '$.due_date') AS DATE);
    DECLARE @invoice_amount    DECIMAL(18,2)= TRY_CAST(JSON_VALUE(@jsonInput, '$.invoice_amount') AS DECIMAL(18,2));
    DECLARE @invoice_file_url  NVARCHAR(500)= JSON_VALUE(@jsonInput, '$.invoice_file_url');
    DECLARE @invoice_type      VARCHAR(20)  = ISNULL(JSON_VALUE(@jsonInput, '$.invoice_type'), 'MATERIAL');
    DECLARE @source_type       VARCHAR(20)  = ISNULL(JSON_VALUE(@jsonInput, '$.source_type'), 'STANDARD');
    DECLARE @remarks           VARCHAR(500) = JSON_VALUE(@jsonInput, '$.remarks');
    DECLARE @created_by        VARCHAR(20)  = JSON_VALUE(@jsonInput, '$.created_by');

    IF @vendor_sno IS NULL OR @invoice_amount IS NULL OR @created_by IS NULL
    BEGIN
        RAISERROR('vendor_sno, invoice_amount and created_by are required.', 16, 1);
        RETURN;
    END

    IF @po_basic_sno IS NULL AND @source_type <> 'RETROSPECTIVE'
    BEGIN
        RAISERROR('po_basic_sno is required unless source_type is RETROSPECTIVE.', 16, 1);
        RETURN;
    END

    DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
    DECLARE @seq  INT;
    SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(invoice_no, 6) AS INT)), 0) + 1
    FROM dbo.invoice_info WITH (UPDLOCK, HOLDLOCK)
    WHERE invoice_no LIKE 'INV-' + @year + '-%';
    DECLARE @invoice_no VARCHAR(30) = 'INV-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

    INSERT INTO dbo.invoice_info (
        invoice_no, vendor_invoice_no, vendor_sno, po_basic_sno, com_sno, div_sno, brn_sno, dept_sno,
        invoice_date, due_date, invoice_amount, invoice_file_url, invoice_type, source_type,
        match_status, remarks, is_active, created_by, created_date
    )
    VALUES (
        @invoice_no, @vendor_invoice_no, @vendor_sno, @po_basic_sno, @com_sno, @div_sno, @brn_sno, @dept_sno,
        @invoice_date, @due_date, @invoice_amount, @invoice_file_url, @invoice_type, @source_type,
        'Pending', @remarks, 'Y', @created_by, GETDATE()
    );

    DECLARE @invoice_sno INT = SCOPE_IDENTITY();

    SELECT invoice_sno = @invoice_sno, invoice_no = @invoice_no, 'SUCCESS' AS result
    FROM dbo.invoice_info WHERE invoice_sno = @invoice_sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- sp_nt_CreateDispatchSlip (REPLACED)
-- @jsonInput: {
--   po_basic_sno, kyc_basic_info_sno,
--   dispatch_mode ('Transport' | 'Direct'), transport_sno, transport_name,
--   deliveries: [ { lr_no, invoice_no, invoice_date, qty, pieces, bundles,
--                   invoice_file_url }, ... ]
-- }
-- Mode rules:
--   Transport : a transporter (sno or name) is required and every delivery
--               must carry an lr_no.
--   Direct    : lr_no optional, but qty, pieces and bundles are compulsory
--               per delivery.
-- invoice_no + invoice_date stay compulsory in both modes.
-- ============================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateDispatchSlip
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @po_basic_sno       INT           = JSON_VALUE(@jsonInput, '$.po_basic_sno');
    DECLARE @kyc_basic_info_sno INT           = JSON_VALUE(@jsonInput, '$.kyc_basic_info_sno');
    DECLARE @transport_sno      INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.transport_sno') AS INT);
    DECLARE @transport_name     VARCHAR(255)  = JSON_VALUE(@jsonInput, '$.transport_name');
    DECLARE @dispatch_mode      VARCHAR(10)   = ISNULL(JSON_VALUE(@jsonInput, '$.dispatch_mode'), 'Transport');

    IF @po_basic_sno IS NULL OR @kyc_basic_info_sno IS NULL
    BEGIN
        RAISERROR('po_basic_sno and kyc_basic_info_sno are required.', 16, 1);
        RETURN;
    END

    IF @dispatch_mode NOT IN ('Transport', 'Direct')
    BEGIN
        RAISERROR('dispatch_mode must be Transport or Direct.', 16, 1);
        RETURN;
    END

    IF NOT EXISTS (
        SELECT 1 FROM dbo.po_request_info
        WHERE po_basic_sno = @po_basic_sno
          AND vendor_sno = @kyc_basic_info_sno
          AND is_active = 'Y'
          AND supplier_ack_status = 'Accepted'
    )
    BEGIN
        RAISERROR('PO must be accepted by this supplier before it can be dispatched.', 16, 1);
        RETURN;
    END

    -- Resolve the transporter from the master when an sno is supplied.
    IF @transport_sno IS NOT NULL
    BEGIN
        SELECT @transport_name = transport_name
        FROM dbo.nt_transport_master
        WHERE transport_sno = @transport_sno AND is_active = 'Y';

        IF @transport_name IS NULL
        BEGIN
            RAISERROR('Selected transporter was not found in the transporter master.', 16, 1);
            RETURN;
        END
    END

    IF @dispatch_mode = 'Transport' AND @transport_name IS NULL
    BEGIN
        RAISERROR('A transporter is required unless the dispatch is Direct.', 16, 1);
        RETURN;
    END

    IF @dispatch_mode = 'Direct'
        SET @transport_name = ISNULL(@transport_name, 'Direct / Self Delivery');

    DECLARE @deliveries TABLE (
        lr_no            VARCHAR(100),
        invoice_no       VARCHAR(100),
        invoice_date     DATE,
        qty              DECIMAL(18,2),
        pieces           INT,
        bundles          INT,
        invoice_file_url VARCHAR(500)
    );

    INSERT INTO @deliveries (lr_no, invoice_no, invoice_date, qty, pieces, bundles, invoice_file_url)
    SELECT NULLIF(LTRIM(RTRIM(lr_no)), ''), invoice_no, invoice_date, qty, pieces, bundles, invoice_file_url
    FROM OPENJSON(@jsonInput, '$.deliveries')
    WITH (
        lr_no            VARCHAR(100) '$.lr_no',
        invoice_no       VARCHAR(100) '$.invoice_no',
        invoice_date     DATE         '$.invoice_date',
        qty              DECIMAL(18,2)'$.qty',
        pieces           INT          '$.pieces',
        bundles          INT          '$.bundles',
        invoice_file_url VARCHAR(500) '$.invoice_file_url'
    );

    IF NOT EXISTS (SELECT 1 FROM @deliveries)
    BEGIN
        RAISERROR('At least one delivery is required.', 16, 1);
        RETURN;
    END

    IF EXISTS (SELECT 1 FROM @deliveries WHERE invoice_no IS NULL OR invoice_date IS NULL)
    BEGIN
        RAISERROR('Each delivery requires invoice_no and invoice_date.', 16, 1);
        RETURN;
    END

    IF @dispatch_mode = 'Transport' AND EXISTS (SELECT 1 FROM @deliveries WHERE lr_no IS NULL)
    BEGIN
        RAISERROR('Each delivery requires an LR no. when dispatching via a transporter.', 16, 1);
        RETURN;
    END

    IF @dispatch_mode = 'Direct' AND EXISTS (
        SELECT 1 FROM @deliveries WHERE qty IS NULL OR pieces IS NULL OR bundles IS NULL
    )
    BEGIN
        RAISERROR('Direct dispatch requires qty, pieces and bundles on every delivery.', 16, 1);
        RETURN;
    END

    DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
    DECLARE @seq  INT;

    SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(dispatch_slip_no, 6) AS INT)), 0) + 1
    FROM dbo.nt_dispatch_slip
    WHERE dispatch_slip_no LIKE 'DS-' + @year + '-%';

    DECLARE @dispatch_slip_no VARCHAR(30) = 'DS-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);
    DECLARE @dispatch_slip_sno INT;

    INSERT INTO dbo.nt_dispatch_slip (
        dispatch_slip_no, po_basic_sno, kyc_basic_info_sno,
        transport_sno, transport_name, dispatch_mode, status, created_at
    )
    VALUES (
        @dispatch_slip_no, @po_basic_sno, @kyc_basic_info_sno,
        @transport_sno, @transport_name, @dispatch_mode, 'Dispatched', GETDATE()
    );

    SET @dispatch_slip_sno = SCOPE_IDENTITY();

    INSERT INTO dbo.nt_dispatch_slip_delivery (
        dispatch_slip_sno, lr_no, invoice_no, invoice_date, qty, pieces, bundles, invoice_file_url, created_at
    )
    SELECT @dispatch_slip_sno, lr_no, invoice_no, invoice_date, qty, pieces, bundles, invoice_file_url, GETDATE()
    FROM @deliveries;

    SELECT dispatch_slip_sno, dispatch_slip_no, dispatch_mode, transport_sno, transport_name, status
    FROM dbo.nt_dispatch_slip
    WHERE dispatch_slip_sno = @dispatch_slip_sno;

    SELECT delivery_sno, lr_no, invoice_no
    FROM dbo.nt_dispatch_slip_delivery
    WHERE dispatch_slip_sno = @dispatch_slip_sno
    ORDER BY delivery_sno;
END;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── ITC 'No': move booked Input GST to expense ──────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_ReclassIneligibleITC
    @invoice_sno INT, @by VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @cg DECIMAL(18,2), @sg DECIMAL(18,2), @ig DECIMAL(18,2), @vendor INT, @com INT, @div INT, @brn INT, @dept INT, @dt DATE, @booked INT, @done INT, @vno VARCHAR(50);
    SELECT @cg = ISNULL(cgst_amount, 0), @sg = ISNULL(sgst_amount, 0), @ig = ISNULL(igst_amount, 0), @vendor = vendor_sno, @com = com_sno, @div = div_sno,
           @brn = brn_sno, @dept = dept_sno, @dt = ISNULL(invoice_date, CAST(GETDATE() AS DATE)), @booked = gst_journal_sno, @done = itc_reclass_journal_sno, @vno = vendor_invoice_no
    FROM dbo.invoice_info WHERE invoice_sno = @invoice_sno;
    IF @booked IS NULL OR @done IS NOT NULL OR (@cg + @sg + @ig) = 0 RETURN;

    DECLARE @h_exp INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'PURCHASE_EXPENSE'),
            @h_cg INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'INPUT_CGST'),
            @h_sg INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'INPUT_SGST'),
            @h_ig INT = (SELECT head_sno FROM dbo.acct_account_head WHERE system_key = 'INPUT_IGST'), @j INT;
    INSERT INTO dbo.acct_journal (journal_date, source_type, source_sno, narration, com_sno, div_sno, brn_sno, dept_sno, created_by)
    VALUES (@dt, 'INVOICE_ITC', @invoice_sno, N'ITC not available in GSTR-2B: invoice ' + ISNULL(@vno, N'') + N' GST to expense', @com, @div, @brn, @dept, @by);
    SET @j = SCOPE_IDENTITY();
    UPDATE dbo.acct_journal SET journal_no = 'JV-' + RIGHT('000000' + CAST(@j AS VARCHAR(6)), 6) WHERE journal_sno = @j;
    INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno) VALUES (@j, @h_exp, @cg + @sg + @ig, 0, @vendor);
    IF @cg > 0 INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno) VALUES (@j, @h_cg, 0, @cg, @vendor);
    IF @sg > 0 INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno) VALUES (@j, @h_sg, 0, @sg, @vendor);
    IF @ig > 0 INSERT INTO dbo.acct_journal_line (journal_sno, head_sno, debit, credit, vendor_sno) VALUES (@j, @h_ig, 0, @ig, @vendor);
    UPDATE dbo.invoice_info SET itc_reclass_journal_sno = @j WHERE invoice_sno = @invoice_sno;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ============================================================
-- PR Tracking — show the PO-approval stage and WHO everyone is, end to end.
-- Database : Non_trade_Dev (re-runnable; same objects exist in Non_Trade)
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
    SELECT po_basic_sno FROM dbo.po_request_info WHERE pr_basic_sno = @pr_basic_sno
    -- a PO merged into another PO is received (gate entry / GRN) under its main PO, so follow that one too
    UNION SELECT merged_into_po_sno FROM dbo.po_request_info WHERE pr_basic_sno = @pr_basic_sno AND merged_into_po_sno IS NOT NULL;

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
-- ── act on an unmatched row ─────────────────────────────────────────────────
-- confirm a supplier: adds the invoice to the books (RETROSPECTIVE, GST already per 2B, ITC status per 2B)
-- { row_sno, vendor_sno, confirmed_by }
CREATE OR ALTER PROCEDURE dbo.sp_nt_Gstr2bConfirmSupplier
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @row INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.row_sno') AS INT), @v INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT),
            @by VARCHAR(30) = JSON_VALUE(@jsonInput, '$.confirmed_by');
    IF @row IS NULL OR @v IS NULL OR @by IS NULL THROW 53610, 'row_sno, vendor_sno and confirmed_by are required.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.kyc_basic_info WHERE kyc_basic_info_sno = @v AND is_active = 'Y') THROW 53611, 'Supplier not found.', 1;

    DECLARE @status VARCHAR(10), @gstin VARCHAR(20), @ino NVARCHAR(100), @idate DATE, @ival DECIMAL(18,2), @tx DECIMAL(18,2), @ig DECIMAL(18,2), @cg DECIMAL(18,2),
            @sg DECIMAL(18,2), @itc VARCHAR(5), @com INT, @doc VARCHAR(4);
    SELECT @status = r.match_status, @gstin = r.supplier_gstin, @ino = r.invoice_no, @idate = r.invoice_date, @ival = r.invoice_value, @tx = r.taxable_value,
           @ig = r.igst, @cg = r.cgst, @sg = r.sgst, @itc = r.itc_available, @com = u.com_sno, @doc = r.doc_type
    FROM dbo.gstr2b_row r JOIN dbo.gstr2b_upload u ON u.upload_sno = r.upload_sno WHERE r.row_sno = @row;
    IF @status IS NULL THROW 53612, 'Row not found.', 1;
    IF @doc <> 'INV' THROW 53613, 'Only invoice rows can be added; credit/debit note rows are informational.', 1;
    IF @status NOT IN ('Unmatched', 'Mismatch') THROW 53614, 'This row is already matched, added or skipped.', 1;
    IF @status = 'Mismatch' THROW 53615, 'This invoice already exists in the books (amounts differ). Correct the books invoice instead of adding another.', 1;

    DECLARE @intra BIT = CASE WHEN @ig > 0 THEN 0 WHEN (@cg + @sg) > 0 THEN 1 ELSE NULL END,
            @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4)), @seq INT, @invno VARCHAR(30), @inv INT;

    BEGIN TRANSACTION;
    BEGIN TRY
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(invoice_no, 6) AS INT)), 0) + 1 FROM dbo.invoice_info WITH (UPDLOCK, HOLDLOCK) WHERE invoice_no LIKE 'INV-' + @year + '-%';
        SET @invno = 'INV-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

        INSERT INTO dbo.invoice_info (invoice_no, vendor_invoice_no, vendor_sno, com_sno, invoice_date, invoice_amount, invoice_type, source_type, match_status, remarks,
                                      is_active, created_by, created_date, supplier_gstin, taxable_value, cgst_amount, sgst_amount, igst_amount, is_intrastate, itc_status, gstr2b_row_sno)
        VALUES (@invno, LEFT(@ino, 50), @v, @com, @idate, @ival, 'MATERIAL', 'RETROSPECTIVE', 'Pending', 'Added from GSTR-2B',
                'Y', @by, GETDATE(), @gstin, @tx, @cg, @sg, @ig, @intra, CASE WHEN @itc = 'No' THEN 'Ineligible' ELSE 'Eligible' END, @row);
        SET @inv = SCOPE_IDENTITY();

        UPDATE dbo.gstr2b_row SET match_status = 'Added', books_invoice_sno = @inv, acted_by = @by, acted_at = GETDATE() WHERE row_sno = @row;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
    SELECT @inv AS invoice_sno, @invno AS invoice_no, 'Added' AS match_status;
END
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
-- ── 3. Purchase order (supplier quotation): approve (next approver = next stage whose condition is met) ──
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
                @transfer_to     VARCHAR(30)    = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.transfer_to_ecno'))), ''),
                @action          VARCHAR(30)    = LOWER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.action'))));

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

        -- sql/182: when a LATER stage of the workflow carries a condition, the next approver is the next stage whose condition is met
        -- (a stage whose rule is not met is skipped; a rule that cannot be evaluated keeps the stage) and none left means final approval.
        -- The workflow's own stages are used (the client's copy is only the fallback). A workflow with no conditions behaves as before.
        DECLARE @cond_json NVARCHAR(MAX) = (SELECT TOP 1 w.stage_order_json FROM dbo.workflow_stage w
                                            WHERE w.workflow_types_id = @workflow_types_id AND w.is_active = 'Y' ORDER BY w.stage_id DESC);
        IF @cond_json IS NULL OR ISJSON(@cond_json) = 0 SET @cond_json = @approval_stages;
        DECLARE @cond_cur INT = (SELECT MIN(CAST(j.[key] AS INT)) FROM OPENJSON(@cond_json) j WHERE JSON_VALUE(j.[value], '$.approver_ecno') = @stage_ecno);
        IF @cond_cur IS NOT NULL
           AND EXISTS (SELECT 1 FROM OPENJSON(@cond_json) j WHERE CAST(j.[key] AS INT) > @cond_cur AND JSON_QUERY(j.[value], '$.condition') IS NOT NULL)
        BEGIN
            DECLARE @cond_next INT = dbo.fn_approval_next_seq(@cond_json, @cond_cur, (SELECT context_json FROM dbo.fn_po_quotation_approval_context(@sq_basic_sno)));
            SELECT @next_approver = NULL, @next_condition = NULL;
            IF @cond_next IS NOT NULL
                SELECT @next_approver  = JSON_VALUE(j.[value], '$.approver_ecno'),
                       @next_condition = JSON_VALUE(j.[value], '$.approver_condition')
                FROM OPENJSON(@cond_json) j WHERE CAST(j.[key] AS INT) = @cond_next;
        END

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
                (SELECT bm.brn_mobile FROM dbo.branch_master bm WHERE bm.brn_sno = po.brn_sno) AS brn_mobile,
                (SELECT bm.brn_email  FROM dbo.branch_master bm WHERE bm.brn_sno = po.brn_sno) AS brn_email,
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
CREATE OR ALTER PROCEDURE dbo.sp_nt_ReleasePayment
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @vendor_sno     INT           = TRY_CAST(JSON_VALUE(@jsonInput, '$.vendor_sno') AS INT);
        DECLARE @payment_date   DATE          = TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_date') AS DATE);
        DECLARE @amount         DECIMAL(18,2) = TRY_CAST(JSON_VALUE(@jsonInput, '$.amount') AS DECIMAL(18,2));
        DECLARE @mode           VARCHAR(10)   = JSON_VALUE(@jsonInput, '$.mode');
        DECLARE @bank_account   VARCHAR(100)  = JSON_VALUE(@jsonInput, '$.bank_account');
        DECLARE @reference_no   VARCHAR(100)  = JSON_VALUE(@jsonInput, '$.reference_no');
        DECLARE @remarks        VARCHAR(500)  = JSON_VALUE(@jsonInput, '$.remarks');
        DECLARE @created_by     VARCHAR(20)   = JSON_VALUE(@jsonInput, '$.created_by');
        DECLARE @allocations    NVARCHAR(MAX) = JSON_QUERY(@jsonInput, '$.allocations');

        IF @vendor_sno IS NULL OR @amount IS NULL OR @mode IS NULL OR @created_by IS NULL OR @allocations IS NULL
            THROW 55001, 'vendor_sno, amount, mode, created_by and allocations are required.', 1;

        DECLARE @allocTable TABLE (invoice_alloc_sno INT, amount DECIMAL(18,2));
        INSERT INTO @allocTable (invoice_alloc_sno, amount)
        SELECT TRY_CAST(JSON_VALUE(value, '$.invoice_alloc_sno') AS INT), TRY_CAST(JSON_VALUE(value, '$.amount') AS DECIMAL(18,2))
        FROM OPENJSON(@allocations);

        IF NOT EXISTS (SELECT 1 FROM @allocTable)
            THROW 55002, 'At least one allocation is required.', 1;

        DECLARE @allocTotal DECIMAL(18,2);
        SELECT @allocTotal = SUM(amount) FROM @allocTable;
        IF ABS(ISNULL(@allocTotal, 0) - @amount) > 1.00
            THROW 55003, 'Allocation amounts must sum to the payment amount.', 1;

        -- Validate every bucket has enough un-paid release_amount left
        IF EXISTS (
            SELECT 1
            FROM @allocTable a
            JOIN dbo.invoice_allocation_details iad ON iad.invoice_alloc_sno = a.invoice_alloc_sno
            OUTER APPLY (
                SELECT paidSoFar = ISNULL(SUM(pad.amount), 0)
                FROM dbo.payment_allocation_details pad
                WHERE pad.invoice_alloc_sno = iad.invoice_alloc_sno
            ) paid
            WHERE a.amount > (iad.release_amount - paid.paidSoFar) + 0.01
        )
            THROW 55004, 'One or more allocations exceed their available (unpaid) release amount.', 1;

        DECLARE @year VARCHAR(4) = CAST(YEAR(GETDATE()) AS VARCHAR(4));
        DECLARE @seq  INT;
        SELECT @seq = ISNULL(MAX(TRY_CAST(RIGHT(payment_no, 6) AS INT)), 0) + 1
        FROM dbo.payment_info WITH (UPDLOCK, HOLDLOCK)
        WHERE payment_no LIKE 'PAY-' + @year + '-%';
        DECLARE @payment_no VARCHAR(30) = 'PAY-' + @year + '-' + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

        INSERT INTO dbo.payment_info (
            payment_no, vendor_sno, payment_date, amount, mode, bank_account, reference_no,
            status, remarks, is_active, created_by, created_date
        )
        VALUES (
            @payment_no, @vendor_sno, @payment_date, @amount, @mode, @bank_account, @reference_no,
            'Processed', @remarks, 'Y', @created_by, GETDATE()
        );

        DECLARE @payment_sno INT = SCOPE_IDENTITY();

        INSERT INTO dbo.payment_allocation_details (payment_sno, invoice_alloc_sno, amount, created_date)
        SELECT @payment_sno, invoice_alloc_sno, amount, GETDATE() FROM @allocTable;

        COMMIT TRANSACTION;

        SELECT @payment_sno AS payment_sno, @payment_no AS payment_no, 'SUCCESS' AS result;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
