-- Rollback of payment_bank_sheet_replace_2026-12-08 on Non_Trade: switches the 14 new rows off and turns the 15 switched-off rows back on
-- with their old default flags (snapshot: payment_bank_master_before_replace_2026-12-08_Non_Trade.json). Run only against Non_Trade.
BEGIN TRAN;
UPDATE dbo.payment_bank_master SET is_active = 'N', is_default = 'N', modified_at = GETDATE(), modified_by = 'ROLLBACK_1208'
WHERE created_by = 'SHEET_REPLACE_1208' AND payment_bank_sno IN (1048, 1049, 1050, 1051, 1052, 1053, 1054, 1055, 1056, 1057, 1058, 1059, 1060, 1061);
UPDATE dbo.payment_bank_master SET is_active = 'Y', is_default = CASE WHEN payment_bank_sno IN (8, 1010, 1011, 1012, 1013, 1024, 1025, 1027, 1030, 1031, 1033) THEN 'Y' ELSE 'N' END, modified_at = GETDATE(), modified_by = 'ROLLBACK_1208'
WHERE modified_by = 'REPLACE_1208' AND payment_bank_sno IN (8, 1010, 1011, 1012, 1013, 1024, 1025, 1026, 1027, 1028, 1029, 1030, 1031, 1032, 1033);
COMMIT;
GO
