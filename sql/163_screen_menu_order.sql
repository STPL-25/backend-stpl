-- ============================================================================
-- 163: Sidebar / Screen Master order  (data only: screens.display_order + screen_group)
-- ============================================================================
-- Requested order (2026-11-12):
--   Dashboard, Masters, KYC, Product Agreement, Service Agreements, PR,
--   Service PO, Gate Entry, GRN, Inventory, Store Request & Issue, Asset,
--   Payment pages.
--
-- HOW THE SIDEBAR ORDER IS DECIDED (read before changing this):
--   * sp_nt_GetUserScreensAndPermissionsJson returns the user's screens
--     ORDER BY screens.display_order ASC (this is the "Display Order" column of
--     the Screen Master).
--   * SideBar.tsx -> buildGroupedMenu() then walks those rows and opens a group
--     header the FIRST time it meets a group_id, so a group sits where its
--     lowest display_order screen is, and every other screen of that group is
--     pulled up under that header. Individual-master rows (comp 'masters.*',
--     group "Individual Masters") are not menu items and are ignored.
--   => To put "Service Agreements" and "Service PO" on either side of "PR", and
--      "Asset" after "Store", they have to be separate groups. Two groups are
--      added and three screens moved:
--         new group "Service Agreements" <- screens 60 Service Agreements,
--                                                   61 Service Agreement Approvals
--         new group "Asset"              <- screen  80 Asset Management
--      Group "Service Po" keeps Vendor Bill (58), Service Purchase Orders (62),
--      Service PO Approvals (63) and Service GRN (161); group "Gate Entry & GRN"
--      keeps Gate Entry, GRN, GRN Approval and GRN Asset Tags.
--   Permissions are keyed on screen_id (nt_screen_permissions /
--   nt_user_permissions_json), so moving a screen between groups changes nobody's
--   access. No cached order anywhere: the sidebar is rebuilt on every login /
--   permission refresh, so users just reload.
--
-- Screens the request did not mention (Role Approval group, Quotation group) are
-- placed after the Payment pages in their previous relative order. Any other
-- active menu screen not in @plan (e.g. screens that exist only on Dev) is
-- appended after those, ordered by its old display_order. Inactive screens and
-- the "masters.*" access rows keep their display_order untouched.
--
-- Idempotent: re-running leaves the same result. Single batch, no GO.
-- Rollback for the 2026-11-12 run on Non_Trade:
--   sql/backups/screen_order_2026-11-12_ROLLBACK.sql
-- ============================================================================
SET NOCOUNT ON;

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @grpAgreements INT = (SELECT TOP 1 group_id FROM dbo.screen_group WHERE group_name = N'Service Agreements');
    IF @grpAgreements IS NULL
    BEGIN
        INSERT INTO dbo.screen_group (group_name, is_active) VALUES (N'Service Agreements', 'Y');
        SET @grpAgreements = SCOPE_IDENTITY();
    END

    DECLARE @grpAsset INT = (SELECT TOP 1 group_id FROM dbo.screen_group WHERE group_name = N'Asset');
    IF @grpAsset IS NULL
    BEGIN
        INSERT INTO dbo.screen_group (group_name, is_active) VALUES (N'Asset', 'Y');
        SET @grpAsset = SCOPE_IDENTITY();
    END

    DECLARE @plan TABLE (screen_id INT NOT NULL PRIMARY KEY, display_order INT NOT NULL, new_group_id INT NULL);
    INSERT INTO @plan (screen_id, display_order, new_group_id) VALUES
        -- Dashboard
        (288,  0, NULL),   -- Dashboard
        -- Masters
        (8,    1, NULL),   -- Masters
        -- KYC
        (5,    2, NULL),   -- KYC Entry
        (25,   3, NULL),   -- KYC Approval Screen
        (76,   4, NULL),   -- Supplier Status
        -- Product Agreement
        (89,   5, NULL),   -- Special Agreements
        (90,   6, NULL),   -- Special Agreement Approvals
        -- Service Agreements (new group)
        (60,   7, @grpAgreements),   -- Service Agreements
        (61,   8, @grpAgreements),   -- Service Agreement Approvals
        -- PR
        (12,   9, NULL),   -- Purchase Requisition
        (15,  10, NULL),   -- PR Approval Screen
        -- Service PO
        (58,  11, NULL),   -- Vendor Bill
        (62,  12, NULL),   -- Service Purchase Orders
        (63,  13, NULL),   -- Service PO Approvals
        (161, 14, NULL),   -- Service GRN
        -- Gate Entry & GRN
        (29,  15, NULL),   -- Gate Entry Page
        (22,  16, NULL),   -- GRN Page
        (87,  17, NULL),   -- GRN Approval Screen
        (88,  18, NULL),   -- GRN Asset Tags
        -- Inventory
        (23,  19, NULL),   -- Inventory Page
        -- Store Requisition & Issue
        (34,  20, NULL),   -- Store Requisition
        (35,  21, NULL),   -- Store Issue Page
        -- Asset (new group)
        (80,  22, @grpAsset),        -- Asset Management
        -- Payment pages
        (33,  23, NULL),   -- Payment Page
        (147, 24, NULL),   -- Payment Approval
        (148, 25, NULL),   -- Payment Run
        (183, 26, NULL),   -- Statutory Payments
        (188, 27, NULL),   -- Unpaid GST
        (85,  28, NULL),   -- GSTR-2B Reconciliation
        (86,  29, NULL),   -- Journals
        -- Not in the request: kept after Payment, previous relative order
        (10,  30, NULL),   -- Role Approval
        (14,  31, NULL),   -- Approval Workflow Page
        (51,  32, NULL),   -- Non-Staff User Management
        (83,  33, NULL),   -- Approval Routing
        (354, 34, NULL),   -- Notification Schedules
        (21,  35, NULL),   -- Purchase (Quotation)
        (28,  36, NULL);   -- PO Approval Screen

    UPDATE s
    SET s.display_order = p.display_order,
        s.group_id      = ISNULL(p.new_group_id, s.group_id)
    FROM dbo.screens s
    INNER JOIN @plan p ON p.screen_id = s.screen_id;

    -- Active menu screens that are not in the plan (none on Non_Trade): append, keeping their old relative order.
    DECLARE @base INT = (SELECT MAX(display_order) FROM @plan);
    ;WITH extra AS (
        SELECT screen_id,
               ROW_NUMBER() OVER (ORDER BY ISNULL(display_order, 9999), screen_id) AS rn
        FROM dbo.screens
        WHERE is_active = 'Y'
          AND comp IS NOT NULL
          AND comp NOT LIKE 'masters.%'
          AND screen_id NOT IN (SELECT screen_id FROM @plan)
    )
    UPDATE s
    SET s.display_order = @base + e.rn
    FROM dbo.screens s
    INNER JOIN extra e ON e.screen_id = s.screen_id;

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH
