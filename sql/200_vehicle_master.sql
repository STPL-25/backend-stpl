-- ============================================================================
-- 200_vehicle_master.sql   (Non_trade_Dev, re-runnable)
--
-- Vehicle master: the company's own vehicles (cars, two wheelers, buses, trucks), taken from the "Vehicle Asset
-- Details" block of the vehicle report sheet. One row per vehicle, keyed by its registration number.
--
--   * table  dbo.vehicle_master
--   * procs  sp_nt_GetVehicleRecords / Create / Update / Delete  (same shape as the other masters: CommonMasterRepo)
--   * screen "Vehicle Master" (comp 'masters.VehicleMaster', group "Individual Masters"), so Role Permissions can grant
--     it master by master - see 151_individual_master_screens.sql. A tile with no screen row is hidden from everyone.
--   * access - granted to KTM1148 only, with exactly the permissions that user holds on the "Masters" row.
--   * seed   - the one vehicle on the sheet (TN66AV3299).
--
-- NOT in this master (they change over time, so they belong on their own screens, not on the vehicle row): the renewals
-- table (RC, insurance, pollution, FC, road tax), the service history, fuel entries and the log book. Vahan penalty and
-- "documents handed over by" sit in those blocks of the sheet and are left out with them.
--
-- Delete = soft (is_active = 'N'). Adding a deleted registration number again brings that row back.
-- Rollback: sql/backups/vehicle_master_2026-12-21_ROLLBACK.sql
-- ============================================================================

