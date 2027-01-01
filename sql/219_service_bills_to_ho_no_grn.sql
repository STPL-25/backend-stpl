-- ============================================================
-- 219_service_bills_to_ho_no_grn.sql
--
-- Service PO bills no longer need a Service GRN:
--   invoice upload -> Service PO approval -> Send Bills to HO -> Receive Bills -> Payment
--
-- 1. sp_nt_SyncServicePoInvoicesToPayables: GRN gate (sql/140) removed; new bills start as ho_status 'To send'.
-- 2. sp_nt_GetBillsToSend: also posts approved service invoices, so they appear without opening Payment first.
-- 3. 'Service GRN' screen hidden (is_active = 'N'); its tables and history stay.
-- Needs grn-service/sql/116 (bill dispatch). Bills already on the Payment list are left as they are.
-- Re-runnable.  Rollback: sql/backups/service_bills_to_ho_2027-01-01_ROLLBACK.sql
-- ============================================================
IF COL_LENGTH('dbo.invoice_info', 'ho_status') IS NULL OR OBJECT_ID('dbo.sp_nt_GetBillsToSend') IS NULL
    THROW 56470, 'Apply grn-service/sql/116_bill_dispatch_to_ho.sql first.', 1;
GO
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
      -- sql/219: no Service GRN gate. The cycle is approved (GENERATED); HO receipt is what holds the payment.
      -- a split cycle whose supplier can't be told apart can't be attributed to one PO
      AND (si.po_basic_sno IS NOT NULL OR cvm.po_basic_sno IS NOT NULL
           OR (SELECT COUNT(*) FROM dbo.service_po_cycle_vendor z WHERE z.cycle_sno = si.cycle_sno) <= 1);

    IF NOT EXISTS (SELECT 1 FROM @cand) RETURN;

    -- sql/219: a service bill goes Send Bills to HO -> Receive Bills -> Payment (blank / future setting = HO flow off)
    DECLARE @ho VARCHAR(10) = CASE WHEN EXISTS (SELECT 1 FROM dbo.nt_payment_run_setting WHERE setting_key = 'BILL_HO_RECEIPT_FROM'
                                                AND TRY_CAST(NULLIF(LTRIM(RTRIM(setting_value)), '') AS DATE) <= CAST(GETDATE() AS DATE))
                                   THEN 'To send' END;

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
                FROM dbo.invoice_info WITH (UPDLOCK, HOLDLOCK) WHERE invoice_no LIKE dbo.fn_nt_DocPrefix('INV', GETDATE()) + '%';
                SET @invno = dbo.fn_nt_DocPrefix('INV', GETDATE()) + RIGHT('000000' + CAST(@seq AS VARCHAR(6)), 6);

                INSERT dbo.invoice_info (invoice_no, vendor_invoice_no, vendor_sno, po_basic_sno, com_sno, div_sno, brn_sno, dept_sno,
                                         invoice_date, invoice_amount, invoice_file_url, invoice_type, source_type, match_status,
                                         net_payable, remarks, is_active, created_by, created_date, ho_status)
                VALUES (@invno, @vno, @vendor, @po, @com, @div, @brn, @dept, @idate, @amt, @url, 'SERVICE', 'STANDARD', 'Matched',
                        @amt, @rem, 'Y', @by, GETDATE(), @ho);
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
    END CATCH
    BEGIN TRY
        EXEC dbo.sp_nt_SyncServicePoInvoicesToPayables;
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
                        dbo.fn_nt_GrnLabel(gx.created_date, gx.grn_no) AS grn_label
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
UPDATE dbo.screens SET is_active = 'N' WHERE comp = 'ServiceGrnPage';
GO
