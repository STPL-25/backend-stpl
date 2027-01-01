-- ============================================================
-- PO send log: where each purchase order PDF went (E-mail / WhatsApp), to whom, and whether it was sent.
-- Database: Non_trade_Dev (MSSQL)
--
-- Why: after final approval the PO PDF goes to the supplier by the channel chosen in KYC (sql/194), but the
-- only trace was a po_history_data row that always said "emailed", even for WhatsApp or a failed send.
--
-- New objects only:
--   nt_po_send_log            one row per send attempt, with the stored PDF URL
--   sp_nt_LogPoSend           insert
--   sp_nt_GetPoSendLogByPr    PR Tracking timeline (access is checked by sp_nt_CanViewPRTracking, sql/189)
--   sp_nt_GetPoSendReport     PR Tracking > "PO Send Report"; own PRs' POs, plus (@all_scope = 1) every PO inside
--                             the caller's org access. '[]' hierarchy = no org access (fail closed).
--
-- sent_at is returned as ISO text without a zone, so the API does not shift it by +5:30.
-- "SENT" means the mail server / WhatsApp provider accepted the message, not that it reached the phone or inbox.
--
-- Re-runnable.
-- ============================================================

IF OBJECT_ID('dbo.nt_po_send_log') IS NULL
BEGIN
    CREATE TABLE dbo.nt_po_send_log (
        po_send_sno       INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_nt_po_send_log PRIMARY KEY,
        po_basic_sno      INT            NOT NULL,
        po_no             VARCHAR(60)    NULL,
        channel           VARCHAR(10)    NOT NULL,          -- EMAIL | WHATSAPP
        requested_channel VARCHAR(10)    NULL,              -- the KYC choice (SMS falls back to EMAIL)
        sent_to           NVARCHAR(200)  NULL,
        send_status       VARCHAR(10)    NOT NULL,          -- SENT | FAILED
        reason            NVARCHAR(500)  NULL,
        po_pdf_url        NVARCHAR(500)  NULL,
        sent_by           VARCHAR(50)    NULL,
        sent_at           DATETIME       NOT NULL CONSTRAINT DF_nt_po_send_log_sent_at DEFAULT (GETDATE())
    );
    CREATE INDEX IX_nt_po_send_log_po ON dbo.nt_po_send_log (po_basic_sno);
    CREATE INDEX IX_nt_po_send_log_at ON dbo.nt_po_send_log (sent_at);
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_LogPoSend
    @po_basic_sno      INT,
    @po_no             VARCHAR(60)   = NULL,
    @channel           VARCHAR(10),
    @requested_channel VARCHAR(10)   = NULL,
    @sent_to           NVARCHAR(200) = NULL,
    @send_status       VARCHAR(10),
    @reason            NVARCHAR(500) = NULL,
    @po_pdf_url        NVARCHAR(500) = NULL,
    @sent_by           VARCHAR(50)   = NULL
AS
BEGIN
    SET NOCOUNT ON;

    INSERT INTO dbo.nt_po_send_log
        (po_basic_sno, po_no, channel, requested_channel, sent_to, send_status, reason, po_pdf_url, sent_by)
    VALUES
        (@po_basic_sno, @po_no, @channel, @requested_channel, @sent_to, @send_status, @reason, @po_pdf_url, @sent_by);

    SELECT CAST(SCOPE_IDENTITY() AS INT) AS po_send_sno;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPoSendLogByPr
    @pr_no VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @base_pr_no VARCHAR(30) =
        LEFT(@pr_no, CASE WHEN CHARINDEX('/', @pr_no) > 0 THEN CHARINDEX('/', @pr_no) - 1 ELSE LEN(@pr_no) END);

    SELECT l.po_send_sno, l.po_basic_sno, l.po_no, l.channel, l.requested_channel, l.sent_to, l.send_status,
           l.reason, l.po_pdf_url, CONVERT(VARCHAR(19), l.sent_at, 126) AS sent_at
    FROM dbo.nt_po_send_log l
    INNER JOIN dbo.po_request_info po ON po.po_basic_sno = l.po_basic_sno
    INNER JOIN dbo.pr_basic_info pb   ON pb.pr_basic_sno = po.pr_basic_sno
    WHERE pb.pr_no = @base_pr_no AND pb.is_active = 'Y'
    ORDER BY l.po_send_sno;
END
GO

CREATE OR ALTER PROCEDURE dbo.sp_nt_GetPoSendReport
    @ecno          VARCHAR(50),
    @all_scope     BIT           = 0,
    @HierarchyJson NVARCHAR(MAX) = '[]',
    @from_date     DATE          = NULL,
    @to_date       DATE          = NULL,
    @channel       VARCHAR(10)   = NULL,
    @send_status   VARCHAR(10)   = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT TOP (1000)
        l.po_send_sno, l.po_basic_sno,
        COALESCE(l.po_no, po.po_df_no) AS po_no,
        pb.pr_no,
        k.company_name AS vendor_name,
        l.channel, l.requested_channel, l.sent_to, l.send_status, l.reason,
        COALESCE(l.po_pdf_url, po.po_pdf_url) AS po_pdf_url,
        l.sent_by,
        COALESCE(NULLIF(LTRIM(RTRIM(e.ename)), ''), ns.full_name) AS sent_by_name,
        CONVERT(VARCHAR(19), l.sent_at, 126) AS sent_at
    FROM dbo.nt_po_send_log l
    INNER JOIN dbo.po_request_info po  ON po.po_basic_sno = l.po_basic_sno
    LEFT JOIN dbo.pr_basic_info pb     ON pb.pr_basic_sno = po.pr_basic_sno
    LEFT JOIN dbo.kyc_basic_info k     ON k.kyc_basic_info_sno = po.vendor_sno
    OUTER APPLY (SELECT TOP 1 ename FROM dbo.vw_verified_employees WHERE ecno = l.sent_by) e
    LEFT JOIN dbo.nt_nonstaff_login ns ON ns.login_id = l.sent_by
    WHERE (@from_date IS NULL OR l.sent_at >= @from_date)
      AND (@to_date IS NULL OR l.sent_at < DATEADD(DAY, 1, @to_date))
      AND (@channel IS NULL OR l.channel = @channel)
      AND (@send_status IS NULL OR l.send_status = @send_status)
      AND (
            pb.created_by = @ecno
            OR (@all_scope = 1 AND EXISTS (
                    SELECT 1
                    FROM OPENJSON(@HierarchyJson)
                         WITH (com_sno INT '$.com_sno', div_sno INT '$.div_sno', brn_sno INT '$.brn_sno', dept_sno INT '$.dept_sno') h
                    WHERE h.com_sno = po.com_sno
                      AND (h.div_sno  IS NULL OR h.div_sno  = po.div_sno)
                      AND (h.brn_sno  IS NULL OR h.brn_sno  = po.brn_sno)
                      AND (h.dept_sno IS NULL OR h.dept_sno = po.dept_sno)))
          )
    ORDER BY l.po_send_sno DESC;
END
GO
