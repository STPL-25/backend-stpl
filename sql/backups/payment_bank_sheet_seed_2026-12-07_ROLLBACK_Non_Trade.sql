-- Rollback of payment_bank_sheet_seed_2026-12-07 on Non_Trade (production): switches the 10 seeded Payment Bank accounts off (soft delete, the app's own way).
-- Run only against Non_Trade. Pre-existing rows (sno 1, 2, 8, 1010-1013) are not touched.
UPDATE dbo.payment_bank_master
SET is_active = 'N', is_default = 'N', modified_at = GETDATE(), modified_by = 'ROLLBACK_1207'
WHERE created_by = 'SEED_SHEET_1207' AND payment_bank_sno IN (1024, 1025, 1026, 1027, 1028, 1029, 1030, 1031, 1032, 1033);
GO
