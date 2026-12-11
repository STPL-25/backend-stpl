-- ROLLBACK for sql/189_pr_tracking_access_check.sql (2026-12-07).
-- Drops the new access-check procedure. Nothing else was changed by 189.
-- Roll back the Node change first (PRTracking controller/route/service/repository + the join-pr-track socket handler in index.js),
-- otherwise getTimeline answers 500 because the procedure it calls no longer exists.
IF OBJECT_ID('dbo.sp_nt_CanViewPRTracking', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_nt_CanViewPRTracking;
GO
