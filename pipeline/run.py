"""Pipeline entry points: one incremental daily run, or one historical window."""

from __future__ import annotations

import logging
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

from .config import Settings
from .extract import incremental_where, iter_pages, make_session, window_where
from .load import SqlLoader
from .storage import RawWriter

log = logging.getLogger(__name__)

# The portal publishes timestamps in Edmonton local time with no zone, so windows are
# computed in local time too.
EDMONTON = ZoneInfo("America/Edmonton")


def _run(settings: Settings, where: str, label: str, run_ts: datetime) -> dict:
    session = make_session(settings)
    writer = RawWriter(settings, run_ts)
    loader = SqlLoader(settings, label) if settings.sql_enabled else None
    rows = 0
    try:
        for page in iter_pages(session, settings, where):
            writer.write(page)  # raw copy first, so the data survives a SQL failure
            if loader:
                loader.stage(page)
            rows += len(page)
        summary = loader.finish() if loader else {"status": "raw-only"}
    except Exception as exc:
        if loader:
            loader.fail(repr(exc))
        raise
    finally:
        if loader:
            loader.close()

    summary.update(window=label, rows_fetched=rows, raw_files=len(writer.paths))
    log.info("Run complete: %s", summary)
    return summary


def run_incremental(settings: Settings | None = None, now: datetime | None = None) -> dict:
    settings = settings or Settings()
    now = now or datetime.now(EDMONTON).replace(tzinfo=None)
    created_since = now - timedelta(days=settings.created_lookback_days)
    closed_since = now - timedelta(days=settings.closed_lookback_days)
    where = incremental_where(created_since, closed_since)
    return _run(settings, where, f"incremental: {where}", now)


def run_window(start: datetime, end: datetime, settings: Settings | None = None) -> dict:
    settings = settings or Settings()
    where = window_where(start, end)
    return _run(settings, where, f"backfill: {where}", datetime.now(EDMONTON).replace(tzinfo=None))
