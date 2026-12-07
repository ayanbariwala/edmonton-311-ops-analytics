"""Write raw API pages to the landing zone (Azure Blob Storage or a local folder).

Raw data is kept exactly as received (gzipped JSON Lines), partitioned by ingest date,
so any warehouse table can be rebuilt from it later without calling the API again.
"""

from __future__ import annotations

import gzip
import json
from datetime import datetime
from pathlib import Path

from .config import Settings


def blob_path(run_ts: datetime, part: int, prefix: str = "311_requests") -> str:
    return (
        f"{prefix}/ingest_date={run_ts:%Y-%m-%d}/run={run_ts:%H%M%S}/"
        f"part-{part:05d}.jsonl.gz"
    )


def encode(records: list[dict]) -> bytes:
    lines = "\n".join(json.dumps(r, ensure_ascii=False) for r in records)
    return gzip.compress(lines.encode("utf-8"))


class RawWriter:
    """Writes one gzipped JSONL file per API page."""

    def __init__(self, settings: Settings, run_ts: datetime, prefix: str = "311_requests"):
        self.settings = settings
        self.run_ts = run_ts
        self.prefix = prefix
        self.part = 0
        self.paths: list[str] = []
        self._container = None

        if settings.local_raw_dir:
            self.mode = "local"
        elif settings.storage_account_url:
            self.mode = "blob"
            # Imported lazily so local runs and tests don't need the Azure SDK configured.
            from azure.identity import DefaultAzureCredential
            from azure.storage.blob import BlobServiceClient

            service = BlobServiceClient(settings.storage_account_url, credential=DefaultAzureCredential())
            self._container = service.get_container_client(settings.raw_container)
        else:
            raise RuntimeError("Set STORAGE_ACCOUNT_URL (Azure) or LOCAL_RAW_DIR (local) for raw output.")

    def write(self, records: list[dict]) -> str:
        self.part += 1
        path = blob_path(self.run_ts, self.part, self.prefix)
        data = encode(records)
        if self.mode == "local":
            target = Path(self.settings.local_raw_dir) / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        else:
            self._container.upload_blob(name=path, data=data, overwrite=True)
        self.paths.append(path)
        return path
