Dev (Non_trade_Dev) -> prod (Non_Trade) STRUCTURE sync tooling, used 2026-11-12. Reads credentials from backend-stpl/.env (never prints them).
  node tmp/dev_to_prod_sync/diff_catalog.mjs   read-only: what differs (modules/tables/columns/constraints), prod refs to Non_trade_Dev
  node tmp/dev_to_prod_sync/preflight.mjs      read-only: data conditions that block steps (NOT NULL adds, dup keys, seeds)
  node tmp/dev_to_prod_sync/sync.mjs plan      builds batches + ROLLBACK into sql/backups (no prod writes)
  node tmp/dev_to_prod_sync/sync.mjs dry       one prod transaction, verify, smoke-test Get* procs, ROLLBACK
  node tmp/dev_to_prod_sync/sync.mjs commit    same, COMMIT only if verification is clean
Rewrites every Non_trade_Dev -> Non_Trade, keeps per-module QUOTED_IDENTIFIER/ANSI_NULLS, skips bk_* tables and prod-only legacy objects.
Hard-coded for 2026-11-12: the stock_type_master seed, the 5 expected ALTER COLUMNs, the service_agreement CHECK skips and the
sp_nt_ApproveSupplierQuotation forward_to/backward_to merge in sync.mjs -- re-check those before reusing. diff_catalog.mjs/lib.mjs
write to a scratchpad path (SCR) set at the top of lib.mjs.
