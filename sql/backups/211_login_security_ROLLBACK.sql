-- Undo 211. The column stays wide: hashes would not fit in 15 characters. People whose password was already hashed cannot sign
-- in with the old code until an administrator sets a new password for them.
DROP PROCEDURE IF EXISTS dbo.sp_nt_GetLoginAccount;
DROP PROCEDURE IF EXISTS dbo.sp_nt_SetSignUpPasswordHash;
DROP PROCEDURE IF EXISTS dbo.sp_nt_CreateSignUpAccount;
DROP PROCEDURE IF EXISTS dbo.sp_nt_ApproveSignUp;
GO
