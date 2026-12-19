/*
  196 - Let a quotation-selecting approver UN-select a quotation.

  Why: on the PO Approval page the approver picks the winning quotation ("Select quotation"). Picking
  the wrong one by mistake could only be swapped for another quotation, never cleared, so the
  PO could not be approved "with nothing chosen" while the approver re-thought it.

  What: new, separate procedure (sp_nt_SelectSupplierQuotation is left untouched).
    - supplier_quotation_info.is_selected -> 0 for the PR's quotations
    - the approver's active QUOTATION_SELECTION history row -> is_active = 0 (row kept for audit)
  The backend still runs assertCanSelectQuotation first, so only the current approver of a stage flagged
  can_select_quotation = 'Y' reaches this.

  Input JSON: { sq_basic_sno, pr_basic_sno, pr_no, selected_by }
*/
CREATE OR ALTER PROCEDURE [dbo].[sp_nt_DeselectSupplierQuotation]
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    IF @jsonInput IS NULL OR @jsonInput = '' OR ISJSON(@jsonInput) = 0
    BEGIN
        SELECT 'Failed' AS Status, 'Valid JSON input is required' AS ErrorMessage;
        RETURN;
    END

    DECLARE @sq_basic_sno INT           = JSON_VALUE(@jsonInput, '$.sq_basic_sno');
    DECLARE @pr_basic_sno INT           = JSON_VALUE(@jsonInput, '$.pr_basic_sno');
    DECLARE @pr_no        NVARCHAR(20)  = JSON_VALUE(@jsonInput, '$.pr_no');
    DECLARE @selected_by  NVARCHAR(100) = JSON_VALUE(@jsonInput, '$.selected_by');

    IF @sq_basic_sno IS NULL OR @pr_basic_sno IS NULL OR @pr_no IS NULL
    BEGIN
        SELECT 'Failed' AS Status, 'sq_basic_sno, pr_basic_sno and pr_no are required' AS ErrorMessage;
        RETURN;
    END
    IF @selected_by IS NULL OR @selected_by = ''
    BEGIN
        SELECT 'Failed' AS Status, 'selected_by is required' AS ErrorMessage;
        RETURN;
    END

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE supplier_quotation_history
        SET    is_active = 0
        WHERE  pr_basic_sno = @pr_basic_sno
          AND  pr_no        = @pr_no
          AND  selected_by  = @selected_by
          AND  action_type  = 'QUOTATION_SELECTION'
          AND  is_active    = '1';

        UPDATE supplier_quotation_info
        SET    is_selected  = 0,
               modifed_by   = @selected_by,
               modifed_date = GETDATE()
        WHERE  pr_basic_sno = @pr_basic_sno
          AND  pr_no        = @pr_no
          AND  is_active    = '1'
          AND  is_selected  = '1';

        COMMIT TRANSACTION;

        SELECT 'Success' AS Status, 'Quotation deselected' AS Message, @sq_basic_sno AS sq_basic_sno;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SELECT 'Failed' AS Status, ERROR_MESSAGE() AS ErrorMessage;
    END CATCH
END
