"""Pipeline configuration.

Every setting can be overridden with an environment variable (Azure Function app
settings, local.settings.json, or your shell), so the same code runs locally and
in Azure without edits.
"""

from __future__ import annotations

import os
from dataclasses import dataclass, field

# City of Edmonton Open Data portal (Socrata SODA API), dataset "311 Requests".
# Landing page: https://data.edmonton.ca/d/q7ua-agfg
# Rolling window: current year plus the previous two years. Older years live in
# separate archive datasets (e.g. 2019 = rb8e-6i3k) if you want more history.
SODA_DOMAIN = "data.edmonton.ca"
DEFAULT_DATASET_ID = "q7ua-agfg"

# Columns we keep. Run scripts/profile_api.py first: it prints the real column
# list so you can confirm these still match what the portal publishes.
FIELDS: tuple[str, ...] = (
    "row_id",
    "date_created",
    "date_closed",
    "request_status",
    "status_detail",
    "service_area",
    "service_category",
    "service_description",
    "interaction_channel",
    "referral_type",
    "neighbourhood_id",
    "neighbourhood",
    "ward",
    "nbhd_latitude",
    "nbhd_longitude",
    "ward_latitude",
    "ward_longitude",
)


def _int(name: str, default: int) -> int:
    value = os.getenv(name)
    return int(value) if value else default


@dataclass(frozen=True)
class Settings:
    dataset_id: str = field(default_factory=lambda: os.getenv("SODA_DATASET_ID", DEFAULT_DATASET_ID))
    app_token: str | None = field(default_factory=lambda: os.getenv("SODA_APP_TOKEN") or None)
    page_size: int = field(default_factory=lambda: _int("SODA_PAGE_SIZE", 50_000))
    timeout_s: int = field(default_factory=lambda: _int("SODA_TIMEOUT_S", 120))

    # Incremental window. Each daily run re-pulls:
    #   * every request CREATED in the last CREATED_LOOKBACK_DAYS (catches late edits), and
    #   * every request CLOSED in the last CLOSED_LOOKBACK_DAYS (catches old requests that
    #     finally closed, so open tickets never get stuck as "open" in the warehouse).
    created_lookback_days: int = field(default_factory=lambda: _int("CREATED_LOOKBACK_DAYS", 14))
    closed_lookback_days: int = field(default_factory=lambda: _int("CLOSED_LOOKBACK_DAYS", 7))

    # Raw landing zone. Set STORAGE_ACCOUNT_URL in Azure; set LOCAL_RAW_DIR to write to
    # a local folder instead (handy for development and tests).
    storage_account_url: str | None = field(default_factory=lambda: os.getenv("STORAGE_ACCOUNT_URL") or None)
    raw_container: str = field(default_factory=lambda: os.getenv("RAW_CONTAINER", "raw"))
    local_raw_dir: str | None = field(default_factory=lambda: os.getenv("LOCAL_RAW_DIR") or None)

    # Azure SQL. Preferred: server + database, authenticated with Microsoft Entra ID
    # (managed identity in Azure, your `az login` locally) so no password is stored anywhere.
    # Fallback: a full ODBC connection string in SQL_CONNECTION_STRING.
    sql_server: str | None = field(default_factory=lambda: os.getenv("SQL_SERVER") or None)
    sql_database: str | None = field(default_factory=lambda: os.getenv("SQL_DATABASE") or None)
    sql_connection_string: str | None = field(default_factory=lambda: os.getenv("SQL_CONNECTION_STRING") or None)
    sql_batch_size: int = field(default_factory=lambda: _int("SQL_BATCH_SIZE", 5_000))

    @property
    def resource_url(self) -> str:
        return f"https://{SODA_DOMAIN}/resource/{self.dataset_id}.json"

    @property
    def sql_enabled(self) -> bool:
        return bool(self.sql_connection_string or (self.sql_server and self.sql_database))
