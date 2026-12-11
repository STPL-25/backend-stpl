-- ============================================================
-- Screen: "PDF Extraction" + access for KTM1148.
-- Database : Non_trade_Dev (the .env of this checkout)
--
-- Frontend: nt-frontend-stpl/src/Application/PdfExtraction (PdfExtractionPage), registered in ComponentsDatas/ComponentDatas.tsx
-- under the key PdfExtractionPage. The page reads the PDF IN THE BROWSER (pdf.js) and uploads nothing, so there is no endpoint and no
-- procedure behind it: this file only puts the screen in the menu and hands it to one person. SideBar.tsx builds the menu from
-- screens.comp / comp_img (a lucide-react icon name) / group_id, so the comp here MUST match the key in ComponentDatas.tsx.
--
-- Where it sits: group 11 "Accounts and Payment", after Journals (display_order 7) — the PDFs people read are mostly invoices and
-- bank / GST statements. Moving it is a one-field change on the Screen Master (group_id / display_order); permissions are keyed on
-- screen_id, so nobody's access changes when it moves. The group keeps its place in the menu: a group sits where its LOWEST
-- display_order screen is (see sql/163), and this one is the highest.
--
-- It is a viewing tool with nothing to create, edit or delete, so View (2) is the only permission that means anything on it.
-- The Role Permissions matrix lists the screen by itself (sp_get_screen_groups_with_screens reads dbo.screens), so everyone else is
-- granted through that screen — a menu / permission change for other people is not made silently here.
--
-- Access for KTM1148 goes through the existing sp_nt_GrantScreenToUser (idempotent: ALREADY_GRANTED on a re-run). Unlike the older
-- screen scripts this one FAILS if KTM1148 has no active permissions row, instead of quietly granting nothing.
--
-- Re-runnable. Rollback: sql/backups/pdf_extraction_screen_2026-12-07_ROLLBACK.sql. Verify: node sql/_verify_190.mjs (always rolled back).
-- ============================================================

IF NOT EXISTS (SELECT 1 FROM dbo.screens WHERE comp = 'PdfExtractionPage')
    INSERT INTO dbo.screens (screen_name, screen_code, comp, comp_img, group_id, display_order, is_active, staff_only)
    VALUES (N'PDF Extraction', 'PDFEXT', 'PdfExtractionPage', 'ScanText', 11, 8, 'Y', 'N');
ELSE
    UPDATE dbo.screens SET is_active = 'Y' WHERE comp = 'PdfExtractionPage' AND is_active <> 'Y';
GO

DECLARE @ecno VARCHAR(50) = 'KTM1148';
DECLARE @screen_id INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'PdfExtractionPage' AND is_active = 'Y');

IF @screen_id IS NULL
    THROW 51901, 'The PDF Extraction screen row was not created.', 1;
IF NOT EXISTS (SELECT 1 FROM dbo.nt_user_permissions_json WHERE ecno = @ecno AND is_active = 'Y')
    THROW 51902, 'KTM1148 has no active nt_user_permissions_json row, so there is nothing to grant the screen to.', 1;

DECLARE @json NVARCHAR(200) = N'{"ecno":"' + @ecno + N'","screen_id":' + CAST(@screen_id AS VARCHAR(10)) + N',"permission_ids":[2]}';
EXEC dbo.sp_nt_GrantScreenToUser @jsonInput = @json;
GO
