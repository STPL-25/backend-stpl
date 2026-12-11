-- ROLLBACK for sql/190_pdf_extraction_screen.sql (2026-12-07).
-- Takes the screen out of everyone's menu (is_active = 'N', the way screens are retired here) and strips its entry from every
-- screens_json, so it also disappears from Role Permissions. No row is deleted, so re-running 190 brings it back.
-- The frontend can stay deployed: without the screen row nobody can open the page.
DECLARE @screen_id INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'PdfExtractionPage');

IF @screen_id IS NOT NULL
BEGIN
    UPDATE dbo.screens SET is_active = 'N' WHERE screen_id = @screen_id;

    UPDATE p
       SET p.screens_json = ISNULL((
               SELECT x.screen_id AS screen_id, JSON_QUERY(x.permissions) AS permissions
                 FROM OPENJSON(RTRIM(p.screens_json)) WITH (screen_id INT '$.screen_id', permissions NVARCHAR(MAX) '$.permissions' AS JSON) x
                WHERE x.screen_id <> @screen_id
                FOR JSON PATH), '[]'),
           p.updated_date = GETDATE()
      FROM dbo.nt_user_permissions_json p
     WHERE ISJSON(RTRIM(p.screens_json)) = 1
       AND EXISTS (SELECT 1 FROM OPENJSON(RTRIM(p.screens_json)) WITH (screen_id INT '$.screen_id') y WHERE y.screen_id = @screen_id);
END
GO
