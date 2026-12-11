Dev (Non_trade_Dev) -> prod (Non_Trade) STRUCTURE sync tooling, used 2026-12-08 (copy of ../dev_to_prod_sync from 2026-11-12, adapted).
Reads credentials from backend-stpl/.env (never prints them). Scratch output goes to SCR at the top of lib.mjs / diff_catalog.mjs.
  node diff_catalog.mjs          read-only: what differs (modules/tables/columns/constraints), prod refs to Non_trade_Dev
  node preflight.mjs             read-only: data conditions that block steps (NOT NULL adds, dup keys)
  [SEEDS=hsn,cond,screens] node sync.mjs plan|dry|commit
                                 plan = batches + ROLLBACK into sql/backups (no prod writes); dry = one prod tx, verify, smoke-test, ROLLBACK;
                                 commit = same, COMMIT only if verification is clean
Hard-coded for 2026-12-08 in sync.mjs -- re-check before reusing:
  KEEP_PROD   6 procs that differ from Dev only by the Dev-only 'Non-Regular' -> 'Asset' rename (sql/176) + sp_nt_SyncGrnInvoicesToPayables (grn 111, prod-only)
  RENAME_BACK sp_nt_GetInventoryItems: Dev text (grn 98) with NOT IN ('Asset', ...) put back to 'Non-Regular'
  sp_nt_ApproveSupplierQuotation keeps prod's forward_to/backward_to hotfix (anchor regex)
  drop + re-create UX_payment_info_advance_stage (Dev's narrower filter, sql/179)
  skipped: service_agreement status / notify_days CHECKs (prod superset), UX_nt_user_permissions_json_nonstaff_user (ED001/IA001 dup rows)
  SEEDS: hsn = all Dev hsn_master rows; cond = approval_condition_field by entity_type+field_key; screens = active Dev screens prod lacks
2026-12-08 commit used SEEDS=hsn only. Rollback: sql/backups/dev_to_non_trade_sync_2026-12-08_ROLLBACK.sql (+ _batches.json = exact SQL applied).
Full backup taken first: E:\Program Files\Microsoft SQL Server\MSSQL16.MSSQLSERVER\MSSQL\Backup\Non_Trade_pre_sync_2026-12-08.bak (on the DB server).
