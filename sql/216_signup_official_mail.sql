-- sql/216: official mail ID of a staff account, asked for on Create Account. Needs sql/211. Re-runnable.
-- NOT unique on purpose: several people may share one mailbox.
-- Scheduled notifications send their e-mail copy to it (notification-service sql/21).
-- Apply: cd backend-stpl && node sql/run_sql.mjs sql/216_signup_official_mail.sql
IF COL_LENGTH('dbo.nt_sign_up', 'official_mail') IS NULL
    ALTER TABLE dbo.nt_sign_up ADD official_mail NVARCHAR(200) NULL;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateSignUpAccount
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ecno VARCHAR(50) = UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.ecno')))),
            @hash NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.password_hash'),
            @cug  NVARCHAR(15) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.sign_up_cug'))), ''),
            @mail NVARCHAR(200) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.official_mail'))), ''),
            @branch NVARCHAR(100), @dept NVARCHAR(100), @found BIT = 0;

    IF @hash IS NULL OR LEN(@hash) <> 60 OR @hash NOT LIKE '$2%'
        THROW 59411, N'Not a password hash.', 1;

    SELECT TOP 1 @found = 1, @branch = v.BRANCH, @dept = v.dept
    FROM dbo.vw_verified_employees v WHERE v.ecno = @ecno;
    IF @found = 0 OR LEN(@ecno) > 10
        THROW 59412, N'That login ID is not a current employee number.', 1;

    BEGIN TRANSACTION;
    IF EXISTS (SELECT 1 FROM dbo.nt_sign_up WITH (UPDLOCK, HOLDLOCK) WHERE ecno = @ecno)
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 59413, N'An account already exists for that login ID. Ask an administrator for help.', 1;
    END;
    INSERT INTO dbo.nt_sign_up (ecno, sign_up_cug, official_mail, sign_up_pass, branch, dept, is_active, workflow_id)
    VALUES (@ecno, @cug, @mail, @hash, @branch, @dept, 'P', 8);
    COMMIT TRANSACTION;
    SELECT @ecno AS ecno, 'P' AS is_active;
END;
GO
