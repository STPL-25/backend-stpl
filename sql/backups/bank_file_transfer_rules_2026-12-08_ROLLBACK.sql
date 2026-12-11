-- ============================================================================
-- ROLLBACK of backend-stpl sql/191_bank_file_transfer_type_rules.sql (2026-12-08)
-- Puts back the procedures of sql/149 and grn-service sql/97, moves the HDFC accounts back to the standard 28-position format,
-- switches off the "HDFC Bulk Upload (16 fields)" format (soft, like the master's own Delete), then drops the two rule columns.
-- Run: cd backend-stpl && node sql/run_sql.mjs sql/backups/bank_file_transfer_rules_2026-12-08_ROLLBACK.sql
-- ============================================================================

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetBankFileFormatRecords
    @jsonInput NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT f.format_sno, f.format_name, f.delimiter, f.has_header, f.line_ending, f.quote_text, f.remarks, f.is_active,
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
                         quote_text CHAR(1), remarks NVARCHAR(MAX), created_by VARCHAR(30));
    INSERT INTO @rows (format_name, delimiter, has_header, line_ending, quote_text, remarks, created_by)
    SELECT NULLIF(LTRIM(RTRIM(format_name)), N''),
           ISNULL(NULLIF(UPPER(LTRIM(RTRIM(delimiter))), N''), N'COMMA'),
           CASE WHEN UPPER(LTRIM(RTRIM(has_header))) IN (N'Y', N'YES', N'TRUE', N'1') THEN 'Y' ELSE 'N' END,
           ISNULL(NULLIF(UPPER(LTRIM(RTRIM(line_ending))), N''), N'LF'),
           CASE WHEN UPPER(LTRIM(RTRIM(quote_text))) IN (N'Y', N'YES', N'TRUE', N'1') THEN 'Y' ELSE 'N' END,
           NULLIF(LTRIM(RTRIM(remarks)), N''), created_by
    FROM OPENJSON(@json) WITH (format_name NVARCHAR(MAX) '$.format_name', delimiter NVARCHAR(MAX) '$.delimiter', has_header NVARCHAR(10) '$.has_header',
                               line_ending NVARCHAR(MAX) '$.line_ending', quote_text NVARCHAR(10) '$.quote_text', remarks NVARCHAR(MAX) '$.remarks', created_by VARCHAR(30) '$.created_by');

    IF NOT EXISTS (SELECT 1 FROM @rows) THROW 59231, N'At least one bank file format is required.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE format_name IS NULL) THROW 59231, N'The format name is required.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE LEN(format_name) > 100 OR LEN(remarks) > 300) THROW 59232, N'The format name can be at most 100 characters and the remarks 300.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE delimiter NOT IN (N'COMMA', N'PIPE', N'TAB', N'SEMICOLON', N'NONE')) THROW 59233, N'The separator must be COMMA, PIPE, TAB, SEMICOLON or NONE.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE line_ending NOT IN (N'LF', N'CRLF')) THROW 59234, N'The line ending must be LF or CRLF.', 1;
    IF EXISTS (SELECT 1 FROM @rows GROUP BY format_name HAVING COUNT(*) > 1) THROW 59235, N'The same format name appears more than once in this request.', 1;
    IF EXISTS (SELECT 1 FROM @rows r JOIN dbo.bank_file_format f ON f.format_name = r.format_name AND f.is_active = 'Y') THROW 59235, N'A bank file format with this name already exists.', 1;

    DECLARE @Touched TABLE (format_sno INT);
    INSERT INTO dbo.bank_file_format (format_name, delimiter, has_header, line_ending, quote_text, remarks, created_by)
    OUTPUT INSERTED.format_sno INTO @Touched
    SELECT format_name, delimiter, has_header, line_ending, quote_text, remarks, created_by FROM @rows ORDER BY rn;

    SELECT f.format_sno, f.format_name, f.delimiter, f.has_header, f.line_ending, f.quote_text, f.remarks, f.is_active, 0 AS column_count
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

    DECLARE @name NVARCHAR(MAX), @delim NVARCHAR(MAX), @header CHAR(1), @eol NVARCHAR(MAX), @quote CHAR(1), @remarks NVARCHAR(MAX);
    SELECT @name = format_name, @delim = delimiter, @header = has_header, @eol = line_ending, @quote = quote_text, @remarks = remarks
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

    IF LEN(@name) > 100 OR LEN(@remarks) > 300 THROW 59232, N'The format name can be at most 100 characters and the remarks 300.', 1;
    IF @delim NOT IN (N'COMMA', N'PIPE', N'TAB', N'SEMICOLON', N'NONE') THROW 59233, N'The separator must be COMMA, PIPE, TAB, SEMICOLON or NONE.', 1;
    IF @eol NOT IN (N'LF', N'CRLF') THROW 59234, N'The line ending must be LF or CRLF.', 1;
    IF EXISTS (SELECT 1 FROM dbo.bank_file_format WHERE format_name = @name AND is_active = 'Y' AND format_sno <> @id) THROW 59235, N'A bank file format with this name already exists.', 1;

    UPDATE dbo.bank_file_format SET format_name = @name, delimiter = @delim, has_header = @header, line_ending = @eol, quote_text = @quote, remarks = @remarks,
           modified_by = JSON_VALUE(@jsonInput, '$.modified_by'), modified_at = GETDATE()
    WHERE format_sno = @id;

    SELECT f.format_sno, f.format_name, f.delimiter, f.has_header, f.line_ending, f.quote_text, f.remarks, f.is_active,
           (SELECT COUNT(*) FROM dbo.bank_file_format_column c WHERE c.format_sno = f.format_sno AND c.is_active = 'Y') AS column_count
    FROM dbo.bank_file_format f WHERE f.format_sno = @id;
