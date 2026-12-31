-- sql/217: official mail ID of EXISTING staff, entered on the User Home Org screen. Needs sql/216. Re-runnable.
-- NOT unique on purpose: several people may share one mailbox. An empty value clears it.
-- Apply: cd backend-stpl && node sql/run_sql.mjs sql/217_user_official_mail.sql

-- sp_nt_GetUserOfficialMails  ->  ecno, official_mail
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetUserOfficialMails
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ecno, official_mail FROM dbo.nt_sign_up WHERE is_active = 'Y';
END
GO

-- sp_nt_SetUserOfficialMail { ecno, official_mail }
CREATE OR ALTER PROCEDURE dbo.sp_nt_SetUserOfficialMail
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ecno VARCHAR(50)   = LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.ecno'))),
            @mail NVARCHAR(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.official_mail'))), '');

    IF NOT EXISTS (SELECT 1 FROM dbo.nt_sign_up WHERE ecno = @ecno COLLATE DATABASE_DEFAULT AND is_active = 'Y')
        THROW 59303, N'That user is not signed up (or is inactive).', 1;

    UPDATE dbo.nt_sign_up SET official_mail = @mail
     WHERE ecno = @ecno COLLATE DATABASE_DEFAULT AND is_active = 'Y';

    SELECT @ecno AS ecno, @mail AS official_mail;
END
GO
