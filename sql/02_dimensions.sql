-- Dimensions. Surrogate keys are INT identities; key 0 is the "Unknown" member so the
-- fact table never needs NULL foreign keys (except closed_date_key for open requests).

------------------------------------------------------------------------------
-- dim_date: one row per calendar day, 2014-01-01 .. 2032-12-31
------------------------------------------------------------------------------
IF OBJECT_ID('dw.dim_date') IS NULL
CREATE TABLE dw.dim_date (
    date_key      INT          NOT NULL PRIMARY KEY,   -- yyyymmdd
    full_date     DATE         NOT NULL UNIQUE,
    [year]        SMALLINT     NOT NULL,
    [quarter]     TINYINT      NOT NULL,
    [month]       TINYINT      NOT NULL,
    month_name    VARCHAR(10)  NOT NULL,
    year_month    CHAR(7)      NOT NULL,               -- '2026-03'
    iso_week      TINYINT      NOT NULL,
    week_start    DATE         NOT NULL,               -- Monday of that week
    day_of_week   TINYINT      NOT NULL,               -- 1 = Monday .. 7 = Sunday
    day_name      VARCHAR(10)  NOT NULL,
    is_weekend    BIT          NOT NULL,
    season        VARCHAR(6)   NOT NULL                -- Winter = Dec-Feb, Spring = Mar-May, ...
);
GO
IF NOT EXISTS (SELECT 1 FROM dw.dim_date)
BEGIN
    -- (@@DATEFIRST + weekday) trick gives Monday = 1 regardless of server language settings.
    ;WITH n AS (
        SELECT TOP (DATEDIFF(DAY, '2014-01-01', '2032-12-31') + 1)
               ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS i
        FROM sys.all_objects a CROSS JOIN sys.all_objects b
    ), d AS (
        SELECT DATEADD(DAY, i, CAST('2014-01-01' AS DATE)) AS dt FROM n
    ), d2 AS (
        SELECT dt, ((DATEPART(WEEKDAY, dt) + @@DATEFIRST - 2) % 7) + 1 AS dow FROM d
    )
    INSERT dw.dim_date
    SELECT CONVERT(INT, FORMAT(dt, 'yyyyMMdd')),
           dt,
           YEAR(dt),
           DATEPART(QUARTER, dt),
           MONTH(dt),
           DATENAME(MONTH, dt),
           FORMAT(dt, 'yyyy-MM'),
           DATEPART(ISO_WEEK, dt),
           DATEADD(DAY, 1 - dow, dt),
           dow,
           DATENAME(WEEKDAY, dt),
           CASE WHEN dow IN (6, 7) THEN 1 ELSE 0 END,
           CASE WHEN MONTH(dt) IN (12, 1, 2) THEN 'Winter'
                WHEN MONTH(dt) IN (3, 4, 5)  THEN 'Spring'
                WHEN MONTH(dt) IN (6, 7, 8)  THEN 'Summer'
                ELSE 'Fall' END
    FROM d2;
END
GO

------------------------------------------------------------------------------
-- dim_ward: Edmonton's 12 wards
------------------------------------------------------------------------------
IF OBJECT_ID('dw.dim_ward') IS NULL
CREATE TABLE dw.dim_ward (
    ward_key    INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    ward_name   NVARCHAR(100) NOT NULL UNIQUE,
    latitude    DECIMAL(9,6)  NULL,
    longitude   DECIMAL(9,6)  NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM dw.dim_ward WHERE ward_key = 0)
BEGIN
    SET IDENTITY_INSERT dw.dim_ward ON;
    INSERT dw.dim_ward (ward_key, ward_name) VALUES (0, N'Unknown');
    SET IDENTITY_INSERT dw.dim_ward OFF;
END
GO

------------------------------------------------------------------------------
-- dim_neighbourhood (natural key = City neighbourhood id; name used if id missing)
------------------------------------------------------------------------------
IF OBJECT_ID('dw.dim_neighbourhood') IS NULL
CREATE TABLE dw.dim_neighbourhood (
    neighbourhood_key   INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    neighbourhood_nk    NVARCHAR(220) NOT NULL UNIQUE,
    neighbourhood_id    INT           NULL,
    neighbourhood_name  NVARCHAR(200) NOT NULL,
    ward_name           NVARCHAR(100) NULL,
    latitude            DECIMAL(9,6)  NULL,
    longitude           DECIMAL(9,6)  NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM dw.dim_neighbourhood WHERE neighbourhood_key = 0)
BEGIN
    SET IDENTITY_INSERT dw.dim_neighbourhood ON;
    INSERT dw.dim_neighbourhood (neighbourhood_key, neighbourhood_nk, neighbourhood_name)
    VALUES (0, N'UNKNOWN', N'Unknown');
    SET IDENTITY_INSERT dw.dim_neighbourhood OFF;
END
GO

------------------------------------------------------------------------------
-- dim_service: area > category > description hierarchy.
-- nk_hash is a SHA-256 of the three levels: the combined text is too long for a
-- unique index (SQL Server's 1,700-byte key limit), the hash is not.
------------------------------------------------------------------------------
IF OBJECT_ID('dw.dim_service') IS NULL
CREATE TABLE dw.dim_service (
    service_key          INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    nk_hash              BINARY(32)    NOT NULL UNIQUE,
    service_area         NVARCHAR(200) NOT NULL,
    service_category     NVARCHAR(200) NOT NULL,
    service_description  NVARCHAR(400) NOT NULL
);
GO

------------------------------------------------------------------------------
-- dim_status: status + the detailed outcome text
------------------------------------------------------------------------------
IF OBJECT_ID('dw.dim_status') IS NULL
CREATE TABLE dw.dim_status (
    status_key      INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    nk_hash         BINARY(32)     NOT NULL UNIQUE,
    request_status  NVARCHAR(100)  NOT NULL,
    status_detail   NVARCHAR(1000) NOT NULL,
    is_closed       BIT            NOT NULL
);
GO

------------------------------------------------------------------------------
-- dim_channel: how the request came in, and whether 311 resolved it or referred it
------------------------------------------------------------------------------
IF OBJECT_ID('dw.dim_channel') IS NULL
CREATE TABLE dw.dim_channel (
    channel_key          INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
    interaction_channel  NVARCHAR(100) NOT NULL,
    referral_type        NVARCHAR(100) NOT NULL,
    CONSTRAINT uq_dim_channel UNIQUE (interaction_channel, referral_type)
);
GO
