-- ROLLBACK for payment_terms_seed_2026-11-18_import.mjs (NOT executed).
-- Target: database Non_Trade (production). The copy ADDED 5 rows (sno 2-6: NET45, NET60, ADV100, ADV50, ONDEL);
-- the existing NET30 row (sno 1) was not touched. payment_terms_master has no foreign keys, but quotations / POs may store the
-- chosen term as text or an id - check nothing in prod uses terms 2-6 before running. Dev stays untouched.
-- Verify DB_NAME() = 'Non_Trade' first.
USE Non_Trade;
BEGIN TRAN;
  DELETE FROM dbo.payment_terms_master WHERE payment_terms_sno IN (2, 3, 4, 5, 6) AND payment_terms_code IN ('NET45', 'NET60', 'ADV100', 'ADV50', 'ONDEL');
  DBCC CHECKIDENT ('dbo.payment_terms_master', RESEED, 1);
  SELECT payment_terms_sno, payment_terms_code FROM dbo.payment_terms_master;
COMMIT;
