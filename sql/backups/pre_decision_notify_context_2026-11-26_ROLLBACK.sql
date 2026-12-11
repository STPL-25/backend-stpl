-- Rollback for sql/169_decision_notify_context.sql: the migration only adds one read-only procedure,
-- so undoing it is dropping that procedure. No tables, columns or data were touched.
-- (The Node services call it best-effort: without it they log once and send no decision notices;
--  approvals themselves are unaffected.)
IF OBJECT_ID('dbo.sp_nt_GetDecisionNotifyContext', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_nt_GetDecisionNotifyContext;
