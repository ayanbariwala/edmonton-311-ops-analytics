"""Load raw records into Azure SQL staging, then run the warehouse load procedure."""

from __future__ import annotations

import logging
import struct
import time
import uuid

from .config import FIELDS, Settings

log = logging.getLogger(__name__)

# ODBC attribute for passing a Microsoft Entra access token (msodbcsql).
SQL_COPT_SS_ACCESS_TOKEN = 1256
SQL_SCOPE = "https://database.windows.net/.default"

INSERT_SQL = (
    f"INSERT INTO stg.requests_raw (load_id, {', '.join(FIELDS)}) "
    f"VALUES (?, {', '.join('?' for _ in FIELDS)})"
)


def to_rows(load_id: uuid.UUID, records: list[dict]) -> list[tuple]:
    return [(str(load_id), *(r.get(f) for f in FIELDS)) for r in records]


# Errors that mean "the database is waking up / briefly unavailable, try again":
# 08001 = can't reach server (login timeout while a paused serverless DB resumes),
# 40613 = database not currently available, 40501 = service busy, 49918/49919/49920 = busy.
TRANSIENT_MARKERS = ("08001", "40613", "40501", "49918", "49919", "49920", "Login timeout")


def _is_transient(exc: Exception) -> bool:
    return any(marker in str(exc) for marker in TRANSIENT_MARKERS)


def _connect_once(settings: Settings):
    import pyodbc

    if settings.sql_connection_string:
        return pyodbc.connect(settings.sql_connection_string, autocommit=False)

    from azure.identity import DefaultAzureCredential

    token = DefaultAzureCredential().get_token(SQL_SCOPE).token.encode("utf-16-le")
    token_struct = struct.pack(f"<I{len(token)}s", len(token), token)
    conn_str = (
        "Driver={ODBC Driver 18 for SQL Server};"
        f"Server=tcp:{settings.sql_server},1433;"
        f"Database={settings.sql_database};"
        "Encrypt=yes;TrustServerCertificate=no;Connection Timeout=60;"
    )
    return pyodbc.connect(conn_str, attrs_before={SQL_COPT_SS_ACCESS_TOKEN: token_struct}, autocommit=False)


def connect(settings: Settings, attempts: int = 5, wait_s: int = 30):
    """Open a pyodbc connection, retrying while a paused serverless database wakes up.

    Uses a password-less Entra ID token by default (managed identity in Azure,
    `az login` on your laptop). Falls back to SQL_CONNECTION_STRING if provided.
    The free Azure SQL database auto-pauses when idle; the first connection after
    that times out while it resumes (about a minute), so transient errors are retried.
    """
    for attempt in range(1, attempts + 1):
        try:
            return _connect_once(settings)
        except Exception as exc:
            if attempt == attempts or not _is_transient(exc):
                raise
            log.warning("SQL connection attempt %d/%d failed (database waking up?); retrying in %ds",
                        attempt, attempts, wait_s)
            time.sleep(wait_s)


class SqlLoader:
    """Stages pages as they arrive, then calls dw.usp_load_requests once at the end."""

    def __init__(self, settings: Settings, source_window: str):
        self.settings = settings
        self.load_id = uuid.uuid4()
        self.source_window = source_window
        self.rows_staged = 0
        self.conn = connect(settings)
        self.cursor = self.conn.cursor()
        self.cursor.fast_executemany = True
        self.cursor.execute(
            "INSERT INTO etl.load_log (load_id, started_at, source_window, status) "
            "VALUES (?, SYSUTCDATETIME(), ?, 'running')",
            str(self.load_id),
            source_window,
        )
        self.conn.commit()

    def stage(self, records: list[dict]) -> None:
        rows = to_rows(self.load_id, records)
        size = self.settings.sql_batch_size
        for i in range(0, len(rows), size):
            self.cursor.executemany(INSERT_SQL, rows[i : i + size])
        self.conn.commit()
        self.rows_staged += len(rows)

    def finish(self) -> dict:
        """Transform staged rows into the star schema. Returns the load summary."""
        self.cursor.execute("EXEC dw.usp_load_requests @load_id = ?", str(self.load_id))
        self.conn.commit()
        self.cursor.execute(
            "SELECT rows_staged, rows_inserted, rows_updated, rows_rejected, status "
            "FROM etl.load_log WHERE load_id = ?",
            str(self.load_id),
        )
        row = self.cursor.fetchone()
        summary = dict(zip(("rows_staged", "rows_inserted", "rows_updated", "rows_rejected", "status"), row))
        summary["load_id"] = str(self.load_id)
        return summary

    def fail(self, message: str) -> None:
        try:
            self.conn.rollback()
            self.cursor.execute(
                "UPDATE etl.load_log SET status = 'failed', finished_at = SYSUTCDATETIME(), "
                "message = LEFT(?, 4000) WHERE load_id = ?",
                message,
                str(self.load_id),
            )
            self.cursor.execute("DELETE FROM stg.requests_raw WHERE load_id = ?", str(self.load_id))
            self.conn.commit()
        except Exception:  # never mask the original error
            log.exception("Could not record failure in etl.load_log")

    def close(self) -> None:
        self.conn.close()