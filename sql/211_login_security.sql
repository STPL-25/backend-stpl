-- 211_login_security.sql  (re-runnable)
-- Staff passwords are stored as bcrypt hashes instead of plain text, and a new account waits for approval.
--   * nt_sign_up.sign_up_pass  nvarchar(15) -> nvarchar(100), so a hash fits. No stored password is changed here:
--     each existing password is replaced by its hash the next time that person signs in.
--   * sp_nt_GetLoginAccount        the login row with its stored password (Node compares the hash)
--   * sp_nt_SetSignUpPasswordHash  stores a hash
--   * sp_nt_CreateSignUpAccount    new account: a verified employee, no existing account, is_active = 'P' (waiting)
--   * sp_nt_ApproveSignUp          'P' -> 'Y', called when an administrator saves the person's access
-- Deploy together with the backend code that goes with it: once a password is hashed, the old code cannot check it.
-- Rollback: sql/backups/211_login_security_ROLLBACK.sql
-- Apply: cd backend-stpl && node sql/run_sql.mjs sql/211_login_security.sql
IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.nt_sign_up') AND name = 'sign_up_pass' AND max_length < 200 AND max_length <> -1)
    ALTER TABLE dbo.nt_sign_up ALTER COLUMN sign_up_pass NVARCHAR(100) NULL;
GO
EXEC sp_refreshview 'dbo.vw_Sign_Up';
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetLoginAccount
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    -- Same columns as sp_nt_Login, plus the stored password and state. An active account wins over an old inactive one.
    SELECT TOP 1 ecno, sign_up_cug, com_name, com_prefix, div_name, div_prefix, div_type, branch, dept,
           brn_name, brn_prefix, dept_name, dept_code, com_sno, div_sno, brn_sno, dept_sno, ename,
           sign_up_pass, is_active
    FROM dbo.vw_Sign_Up
    WHERE ecno = JSON_VALUE(@jsonInput, '$.ecno')
    ORDER BY CASE is_active WHEN 'Y' THEN 0 WHEN 'P' THEN 1 ELSE 2 END, nt_sign_up_sno DESC;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_SetSignUpPasswordHash
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @hash NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.password_hash');
    IF @hash IS NULL OR LEN(@hash) <> 60 OR @hash NOT LIKE '$2%'
        THROW 59411, N'Not a password hash.', 1;
    UPDATE dbo.nt_sign_up SET sign_up_pass = @hash
    WHERE ecno = JSON_VALUE(@jsonInput, '$.ecno') AND is_active = 'Y';
    SELECT @@ROWCOUNT AS rows_affected;
END;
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
    INSERT INTO dbo.nt_sign_up (ecno, sign_up_cug, sign_up_pass, branch, dept, is_active, workflow_id)
    VALUES (@ecno, @cug, @hash, @branch, @dept, 'P', 8);
    COMMIT TRANSACTION;
    SELECT @ecno AS ecno, 'P' AS is_active;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_nt_ApproveSignUp
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.nt_sign_up SET is_active = 'Y'
    WHERE nt_sign_up_sno = TRY_CAST(JSON_VALUE(@jsonInput, '$.user_id') AS INT) AND is_active = 'P';
    SELECT @@ROWCOUNT AS rows_affected;
END;
GO
