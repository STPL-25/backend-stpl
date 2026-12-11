-- ============================================================================
-- 191_bank_file_transfer_type_rules.sql   (Non_trade_Dev, re-runnable)
--
-- Transfer type rules of the payment bank file, kept on the Bank File Format master (Masters > Finance > Bank File Format) instead of
-- in code. The user asked (2026-12-08): "if HDFC use I instead of N; if amount above 2 lakhs RTGS".
--
--   bank_file_format.same_bank_code     the transfer type written when the receiver banks where we pay from - the receiver's IFSC
--                                       starts with the same 4 letters as the paying account's IFSC (HDFC... to HDFC...). HDFC: "I"
--                                       (a transfer inside the bank). Blank = no same-bank rule (N / R as usual). Letters / digits, at most 10.
--   bank_file_format.rtgs_above_amount  a transfer ABOVE this amount goes as RTGS (R) even when the payment was entered as NEFT. 200000
--                                       = above 2 lakhs. Blank = the payment's own mode. Exactly the amount stays as entered.
--   A same-bank transfer takes the same-bank code whatever its amount (no RTGS needed inside the bank).
--
-- Seed: a format that only HDFC accounts use (every active Payment Bank account on it has an HDFC IFSC, and at least one does) gets
-- I and 200000 - ONCE, in the same batch that adds the columns, so a value the user later clears is not put back by a re-run.
--
-- The user also gave the HDFC line the file must look like, with no extra information (invoice nos, part / TDS details):
--   N,,HDFC HP CORPORATE FUNDING VIRTUALACCOUNT,2000,,26/11/2026,HDFC HP CORPORATE,,,HDFC552941129,2139643726,E,,HDFC0004989,,
-- Seeded as the format "HDFC Bulk Upload (16 fields)" (bottom of this file) and the active HDFC accounts on the standard 28-position
-- format are moved to it. Position 3 is the SUPPLIER name and 7 the KYC account holder name, so a new column source SUPPLIER_NAME is added.
--
-- Re-defines (columns / one source value added, nothing else changed):
--   sp_nt_GetBankFileFormatRecords / sp_nt_CreateBankFileFormatRecords / sp_nt_UpdateBankFileFormatRecords   (from sql/149)
--   sp_nt_CreateBankFileFormatColumnRecords / sp_nt_UpdateBankFileFormatColumnRecords   (from sql/149, + SUPPLIER_NAME)
--   sp_nt_GetBankFileLayout   (grn-service sql/97 - the payment file writer's read; it now also returns the two rules)
-- Update: a key that is present (even blank) sets / clears the rule; an absent key leaves it alone. New errors 59247, 59248.
-- grn-service paymentnet/paymentFile.js transferOf() applies the rules; without this script it reads no rules and writes N / R as before.
-- Rollback: sql/backups/bank_file_transfer_rules_2026-12-08_ROLLBACK.sql
-- Apply: cd backend-stpl && node sql/run_sql.mjs sql/191_bank_file_transfer_type_rules.sql
-- ============================================================================

IF COL_LENGTH('dbo.bank_file_format', 'rtgs_above_amount') IS NULL
BEGIN
    ALTER TABLE dbo.bank_file_format ADD same_bank_code NVARCHAR(10) NULL, rtgs_above_amount DECIMAL(18,2) NULL;
    -- dynamic, so it compiles after the ALTER above
    EXEC (N'
        UPDATE f SET same_bank_code = N''I'', rtgs_above_amount = 200000, modified_by = ''SYSTEM'', modified_at = GETDATE()
        FROM dbo.bank_file_format f
        WHERE f.is_active = ''Y''
          AND EXISTS (SELECT 1 FROM dbo.payment_bank_master m WHERE m.file_format_sno = f.format_sno AND m.is_active = ''Y'')
          AND NOT EXISTS (SELECT 1 FROM dbo.payment_bank_master m WHERE m.file_format_sno = f.format_sno AND m.is_active = ''Y''
                          AND UPPER(LEFT(LTRIM(m.ifsc), 4)) <> N''HDFC'');');
END;
GO

IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_bank_file_format_same_bank_code')
    ALTER TABLE dbo.bank_file_format ADD CONSTRAINT CK_bank_file_format_same_bank_code
        CHECK (same_bank_code IS NULL OR (LEN(same_bank_code) BETWEEN 1 AND 10 AND same_bank_code NOT LIKE N'%[^A-Za-z0-9]%'));
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_bank_file_format_rtgs_above')
    ALTER TABLE dbo.bank_file_format ADD CONSTRAINT CK_bank_file_format_rtgs_above CHECK (rtgs_above_amount IS NULL OR rtgs_above_amount > 0);
GO

-- ── Bank File Format: list / create / update (sql/149 + the two rules) ─────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBankFileFormatRecords
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT f.format_sno, f.format_name, f.delimiter, f.has_header, f.line_ending, f.quote_text, f.same_bank_code, f.rtgs_above_amount, f.remarks, f.is_active,
           (SELECT COUNT(*) FROM dbo.bank_file_format_column c WHERE c.format_sno = f.format_sno AND c.is_active = 'Y') AS column_count
    FROM dbo.bank_file_format f
    WHERE f.is_active = 'Y'
    ORDER BY f.format_name;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateBankFileFormatRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0 THROW 50000, N'Invalid JSON payload provided.', 1;
    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    DECLARE @rows TABLE (rn INT IDENTITY(1,1), format_name NVARCHAR(MAX), delimiter NVARCHAR(MAX), has_header CHAR(1), line_ending NVARCHAR(MAX),
                         quote_text CHAR(1), same_bank_code NVARCHAR(MAX), rtgs_text NVARCHAR(MAX), remarks NVARCHAR(MAX), created_by VARCHAR(30));
    INSERT INTO @rows (format_name, delimiter, has_header, line_ending, quote_text, same_bank_code, rtgs_text, remarks, created_by)
    SELECT NULLIF(LTRIM(RTRIM(format_name)), N''),
           ISNULL(NULLIF(UPPER(LTRIM(RTRIM(delimiter))), N''), N'COMMA'),
           CASE WHEN UPPER(LTRIM(RTRIM(has_header))) IN (N'Y', N'YES', N'TRUE', N'1') THEN 'Y' ELSE 'N' END,
           ISNULL(NULLIF(UPPER(LTRIM(RTRIM(line_ending))), N''), N'LF'),
           CASE WHEN UPPER(LTRIM(RTRIM(quote_text))) IN (N'Y', N'YES', N'TRUE', N'1') THEN 'Y' ELSE 'N' END,
           NULLIF(UPPER(LTRIM(RTRIM(same_bank_code))), N''),
           NULLIF(LTRIM(RTRIM(REPLACE(rtgs_above_amount, N',', N''))), N''),
           NULLIF(LTRIM(RTRIM(remarks)), N''), created_by
    FROM OPENJSON(@json) WITH (format_name NVARCHAR(MAX) '$.format_name', delimiter NVARCHAR(MAX) '$.delimiter', has_header NVARCHAR(10) '$.has_header',
                               line_ending NVARCHAR(MAX) '$.line_ending', quote_text NVARCHAR(10) '$.quote_text',
                               same_bank_code NVARCHAR(MAX) '$.same_bank_code', rtgs_above_amount NVARCHAR(MAX) '$.rtgs_above_amount',
                               remarks NVARCHAR(MAX) '$.remarks', created_by VARCHAR(30) '$.created_by');

    IF NOT EXISTS (SELECT 1 FROM @rows) THROW 59231, N'At least one bank file format is required.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE format_name IS NULL) THROW 59231, N'The format name is required.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE LEN(format_name) > 100 OR LEN(remarks) > 300) THROW 59232, N'The format name can be at most 100 characters and the remarks 300.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE delimiter NOT IN (N'COMMA', N'PIPE', N'TAB', N'SEMICOLON', N'NONE')) THROW 59233, N'The separator must be COMMA, PIPE, TAB, SEMICOLON or NONE.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE line_ending NOT IN (N'LF', N'CRLF')) THROW 59234, N'The line ending must be LF or CRLF.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE LEN(same_bank_code) > 10 OR same_bank_code LIKE N'%[^A-Za-z0-9]%')
        THROW 59247, N'The same-bank code can only have letters and digits, at most 10 (e.g. I for HDFC).', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE rtgs_text IS NOT NULL AND ISNULL(TRY_CAST(rtgs_text AS DECIMAL(18,2)), 0) <= 0)
        THROW 59248, N'The RTGS-above amount must be a number above 0 (e.g. 200000 for 2 lakhs), or left blank.', 1;
    IF EXISTS (SELECT 1 FROM @rows GROUP BY format_name HAVING COUNT(*) > 1) THROW 59235, N'The same format name appears more than once in this request.', 1;
    IF EXISTS (SELECT 1 FROM @rows r JOIN dbo.bank_file_format f ON f.format_name = r.format_name AND f.is_active = 'Y') THROW 59235, N'A bank file format with this name already exists.', 1;

    DECLARE @Touched TABLE (format_sno INT);
    INSERT INTO dbo.bank_file_format (format_name, delimiter, has_header, line_ending, quote_text, same_bank_code, rtgs_above_amount, remarks, created_by)
    OUTPUT INSERTED.format_sno INTO @Touched
    SELECT format_name, delimiter, has_header, line_ending, quote_text, same_bank_code, TRY_CAST(rtgs_text AS DECIMAL(18,2)), remarks, created_by FROM @rows ORDER BY rn;

    SELECT f.format_sno, f.format_name, f.delimiter, f.has_header, f.line_ending, f.quote_text, f.same_bank_code, f.rtgs_above_amount, f.remarks, f.is_active, 0 AS column_count
    FROM dbo.bank_file_format f JOIN @Touched t ON t.format_sno = f.format_sno ORDER BY f.format_sno;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateBankFileFormatRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0 THROW 50000, N'Invalid JSON payload provided.', 1;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.format_sno') AS INT);
    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.bank_file_format WHERE format_sno = @id AND is_active = 'Y') THROW 59236, N'Bank file format not found.', 1;

    DECLARE @name NVARCHAR(MAX), @delim NVARCHAR(MAX), @header CHAR(1), @eol NVARCHAR(MAX), @quote CHAR(1), @remarks NVARCHAR(MAX),
            @same NVARCHAR(MAX), @rtgs DECIMAL(18,2);
    SELECT @name = format_name, @delim = delimiter, @header = has_header, @eol = line_ending, @quote = quote_text, @remarks = remarks,
           @same = same_bank_code, @rtgs = rtgs_above_amount
    FROM dbo.bank_file_format WHERE format_sno = @id;

    DECLARE @n_name NVARCHAR(MAX) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.format_name'))), N''),
            @n_delim NVARCHAR(MAX) = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.delimiter')))), N''),
            @n_header NVARCHAR(10) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.has_header'))), N''),
            @n_eol NVARCHAR(MAX) = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.line_ending')))), N''),
            @n_quote NVARCHAR(10) = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.quote_text'))), N'');
    SELECT @name = ISNULL(@n_name, @name), @delim = ISNULL(@n_delim, @delim), @eol = ISNULL(@n_eol, @eol),
           @header = CASE WHEN @n_header IS NULL THEN @header WHEN UPPER(@n_header) IN (N'Y', N'YES', N'TRUE', N'1') THEN 'Y' ELSE 'N' END,
           @quote  = CASE WHEN @n_quote  IS NULL THEN @quote  WHEN UPPER(@n_quote)  IN (N'Y', N'YES', N'TRUE', N'1') THEN 'Y' ELSE 'N' END;
    IF EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'remarks') SET @remarks = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.remarks'))), N'');
    -- the two rules: present (even blank) = set / clear, absent = keep
    IF EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'same_bank_code')
    BEGIN
        SET @same = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.same_bank_code')))), N'');
        IF LEN(@same) > 10 OR @same LIKE N'%[^A-Za-z0-9]%' THROW 59247, N'The same-bank code can only have letters and digits, at most 10 (e.g. I for HDFC).', 1;
    END
    IF EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'rtgs_above_amount')
    BEGIN
        DECLARE @rtgs_text NVARCHAR(MAX) = NULLIF(LTRIM(RTRIM(REPLACE(JSON_VALUE(@jsonInput, '$.rtgs_above_amount'), N',', N''))), N'');
        IF @rtgs_text IS NOT NULL AND ISNULL(TRY_CAST(@rtgs_text AS DECIMAL(18,2)), 0) <= 0
            THROW 59248, N'The RTGS-above amount must be a number above 0 (e.g. 200000 for 2 lakhs), or left blank.', 1;
        SET @rtgs = TRY_CAST(@rtgs_text AS DECIMAL(18,2));
    END

    IF LEN(@name) > 100 OR LEN(@remarks) > 300 THROW 59232, N'The format name can be at most 100 characters and the remarks 300.', 1;
    IF @delim NOT IN (N'COMMA', N'PIPE', N'TAB', N'SEMICOLON', N'NONE') THROW 59233, N'The separator must be COMMA, PIPE, TAB, SEMICOLON or NONE.', 1;
    IF @eol NOT IN (N'LF', N'CRLF') THROW 59234, N'The line ending must be LF or CRLF.', 1;
    IF EXISTS (SELECT 1 FROM dbo.bank_file_format WHERE format_name = @name AND is_active = 'Y' AND format_sno <> @id) THROW 59235, N'A bank file format with this name already exists.', 1;

    UPDATE dbo.bank_file_format SET format_name = @name, delimiter = @delim, has_header = @header, line_ending = @eol, quote_text = @quote, remarks = @remarks,
           same_bank_code = @same, rtgs_above_amount = @rtgs,
           modified_by = JSON_VALUE(@jsonInput, '$.modified_by'), modified_at = GETDATE()
    WHERE format_sno = @id;

    SELECT f.format_sno, f.format_name, f.delimiter, f.has_header, f.line_ending, f.quote_text, f.same_bank_code, f.rtgs_above_amount, f.remarks, f.is_active,
           (SELECT COUNT(*) FROM dbo.bank_file_format_column c WHERE c.format_sno = f.format_sno AND c.is_active = 'Y') AS column_count
    FROM dbo.bank_file_format f WHERE f.format_sno = @id;