IF OBJECT_ID('dbo.vehicle_master', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.vehicle_master (
        vehicle_sno           INT IDENTITY(1,1) PRIMARY KEY,
        registration_number   NVARCHAR(20)  NOT NULL,           -- stored upper case, no spaces: TN66AV3299
        chassis_number        NVARCHAR(30)  NULL,
        engine_number         NVARCHAR(30)  NULL,
        owner_name            NVARCHAR(150) NULL,
        vehicle_class         NVARCHAR(50)  NULL,               -- RTO class on the RC: CAR, MOTOR CYCLE ...
        vehicle_type          NVARCHAR(20)  NULL,               -- Two Wheeler / Four Wheeler / Bus / Truck
        registration_date     DATE          NULL,
        registration_validity DATE          NULL,
        maker_name            NVARCHAR(100) NULL,
        model_name            NVARCHAR(100) NULL,
        colour                NVARCHAR(50)  NULL,
        body_type             NVARCHAR(50)  NULL,
        mfg_month_year        DATE          NULL,               -- month + year of manufacture, kept as the 1st of the month
        vehicle_amount        DECIMAL(14,2) NULL,
        fuel_type             NVARCHAR(10)  NULL,               -- Petrol / Diesel / EV
        fuel_tank_capacity    DECIMAL(8,2)  NULL,               -- litres
        brand_mileage         DECIMAL(8,2)  NULL,               -- km per litre
        tally_asset_ledger    NVARCHAR(100) NULL,               -- the vehicle's asset ledger in Tally
        brn_sno               INT           NULL,               -- branch now using the vehicle (the sheet's HSR = Hosur)
        fast_tag              NVARCHAR(50)  NULL,
        vehicle_tracker       CHAR(1)       NOT NULL CONSTRAINT DF_vehicle_master_tracker DEFAULT 'N',
        is_active             CHAR(1)       NOT NULL CONSTRAINT DF_vehicle_master_active  DEFAULT 'Y',
        created_by            VARCHAR(20)   NULL,
        created_at            DATETIME      NOT NULL CONSTRAINT DF_vehicle_master_created DEFAULT GETDATE(),
        modified_by           VARCHAR(20)   NULL,
        modified_at           DATETIME      NULL,
        CONSTRAINT UQ_vehicle_master_registration UNIQUE (registration_number),
        CONSTRAINT CK_vehicle_master_type    CHECK (vehicle_type IS NULL OR vehicle_type IN (N'Two Wheeler', N'Four Wheeler', N'Bus', N'Truck')),
        CONSTRAINT CK_vehicle_master_fuel    CHECK (fuel_type IS NULL OR fuel_type IN (N'Petrol', N'Diesel', N'EV')),
        CONSTRAINT CK_vehicle_master_tracker CHECK (vehicle_tracker IN ('Y', 'N')),
        CONSTRAINT CK_vehicle_master_active  CHECK (is_active IN ('Y', 'N')),
        CONSTRAINT FK_vehicle_master_branch FOREIGN KEY (brn_sno) REFERENCES dbo.branch_master (brn_sno)
    );
    -- a chassis / engine number belongs to one vehicle (blank ones do not count)
    CREATE UNIQUE INDEX UX_vehicle_master_chassis ON dbo.vehicle_master (chassis_number) WHERE chassis_number IS NOT NULL;
    CREATE UNIQUE INDEX UX_vehicle_master_engine  ON dbo.vehicle_master (engine_number)  WHERE engine_number  IS NOT NULL;
END;
GO

-- ── list: active vehicles; dates go out as 'YYYY-MM-DD' text so the date inputs fill without a time-zone shift ─────
CREATE OR ALTER PROCEDURE dbo.sp_nt_GetVehicleRecords
AS
BEGIN
    SET NOCOUNT ON;
    SELECT v.vehicle_sno, v.registration_number, v.chassis_number, v.engine_number, v.owner_name,
           v.vehicle_class, v.vehicle_type,
           CONVERT(VARCHAR(10), v.registration_date, 23)     AS registration_date,
           CONVERT(VARCHAR(10), v.registration_validity, 23) AS registration_validity,
           v.maker_name, v.model_name, v.colour, v.body_type,
           CONVERT(VARCHAR(10), v.mfg_month_year, 23)        AS mfg_month_year,
           v.vehicle_amount, v.fuel_type, v.fuel_tank_capacity, v.brand_mileage,
           v.tally_asset_ledger, v.brn_sno, b.brn_name, d.div_name, v.fast_tag, v.vehicle_tracker, v.is_active
    FROM dbo.vehicle_master v
    LEFT JOIN dbo.branch_master b ON b.brn_sno = v.brn_sno
    LEFT JOIN dbo.division_master d ON d.div_sno = b.div_sno
    WHERE v.is_active = 'Y'
    ORDER BY v.vehicle_sno;
END;
GO

-- ── create: one object or an array (Excel import) ──────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_CreateVehicleRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 51000, N'Invalid JSON payload provided.', 1;

    DECLARE @json NVARCHAR(MAX) = CASE WHEN LEFT(LTRIM(@jsonInput), 1) = '[' THEN @jsonInput ELSE '[' + @jsonInput + ']' END;

    -- every value as text first, so a bad date / number is reported instead of failing the whole batch with a cast error
    DECLARE @rows TABLE (
        rn INT IDENTITY(1,1), registration_number NVARCHAR(20), chassis_number NVARCHAR(30), engine_number NVARCHAR(30),
        owner_name NVARCHAR(150), vehicle_class NVARCHAR(50), vehicle_type NVARCHAR(20),
        registration_date NVARCHAR(40), registration_validity NVARCHAR(40), maker_name NVARCHAR(100), model_name NVARCHAR(100),
        colour NVARCHAR(50), body_type NVARCHAR(50), mfg_month_year NVARCHAR(40), vehicle_amount NVARCHAR(40),
        fuel_type NVARCHAR(10), fuel_tank_capacity NVARCHAR(40), brand_mileage NVARCHAR(40), tally_asset_ledger NVARCHAR(100),
        brn_sno NVARCHAR(20), fast_tag NVARCHAR(50), vehicle_tracker NVARCHAR(10), created_by VARCHAR(20));

    INSERT INTO @rows (registration_number, chassis_number, engine_number, owner_name, vehicle_class, vehicle_type,
                       registration_date, registration_validity, maker_name, model_name, colour, body_type, mfg_month_year,
                       vehicle_amount, fuel_type, fuel_tank_capacity, brand_mileage, tally_asset_ledger, brn_sno, fast_tag,
                       vehicle_tracker, created_by)
    SELECT UPPER(REPLACE(NULLIF(LTRIM(RTRIM(registration_number)), N''), N' ', N'')),
           NULLIF(LTRIM(RTRIM(chassis_number)), N''), NULLIF(LTRIM(RTRIM(engine_number)), N''),
           NULLIF(LTRIM(RTRIM(owner_name)), N''), NULLIF(LTRIM(RTRIM(vehicle_class)), N''), NULLIF(LTRIM(RTRIM(vehicle_type)), N''),
           NULLIF(LTRIM(RTRIM(registration_date)), N''), NULLIF(LTRIM(RTRIM(registration_validity)), N''),
           NULLIF(LTRIM(RTRIM(maker_name)), N''), NULLIF(LTRIM(RTRIM(model_name)), N''), NULLIF(LTRIM(RTRIM(colour)), N''),
           NULLIF(LTRIM(RTRIM(body_type)), N''), NULLIF(LTRIM(RTRIM(mfg_month_year)), N''), NULLIF(LTRIM(RTRIM(vehicle_amount)), N''),
           NULLIF(LTRIM(RTRIM(fuel_type)), N''), NULLIF(LTRIM(RTRIM(fuel_tank_capacity)), N''), NULLIF(LTRIM(RTRIM(brand_mileage)), N''),
           NULLIF(LTRIM(RTRIM(tally_asset_ledger)), N''), NULLIF(LTRIM(RTRIM(brn_sno)), N''), NULLIF(LTRIM(RTRIM(fast_tag)), N''),
           NULLIF(LTRIM(RTRIM(vehicle_tracker)), N''), created_by
    FROM OPENJSON(@json) WITH (
        registration_number NVARCHAR(60) '$.registration_number', chassis_number NVARCHAR(60) '$.chassis_number',
        engine_number NVARCHAR(60) '$.engine_number', owner_name NVARCHAR(300) '$.owner_name',
        vehicle_class NVARCHAR(100) '$.vehicle_class', vehicle_type NVARCHAR(40) '$.vehicle_type',
        registration_date NVARCHAR(40) '$.registration_date', registration_validity NVARCHAR(40) '$.registration_validity',
        maker_name NVARCHAR(200) '$.maker_name', model_name NVARCHAR(200) '$.model_name', colour NVARCHAR(100) '$.colour',
        body_type NVARCHAR(100) '$.body_type', mfg_month_year NVARCHAR(40) '$.mfg_month_year',
        vehicle_amount NVARCHAR(40) '$.vehicle_amount', fuel_type NVARCHAR(20) '$.fuel_type',
        fuel_tank_capacity NVARCHAR(40) '$.fuel_tank_capacity', brand_mileage NVARCHAR(40) '$.brand_mileage',
        tally_asset_ledger NVARCHAR(200) '$.tally_asset_ledger', brn_sno NVARCHAR(20) '$.brn_sno', fast_tag NVARCHAR(100) '$.fast_tag',
        vehicle_tracker NVARCHAR(10) '$.vehicle_tracker', created_by VARCHAR(20) '$.created_by');

    IF NOT EXISTS (SELECT 1 FROM @rows) THROW 51001, N'No vehicle rows were sent.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE registration_number IS NULL) THROW 51002, N'Registration number is required for every vehicle.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE LEN(registration_number) > 20) THROW 51003, N'Registration number is too long (20 characters at most).', 1;
    IF EXISTS (SELECT registration_number FROM @rows GROUP BY registration_number HAVING COUNT(*) > 1)
        THROW 51004, N'The same registration number appears more than once in the rows sent.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE vehicle_type IS NOT NULL AND vehicle_type NOT IN (N'Two Wheeler', N'Four Wheeler', N'Bus', N'Truck'))
        THROW 51005, N'Vehicle type must be Two Wheeler, Four Wheeler, Bus or Truck.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE fuel_type IS NOT NULL AND fuel_type NOT IN (N'Petrol', N'Diesel', N'EV'))
        THROW 51006, N'Fuel type must be Petrol, Diesel or EV.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE vehicle_tracker IS NOT NULL AND vehicle_tracker NOT IN (N'Y', N'N', N'Yes', N'No', N'YES', N'NO'))
        THROW 51007, N'Vehicle tracker must be Yes or No.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE (registration_date IS NOT NULL AND TRY_CONVERT(DATE, LEFT(registration_date, 10), 23) IS NULL)
                                       OR (registration_validity IS NOT NULL AND TRY_CONVERT(DATE, LEFT(registration_validity, 10), 23) IS NULL)
                                       OR (mfg_month_year IS NOT NULL AND TRY_CONVERT(DATE, LEFT(mfg_month_year, 10), 23) IS NULL))
        THROW 51008, N'A date is not valid (use YYYY-MM-DD).', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE (vehicle_amount IS NOT NULL AND (TRY_CONVERT(DECIMAL(14,2), vehicle_amount) IS NULL OR TRY_CONVERT(DECIMAL(14,2), vehicle_amount) < 0))
                                       OR (fuel_tank_capacity IS NOT NULL AND (TRY_CONVERT(DECIMAL(8,2), fuel_tank_capacity) IS NULL OR TRY_CONVERT(DECIMAL(8,2), fuel_tank_capacity) < 0))
                                       OR (brand_mileage IS NOT NULL AND (TRY_CONVERT(DECIMAL(8,2), brand_mileage) IS NULL OR TRY_CONVERT(DECIMAL(8,2), brand_mileage) < 0)))
        THROW 51009, N'Vehicle amount, fuel tank capacity and brand mileage must be numbers, 0 or more.', 1;
    IF EXISTS (SELECT 1 FROM @rows WHERE registration_date IS NOT NULL AND registration_validity IS NOT NULL
                 AND TRY_CONVERT(DATE, LEFT(registration_validity, 10), 23) < TRY_CONVERT(DATE, LEFT(registration_date, 10), 23))
        THROW 51010, N'Registration validity cannot be before the registration date.', 1;
    IF EXISTS (SELECT 1 FROM @rows r WHERE r.brn_sno IS NOT NULL
                 AND NOT EXISTS (SELECT 1 FROM dbo.branch_master b WHERE b.brn_sno = TRY_CONVERT(INT, r.brn_sno)))
        THROW 51011, N'The branch chosen does not exist.', 1;
    IF EXISTS (SELECT 1 FROM @rows r JOIN dbo.vehicle_master m ON m.registration_number = r.registration_number AND m.is_active = 'Y')
        THROW 51012, N'A vehicle with this registration number already exists.', 1;
    IF EXISTS (SELECT 1 FROM @rows r JOIN dbo.vehicle_master m ON m.chassis_number = r.chassis_number AND m.registration_number <> r.registration_number)
        THROW 51013, N'Another vehicle already has this chassis number.', 1;
    IF EXISTS (SELECT 1 FROM @rows r JOIN dbo.vehicle_master m ON m.engine_number = r.engine_number AND m.registration_number <> r.registration_number)
        THROW 51014, N'Another vehicle already has this engine number.', 1;
    IF EXISTS (SELECT chassis_number FROM @rows WHERE chassis_number IS NOT NULL GROUP BY chassis_number HAVING COUNT(*) > 1)
        THROW 51013, N'The same chassis number appears more than once in the rows sent.', 1;
    IF EXISTS (SELECT engine_number FROM @rows WHERE engine_number IS NOT NULL GROUP BY engine_number HAVING COUNT(*) > 1)
        THROW 51014, N'The same engine number appears more than once in the rows sent.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Touched TABLE (vehicle_sno INT);

        -- a registration number that was deleted earlier is brought back with the new details
        UPDATE m SET
            chassis_number = r.chassis_number, engine_number = r.engine_number, owner_name = r.owner_name,
            vehicle_class = r.vehicle_class, vehicle_type = r.vehicle_type,
            registration_date = TRY_CONVERT(DATE, LEFT(r.registration_date, 10), 23),
            registration_validity = TRY_CONVERT(DATE, LEFT(r.registration_validity, 10), 23),
            maker_name = r.maker_name, model_name = r.model_name, colour = r.colour, body_type = r.body_type,
            mfg_month_year = TRY_CONVERT(DATE, LEFT(r.mfg_month_year, 10), 23),
            vehicle_amount = TRY_CONVERT(DECIMAL(14,2), r.vehicle_amount), fuel_type = r.fuel_type,
            fuel_tank_capacity = TRY_CONVERT(DECIMAL(8,2), r.fuel_tank_capacity), brand_mileage = TRY_CONVERT(DECIMAL(8,2), r.brand_mileage),
            tally_asset_ledger = r.tally_asset_ledger, brn_sno = TRY_CONVERT(INT, r.brn_sno), fast_tag = r.fast_tag,
            vehicle_tracker = CASE WHEN UPPER(LEFT(ISNULL(r.vehicle_tracker, 'N'), 1)) = 'Y' THEN 'Y' ELSE 'N' END,
            is_active = 'Y', modified_by = r.created_by, modified_at = GETDATE()
        OUTPUT INSERTED.vehicle_sno INTO @Touched
        FROM dbo.vehicle_master m JOIN @rows r ON r.registration_number = m.registration_number
        WHERE m.is_active = 'N';

        INSERT INTO dbo.vehicle_master (registration_number, chassis_number, engine_number, owner_name, vehicle_class, vehicle_type,
            registration_date, registration_validity, maker_name, model_name, colour, body_type, mfg_month_year, vehicle_amount,
            fuel_type, fuel_tank_capacity, brand_mileage, tally_asset_ledger, brn_sno, fast_tag, vehicle_tracker, created_by)
        OUTPUT INSERTED.vehicle_sno INTO @Touched
        SELECT r.registration_number, r.chassis_number, r.engine_number, r.owner_name, r.vehicle_class, r.vehicle_type,
               TRY_CONVERT(DATE, LEFT(r.registration_date, 10), 23), TRY_CONVERT(DATE, LEFT(r.registration_validity, 10), 23),
               r.maker_name, r.model_name, r.colour, r.body_type, TRY_CONVERT(DATE, LEFT(r.mfg_month_year, 10), 23),
               TRY_CONVERT(DECIMAL(14,2), r.vehicle_amount), r.fuel_type, TRY_CONVERT(DECIMAL(8,2), r.fuel_tank_capacity),
               TRY_CONVERT(DECIMAL(8,2), r.brand_mileage), r.tally_asset_ledger, TRY_CONVERT(INT, r.brn_sno), r.fast_tag,
               CASE WHEN UPPER(LEFT(ISNULL(r.vehicle_tracker, 'N'), 1)) = 'Y' THEN 'Y' ELSE 'N' END, r.created_by
        FROM @rows r
        WHERE NOT EXISTS (SELECT 1 FROM dbo.vehicle_master m WHERE m.registration_number = r.registration_number);

        COMMIT TRANSACTION;

        SELECT v.* FROM dbo.vehicle_master v JOIN @Touched t ON t.vehicle_sno = v.vehicle_sno ORDER BY v.vehicle_sno;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

