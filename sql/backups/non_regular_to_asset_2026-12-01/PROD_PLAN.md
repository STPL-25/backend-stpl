# Prod (`Non_Trade`) plan for the Non-Regular -> Asset rename

Status 2026-12-01: **Dev is renamed (sql/176 applied). Prod is untouched.** Everything below on prod was read with SELECTs only.

## Finding that changes the plan

On prod the "Non-Regular" type is not holding assets. Its only sub category is **Pulse** (category Groceries, 115 products):

| What | Count |
|---|---|
| Products under it | 115 rows, 100 distinct names |
| Look like durable goods | ~7: Pressure Cooker, Foldable Table, Iron box, Television, Fridge, Dell Lattitude 1400, moto mobile (plus "Test 1" x16) |
| Everything else | dal, sugar, oils, masalas, tea, salt, soap, biscuits ... (consumables) |
| Issued lines (what the Asset Management register shows) | 308 (258 kg, 37 pieces, 13 litres) |
| of those, a durable item | 1 line (Pressure Cooker, 50) |
| Return / service requests raised | 0 (`nt_asset_requests` is empty) |

So on prod, Non-Regular means "buy per PR, skip Store Requisition, issue straight from GRN" for the canteen. It does **not** mean "asset".
The Asset Management register and the dashboard's asset value already count those consumables as assets today; nobody has noticed
because no return/service request has been raised. A straight rename would put the word "Asset" on dal, sugar and oil
(type, sub category, dashboard pill, register pill).

Dev only looked fine because its single Non-Regular sub category is test data (FREIGHT A/C, 40 products).

## What prod looks like (so any path can be built safely)
- `stock_type_master`: same 7 rows as Dev; `FK_subcategory_stock_type` ON UPDATE CASCADE present; no triggers; no CHECK on the type.
- The 7 procedures with the literal exist, with the same literal counts as Dev (7,2,1,1,5,1,1).
- 6 of 7 are byte-identical to Dev once `Non_trade_Dev` -> `Non_Trade` is applied. **`sp_nt_GetInventoryItems` is an older version** on prod
  (grn `sql/98` is not applied there), so any prod change must patch prod's own text (saved in `prod_before/`), never copy Dev's.
- Quiet flow: last Auto-GRN request 2026-11-18, 11 user sessions open when checked. 211 old `purpose` texts say "non-regular item" (history, leave).
- Mechanics for any prod change: one transaction, `SET LOCK_TIMEOUT 15000`, dry-run (ROLLBACK) first, in-tx read-only comparisons (asset register,
  tags, inventory, dashboard), COMMIT only if clean. **No write-path tests on prod** (they burn identity values even when rolled back).
- Apply order: rename/split migration first, grn `sql/98` afterwards. `sql/98` still contains `'Non-Regular'`; edit it to the new name(s) before it
  is ever applied, or it silently reverts the change.

## Hazard right now
Dev's 7 procedures now say `'Asset'`. A Dev -> prod sync of those procedures **before** prod is changed would make prod's auto-issue stop
creating requests for Non-Regular items (silent), and empty the asset register. Do not sync them until a path below is chosen.

## Options

**A. Revert Dev, keep the name Non-Regular everywhere.** Run `ROLLBACK.sql` (tested). No prod work. The register still lists consumables as assets.

**B. Split the two meanings (recommended).** Keep `Non-Regular` = direct issue off GRN (the canteen behaviour). Add a separate built-in type `Asset`
that also issues directly but is the only one the Asset Management register, asset requests and the dashboard's asset value look at.
1. Dev: run `ROLLBACK.sql`, then one new migration (177) applied to Dev and prod alike: insert the `Asset` type (system row); patch the procs —
   auto-issue `IN ('Non-Regular','Asset','Perishable')` (2 places), inventory exclusion adds `'Asset'`, asset register / asset request / dashboard
   asset block compare `= 'Asset'`, dashboard stock-type ordering adds `'Asset'`. Prod text patched from `prod_before/`.
2. Web + mobile: Asset Management wording says "Asset"; colour map gets both types.
3. Your data step on prod: create a sub category for durables (e.g. "Appliances & Equipment", type Asset) and re-file the 7 durable products into it;
   consider renaming "Pulse" to "Groceries". Until then the register is empty. The 307 consumable lines leave the register and the dashboard's
   asset value (a correction, tell the store team).

**C. Straight rename on prod anyway.** Technically ready (6 procs + prod's own GetInventoryItems patched, same method as Dev). Not recommended: it
labels groceries as assets and entrenches the mix-up.

Artifacts: `prod_before/*.before.sql` (prod's live definitions as of 2026-12-01), `ROLLBACK.sql` (Dev), `verify_in_rolled_back_tx.mjs` (Dev harness).