END
GO

-- ── the payment file writer's read (grn-service sql/97 + the two rules) ─────
-- The Bank File Format of a payment bank account, for the payment file writer. Result 1 is empty when the account has no active
-- format (the caller then writes no format-driven file); result 2 is then empty too.
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBankFileLayout
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @payment_bank_sno INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.payment_bank_sno') AS INT);
    DECLARE @format_sno INT;

    SELECT @format_sno = f.format_sno
    FROM dbo.payment_bank_master m
    JOIN dbo.bank_file_format f ON f.format_sno = m.file_format_sno AND f.is_active = 'Y'
    WHERE m.payment_bank_sno = @payment_bank_sno;

    SELECT f.format_sno, f.format_name, f.delimiter, f.has_header, f.line_ending, f.quote_text, f.same_bank_code, f.rtgs_above_amount, m.ac_holder_name, m.ifsc
    FROM dbo.payment_bank_master m
    JOIN dbo.bank_file_format f ON f.format_sno = m.file_format_sno AND f.is_active = 'Y'
    WHERE m.payment_bank_sno = @payment_bank_sno;

    SELECT position, header_text, source_field, fixed_value, max_len, pad_side, pad_char, date_format
    FROM dbo.bank_file_format_column
    WHERE format_sno = @format_sno AND is_active = 'Y'
    ORDER BY position;