-- ── update: a key that is sent changes the column (a blank clears it); a key that is not sent leaves it alone ───────
CREATE OR ALTER PROCEDURE dbo.sp_nt_UpdateVehicleRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    IF ISJSON(@jsonInput) = 0
        THROW 51000, N'Invalid JSON payload provided.', 1;

    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL SET @id = TRY_CAST(JSON_VALUE(@jsonInput, '$.vehicle_sno') AS INT);
    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.vehicle_master WHERE vehicle_sno = @id)
        THROW 51020, N'Vehicle not found.', 1;

    DECLARE @sent TABLE (k NVARCHAR(60) PRIMARY KEY);
    INSERT INTO @sent SELECT [key] FROM OPENJSON(@jsonInput);

    -- current row, overwritten key by key with what was sent
    DECLARE @reg NVARCHAR(20), @chassis NVARCHAR(30), @engine NVARCHAR(30), @owner NVARCHAR(150), @class NVARCHAR(50), @vtype NVARCHAR(20),
            @regdate DATE, @validity DATE, @maker NVARCHAR(100), @model NVARCHAR(100), @colour NVARCHAR(50), @body NVARCHAR(50),
            @mfg DATE, @amount DECIMAL(14,2), @fuel NVARCHAR(10), @tank DECIMAL(8,2), @mileage DECIMAL(8,2),
            @tally NVARCHAR(100), @brn INT, @tag NVARCHAR(50), @tracker CHAR(1);
    SELECT @reg = registration_number, @chassis = chassis_number, @engine = engine_number, @owner = owner_name, @class = vehicle_class,
           @vtype = vehicle_type, @regdate = registration_date, @validity = registration_validity, @maker = maker_name,
           @model = model_name, @colour = colour, @body = body_type, @mfg = mfg_month_year, @amount = vehicle_amount,
           @fuel = fuel_type, @tank = fuel_tank_capacity, @mileage = brand_mileage, @tally = tally_asset_ledger, @brn = brn_sno,
           @tag = fast_tag, @tracker = vehicle_tracker
    FROM dbo.vehicle_master WHERE vehicle_sno = @id;

    DECLARE @t NVARCHAR(400);
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'registration_number')
    BEGIN
        SET @reg = UPPER(REPLACE(NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.registration_number'))), N''), N' ', N''));
        IF @reg IS NULL THROW 51002, N'Registration number is required.', 1;
        IF LEN(@reg) > 20 THROW 51003, N'Registration number is too long (20 characters at most).', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'chassis_number') SET @chassis = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.chassis_number'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'engine_number')  SET @engine  = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.engine_number'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'owner_name')     SET @owner   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.owner_name'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'vehicle_class')  SET @class   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.vehicle_class'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'vehicle_type')
    BEGIN
        SET @vtype = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.vehicle_type'))), N'');
        IF @vtype IS NOT NULL AND @vtype NOT IN (N'Two Wheeler', N'Four Wheeler', N'Bus', N'Truck')
            THROW 51005, N'Vehicle type must be Two Wheeler, Four Wheeler, Bus or Truck.', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'registration_date')
    BEGIN
        SET @t = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.registration_date'))), N'');
        SET @regdate = TRY_CONVERT(DATE, LEFT(@t, 10), 23);
        IF @t IS NOT NULL AND @regdate IS NULL THROW 51008, N'A date is not valid (use YYYY-MM-DD).', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'registration_validity')
    BEGIN
        SET @t = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.registration_validity'))), N'');
        SET @validity = TRY_CONVERT(DATE, LEFT(@t, 10), 23);
        IF @t IS NOT NULL AND @validity IS NULL THROW 51008, N'A date is not valid (use YYYY-MM-DD).', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'maker_name') SET @maker  = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.maker_name'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'model_name') SET @model  = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.model_name'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'colour')     SET @colour = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.colour'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'body_type')  SET @body   = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.body_type'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'mfg_month_year')
    BEGIN
        SET @t = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.mfg_month_year'))), N'');
        SET @mfg = TRY_CONVERT(DATE, LEFT(@t, 10), 23);
        IF @t IS NOT NULL AND @mfg IS NULL THROW 51008, N'A date is not valid (use YYYY-MM-DD).', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'vehicle_amount')
    BEGIN
        SET @t = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.vehicle_amount'))), N'');
        SET @amount = TRY_CONVERT(DECIMAL(14,2), @t);
        IF @t IS NOT NULL AND (@amount IS NULL OR @amount < 0) THROW 51009, N'Vehicle amount, fuel tank capacity and brand mileage must be numbers, 0 or more.', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'fuel_type')
    BEGIN
        SET @fuel = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.fuel_type'))), N'');
        IF @fuel IS NOT NULL AND @fuel NOT IN (N'Petrol', N'Diesel', N'EV') THROW 51006, N'Fuel type must be Petrol, Diesel or EV.', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'fuel_tank_capacity')
    BEGIN
        SET @t = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.fuel_tank_capacity'))), N'');
        SET @tank = TRY_CONVERT(DECIMAL(8,2), @t);
        IF @t IS NOT NULL AND (@tank IS NULL OR @tank < 0) THROW 51009, N'Vehicle amount, fuel tank capacity and brand mileage must be numbers, 0 or more.', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'brand_mileage')
    BEGIN
        SET @t = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.brand_mileage'))), N'');
        SET @mileage = TRY_CONVERT(DECIMAL(8,2), @t);
        IF @t IS NOT NULL AND (@mileage IS NULL OR @mileage < 0) THROW 51009, N'Vehicle amount, fuel tank capacity and brand mileage must be numbers, 0 or more.', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'tally_asset_ledger') SET @tally = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.tally_asset_ledger'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'brn_sno')
    BEGIN
        SET @t = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.brn_sno'))), N'');
        SET @brn = TRY_CONVERT(INT, @t);
        IF @t IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.branch_master WHERE brn_sno = @brn) THROW 51011, N'The branch chosen does not exist.', 1;
    END;
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'fast_tag') SET @tag = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.fast_tag'))), N'');
    IF EXISTS (SELECT 1 FROM @sent WHERE k = 'vehicle_tracker')
    BEGIN
        SET @t = NULLIF(LTRIM(RTRIM(JSON_VALUE(@jsonInput, '$.vehicle_tracker'))), N'');
        IF @t IS NOT NULL AND @t NOT IN (N'Y', N'N', N'Yes', N'No', N'YES', N'NO') THROW 51007, N'Vehicle tracker must be Yes or No.', 1;
        SET @tracker = CASE WHEN UPPER(LEFT(ISNULL(@t, 'N'), 1)) = 'Y' THEN 'Y' ELSE 'N' END;
    END;

    IF @regdate IS NOT NULL AND @validity IS NOT NULL AND @validity < @regdate
        THROW 51010, N'Registration validity cannot be before the registration date.', 1;
    IF EXISTS (SELECT 1 FROM dbo.vehicle_master WHERE registration_number = @reg AND vehicle_sno <> @id)
        THROW 51012, N'A vehicle with this registration number already exists.', 1;
    IF @chassis IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.vehicle_master WHERE chassis_number = @chassis AND vehicle_sno <> @id)
        THROW 51013, N'Another vehicle already has this chassis number.', 1;
    IF @engine IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.vehicle_master WHERE engine_number = @engine AND vehicle_sno <> @id)
        THROW 51014, N'Another vehicle already has this engine number.', 1;

    UPDATE dbo.vehicle_master SET
        registration_number = @reg, chassis_number = @chassis, engine_number = @engine, owner_name = @owner, vehicle_class = @class,
        vehicle_type = @vtype, registration_date = @regdate, registration_validity = @validity, maker_name = @maker,
        model_name = @model, colour = @colour, body_type = @body, mfg_month_year = @mfg, vehicle_amount = @amount, fuel_type = @fuel,
        fuel_tank_capacity = @tank, brand_mileage = @mileage, tally_asset_ledger = @tally, brn_sno = @brn, fast_tag = @tag,
        vehicle_tracker = @tracker, modified_by = JSON_VALUE(@jsonInput, '$.modified_by'), modified_at = GETDATE()
    WHERE vehicle_sno = @id;

    SELECT * FROM dbo.vehicle_master WHERE vehicle_sno = @id;
