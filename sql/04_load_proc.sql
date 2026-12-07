-- Text cleaning used for every column: tabs -> spaces, collapse repeated spaces,
-- trim, and turn empty strings into NULL.
CREATE OR ALTER FUNCTION dw.fn_clean_text (@s NVARCHAR(4000))
RETURNS NVARCHAR(4000)
WITH SCHEMABINDING
AS
BEGIN
    RETURN NULLIF(TRIM(REPLACE(REPLACE(REPLACE(REPLACE(@s, CHAR(9), N' '), N'    ', N' '), N'  ', N' '), N'  ', N' ')), N'');
END
GO

/*
dw.usp_load_requests: staging batch -> star schema.

  1. type + clean every column (TRY_CONVERT, so bad values become NULL instead of failing)
  2. reject rows with no id or no created date; keep one row per request
  3. apply business rules (open vs closed, impossible dates) and record data-quality flags
  4. add any new dimension members
  5. MERGE into dw.fact_request (insert new requests, update changed ones)
  6. refresh SLA status and recent backlog snapshots, log the run, clear staging

Called by the Python loader with the batch's load_id. Safe to re-run for the same data.
*/
CREATE OR ALTER PROCEDURE dw.usp_load_requests
    @load_id UNIQUEIDENTIFIER
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @staged INT, @rejected INT, @inserted INT, @updated INT;
    DECLARE @actions TABLE (merge_action NVARCHAR(10));

    SELECT @staged = COUNT(*) FROM stg.requests_raw WHERE load_id = @load_id;

    ---------------------------------------------------------------------------
    -- 1. Type and clean
    ---------------------------------------------------------------------------
    SELECT
        dw.fn_clean_text(row_id)                                                AS request_id,
        TRY_CONVERT(DATETIME2(0), dw.fn_clean_text(date_created))               AS created_at,
        TRY_CONVERT(DATETIME2(0), dw.fn_clean_text(date_closed))                AS closed_at_raw,
        dw.fn_clean_text(request_status)                                        AS request_status,
        dw.fn_clean_text(status_detail)                                         AS status_detail,
        dw.fn_clean_text(service_area)                                          AS service_area,
        dw.fn_clean_text(service_category)                                      AS service_category,
        dw.fn_clean_text(service_description)                                   AS service_description,
        dw.fn_clean_text(interaction_channel)                                   AS interaction_channel,
        dw.fn_clean_text(referral_type)                                         AS referral_type,
        TRY_CONVERT(INT, dw.fn_clean_text(neighbourhood_id))                    AS neighbourhood_id,
        dw.fn_clean_text(neighbourhood)                                         AS neighbourhood,
        dw.fn_clean_text(ward)                                                  AS ward,
        TRY_CONVERT(DECIMAL(9,6), TRY_CONVERT(FLOAT, nbhd_latitude))            AS nbhd_latitude,
        TRY_CONVERT(DECIMAL(9,6), TRY_CONVERT(FLOAT, nbhd_longitude))           AS nbhd_longitude,
        TRY_CONVERT(DECIMAL(9,6), TRY_CONVERT(FLOAT, ward_latitude))            AS ward_latitude,
        TRY_CONVERT(DECIMAL(9,6), TRY_CONVERT(FLOAT, ward_longitude))           AS ward_longitude
    INTO #typed
    FROM stg.requests_raw
    WHERE load_id = @load_id;

    -- Rows we cannot use at all: no request id or no parseable created date.
    SELECT @rejected = COUNT(*) FROM #typed WHERE request_id IS NULL OR created_at IS NULL;

    ---------------------------------------------------------------------------
    -- 2 + 3. Validate, de-duplicate, apply business rules
    --   * The same request can appear twice in one pull (it changed status mid-pull);
    --     keep the most complete version: closed beats open, then latest dates.
    --   * 'Open' and 'In Progress' mean open; any other status means closed.
    --   * A close time before the create time is impossible: keep the request, drop the
    --     time, flag it. Same for an open request that carries a close time.
    ---------------------------------------------------------------------------
    ;WITH ranked AS (
        SELECT *,
               ROW_NUMBER() OVER (
                   PARTITION BY request_id
                   ORDER BY CASE WHEN closed_at_raw IS NULL THEN 1 ELSE 0 END,
                            closed_at_raw DESC, created_at DESC) AS rn
        FROM #typed
        WHERE request_id IS NOT NULL AND created_at IS NOT NULL
    )
    SELECT
        r.request_id,
        r.created_at,
        CASE WHEN s.is_closed = 1 AND r.closed_at_raw >= r.created_at THEN r.closed_at_raw END AS closed_at,
        s.request_status,
        COALESCE(r.status_detail, N'(none)')                AS status_detail,
        s.is_closed,
        COALESCE(r.service_area, N'Unclassified')           AS service_area,
        COALESCE(r.service_category, N'Unclassified')       AS service_category,
        COALESCE(r.service_description, N'Unclassified')    AS service_description,
        COALESCE(r.interaction_channel, N'Unknown')         AS interaction_channel,
        COALESCE(r.referral_type, N'Unknown')               AS referral_type,
        r.neighbourhood_id,
        r.neighbourhood,
        CASE WHEN r.neighbourhood_id IS NOT NULL THEN CAST(r.neighbourhood_id AS NVARCHAR(20))
             WHEN r.neighbourhood IS NOT NULL THEN N'NAME:' + UPPER(r.neighbourhood) END AS neighbourhood_nk,
        r.ward,
        r.nbhd_latitude, r.nbhd_longitude, r.ward_latitude, r.ward_longitude,
        NULLIF(CONCAT_WS(',',
            IIF(s.is_closed = 0 AND r.closed_at_raw IS NOT NULL, 'OPEN_WITH_CLOSE_DATE', NULL),
            IIF(r.closed_at_raw < r.created_at, 'CLOSED_BEFORE_CREATED', NULL),
            IIF(s.is_closed = 1 AND r.closed_at_raw IS NULL, 'CLOSED_NO_DATE', NULL),
            IIF(r.ward IS NULL, 'NO_WARD', NULL),
            IIF(r.service_category IS NULL, 'NO_CATEGORY', NULL)), '') AS dq_flags
    INTO #clean0
    FROM ranked r
    CROSS APPLY (
        SELECT st.request_status,
               CASE WHEN st.request_status IN (N'Open', N'In Progress') THEN 0 ELSE 1 END AS is_closed
        FROM (SELECT COALESCE(r.request_status,
                              CASE WHEN r.closed_at_raw IS NULL THEN N'Open' ELSE N'Closed' END) AS request_status) st
    ) s
    WHERE r.rn = 1;

    -- Natural-key hashes used to match dim_service / dim_status rows.
    SELECT *,
           CAST(HASHBYTES('SHA2_256', CONCAT(service_area, N'|', service_category, N'|', service_description)) AS BINARY(32)) AS service_hash,
           CAST(HASHBYTES('SHA2_256', CONCAT(request_status, N'|', status_detail)) AS BINARY(32)) AS status_hash
    INTO #clean
    FROM #clean0;

    BEGIN TRANSACTION;

    ---------------------------------------------------------------------------
    -- 4. New dimension members
    ---------------------------------------------------------------------------
    INSERT dw.dim_ward (ward_name, latitude, longitude)
    SELECT c.ward, MAX(c.ward_latitude), MAX(c.ward_longitude)
    FROM #clean c
    WHERE c.ward IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM dw.dim_ward w WHERE w.ward_name = c.ward)
    GROUP BY c.ward;

    INSERT dw.dim_neighbourhood (neighbourhood_nk, neighbourhood_id, neighbourhood_name, ward_name, latitude, longitude)
    SELECT c.neighbourhood_nk, MAX(c.neighbourhood_id), COALESCE(MAX(c.neighbourhood), N'Unknown'),
           MAX(c.ward), MAX(c.nbhd_latitude), MAX(c.nbhd_longitude)
    FROM #clean c
    WHERE c.neighbourhood_nk IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM dw.dim_neighbourhood n WHERE n.neighbourhood_nk = c.neighbourhood_nk)
    GROUP BY c.neighbourhood_nk;

    INSERT dw.dim_service (nk_hash, service_area, service_category, service_description)
    SELECT c.service_hash, MAX(c.service_area), MAX(c.service_category), MAX(c.service_description)
    FROM #clean c
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_service s WHERE s.nk_hash = c.service_hash)
    GROUP BY c.service_hash;

    INSERT dw.dim_status (nk_hash, request_status, status_detail, is_closed)
    SELECT c.status_hash, MAX(c.request_status), MAX(c.status_detail), MAX(CAST(c.is_closed AS INT))
    FROM #clean c
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_status s WHERE s.nk_hash = c.status_hash)
    GROUP BY c.status_hash;

    INSERT dw.dim_channel (interaction_channel, referral_type)
    SELECT DISTINCT c.interaction_channel, c.referral_type
    FROM #clean c
    WHERE NOT EXISTS (SELECT 1 FROM dw.dim_channel ch
                      WHERE ch.interaction_channel = c.interaction_channel
                        AND ch.referral_type = c.referral_type);

    ---------------------------------------------------------------------------
    -- 5. Upsert the fact table
    ---------------------------------------------------------------------------
    MERGE dw.fact_request AS t
    USING (
        SELECT
            c.request_id,
            c.created_at,
            c.closed_at,
            CONVERT(INT, CONVERT(CHAR(8), c.created_at, 112))                       AS created_date_key,
            CONVERT(INT, CONVERT(CHAR(8), c.closed_at, 112))                        AS closed_date_key,
            sv.service_key,
            COALESCE(w.ward_key, 0)                                                  AS ward_key,
            COALESCE(n.neighbourhood_key, 0)                                         AS neighbourhood_key,
            st.status_key,
            ch.channel_key,
            c.is_closed,
            CAST(DATEDIFF(MINUTE, c.created_at, c.closed_at) / 60.0 AS DECIMAL(10,2)) AS hours_to_close,
            c.dq_flags
        FROM #clean c
        JOIN dw.dim_service sv ON sv.nk_hash = c.service_hash
        JOIN dw.dim_status  st ON st.nk_hash = c.status_hash
        JOIN dw.dim_channel ch ON ch.interaction_channel = c.interaction_channel
                              AND ch.referral_type = c.referral_type
        LEFT JOIN dw.dim_ward w ON w.ward_name = c.ward
        LEFT JOIN dw.dim_neighbourhood n ON n.neighbourhood_nk = c.neighbourhood_nk
    ) AS s
    ON t.request_id = s.request_id
    -- Only touch rows that actually changed (EXCEPT treats NULL = NULL as equal).
    WHEN MATCHED AND EXISTS (
        SELECT s.created_at, s.closed_at, s.service_key, s.ward_key, s.neighbourhood_key,
               s.status_key, s.channel_key, s.is_closed, s.dq_flags
        EXCEPT
        SELECT t.created_at, t.closed_at, t.service_key, t.ward_key, t.neighbourhood_key,
               t.status_key, t.channel_key, t.is_closed, t.dq_flags
    ) THEN UPDATE SET
        created_at        = s.created_at,
        closed_at         = s.closed_at,
        created_date_key  = s.created_date_key,
        closed_date_key   = s.closed_date_key,
        service_key       = s.service_key,
        ward_key          = s.ward_key,
        neighbourhood_key = s.neighbourhood_key,
        status_key        = s.status_key,
        channel_key       = s.channel_key,
        is_closed         = s.is_closed,
        hours_to_close    = s.hours_to_close,
        dq_flags          = s.dq_flags,
        last_loaded_at    = SYSUTCDATETIME(),
        last_load_id      = @load_id
    WHEN NOT MATCHED BY TARGET THEN INSERT (
        request_id, created_at, closed_at, created_date_key, closed_date_key, service_key, ward_key,
        neighbourhood_key, status_key, channel_key, is_closed, hours_to_close, dq_flags,
        last_loaded_at, last_load_id)
    VALUES (
        s.request_id, s.created_at, s.closed_at, s.created_date_key, s.closed_date_key, s.service_key, s.ward_key,
        s.neighbourhood_key, s.status_key, s.channel_key, s.is_closed, s.hours_to_close, s.dq_flags,
        SYSUTCDATETIME(), @load_id)
    OUTPUT $action INTO @actions;

    SELECT @inserted = COUNT(CASE WHEN merge_action = 'INSERT' THEN 1 END),
           @updated  = COUNT(CASE WHEN merge_action = 'UPDATE' THEN 1 END)
    FROM @actions;

    ---------------------------------------------------------------------------
    -- 6. Derived data, logging, cleanup
    ---------------------------------------------------------------------------
    EXEC dw.usp_apply_sla @load_id = @load_id;
    EXEC dw.usp_rebuild_backlog @full = 0;

    DELETE FROM stg.requests_raw WHERE load_id = @load_id;

    UPDATE etl.load_log
    SET finished_at   = SYSUTCDATETIME(),
        rows_staged   = @staged,
        rows_rejected = @rejected,
        rows_inserted = @inserted,
        rows_updated  = @updated,
        status        = 'succeeded'
    WHERE load_id = @load_id;

    COMMIT TRANSACTION;
END
GO
