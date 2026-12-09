"""Unit tests for the ingestion pipeline. The SODA API is mocked, so these run offline.

    pip install -r requirements-dev.txt
    pytest -q
"""

from __future__ import annotations

import gzip
import json
import sys
import uuid
from datetime import datetime
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import pytest
import responses

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from pipeline import extract, load, storage  # noqa: E402
from pipeline.config import FIELDS, Settings  # noqa: E402
from pipeline.run import run_incremental  # noqa: E402
from scripts.apply_sql import batches  # noqa: E402
from scripts.backfill import month_starts  # noqa: E402


def fake_record(i: int, **overrides) -> dict:
    rec = {
        "row_id": str(8_000_000 + i),
        "date_created": "2026-11-20T09:15:00.000",
        "date_closed": None,
        "request_status": "Open",
        "service_area": "Roadway Maintenance",
        "service_category": "Potholes",
        "service_description": "Potholes",
        "ward": "O-day'min",
        "neighbourhood_id": 1090,
        "nbhd_latitude": 53.54,
        ":@computed_region_xyz": "ignored",
    }
    rec.update(overrides)
    return rec


@pytest.fixture
def settings(tmp_path, monkeypatch):
    for var in ("SQL_SERVER", "SQL_DATABASE", "SQL_CONNECTION_STRING", "STORAGE_ACCOUNT_URL", "SODA_APP_TOKEN"):
        monkeypatch.delenv(var, raising=False)
    monkeypatch.setenv("LOCAL_RAW_DIR", str(tmp_path / "raw"))
    monkeypatch.setenv("SODA_PAGE_SIZE", "2")
    return Settings()


# ---------------------------------------------------------------- extract
def test_incremental_where_covers_created_and_closed():
    where = extract.incremental_where(datetime(2026, 11, 1), datetime(2026, 11, 10, 6, 30))
    assert where == "date_created >= '2026-11-01T00:00:00' OR date_closed >= '2026-11-10T06:30:00'"


def test_window_where_is_half_open():
    where = extract.window_where(datetime(2026, 1, 1), datetime(2026, 2, 1))
    assert where == "date_created >= '2026-01-01T00:00:00' AND date_created < '2026-02-01T00:00:00'"


def test_normalise_keeps_expected_fields_as_strings():
    out = extract.normalise(fake_record(1))
    assert list(out) == list(FIELDS)
    assert out["neighbourhood_id"] == "1090"      # int -> str
    assert out["nbhd_latitude"] == "53.54"         # float -> str
    assert out["date_closed"] is None              # None stays None
    assert out["status_detail"] is None            # missing -> None
    assert ":@computed_region_xyz" not in out      # extras dropped


@responses.activate
def test_iter_pages_follows_offsets_until_short_page(settings):
    pages = [[fake_record(1), fake_record(2)], [fake_record(3), fake_record(4)], [fake_record(5)]]
    for page in pages:
        responses.add(responses.GET, settings.resource_url, json=page)

    got = list(extract.iter_pages(extract.make_session(settings), settings, "1=1"))

    assert [len(p) for p in got] == [2, 2, 1]
    offsets = [parse_qs(urlparse(c.request.url).query)["$offset"][0] for c in responses.calls]
    assert offsets == ["0", "2", "4"]
    assert parse_qs(urlparse(responses.calls[0].request.url).query)["$order"] == ["row_id"]


@responses.activate
def test_iter_pages_stops_on_empty_page(settings):
    responses.add(responses.GET, settings.resource_url, json=[fake_record(1), fake_record(2)])
    responses.add(responses.GET, settings.resource_url, json=[])
    got = list(extract.iter_pages(extract.make_session(settings), settings, "1=1"))
    assert [len(p) for p in got] == [2]


@responses.activate
def test_app_token_header_sent_when_configured(settings, monkeypatch):
    monkeypatch.setenv("SODA_APP_TOKEN", "abc123")
    s = Settings()
    responses.add(responses.GET, s.resource_url, json=[])
    list(extract.iter_pages(extract.make_session(s), s, "1=1"))
    assert responses.calls[0].request.headers["X-App-Token"] == "abc123"