END
GO

-- ── delete: soft ───────────────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.sp_nt_DeleteVehicleRecords
    @jsonInput NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @id INT = TRY_CAST(JSON_VALUE(@jsonInput, '$.id') AS INT);
    IF @id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.vehicle_master WHERE vehicle_sno = @id)
        THROW 51020, N'Vehicle not found.', 1;

    UPDATE dbo.vehicle_master SET is_active = 'N', modified_at = GETDATE() WHERE vehicle_sno = @id;
    SELECT @id AS vehicle_sno, 'N' AS is_active, 'SUCCESS' AS status;
END
GO

-- ── screen row: "Vehicle Master" in the Individual Masters group ───────────────────────────────────────────────────
DECLARE @group_id INT = (SELECT TOP 1 group_id FROM dbo.screen_group WHERE group_name = N'Individual Masters');
DECLARE @parent   INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'masters');
IF @group_id IS NULL OR @parent IS NULL
    THROW 51030, 'screen_group "Individual Masters" or the "Masters" screen row is missing (run 151 first).', 1;
IF EXISTS (SELECT 1 FROM dbo.screens WHERE screen_name = N'Vehicle Master' AND ISNULL(comp, '') <> 'masters.VehicleMaster')
    THROW 51031, 'A different screen is already called "Vehicle Master".', 1;

