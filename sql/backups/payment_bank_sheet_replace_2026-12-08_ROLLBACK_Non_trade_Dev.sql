-- Rollback of payment_bank_sheet_replace_2026-12-08 on Non_trade_Dev: switches the 12 new rows off and turns the 15 switched-off rows back on
-- with their old default flags (snapshot: payment_bank_master_before_replace_2026-12-08_Non_trade_Dev.json). Run only against Non_trade_Dev.
BEGIN TRAN;
UPDATE dbo.payment_bank_master SET is_active = 'N', is_default = 'N', modified_at = GETDATE(), modified_by = 'ROLLBACK_1208'
WHERE created_by = 'SHEET_REPLACE_1208' AND payment_bank_sno IN (1056, 1057, 1058, 1059, 1060, 1061, 1062, 1063, 1064, 1065, 1066, 1067);
UPDATE dbo.payment_bank_master SET is_active = 'Y', is_default = CASE WHEN payment_bank_sno IN (1, 2, 8, 1010, 1033, 1034, 1036, 1041, 1042, 1043) THEN 'Y' ELSE 'N' END, modified_at = GETDATE(), modified_by = 'ROLLBACK_1208'
WHERE modified_by = 'REPLACE_1208' AND payment_bank_sno IN (1, 2, 8, 1010, 1033, 1034, 1035, 1036, 1037, 1038, 1039, 1040, 1041, 1042, 1043);
COMMIT;
GO
