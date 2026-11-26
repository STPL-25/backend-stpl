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