# ---------------------------------------------------------------- storage
def test_blob_path_is_partitioned_by_ingest_date():
    path = storage.blob_path(datetime(2026, 11, 24, 3, 5, 9), 7)
    assert path == "311_requests/ingest_date=2026-11-24/run=030509/part-00007.jsonl.gz"


def test_raw_writer_local_roundtrip(settings):
    writer = storage.RawWriter(settings, datetime(2026, 11, 24, 3, 0, 0))
    records = [extract.normalise(fake_record(i)) for i in range(3)]
    path = writer.write(records)
    lines = gzip.decompress((Path(settings.local_raw_dir) / path).read_bytes()).decode().splitlines()
    assert [json.loads(line) for line in lines] == records


def test_raw_writer_requires_a_destination(monkeypatch):
    monkeypatch.delenv("LOCAL_RAW_DIR", raising=False)
    monkeypatch.delenv("STORAGE_ACCOUNT_URL", raising=False)
    with pytest.raises(RuntimeError):
        storage.RawWriter(Settings(), datetime.now())


# ---------------------------------------------------------------- load
def test_insert_sql_matches_staging_columns():
    staging_ddl = (Path(__file__).resolve().parents[1] / "sql" / "01_staging.sql").read_text()
    for column in FIELDS:
        assert f"    {column} " in staging_ddl, f"{column} missing from stg.requests_raw"
    assert load.INSERT_SQL.count("?") == len(FIELDS) + 1


def test_to_rows_orders_values_like_insert_sql():
    load_id = uuid.uuid4()
    rec = extract.normalise(fake_record(1))
    (row,) = load.to_rows(load_id, [rec])
    assert row[0] == str(load_id)
    assert row[1:] == tuple(rec[f] for f in FIELDS)


# ---------------------------------------------------------------- end to end (raw only)
@responses.activate
def test_run_incremental_without_sql_writes_raw_files(settings):
    responses.add(responses.GET, settings.resource_url, json=[fake_record(1), fake_record(2)])
    responses.add(responses.GET, settings.resource_url, json=[fake_record(3)])

    summary = run_incremental(settings, now=datetime(2026, 11, 24, 3, 0))

    assert summary["status"] == "raw-only"
    assert summary["rows_fetched"] == 3
    assert summary["raw_files"] == 2
    where = parse_qs(urlparse(responses.calls[0].request.url).query)["$where"][0]
    assert where == "date_created >= '2026-11-10T03:00:00' OR date_closed >= '2026-11-17T03:00:00'"
    assert len(list(Path(settings.local_raw_dir).rglob("*.jsonl.gz"))) == 2


# ---------------------------------------------------------------- scripts
def test_month_starts_crosses_year_boundary():
    from datetime import date

    months = list(month_starts(date(2025, 11, 15), date(2026, 1, 3)))
    assert months == [
        (date(2025, 11, 1), date(2025, 12, 1)),
        (date(2025, 12, 1), date(2026, 1, 1)),
        (date(2026, 1, 1), date(2026, 2, 1)),
    ]


def test_sql_batches_split_on_go_lines_only():
    sql = "SELECT 1;\nGO\nSELECT 'GOOD' AS go_col;\n  go  \n"
    assert batches(sql) == ["SELECT 1;", "SELECT 'GOOD' AS go_col;"]


# ---------------------------------------------------------------- connection retries
def test_connect_retries_transient_errors(monkeypatch, settings):
    calls = {"n": 0}

    def flaky(_settings):
        calls["n"] += 1
        if calls["n"] < 3:
            raise RuntimeError("('08001', 'TCP Provider: Timeout error [258]')")
        return "connection"

    monkeypatch.setattr(load, "_connect_once", flaky)
    monkeypatch.setattr(load.time, "sleep", lambda s: None)
    assert load.connect(settings) == "connection"
    assert calls["n"] == 3


def test_connect_does_not_retry_real_errors(monkeypatch, settings):
    calls = {"n": 0}

    def broken(_settings):
        calls["n"] += 1
        raise RuntimeError("Login failed for user '<token-identified principal>'")

    monkeypatch.setattr(load, "_connect_once", broken)
    monkeypatch.setattr(load.time, "sleep", lambda s: None)
    with pytest.raises(RuntimeError):
        load.connect(settings)
    assert calls["n"] == 1