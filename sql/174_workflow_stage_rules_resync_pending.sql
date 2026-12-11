-- ============================================================
-- 174: Editing a workflow stage's RULES must reach the PRs / Payments already waiting in it.
-- Database: Non_trade_Dev (then Non_Trade after approval). Re-runnable.
-- Rollback: sql/backups/174_ROLLBACK_<db>.sql (written by sql/_apply_174.mjs: the trigger as it was, DROP of the new proc,
--           and the old stage snapshots of every item this changed).
--
-- Problem (user report 2026-11-30): approver IA001 - "can forward and can send back are Yes in the workflow, but the PR
--   approval screen does not show them".
--   A PR / Payment runs by the stage SNAPSHOT taken when it was raised (approval_instance.stages_json). sql/115 + 145 + 167
--   re-point that snapshot when WHO approves or the ORDER changes, but deliberately left stage properties alone
--   ("escalation hours, can_forward, ... are NOT pushed into pending items"). So PR26270054, raised while IA001's stage had
--   can_backward = 'N', kept 'N' after the workflow was changed to 'Y' - Send back never appeared.
--
-- Now: sp_nt_SyncPendingStageRules copies the workflow's current stage JSON (can_forward, can_backward, can_edit_data,
--   escalation_hours, alternates, condition, stage name ...) into every PENDING item of that workflow whose people and order
--   are unchanged (when they changed, sp_nt_ResyncPendingApprovalChains already re-bases the item on the new flow).
--   The trigger calls it after every workflow edit. current_seq / current_since / the action log are not touched.
--   Run by hand:  EXEC dbo.sp_nt_SyncPendingStageRules @wf = NULL, @return_rows = 1;   (NULL = every workflow)
--
-- Note: "Forward" still needs a LATER stage to forward to; a one-stage workflow shows no Forward button however
--   can_forward is set (the PR approval screen now says so).
-- ============================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_SyncPendingStageRules
    @wf          INT = NULL,     -- NULL = every workflow
    @return_rows BIT = 0         -- 1 = return what changed (manual run); keep 0 when called from a trigger
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #t (inst INT PRIMARY KEY, etype VARCHAR(40) COLLATE DATABASE_DEFAULT, eid INT, wf INT, cur INT,
                     old_json NVARCHAR(MAX), new_json NVARCHAR(MAX));

    INSERT INTO #t (inst, etype, eid, wf, cur, old_json, new_json)
    SELECT ai.instance_id, ai.entity_type, ai.entity_ref_id, ai.workflow_types_id, ai.current_seq, ai.stages_json, ws.stage_order_json
    FROM dbo.approval_instance ai
    CROSS APPLY (SELECT TOP 1 w.stage_order_json FROM dbo.workflow_stage w
                 WHERE w.workflow_types_id = ai.workflow_types_id AND w.is_active = 'Y' AND ISJSON(w.stage_order_json) = 1
                 ORDER BY w.stage_id) ws
    WHERE ai.status = 'P' AND ai.current_seq IS NOT NULL AND ISJSON(ai.stages_json) = 1
      AND (@wf IS NULL OR ai.workflow_types_id = @wf)
      AND ai.stages_json <> ws.stage_order_json;

    -- only when the people and their order are the same (a different chain is the re-basing procedure's business),
    -- and never when the workflow has an unnamed stage
    DELETE t FROM #t t
    WHERE EXISTS (SELECT 1 FROM OPENJSON(t.new_json) j WHERE NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.approver_ecno'))), '') IS NULL)
       OR ISNULL((SELECT STRING_AGG(ISNULL(NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.approver_ecno'))), ''), ''), '|') WITHIN GROUP (ORDER BY CAST(j.[key] AS INT))
                  FROM OPENJSON(t.old_json) j), '')
       <> ISNULL((SELECT STRING_AGG(ISNULL(NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.approver_ecno'))), ''), ''), '|') WITHIN GROUP (ORDER BY CAST(j.[key] AS INT))
                  FROM OPENJSON(t.new_json) j), '');

    IF @return_rows = 1
        SELECT t.etype AS entity_type, t.eid AS entity_id, t.wf AS workflow_types_id, t.cur AS current_seq,
               JSON_VALUE(t.old_json, '$[0].can_forward') AS was_can_forward, JSON_VALUE(t.new_json, '$[0].can_forward') AS now_can_forward,
               JSON_VALUE(t.old_json, '$[0].can_backward') AS was_can_backward, JSON_VALUE(t.new_json, '$[0].can_backward') AS now_can_backward,
               t.inst AS instance_id
        FROM #t t ORDER BY t.etype, t.eid;

    UPDATE ai SET stages_json = t.new_json, updated_at = GETDATE()
    FROM dbo.approval_instance ai JOIN #t t ON t.inst = ai.instance_id;

    DROP TABLE #t;
END;
GO

-- the trigger: swaps + re-basing (sql/167) + the stage-rules sync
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
            -- same people in the same order, but the stage RULES were edited (can forward / send back / edit, cut-off hours, alternates, conditions)
            EXEC dbo.sp_nt_SyncPendingStageRules @wf = @wf, @return_rows = 0;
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
