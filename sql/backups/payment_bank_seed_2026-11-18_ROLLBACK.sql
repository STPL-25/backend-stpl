-- ROLLBACK for payment_bank_seed_2026-11-18_import.mjs (NOT executed).
-- Target: database Non_Trade (production). payment_bank_master was EMPTY before the copy (4 rows added: sno 1, 2, 8, 1010).
-- Run only if no payment batch / bank event in prod references these banks yet (payment_batch, payment_bank_event,
-- payment_file_creation_no ... carry payment_bank_sno). Dev stays untouched. Verify DB_NAME() = 'Non_Trade' first.
USE Non_Trade;
BEGIN TRAN;
  DELETE FROM dbo.payment_bank_master WHERE payment_bank_sno IN (1, 2, 8, 1010);
  DBCC CHECKIDENT ('dbo.payment_bank_master', RESEED, 0);
  SELECT COUNT(*) remaining FROM dbo.payment_bank_master;
COMMIT;
