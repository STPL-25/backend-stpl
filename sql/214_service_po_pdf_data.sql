-- ============================================================
-- 214_service_po_pdf_data.sql
--
-- What the auto-issued Service PO's PDF prints (ServiceAgreement/services/servicePoPdf.js):
-- result set 1 = header (buying company, supplier), result set 2 = every active line.
-- Read-only and additive. Until it is applied, dispatchServicePo sends the PO without a PDF,
-- as before.
--
-- Idempotent - safe to re-run.
-- ============================================================
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetServicePoPdfData
    @po_basic_sno INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT TOP 1
        po.po_df_no AS po_no, po.po_date, po.required_date, po.terms_conditions, po.delivery_address,
        c.com_name, c.add_gst AS com_gst, c.add_door_no AS com_door_no, c.add_street AS com_street,
        c.add_city AS com_city, c.add_state AS com_state, c.add_pin_code AS com_pin_code,
        k.company_name AS vendor_name, k.gst_no AS vendor_gst, a.door_no AS vendor_door_no,
        a.street AS vendor_street, a.area AS vendor_area, a.city AS vendor_city, a.state AS vendor_state,
        a.pincode AS vendor_pin_code
    FROM dbo.po_request_info po
    LEFT JOIN dbo.vw_company_address c ON c.com_sno = po.com_sno
    LEFT JOIN dbo.kyc_basic_info k ON k.kyc_basic_info_sno = po.vendor_sno
    OUTER APPLY (SELECT TOP 1 x.* FROM dbo.kyc_address_info x
                 WHERE x.kyc_basic_info_sno = po.vendor_sno
                 ORDER BY x.is_primary DESC, x.is_active DESC, x.kyc_address_sno DESC) a
    WHERE po.po_basic_sno = @po_basic_sno;

    SELECT COALESCE(sm.service_name, i.prod_name) AS item_name, i.specification, i.qty, i.unit_name,
           i.agreed_unit_price AS unit_price, i.discount_pct, i.tax_pct, i.total_cost, i.net_cost
    FROM dbo.po_item_details i
    LEFT JOIN dbo.service_master sm ON sm.service_sno = i.service_sno
    WHERE i.po_basic_sno = @po_basic_sno AND i.is_active = '1'
    ORDER BY i.po_item_sno;
END;
GO
