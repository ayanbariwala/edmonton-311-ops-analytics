-- Fact: one row per 311 request (grain = request). Upserted on every load because a
-- request's status, close date and outcome change over its life.
IF OBJECT_ID('dw.fact_request') IS NULL
CREATE TABLE dw.fact_request (
    request_id          NVARCHAR(50)  NOT NULL PRIMARY KEY,
    created_at          DATETIME2(0)  NOT NULL,           -- Edmonton local time, as published
    closed_at           DATETIME2(0)  NULL,               -- NULL while open
    created_date_key    INT           NOT NULL REFERENCES dw.dim_date (date_key),
    closed_date_key     INT           NULL     REFERENCES dw.dim_date (date_key),
    service_key         INT           NOT NULL REFERENCES dw.dim_service (service_key),
    ward_key            INT           NOT NULL REFERENCES dw.dim_ward (ward_key),
    neighbourhood_key   INT           NOT NULL REFERENCES dw.dim_neighbourhood (neighbourhood_key),
    status_key          INT           NOT NULL REFERENCES dw.dim_status (status_key),
    channel_key         INT           NOT NULL REFERENCES dw.dim_channel (channel_key),
    is_closed           BIT           NOT NULL,
    hours_to_close      DECIMAL(10,2) NULL,
    days_to_close       AS CAST(hours_to_close / 24.0 AS DECIMAL(10,2)) PERSISTED,
    sla_target_days     DECIMAL(6,1)  NULL,               -- set by dw.usp_apply_sla
    sla_breached        BIT           NULL,               -- closed late, or still open past target
    dq_flags            VARCHAR(100)  NULL,               -- data-quality issues found while loading
    first_loaded_at     DATETIME2(0)  NOT NULL CONSTRAINT df_fact_first_loaded DEFAULT SYSUTCDATETIME(),
    last_loaded_at      DATETIME2(0)  NOT NULL,
    last_load_id        UNIQUEIDENTIFIER NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'ix_fact_created' AND object_id = OBJECT_ID('dw.fact_request'))
    CREATE INDEX ix_fact_created ON dw.fact_request (created_date_key) INCLUDE (service_key, ward_key, is_closed, hours_to_close, sla_breached);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'ix_fact_open' AND object_id = OBJECT_ID('dw.fact_request'))
    CREATE INDEX ix_fact_open ON dw.fact_request (is_closed, service_key) INCLUDE (created_at, closed_at, ward_key);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'ix_fact_load' AND object_id = OBJECT_ID('dw.fact_request'))
    CREATE INDEX ix_fact_load ON dw.fact_request (last_load_id);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'ix_fact_closed' AND object_id = OBJECT_ID('dw.fact_request'))
    CREATE INDEX ix_fact_closed ON dw.fact_request (closed_at) INCLUDE (created_at, service_key, ward_key);
GO