"""Extract 311 requests from the Edmonton Open Data (Socrata SODA) API."""

from __future__ import annotations

import logging
from collections.abc import Iterator
from datetime import datetime

import requests
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

from .config import FIELDS, Settings

log = logging.getLogger(__name__)

SODA_TS_FORMAT = "%Y-%m-%dT%H:%M:%S"


def make_session(settings: Settings) -> requests.Session:
    """HTTP session with retries/backoff for flaky responses and rate limits."""
    retry = Retry(
        total=5,
        backoff_factor=2,  # 2s, 4s, 8s, ...
        status_forcelist=(429, 500, 502, 503, 504),
        allowed_methods=("GET",),
        respect_retry_after_header=True,
    )
    session = requests.Session()
    session.mount("https://", HTTPAdapter(max_retries=retry))
    session.headers["Accept"] = "application/json"
    if settings.app_token:
        # Optional, free: an app token raises Socrata's rate limits.
        session.headers["X-App-Token"] = settings.app_token
    return session


def _ts(value: datetime) -> str:
    return value.strftime(SODA_TS_FORMAT)


def incremental_where(created_since: datetime, closed_since: datetime) -> str:
    """Rows created recently OR closed recently (see Settings for why both)."""
    return f"date_created >= '{_ts(created_since)}' OR date_closed >= '{_ts(closed_since)}'"


def window_where(start: datetime, end: datetime) -> str:
    """Rows created in [start, end). Used for the one-off historical backfill."""
    return f"date_created >= '{_ts(start)}' AND date_created < '{_ts(end)}'"


def normalise(record: dict) -> dict:
    """Keep only the expected fields, as strings (or None). Typing happens in SQL."""
    out = {}
    for name in FIELDS:
        value = record.get(name)
        if value is None or isinstance(value, str):
            out[name] = value
        else:
            out[name] = str(value)
    return out


def iter_pages(session: requests.Session, settings: Settings, where: str) -> Iterator[list[dict]]:
    """Yield pages of normalised records matching a SoQL $where clause.

    Ordering by row_id gives stable paging with $offset.
    """
    offset = 0
    warned_missing: set[str] = set()
    while True:
        params = {
            "$where": where,
            "$order": "row_id",
            "$limit": settings.page_size,
            "$offset": offset,
        }
        resp = session.get(settings.resource_url, params=params, timeout=settings.timeout_s)
        resp.raise_for_status()
        page = resp.json()
        if not page:
            return

        # Schema drift check: warn once if the portal stops publishing a field we expect.
        missing = {f for f in FIELDS if all(f not in r for r in page)} - warned_missing
        if missing:
            log.warning("Fields absent from this page (schema drift?): %s", sorted(missing))
            warned_missing |= missing

        yield [normalise(r) for r in page]
        log.info("Fetched %d rows (offset %d)", len(page), offset)
        if len(page) < settings.page_size:
            return
        offset += settings.page_size