END
GO

-- ── Bank File Format Column: create / update (sql/149 + SUPPLIER_NAME) ──────
-- source_field values: TRANSFER_TYPE MODE ACCOUNT_NO AMOUNT BENEFICIARY_NAME (account holder, KYC) SUPPLIER_NAME (supplier / payee name)
--   REFERENCE PAYMENT_NO SUPPLIER_CODE DETAIL_1 DETAIL_2 DETAIL_3 PAYMENT_DATE IFSC BANK_NAME BRANCH_NAME SERIAL_NO SENDER_ACCOUNT_NO SENDER_NAME
--   SENDER_IFSC SENDER_BANK_NAME SENDER_CLIENT_CODE SENDER_EMAIL FIXED BLANK
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateBankFileFormatColumnRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0 THROW 50000, N'Invalid JSON payload provided.', 1;
    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    DECLARE @rows TABLE (rn INT IDENTITY(1,1), format_sno INT, position INT, header_text NVARCHAR(MAX), source_field NVARCHAR(MAX), fixed_value NVARCHAR(MAX),
                         max_len INT, pad_side NVARCHAR(MAX), pad_char NVARCHAR(MAX), date_format NVARCHAR(MAX), created_by VARCHAR(30));
    INSERT INTO @rows (format_sno, position, header_text, source_field, fixed_value, max_len, pad_side, pad_char, date_format, created_by)
    SELECT TRY_CAST(NULLIF(LTRIM(RTRIM(format_sno)), N'') AS INT), TRY_CAST(NULLIF(LTRIM(RTRIM(position)), N'') AS INT),
           NULLIF(LTRIM(RTRIM(header_text)), N''), NULLIF(UPPER(LTRIM(RTRIM(source_field))), N''), NULLIF(LTRIM(RTRIM(fixed_value)), N''),
           TRY_CAST(NULLIF(LTRIM(RTRIM(max_len)), N'') AS INT), NULLIF(UPPER(LTRIM(RTRIM(pad_side))), N''), NULLIF(pad_char, N''),
           NULLIF(UPPER(LTRIM(RTRIM(date_format))), N''), created_by
    FROM OPENJSON(@json) WITH (format_sno NVARCHAR(30) '$.format_sno', position NVARCHAR(30) '$.position', header_text NVARCHAR(MAX) '$.header_text',
                               source_field NVARCHAR(MAX) '$.source_field', fixed_value NVARCHAR(MAX) '$.fixed_value', max_len NVARCHAR(30) '$.max_len',
                               pad_side NVARCHAR(MAX) '$.pad_side', pad_char NVARCHAR(MAX) '$.pad_char', date_format NVARCHAR(MAX) '$.date_format', created_by VARCHAR(30) '$.created_by');

    IF NOT EXISTS (SELECT 1 FROM @rows) THROW 59238, N'At least one format column is required.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE format_sno IS NULL OR position IS NULL OR source_field IS NULL) THROW 59238, N'Format, position and source field are required.', 1;
    IF EXISTS (SELECT 1 FROM @rows r WHERE NOT EXISTS (SELECT 1 FROM dbo.bank_file_format f WHERE f.format_sno = r.format_sno AND f.is_active = 'Y')) THROW 59236, N'Bank file format not found.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE position < 1 OR position > 200) THROW 59239, N'The position must be from 1 to 200.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE source_field NOT IN (N'TRANSFER_TYPE', N'MODE', N'ACCOUNT_NO', N'AMOUNT', N'BENEFICIARY_NAME', N'REFERENCE', N'PAYMENT_NO', N'SUPPLIER_CODE',
                                                              N'DETAIL_1', N'DETAIL_2', N'DETAIL_3', N'PAYMENT_DATE', N'IFSC', N'BANK_NAME', N'BRANCH_NAME', N'SERIAL_NO',
                                                              N'SENDER_ACCOUNT_NO', N'SENDER_NAME', N'SENDER_IFSC', N'SENDER_BANK_NAME', N'SENDER_CLIENT_CODE', N'SENDER_EMAIL', N'SUPPLIER_NAME', N'FIXED', N'BLANK'))
        THROW 59240, N'Unknown source field. Choose one from the list.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE source_field = N'FIXED' AND fixed_value IS NULL) THROW 59241, N'A FIXED column needs the fixed text.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE max_len IS NOT NULL AND (max_len < 1 OR max_len > 500)) THROW 59242, N'The maximum length must be from 1 to 500.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE pad_side IS NOT NULL AND (pad_side NOT IN (N'L', N'R') OR pad_char IS NULL OR LEN(pad_char) <> 1 OR max_len IS NULL)) THROW 59243, N'Padding needs a side (L or R), ONE pad character and a maximum length.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE date_format IS NOT NULL AND date_format NOT IN (N'DD/MM/YYYY', N'DD-MM-YYYY', N'YYYY-MM-DD', N'DDMMYYYY', N'YYYYMMDD')) THROW 59244, N'The date format must be DD/MM/YYYY, DD-MM-YYYY, YYYY-MM-DD, DDMMYYYY or YYYYMMDD.', 1;
    IF EXISTS (SELECT 1 FROM @rows GROUP BY format_sno, position HAVING COUNT(*) > 1) THROW 59245, N'The same position appears more than once in this request.', 1;
    IF EXISTS (SELECT 1 FROM @rows r JOIN dbo.bank_file_format_column c ON c.format_sno = r.format_sno AND c.position = r.position AND c.is_active = 'Y') THROW 59245, N'This format already has a column at this position.', 1;

    DECLARE @Touched TABLE (column_sno INT);
    INSERT INTO dbo.bank_file_format_column (format_sno, position, header_text, source_field, fixed_value, max_len, pad_side, pad_char, date_format, created_by)
    OUTPUT INSERTED.column_sno INTO @Touched
    SELECT format_sno, position, header_text, source_field, fixed_value, max_len, pad_side, pad_char, date_format, created_by FROM @rows ORDER BY rn;

    SELECT c.column_sno, c.format_sno, f.format_name, c.position, c.header_text, c.source_field, c.fixed_value, c.max_len, c.pad_side, c.pad_char, c.date_format, c.is_active
    FROM dbo.bank_file_format_column c JOIN @Touched t ON t.column_sno = c.column_sno JOIN dbo.bank_file_format f ON f.format_sno = c.format_sno ORDER BY c.column_sno;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateBankFileFormatColumnRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0 THROW 50000, N'Invalid JSON payload provided.', 1;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.column_sno') AS INT);
    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.bank_file_format_column WHERE column_sno = @id AND is_active = 'Y') THROW 59246, N'Format column not found.', 1;

    DECLARE @fmt INT, @pos INT, @hdr NVARCHAR(MAX), @src NVARCHAR(MAX), @fix NVARCHAR(MAX), @mx INT, @side NVARCHAR(MAX), @pc NVARCHAR(MAX), @df NVARCHAR(MAX);
    SELECT @fmt = format_sno, @pos = position, @hdr = header_text, @src = source_field, @fix = fixed_value, @mx = max_len, @side = pad_side, @pc = pad_char, @df = date_format
    FROM dbo.bank_file_format_column WHERE column_sno = @id;

    DECLARE @n_fmt INT = TRY_CAST(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.format_sno'))), N'') AS INT),
            @n_pos INT = TRY_CAST(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.position'))), N'') AS INT),
            @n_src NVARCHAR(MAX) = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.source_field')))), N'');
    SELECT @fmt = ISNULL(@n_fmt, @fmt), @pos = ISNULL(@n_pos, @pos), @src = ISNULL(@n_src, @src);
    -- optional fields: a key that is present (even blank) sets them, so they can be cleared
    IF EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'header_text') SET @hdr = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.header_text'))), N'');
    IF EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'fixed_value') SET @fix = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.fixed_value'))), N'');
    IF EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'max_len') SET @mx = TRY_CAST(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.max_len'))), N'') AS INT);
    IF EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'pad_side') SET @side = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.pad_side')))), N'');
    IF EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'pad_char') SET @pc = NULLIF(JSON_VALUE(@jsonInput, '$.pad_char'), N'');
    IF EXISTS (SELECT 1 FROM OPENJSON(@jsonInput) WHERE [key] = 'date_format') SET @df = NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.date_format')))), N'');
    IF @side IS NULL SET @pc = NULL;

    IF NOT EXISTS (SELECT 1 FROM dbo.bank_file_format WHERE format_sno = @fmt AND is_active = 'Y') THROW 59236, N'Bank file format not found.', 1;
    IF @pos < 1 OR @pos > 200 THROW 59239, N'The position must be from 1 to 200.', 1;
    IF @src NOT IN (N'TRANSFER_TYPE', N'MODE', N'ACCOUNT_NO', N'AMOUNT', N'BENEFICIARY_NAME', N'REFERENCE', N'PAYMENT_NO', N'SUPPLIER_CODE', N'DETAIL_1', N'DETAIL_2', N'DETAIL_3',
                    N'PAYMENT_DATE', N'IFSC', N'BANK_NAME', N'BRANCH_NAME', N'SERIAL_NO', N'SENDER_ACCOUNT_NO', N'SENDER_NAME', N'SENDER_IFSC', N'SENDER_BANK_NAME',
                    N'SENDER_CLIENT_CODE', N'SENDER_EMAIL', N'SUPPLIER_NAME', N'FIXED', N'BLANK') THROW 59240, N'Unknown source field. Choose one from the list.', 1;
    IF @src = N'FIXED' AND @fix IS NULL THROW 59241, N'A FIXED column needs the fixed text.', 1;
    IF @mx IS NOT NULL AND (@mx < 1 OR @mx > 500) THROW 59242, N'The maximum length must be from 1 to 500.', 1;
    IF @side IS NOT NULL AND (@side NOT IN (N'L', N'R') OR @pc IS NULL OR LEN(@pc) <> 1 OR @mx IS NULL) THROW 59243, N'Padding needs a side (L or R), ONE pad character and a maximum length.', 1;
    IF @df IS NOT NULL AND @df NOT IN (N'DD/MM/YYYY', N'DD-MM-YYYY', N'YYYY-MM-DD', N'DDMMYYYY', N'YYYYMMDD') THROW 59244, N'The date format must be DD/MM/YYYY, DD-MM-YYYY, YYYY-MM-DD, DDMMYYYY or YYYYMMDD.', 1;
    IF EXISTS (SELECT 1 FROM dbo.bank_file_format_column WHERE format_sno = @fmt AND position = @pos AND is_active = 'Y' AND column_sno <> @id) THROW 59245, N'This format already has a column at this position.', 1;

    UPDATE dbo.bank_file_format_column
    SET format_sno = @fmt, position = @pos, header_text = @hdr, source_field = @src, fixed_value = @fix, max_len = @mx, pad_side = @side, pad_char = @pc, date_format = @df,
        modified_by = JSON_VALUE(@jsonInput, '$.modified_by'), modified_at = GETDATE()
    WHERE column_sno = @id;

    SELECT c.column_sno, c.format_sno, f.format_name, c.position, c.header_text, c.source_field, c.fixed_value, c.max_len, c.pad_side, c.pad_char, c.date_format, c.is_active
    FROM dbo.bank_file_format_column c JOIN dbo.bank_file_format f ON f.format_sno = c.format_sno WHERE c.column_sno = @id;
END
GO

-- ── seed: the HDFC bulk upload layout the user gave (2026-12-08), 16 comma separated positions, no header ──
--   N,,HDFC HP CORPORATE FUNDING VIRTUALACCOUNT,2000,,26/11/2026,HDFC HP CORPORATE,,,HDFC552941129,2139643726,E,,HDFC0004989,,
--   1 type (N / R / I)  3 supplier name  4 amount  6 date dd/mm/yyyy  7 account holder name (KYC)  10 account no  11 payment number
--   12 always E  14 IFSC  - the rest empty; no invoice / TDS details. HDFC to HDFC = I, above 2,00,000 = RTGS.
-- Active HDFC accounts on the standard 28-position format (or on none) are moved to it - once, when the format is created.
IF NOT EXISTS (SELECT 1 FROM dbo.bank_file_format WHERE UPPER(format_name) = UPPER(N'HDFC Bulk Upload (16 fields)') AND is_active = 'Y')
BEGIN
    INSERT INTO dbo.bank_file_format (format_name, delimiter, has_header, line_ending, quote_text, same_bank_code, rtgs_above_amount, remarks, created_by)
    VALUES (N'HDFC Bulk Upload (16 fields)', 'COMMA', 'N', 'LF', 'N', N'I', 200000,
            N'HDFC bulk upload: type, supplier name, amount, date, account holder, account no, payment no, E, IFSC. HDFC to HDFC = I; above 2,00,000 = RTGS.', 'SYSTEM');
    DECLARE @hdfc INT = SCOPE_IDENTITY();
    INSERT INTO dbo.bank_file_format_column (format_sno, position, header_text, source_field, fixed_value, date_format, created_by)
    SELECT @hdfc, v.pos, v.hdr, v.src, v.fix, v.df, 'SYSTEM'
    FROM (VALUES
        (1,  N'Transaction type',    'TRANSFER_TYPE',    NULL,  NULL),
        (2,  N'',                    'BLANK',            NULL,  NULL),
        (3,  N'Beneficiary name',    'SUPPLIER_NAME',    NULL,  NULL),
        (4,  N'Amount',              'AMOUNT',           NULL,  NULL),
        (5,  N'',                    'BLANK',            NULL,  NULL),
        (6,  N'Payment date',        'PAYMENT_DATE',     NULL,  'DD/MM/YYYY'),
        (7,  N'Account holder name', 'BENEFICIARY_NAME', NULL,  NULL),
        (8,  N'',                    'BLANK',            NULL,  NULL),
        (9,  N'',                    'BLANK',            NULL,  NULL),
        (10, N'Account number',      'ACCOUNT_NO',       NULL,  NULL),
        (11, N'Payment number',      'PAYMENT_NO',       NULL,  NULL),
        (12, N'',                    'FIXED',            N'E',  NULL),
        (13, N'',                    'BLANK',            NULL,  NULL),
        (14, N'IFSC',                'IFSC',             NULL,  NULL),
        (15, N'',                    'BLANK',            NULL,  NULL),
        (16, N'',                    'BLANK',            NULL,  NULL)
    ) v (pos, hdr, src, fix, df);

    UPDATE m SET file_format_sno = @hdfc
    FROM dbo.payment_bank_master m
    WHERE m.is_active = 'Y' AND UPPER(LEFT(LTRIM(m.ifsc), 4)) = N'HDFC'
      AND (m.file_format_sno IS NULL
           OR m.file_format_sno IN (SELECT f.format_sno FROM dbo.bank_file_format f WHERE UPPER(f.format_name) = UPPER(N'Standard 28-position (NEFT / RTGS)')));
END;
GO
