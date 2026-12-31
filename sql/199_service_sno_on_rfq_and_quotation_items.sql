-- 199 - service_sno column on rfq_item, rfq_response_item, supplier_quotation_items.
-- A service line has prod_sno NULL; its identity lived only in pr_item_details.service_sno (reached via pr_item_sno), so the
-- RFQ / quotation tables looked empty for it. This adds the column, backfills it, and keeps it filled by a trigger so every
-- insert path (RFQ, quotation, approver edit, vendor-driven, "added at quotation") is covered without patching each procedure.
-- Re-runnable.

IF COL_LENGTH('dbo.rfq_item','service_sno') IS NULL ALTER TABLE dbo.rfq_item ADD service_sno INT NULL;
GO
IF COL_LENGTH('dbo.rfq_response_item','service_sno') IS NULL ALTER TABLE dbo.rfq_response_item ADD service_sno INT NULL;
GO
IF COL_LENGTH('dbo.supplier_quotation_items','service_sno') IS NULL ALTER TABLE dbo.supplier_quotation_items ADD service_sno INT NULL;
GO

UPDATE x SET x.service_sno = p.service_sno FROM dbo.rfq_item x JOIN dbo.pr_item_details p ON p.pr_item_sno = x.pr_item_sno
 WHERE x.service_sno IS NULL AND p.service_sno IS NOT NULL;
UPDATE x SET x.service_sno = p.service_sno FROM dbo.rfq_response_item x JOIN dbo.pr_item_details p ON p.pr_item_sno = x.pr_item_sno
 WHERE x.service_sno IS NULL AND p.service_sno IS NOT NULL;
UPDATE x SET x.service_sno = p.service_sno FROM dbo.supplier_quotation_items x JOIN dbo.pr_item_details p ON p.pr_item_sno = x.pr_item_sno
 WHERE x.service_sno IS NULL AND p.service_sno IS NOT NULL;
GO

CREATE OR ALTER TRIGGER dbo.trg_rfq_item_service_sno ON dbo.rfq_item AFTER INSERT, UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF TRIGGER_NESTLEVEL(@@PROCID) > 1 RETURN;
    UPDATE x SET x.service_sno = p.service_sno
      FROM dbo.rfq_item x JOIN inserted i ON i.rfq_item_sno = x.rfq_item_sno
      JOIN dbo.pr_item_details p ON p.pr_item_sno = x.pr_item_sno
     WHERE x.service_sno IS NULL AND p.service_sno IS NOT NULL;
END
GO
CREATE OR ALTER TRIGGER dbo.trg_rfq_response_item_service_sno ON dbo.rfq_response_item AFTER INSERT, UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF TRIGGER_NESTLEVEL(@@PROCID) > 1 RETURN;
    UPDATE x SET x.service_sno = p.service_sno
      FROM dbo.rfq_response_item x JOIN inserted i ON i.rfq_response_item_sno = x.rfq_response_item_sno
      JOIN dbo.pr_item_details p ON p.pr_item_sno = x.pr_item_sno
     WHERE x.service_sno IS NULL AND p.service_sno IS NOT NULL;
END
GO
CREATE OR ALTER TRIGGER dbo.trg_supplier_quotation_items_service_sno ON dbo.supplier_quotation_items AFTER INSERT, UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF TRIGGER_NESTLEVEL(@@PROCID) > 1 RETURN;
    UPDATE x SET x.service_sno = p.service_sno
      FROM dbo.supplier_quotation_items x JOIN inserted i ON i.sq_item_sno = x.sq_item_sno
      JOIN dbo.pr_item_details p ON p.pr_item_sno = x.pr_item_sno
     WHERE x.service_sno IS NULL AND p.service_sno IS NOT NULL;
END
GO