END
GO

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
                                                              N'SENDER_ACCOUNT_NO', N'SENDER_NAME', N'SENDER_IFSC', N'SENDER_BANK_NAME', N'SENDER_CLIENT_CODE', N'SENDER_EMAIL', N'FIXED', N'BLANK'))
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
                    N'SENDER_CLIENT_CODE', N'SENDER_EMAIL', N'FIXED', N'BLANK') THROW 59240, N'Unknown source field. Choose one from the list.', 1;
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

    SELECT f.format_sno, f.format_name, f.delimiter, f.has_header, f.line_ending, f.quote_text, m.ac_holder_name, m.ifsc
    FROM dbo.payment_bank_master m
    JOIN dbo.bank_file_format f ON f.format_sno = m.file_format_sno AND f.is_active = 'Y'
    WHERE m.payment_bank_sno = @payment_bank_sno;

    SELECT position, header_text, source_field, fixed_value, max_len, pad_side, pad_char, date_format
    FROM dbo.bank_file_format_column
    WHERE format_sno = @format_sno AND is_active = 'Y'
    ORDER BY position;
END
GO

DECLARE @hdfc INT = (SELECT format_sno FROM dbo.bank_file_format WHERE UPPER(format_name) = UPPER(N'HDFC Bulk Upload (16 fields)') AND is_active = 'Y');
DECLARE @std INT = (SELECT TOP 1 format_sno FROM dbo.bank_file_format WHERE UPPER(format_name) = UPPER(N'Standard 28-position (NEFT / RTGS)') AND is_active = 'Y' ORDER BY format_sno);
IF @hdfc IS NOT NULL
BEGIN
    IF @std IS NULL THROW 59299, N'Rollback stopped: the standard 28-position format is not there to move the HDFC accounts back to.', 1;
    UPDATE dbo.payment_bank_master SET file_format_sno = @std WHERE file_format_sno = @hdfc;
    UPDATE dbo.bank_file_format_column SET is_active = 'N', modified_at = GETDATE() WHERE format_sno = @hdfc AND is_active = 'Y';
    UPDATE dbo.bank_file_format SET is_active = 'N', modified_at = GETDATE() WHERE format_sno = @hdfc;
END;
GO

IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_bank_file_format_same_bank_code') ALTER TABLE dbo.bank_file_format DROP CONSTRAINT CK_bank_file_format_same_bank_code;
GO
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_bank_file_format_rtgs_above') ALTER TABLE dbo.bank_file_format DROP CONSTRAINT CK_bank_file_format_rtgs_above;
GO
IF COL_LENGTH('dbo.bank_file_format', 'same_bank_code') IS NOT NULL ALTER TABLE dbo.bank_file_format DROP COLUMN same_bank_code;
GO
IF COL_LENGTH('dbo.bank_file_format', 'rtgs_above_amount') IS NOT NULL ALTER TABLE dbo.bank_file_format DROP COLUMN rtgs_above_amount;
GO
