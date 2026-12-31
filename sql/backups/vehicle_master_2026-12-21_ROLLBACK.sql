-- Rollback of 200_vehicle_master.sql (Vehicle master).
-- Refuses to run if anything besides the seeded TN66AV3299 has been entered (it would drop that data).
IF EXISTS (SELECT 1 FROM dbo.vehicle_master WHERE registration_number <> N'TN66AV3299')
    THROW 51099, N'vehicle_master holds vehicles besides the seed row - export them before rolling back.', 1;
GO

-- take the screen off every user, then switch it off (a switched-off row is reused if 200 is run again)
DECLARE @sid INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'masters.VehicleMaster');
IF @sid IS NOT NULL
BEGIN
    UPDATE u
    SET u.screens_json = ISNULL((
            SELECT e.screen_id, JSON_QUERY(e.permissions) AS permissions
            FROM OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id', permissions NVARCHAR(MAX) '$.permissions' AS JSON) e
            WHERE e.screen_id <> @sid
            FOR JSON PATH), '[]'),
        u.updated_date = GETDATE()
    FROM dbo.nt_user_permissions_json u
    WHERE ISJSON(u.screens_json) = 1
      AND EXISTS (SELECT 1 FROM OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id') h WHERE h.screen_id = @sid);

    UPDATE dbo.screens SET is_active = 'N' WHERE screen_id = @sid;
END;
GO

DROP PROCEDURE IF EXISTS dbo.sp_nt_GetVehicleRecords;
DROP PROCEDURE IF EXISTS dbo.sp_nt_CreateVehicleRecords;
DROP PROCEDURE IF EXISTS dbo.sp_nt_UpdateVehicleRecords;
DROP PROCEDURE IF EXISTS dbo.sp_nt_DeleteVehicleRecords;
DROP TABLE IF EXISTS dbo.vehicle_master;
GO
