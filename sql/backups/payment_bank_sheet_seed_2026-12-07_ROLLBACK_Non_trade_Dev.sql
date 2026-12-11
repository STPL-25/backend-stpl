-- Rollback of payment_bank_sheet_seed_2026-12-07 on Non_trade_Dev: switches the 11 seeded Payment Bank accounts off (soft delete, the app's own way).
-- Run only against Non_trade_Dev. The 4 pre-existing dummy rows (sno 1, 2, 8, 1010) are not touched.
UPDATE dbo.payment_bank_master
SET is_active = 'N', is_default = 'N', modified_at = GETDATE(), modified_by = 'ROLLBACK_1207'
WHERE created_by = 'SEED_SHEET_1207' AND payment_bank_sno IN (1033, 1034, 1035, 1036, 1037, 1038, 1039, 1040, 1041, 1042, 1043);
GO