IF NOT EXISTS (SELECT 1 FROM dbo.screens WHERE comp = 'masters.VehicleMaster')
    INSERT INTO dbo.screens (screen_name, screen_code, parent_screen_id, display_order, is_active, group_id, comp, comp_img, staff_only)
    VALUES (N'Vehicle Master', 'S5', @parent, (SELECT ISNULL(MAX(display_order), 0) + 1 FROM dbo.screens WHERE group_id = @group_id),
            'Y', @group_id, 'masters.VehicleMaster', 'Table', 'N');
ELSE
    UPDATE dbo.screens SET is_active = 'Y' WHERE comp = 'masters.VehicleMaster' AND is_active <> 'Y';
GO

-- ── access: KTM1148 gets the new row with the permissions they already hold on "Masters" ───────────────────────────
-- Anyone else keeps no access (a master tile shows only to users who hold its screen row). Re-running leaves a row
-- the user already holds alone.
DECLARE @vehicle_screen INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'masters.VehicleMaster');
DECLARE @masters_screen INT = (SELECT TOP 1 screen_id FROM dbo.screens WHERE comp = 'masters');

UPDATE u
SET u.screens_json = (
        SELECT a.screen_id, JSON_QUERY(a.permissions) AS permissions
        FROM (
            SELECT e.screen_id, e.permissions
            FROM OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id', permissions NVARCHAR(MAX) '$.permissions' AS JSON) e
            UNION ALL
            SELECT @vehicle_screen, m.permissions
        ) a
        FOR JSON PATH
    ),
    u.updated_date = GETDATE()
