-- Staging: every column is text, so a bad value never fails the insert.
-- Typing, cleaning and validation happen in dw.usp_load_requests.
IF OBJECT_ID('stg.requests_raw') IS NULL
CREATE TABLE stg.requests_raw (
    load_id              UNIQUEIDENTIFIER NOT NULL,
    row_id               NVARCHAR(50)   NULL,
    date_created         NVARCHAR(40)   NULL,
    date_closed          NVARCHAR(40)   NULL,
    request_status       NVARCHAR(100)  NULL,
    status_detail        NVARCHAR(1000) NULL,
    service_area         NVARCHAR(200)  NULL,
    service_category     NVARCHAR(200)  NULL,
    service_description  NVARCHAR(400)  NULL,
    interaction_channel  NVARCHAR(100)  NULL,
    referral_type        NVARCHAR(100)  NULL,
    neighbourhood_id     NVARCHAR(20)   NULL,
    neighbourhood        NVARCHAR(200)  NULL,
    ward                 NVARCHAR(100)  NULL,
    nbhd_latitude        NVARCHAR(40)   NULL,
    nbhd_longitude       NVARCHAR(40)   NULL,
    ward_latitude        NVARCHAR(40)   NULL,
    ward_longitude       NVARCHAR(40)   NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'ix_requests_raw_load' AND object_id = OBJECT_ID('stg.requests_raw'))
    CREATE INDEX ix_requests_raw_load ON stg.requests_raw (load_id);
GO

-- One row per pipeline run: what was asked for, what happened.
IF OBJECT_ID('etl.load_log') IS NULL
CREATE TABLE etl.load_log (
    load_id        UNIQUEIDENTIFIER NOT NULL PRIMARY KEY,
    started_at     DATETIME2(0)     NOT NULL,
    finished_at    DATETIME2(0)     NULL,
    source_window  NVARCHAR(400)    NULL,
    rows_staged    INT              NULL,
    rows_rejected  INT              NULL,
    rows_inserted  INT              NULL,
    rows_updated   INT              NULL,
    status         VARCHAR(20)      NOT NULL,
    message        NVARCHAR(4000)   NULL
);
GO
