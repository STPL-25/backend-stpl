-- Rollback for bank_file_format_seed_2026-11-12 (Dev -> Non_Trade, prod).
-- Before the import both tables were EMPTY in Non_Trade, so undoing it = removing exactly these rows.
-- Run on Non_Trade ONLY. Child rows first (FK). payment_bank_master.file_format_sno must not point at format 1
-- (it was 0 rows in prod when imported); if a Payment Bank now uses it, set that bank's file_format_sno to NULL first.
USE Non_Trade;
BEGIN TRAN;
DELETE FROM dbo.bank_file_format_column WHERE format_sno = 1;   -- 28 rows
DELETE FROM dbo.bank_file_format        WHERE format_sno = 1;   -- 1 row
-- reseed so the next format gets sno 1 again
DBCC CHECKIDENT ('dbo.bank_file_format', RESEED, 0);
DBCC CHECKIDENT ('dbo.bank_file_format_column', RESEED, 0);
COMMIT;
