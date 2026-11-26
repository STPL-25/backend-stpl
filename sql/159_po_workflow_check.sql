-- 159: Purchase screen - tell the buyer UP FRONT when a PR can never get a quotation / RFQ taken, because no
-- Purchase Order approval workflow is configured for the scope the quotation will be raised in.
--
-- Background (2026-11-11 bug report: "quotation submitted shows no error, but nothing is saved"):
--  * sp_nt_CreateSupplierQuotation (sql/144) looks up the PO workflow by company/division/branch/department and
--    THROWs 52112 when there is none - but its CATCH turns that into a `success = 0` row instead of an error, and the
--    controller used to reply success:true. Fixed in the Node repository (no SQL). This file adds the pre-flight.
--  * sp_nt_CreateRfq has no such check, so an RFQ could be mailed to suppliers who then quote, and only "Take as
--    final" (sp_nt_TakeRfqResponse, THROW 53139) failed.
--  * sp_nt_GetApprovedPRsForPurchase lists every approved PR regardless; e.g. the IT-Hardware / Sktm-Ho PRs
--    (com 1, div 16, brn 8, dept 18) have PR, Service and GRN workflows but no PurchaseOrder one.
--
-- sp_nt_CheckPoWorkflow is READ-ONLY and additive (no existing object is changed). Its WHERE clause is the same lookup
-- sp_nt_CreateSupplierQuotation / sp_nt_TakeRfqResponse use, so "configured = 1" means those procs will find a
-- workflow. The scope is passed in (not read from the PR) because the quotation is raised against the BILLING scope
-- chosen in PO confirmation step 1, which can differ from the PR's own. Re-runnable.
CREATE OR ALTER PROCEDURE dbo.sp_nt_CheckPoWorkflow
    @com_sno  INT,
    @div_sno  INT,
    @brn_sno  INT,
    @dept_sno INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @workflow_types_id INT;

    SELECT TOP (1) @workflow_types_id = wt.workflow_types_id
    FROM dbo.workflow_types wt
    INNER JOIN dbo.approval_workflow_master awm ON awm.workflow_id = wt.workflow_id
    WHERE wt.brn_sno  = @brn_sno
      AND wt.dept_sno = @dept_sno
      AND wt.com_sno  = @com_sno
      AND wt.div_sno  = @div_sno
      AND awm.entity_type = dbo.fn_resolve_approval_entity('PurchaseOrder', 'STANDARD')
      AND wt.is_active = 'Y' AND awm.is_active = 'Y'
      AND EXISTS (SELECT 1 FROM dbo.workflow_stage act_ws
                  WHERE act_ws.workflow_types_id = wt.workflow_types_id AND act_ws.is_active = 'Y')
    ORDER BY wt.workflow_types_id;

    SELECT
        CAST(CASE WHEN @workflow_types_id IS NULL THEN 0 ELSE 1 END AS BIT) AS configured,
        @workflow_types_id                                                   AS workflow_types_id,
        -- a readable scope for the message ("SPACE TEXTILES ... / Head Office / Sktm-Ho / It-Hardware")
        (SELECT TOP (1) CONCAT(v.com_name, ' / ', v.div_name, ' / ', v.brn_name, ' / ', v.dept_name)
           FROM dbo.vw_ActiveDeptRecords v
          WHERE v.brn_sno = @brn_sno AND v.dept_sno = @dept_sno)             AS scope_label;
END;
GO
