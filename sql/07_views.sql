-- Reporting views: each one answers a business question directly in SQL.
-- Power BI imports the dw tables (star schema); these views are for quick answers,
-- the recommendations memo, and as model inputs.
--
-- Why "Referral" filters: about 60% of 311 contacts are "Full Service" - questions the
-- call centre answers on the spot (schedules, tax questions). They have no location and
-- no crew involved. Ward and crew questions are about Referral requests: work sent to a
-- City department.

/* Q1. Which wards have the slowest resolution times?
   Referral requests (work sent to crews) created in the last 90 days, with a known ward. */
CREATE OR ALTER VIEW rpt.v_ward_scorecard_90d
AS
WITH recent AS (
    SELECT w.ward_name, f.is_closed, f.days_to_close, f.sla_breached
    FROM dw.fact_request f
    JOIN dw.dim_ward w     ON w.ward_key = f.ward_key
    JOIN dw.dim_channel ch ON ch.channel_key = f.channel_key
    WHERE f.created_at >= DATEADD(DAY, -90, CAST(SYSDATETIME() AS DATE))
      AND ch.referral_type = N'Referral'
      AND f.ward_key <> 0
),
medians AS (
    SELECT DISTINCT ward_name,
           PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY days_to_close) OVER (PARTITION BY ward_name) AS median_days_to_close,
           PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY days_to_close) OVER (PARTITION BY ward_name) AS p90_days_to_close
    FROM recent
    WHERE is_closed = 1 AND days_to_close IS NOT NULL
)
SELECT r.ward_name,
       COUNT(*)                                                     AS requests,
       SUM(CAST(r.is_closed AS INT))                                AS closed,
       SUM(CASE WHEN r.is_closed = 0 THEN 1 ELSE 0 END)             AS still_open,
       CAST(m.median_days_to_close AS DECIMAL(8,2))                 AS median_days_to_close,
       CAST(m.p90_days_to_close AS DECIMAL(8,2))                    AS p90_days_to_close,
       CAST(100.0 * SUM(CASE WHEN r.is_closed = 1 AND r.sla_breached = 0 THEN 1 ELSE 0 END)
            / NULLIF(SUM(CASE WHEN r.is_closed = 1 AND r.sla_breached IS NOT NULL THEN 1 ELSE 0 END), 0)
            AS DECIMAL(5,1))                                        AS sla_met_pct
FROM recent r
LEFT JOIN medians m ON m.ward_name = r.ward_name
GROUP BY r.ward_name, m.median_days_to_close, m.p90_days_to_close;
GO

/* Q2. How does demand change with the seasons? Monthly volume by category. */
CREATE OR ALTER VIEW rpt.v_monthly_demand
AS
SELECT d.[year], d.[month], d.year_month, d.season,
       s.service_area, s.service_category,
       ch.referral_type,
       COUNT(*) AS requests
FROM dw.fact_request f
JOIN dw.dim_date d     ON d.date_key = f.created_date_key
JOIN dw.dim_service s  ON s.service_key = f.service_key
JOIN dw.dim_channel ch ON ch.channel_key = f.channel_key
GROUP BY d.[year], d.[month], d.year_month, d.season, s.service_area, s.service_category, ch.referral_type;
GO

/* Q3 input. Weekly crew workload (Referral requests) by category and ward: the
   forecasting model's training data. Weeks with zero requests are absent here;
   the Python step fills them with 0. */
CREATE OR ALTER VIEW rpt.v_weekly_demand
AS
SELECT d.week_start,
       s.service_area, s.service_category,
       w.ward_name,
       COUNT(*) AS requests
FROM dw.fact_request f
JOIN dw.dim_date d     ON d.date_key = f.created_date_key
JOIN dw.dim_service s  ON s.service_key = f.service_key
JOIN dw.dim_ward w     ON w.ward_key = f.ward_key
JOIN dw.dim_channel ch ON ch.channel_key = f.channel_key
WHERE ch.referral_type = N'Referral'
GROUP BY d.week_start, s.service_area, s.service_category, w.ward_name;
GO

/* Service categories ranked by volume, speed and SLA performance (last 365 days). */
CREATE OR ALTER VIEW rpt.v_category_performance_365d
AS
WITH recent AS (
    SELECT s.service_area, s.service_category, f.is_closed, f.days_to_close, f.sla_breached
    FROM dw.fact_request f
    JOIN dw.dim_service s ON s.service_key = f.service_key
    WHERE f.created_at >= DATEADD(DAY, -365, CAST(SYSDATETIME() AS DATE))
),
medians AS (
    SELECT DISTINCT service_area, service_category,
           PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY days_to_close)
               OVER (PARTITION BY service_area, service_category) AS median_days_to_close
    FROM recent
    WHERE is_closed = 1 AND days_to_close IS NOT NULL
)
SELECT r.service_area, r.service_category,
       COUNT(*)                                          AS requests,
       SUM(CASE WHEN r.is_closed = 0 THEN 1 ELSE 0 END)  AS still_open,
       CAST(m.median_days_to_close AS DECIMAL(8,2))      AS median_days_to_close,
       CAST(100.0 * SUM(CASE WHEN r.is_closed = 1 AND r.sla_breached = 0 THEN 1 ELSE 0 END)
            / NULLIF(SUM(CASE WHEN r.is_closed = 1 AND r.sla_breached IS NOT NULL THEN 1 ELSE 0 END), 0)
            AS DECIMAL(5,1))                             AS sla_met_pct
FROM recent r
LEFT JOIN medians m ON m.service_area = r.service_area AND m.service_category = r.service_category
GROUP BY r.service_area, r.service_category, m.median_days_to_close;
GO