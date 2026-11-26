-- ROLLBACK for stock_type_seed_2026-11-21_import.mjs (NOT executed unless noted in the project memory).
-- Target: database Non_Trade (production). The copy ADDED 4 custom rows (sno 4-7: Component, Spare part, Consumable,
-- Non-durable goods); the 3 built-in rows (Regular, Non-Regular, Perishable) were not touched. Dev stays untouched.
-- subcategory_master.subcat_stock_type has an FK to stock_type_master.stock_type_name, so this script REFUSES to run
-- if any sub category (active or not) already uses one of the 4 types - move those sub categories to another type first.
-- Verify DB_NAME() = 'Non_Trade' first.
USE Non_Trade;
BEGIN TRAN;
  IF EXISTS (SELECT 1 FROM dbo.subcategory_master WHERE subcat_stock_type IN ('Component', 'Spare part', 'Consumable', 'Non-durable goods'))
  BEGIN
    ROLLBACK;
    THROW 50001, 'A sub category already uses one of the seeded stock types - not removing them.', 1;
  END;
  DELETE FROM dbo.stock_type_master
  WHERE stock_type_sno IN (4, 5, 6, 7) AND is_system = 'N'
    AND stock_type_name IN ('Component', 'Spare part', 'Consumable', 'Non-durable goods');
  DBCC CHECKIDENT ('dbo.stock_type_master', RESEED, 3);
  SELECT stock_type_sno, stock_type_name FROM dbo.stock_type_master ORDER BY stock_type_sno;
COMMIT;
