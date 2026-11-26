-- ROLLBACK for tds_account_head_seed_2026-11-18_import.mjs (NOT executed).
-- Target: database Non_Trade (production). Both tables were EMPTY before the copy.
-- Run only if nothing in production references these rows yet: product_master.account_head_sno,
-- subcategory_master.subcat_account_head_sno, acct_journal_line.head_sno, tds_deduction / invoice rows that
-- carry a tds_section_sno. If any exist, the FKs below will stop the delete - clear those references first.
-- Dev stays untouched. Verify DB_NAME() = 'Non_Trade' before running.
USE Non_Trade;
BEGIN TRAN;
  -- children first: the self-referencing FK FK_acct_head_parent needs parents last, so null the parent links
  UPDATE dbo.acct_account_head SET parent_head_sno = NULL;
  DELETE FROM dbo.acct_account_head;
  DELETE FROM dbo.tds_section_master;
  DBCC CHECKIDENT ('dbo.acct_account_head', RESEED, 0);
  DBCC CHECKIDENT ('dbo.tds_section_master', RESEED, 0);
  SELECT (SELECT COUNT(*) FROM dbo.acct_account_head) heads, (SELECT COUNT(*) FROM dbo.tds_section_master) tds;
COMMIT;
