# Data dictionary

Source: City of Edmonton Open Data, **311 Requests** (`q7ua-agfg`), used under the City of
Edmonton Open Data Terms of Use. The City publishes neighbourhood- and ward-level locations
only (no exact addresses), so this project handles no personal information.

## dw.fact_request (one row per 311 request)

| Column | Type | Meaning |
|---|---|---|
| request_id | nvarchar(50) | 311 ticket id (`row_id` in the source). Primary key. |
| created_at / closed_at | datetime2 | Edmonton local time, as published. `closed_at` is NULL while open or when the source date was impossible. |
| created_date_key / closed_date_key | int | FK to `dim_date` (yyyymmdd). |
| service_key, ward_key, neighbourhood_key, status_key, channel_key | int | FKs to dimensions. Key 0 = Unknown. |
| is_closed | bit | 0 when status is `Open` or `In Progress`, else 1. |
| hours_to_close / days_to_close | decimal | Resolution time for closed requests. |
| sla_target_days | decimal | Derived target for this service type (see `dw.sla_target`). |
| sla_breached | bit | Closed: took longer than target. Open: already older than target. NULL if unknown. |
| dq_flags | varchar | Comma list: `OPEN_WITH_CLOSE_DATE`, `CLOSED_BEFORE_CREATED`, `CLOSED_NO_DATE`, `NO_WARD`, `NO_CATEGORY`. |

## dw.fact_backlog_weekly (one row per Sunday × service × ward)

| Column | Meaning |
|---|---|
| week_end_date_key | The Sunday; snapshot taken at the end of that day. |
| open_requests | Requests open at that moment. |
| open_past_target | Of those, how many were already older than their SLA target. |

## Dimensions

| Table | Grain | Notes |
|---|---|---|
| dim_date | day, 2014–2032 | Monday-start weeks, `season` (Winter = Dec–Feb). |
| dim_ward | ward | Edmonton's 12 wards + Unknown. |
| dim_neighbourhood | neighbourhood | Natural key = City id (name if id missing). |
| dim_service | area > category > description | Matched by SHA-256 of the three levels. |
| dim_status | status + detail text | `is_closed` derived from status. |
| dim_channel | channel × referral type | How the request arrived and whether 311 referred it. |

## dw.sla_target

The City does not publish its internal service targets, so targets are **derived**: the
80th-percentile resolution time per service type over a 12-month baseline ending 60 days
ago (fallback: category, then city-wide; floor 1 day). Treat SLA figures as "slower than
80% of similar past requests", not as official City performance.
