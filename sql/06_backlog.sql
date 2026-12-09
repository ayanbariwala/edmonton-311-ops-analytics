/*
Weekly backlog snapshot: how many requests were open at the end of each Sunday,
by service and ward, and how many of those were already past their SLA target.

Why a separate fact: "backlog on a past date" can't be read from current statuses
in Power BI efficiently; snapshotting it makes trend lines trivial.

History is stable: a request open on a past Sunday stays open on that Sunday no
matter when it later closes. So the daily load only recomputes the last few weeks;
run with @full = 1 once after the backfill (and after refreshing SLA targets).
*/
IF OBJECT_ID('dw.fact_backlog_weekly') IS NULL
CREATE TABLE dw.fact_backlog_weekly (
    week_end_date_key  INT NOT NULL REFERENCES dw.dim_date (date_key),
    service_key        INT NOT NULL REFERENCES dw.dim_service (service_key),
    ward_key           INT NOT NULL REFERENCES dw.dim_ward (ward_key),
    open_requests      INT NOT NULL,
    open_past_target   INT NOT NULL,
    CONSTRAINT pk_fact_backlog_weekly PRIMARY KEY (week_end_date_key, service_key, ward_key)
);
GO

CREATE OR ALTER PROCEDURE dw.usp_rebuild_backlog
    @full          BIT = 0,
    @recent_weeks  INT = 4
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @today DATE =
        CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Mountain Standard Time' AS DATE);
    DECLARE @first DATE, @week_key INT, @snapshot_at DATETIME2(0);

    IF @full = 1
        SELECT @first = MIN(CAST(created_at AS DATE)) FROM dw.fact_request;
    ELSE
        SET @first = DATEADD(WEEK, -@recent_weeks, @today);

    -- Snapshot moment = midnight at the end of each Sunday.
    DECLARE weeks CURSOR LOCAL FAST_FORWARD FOR
        SELECT date_key, DATEADD(DAY, 1, CAST(full_date AS DATETIME2(0)))
        FROM dw.dim_date
        WHERE day_of_week = 7 AND full_date BETWEEN @first AND @today
        ORDER BY date_key;

    OPEN weeks;
    FETCH NEXT FROM weeks INTO @week_key, @snapshot_at;

    -- One small transaction per week. "Open at the snapshot" = created before it and
    -- either closed after it (index ix_fact_closed) or still open (index ix_fact_open).
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRANSACTION;

        DELETE FROM dw.fact_backlog_weekly WHERE week_end_date_key = @week_key;

        INSERT dw.fact_backlog_weekly (week_end_date_key, service_key, ward_key, open_requests, open_past_target)
        SELECT @week_key,
               x.service_key,
               x.ward_key,
               COUNT(*),
               SUM(CASE WHEN t.target_days IS NOT NULL
                         AND DATEDIFF(MINUTE, x.created_at, @snapshot_at) > t.target_days * 1440
                        THEN 1 ELSE 0 END)
        FROM (
            SELECT service_key, ward_key, created_at
            FROM dw.fact_request
            WHERE closed_at >= @snapshot_at AND created_at < @snapshot_at
            UNION ALL
            SELECT service_key, ward_key, created_at
            FROM dw.fact_request
            WHERE is_closed = 0 AND created_at < @snapshot_at
        ) AS x
        LEFT JOIN dw.sla_target t ON t.service_key = x.service_key
        GROUP BY x.service_key, x.ward_key;

        COMMIT TRANSACTION;
        FETCH NEXT FROM weeks INTO @week_key, @snapshot_at;
    END

    CLOSE weeks;
    DEALLOCATE weeks;
END
GO