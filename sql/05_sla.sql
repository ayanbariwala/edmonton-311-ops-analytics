/*
SLA targets.

The open data does not publish the City's internal service-level targets, so this
project DERIVES them from history and says so openly:

    target = the 80th-percentile resolution time for that service type
             ("a request breaches when it takes longer than 80% of similar past requests")

  * Baseline = requests created in the 12 months ending 60 days ago. The 60-day gap lets
    most of those requests close first; otherwise slow requests are missing and targets
    come out too short.
  * Fallback when a service type has fewer than @min_samples closed requests:
    its service category, then the city-wide value.
  * Floor of 1 day, so instant first-contact answers don't "breach" by minutes.

Re-run dw.usp_refresh_sla_targets monthly (or after the backfill), then dw.usp_apply_sla.
*/
IF OBJECT_ID('dw.sla_target') IS NULL
CREATE TABLE dw.sla_target (
    service_key     INT          NOT NULL PRIMARY KEY REFERENCES dw.dim_service (service_key),
    target_days     DECIMAL(6,1) NOT NULL,
    basis           VARCHAR(20)  NOT NULL,    -- 'service p80' | 'category p80' | 'city p80'
    sample_size     INT          NOT NULL,
    baseline_start  DATE         NOT NULL,
    baseline_end    DATE         NOT NULL,
    computed_at     DATETIME2(0) NOT NULL
);
GO

CREATE OR ALTER PROCEDURE dw.usp_refresh_sla_targets
    @min_samples     INT          = 30,
    @floor_days      DECIMAL(6,1) = 1.0,
    @baseline_start  DATE         = NULL,
    @baseline_end    DATE         = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @baseline_end IS NULL   SET @baseline_end   = DATEADD(DAY, -60, CAST(SYSDATETIME() AS DATE));
    IF @baseline_start IS NULL SET @baseline_start = DATEADD(DAY, -365, @baseline_end);

    SELECT f.service_key, s.service_area, s.service_category, CAST(f.days_to_close AS FLOAT) AS days_to_close
    INTO #base
    FROM dw.fact_request f
    JOIN dw.dim_service s ON s.service_key = f.service_key
    WHERE f.is_closed = 1
      AND f.days_to_close IS NOT NULL
      AND f.created_at >= @baseline_start
      AND f.created_at <  @baseline_end;

    -- PERCENTILE_CONT is a window function in T-SQL, hence SELECT DISTINCT.
    SELECT DISTINCT service_key,
           COUNT(*) OVER (PARTITION BY service_key) AS n,
           PERCENTILE_CONT(0.8) WITHIN GROUP (ORDER BY days_to_close) OVER (PARTITION BY service_key) AS p80
    INTO #by_service FROM #base;

    SELECT DISTINCT service_area, service_category,
           COUNT(*) OVER (PARTITION BY service_area, service_category) AS n,
           PERCENTILE_CONT(0.8) WITHIN GROUP (ORDER BY days_to_close) OVER (PARTITION BY service_area, service_category) AS p80
    INTO #by_category FROM #base;

    SELECT DISTINCT COUNT(*) OVER () AS n,
           PERCENTILE_CONT(0.8) WITHIN GROUP (ORDER BY days_to_close) OVER () AS p80
    INTO #city FROM #base;

    BEGIN TRANSACTION;

    DELETE FROM dw.sla_target;

    INSERT dw.sla_target (service_key, target_days, basis, sample_size, baseline_start, baseline_end, computed_at)
    SELECT d.service_key,
           CAST(CASE WHEN x.p80 < @floor_days THEN @floor_days ELSE x.p80 END AS DECIMAL(6,1)),
           x.basis, x.n, @baseline_start, @baseline_end, SYSUTCDATETIME()
    FROM dw.dim_service d
    LEFT JOIN #by_service  bs ON bs.service_key = d.service_key AND bs.n >= @min_samples
    LEFT JOIN #by_category bc ON bc.service_area = d.service_area
                             AND bc.service_category = d.service_category
                             AND bc.n >= @min_samples
    CROSS JOIN #city c
    CROSS APPLY (
        SELECT CASE WHEN bs.service_key IS NOT NULL THEN bs.p80
                    WHEN bc.service_area IS NOT NULL THEN bc.p80
                    ELSE c.p80 END AS p80,
               CASE WHEN bs.service_key IS NOT NULL THEN 'service p80'
                    WHEN bc.service_area IS NOT NULL THEN 'category p80'
                    ELSE 'city p80' END AS basis,
               CASE WHEN bs.service_key IS NOT NULL THEN bs.n
                    WHEN bc.service_area IS NOT NULL THEN bc.n
                    ELSE c.n END AS n
    ) x;

    COMMIT TRANSACTION;

    SELECT basis, COUNT(*) AS service_types, MIN(target_days) AS min_days, MAX(target_days) AS max_days
    FROM dw.sla_target GROUP BY basis;
END
GO

/*
Stamp each request with its target and breach status.
  closed: breached = took longer than the target
  open:   breached = already older than the target (as of now, Edmonton time)

With @load_id (the daily load): only that load's rows plus all open rows.
Without it (after refreshing targets): every row, ONE MONTH AT A TIME. A single
3.6-million-row UPDATE is slow, holds locks for minutes and can hit tool timeouts;
month-sized batches keep each transaction small and let progress survive interruptions.
*/
CREATE OR ALTER PROCEDURE dw.usp_apply_sla
    @load_id UNIQUEIDENTIFIER = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @now DATETIME2(0) =
        CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE 'Mountain Standard Time' AS DATETIME2(0));

    IF @load_id IS NOT NULL
    BEGIN
        UPDATE f
        SET sla_target_days = t.target_days,
            sla_breached = CASE
                WHEN t.target_days IS NULL THEN NULL
                WHEN f.is_closed = 1 AND f.hours_to_close IS NULL THEN NULL
                WHEN f.is_closed = 1 THEN IIF(f.hours_to_close > t.target_days * 24, 1, 0)
                ELSE IIF(DATEDIFF(MINUTE, f.created_at, @now) > t.target_days * 1440, 1, 0)
            END
        FROM dw.fact_request f
        LEFT JOIN dw.sla_target t ON t.service_key = f.service_key
        WHERE f.last_load_id = @load_id OR f.is_closed = 0;
        RETURN;
    END

    DECLARE @month INT, @last_month INT;   -- yyyymm
    SELECT @month = MIN(created_date_key) / 100, @last_month = MAX(created_date_key) / 100
    FROM dw.fact_request;

    WHILE @month <= @last_month
    BEGIN
        UPDATE f
        SET sla_target_days = t.target_days,
            sla_breached = CASE
                WHEN t.target_days IS NULL THEN NULL
                WHEN f.is_closed = 1 AND f.hours_to_close IS NULL THEN NULL
                WHEN f.is_closed = 1 THEN IIF(f.hours_to_close > t.target_days * 24, 1, 0)
                ELSE IIF(DATEDIFF(MINUTE, f.created_at, @now) > t.target_days * 1440, 1, 0)
            END
        FROM dw.fact_request f
        LEFT JOIN dw.sla_target t ON t.service_key = f.service_key
        WHERE f.created_date_key BETWEEN @month * 100 AND @month * 100 + 99;

        -- next month: 202312 -> 202401
        SET @month = CASE WHEN @month % 100 = 12 THEN @month + 89 ELSE @month + 1 END;
    END
END
GO