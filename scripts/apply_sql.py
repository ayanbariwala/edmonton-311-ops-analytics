"""Create or update every warehouse object by running sql/*.sql in filename order.

    python scripts/apply_sql.py            # all files
    python scripts/apply_sql.py 05 06      # only files whose name starts with these prefixes

All scripts are idempotent (IF NOT EXISTS / CREATE OR ALTER), so re-running is safe.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from pipeline.config import Settings  # noqa: E402
from pipeline.load import connect  # noqa: E402

GO = re.compile(r"^\s*GO\s*$", re.IGNORECASE | re.MULTILINE)


def batches(sql: str) -> list[str]:
    return [b.strip() for b in GO.split(sql) if b.strip()]


def main(prefixes: list[str]) -> None:
    files = sorted((ROOT / "sql").glob("*.sql"))
    files = [f for f in files if not f.name.startswith("99_")]  # checks are run by hand
    if prefixes:
        files = [f for f in files if f.name.startswith(tuple(prefixes))]

    conn = connect(Settings())
    cursor = conn.cursor()
    for path in files:
        for i, batch in enumerate(batches(path.read_text(encoding="utf-8")), 1):
            try:
                cursor.execute(batch)
                while cursor.nextset():  # drain result sets / row counts
                    pass
            except Exception as exc:
                conn.rollback()
                raise SystemExit(f"Failed in {path.name}, batch {i}:\n{batch[:400]}\n\n{exc}") from exc
        conn.commit()
        print(f"applied {path.name}")
    conn.close()


if __name__ == "__main__":
    main(sys.argv[1:])
