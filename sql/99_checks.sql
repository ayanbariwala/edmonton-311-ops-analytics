-- Data-quality and health checks. Run by hand (Azure portal Query editor or VS Code)
-- after the backfill and whenever numbers look odd. Screenshot the results for the README.

-- 1. Recent pipeline runs
SELECT TOP (10) started_at, finished_at, status, rows_staged, rows_rejected, rows_inserted, rows_updated,
       LEFT(source_window, 120) AS source_window, LEFT(message, 200) AS message
FROM etl.load_log ORDER BY started_at DESC;

-- 2. Freshness: newest request in the warehouse (should be within ~1 day)
SELECT MAX(created_at) AS newest_request, DATEDIFF(HOUR, MAX(created_at), SYSDATETIME()) AS hours_old
FROM dw.fact_request;

-- 3. Size and open/closed split
SELECT COUNT(*) AS requests, SUM(CAST(is_closed AS INT)) AS closed, SUM(1 - CAST(is_closed AS INT)) AS still_open
FROM dw.fact_request;

-- 4. Data-quality flags (counted per flag)
SELECT TRIM(value) AS flag, COUNT(*) AS requests
FROM dw.fact_request CROSS APPLY STRING_SPLIT(dq_flags, ',')
WHERE dq_flags IS NOT NULL
GROUP BY TRIM(value) ORDER BY requests DESC;

-- 5. Unknown-ward share by referral type. Full Service (answered on the phone) is mostly
--    Unknown: no location is recorded. Referral should be low; if it's high, a join is broken.
SELECT ch.referral_type,
       COUNT(*) AS requests,
       CAST(100.0 * AVG(CASE WHEN f.ward_key = 0 THEN 1.0 ELSE 0 END) AS DECIMAL(5,2))          AS pct_unknown_ward,
       CAST(100.0 * AVG(CASE WHEN f.neighbourhood_key = 0 THEN 1.0 ELSE 0 END) AS DECIMAL(5,2)) AS pct_unknown_neighbourhood
FROM dw.fact_request f
JOIN dw.dim_channel ch ON ch.channel_key = f.channel_key
GROUP BY ch.referral_type
ORDER BY requests DESC;

-- 6. Status values and how they were classified (check 'is_closed' looks right!)
SELECT request_status, is_closed, COUNT(*) AS status_details
FROM dw.dim_status GROUP BY request_status, is_closed ORDER BY request_status;

-- 7. SLA targets by basis
SELECT basis, COUNT(*) AS service_types, MIN(target_days) AS min_days,
       MAX(target_days) AS max_days, MIN(computed_at) AS computed_at
FROM dw.sla_target GROUP BY basis;

-- 8. Requests per month (look for gaps or sudden drops = missing loads)
SELECT d.year_month, COUNT(*) AS requests
FROM dw.fact_request f JOIN dw.dim_date d ON d.date_key = f.created_date_key
GROUP BY d.year_month ORDER BY d.year_month;