FROM dbo.nt_user_permissions_json u
CROSS APPLY (
    SELECT TOP 1 x.permissions
    FROM OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id', permissions NVARCHAR(MAX) '$.permissions' AS JSON) x
    WHERE x.screen_id = @masters_screen
) m
WHERE u.ecno = 'KTM1148'
  AND u.is_active = 'Y'
  AND ISJSON(u.screens_json) = 1
  AND ISNULL(m.permissions, '[]') <> '[]'
  AND NOT EXISTS (SELECT 1 FROM OPENJSON(u.screens_json) WITH (screen_id INT '$.screen_id') h WHERE h.screen_id = @vehicle_screen);
GO

-- ── seed: the vehicle on the sheet (blank / placeholder cells of the sheet stay blank) ─────────────────────────────
-- The sheet's colour cell holds a damaged character ("CAF? WHITE"); read here as CAFE WHITE. Fuel type and vehicle type
-- hold the template's pick-list text ("Perol/Disel/EV", "Two / Four/ Bus / Truck"), i.e. nothing was chosen. "Now using" is
-- HSR, which is Hosur - two Hosur branches exist (brn 5 and 12), so the branch is left for the user to pick.
IF NOT EXISTS (SELECT 1 FROM dbo.vehicle_master WHERE registration_number = N'TN66AV3299')
    INSERT INTO dbo.vehicle_master (registration_number, chassis_number, engine_number, owner_name, vehicle_class,
        registration_date, registration_validity, maker_name, model_name, colour, body_type, mfg_month_year,
        tally_asset_ledger, vehicle_tracker, created_by)
    VALUES (N'TN66AV3299', N'MBJUYMMISSG182335', N'M15DNE44668', N'SPACE TEXTILES PRIVATE LIMITED', N'CAR',
        '2025-08-28', '2040-08-27', N'TOYOTA KIRLOSKER MOTOR PVT LDT', N'URBAN CRUSER HYREDER V HYBRED', N'CAFE WHITE',
        N'RGID PASSENGER CAR', '2025-07-01', N'CBE-3', 'Y', 'KTM1148');
GO
