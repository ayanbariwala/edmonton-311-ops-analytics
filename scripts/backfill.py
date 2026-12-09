"""One-off historical load, one month at a time (small, restartable chunks).

    python scripts/backfill.py                      # everything the dataset holds
    python scripts/backfill.py --start 2025-01 --end 2025-06

Run it from your laptop after `az login`, with SQL_SERVER / SQL_DATABASE /
STORAGE_ACCOUNT_URL set (see local.settings.example.json). If a month fails,
re-run from that month: loads are upserts, so repeating a month is safe.
"""

from __future__ import annotations

import argparse
import logging
import sys
from datetime import date, datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from pipeline.run import run_window  # noqa: E402


def month_starts(start: date, end: date):
    current = start.replace(day=1)
    while current <= end:
        nxt = date(current.year + (current.month == 12), current.month % 12 + 1, 1)
        yield current, nxt
        current = nxt


def parse_month(value: str) -> date:
    return datetime.strptime(value, "%Y-%m").date()


def main() -> None:
    today = date.today()
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    # The live dataset keeps the current year plus the three before it
    # (profiled 2026-12-07: first request 2023-01-01). Asking for months that
    # aren't there is harmless: they just return 0 rows.
    parser.add_argument("--start", type=parse_month, default=date(today.year - 3, 1, 1))
    parser.add_argument("--end", type=parse_month, default=today)
    args = parser.parse_args()

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    # The Azure SDKs log every HTTP request at INFO; keep only their warnings.
    for noisy in ("azure", "urllib3"):
        logging.getLogger(noisy).setLevel(logging.WARNING)
    for start, end in month_starts(args.start, args.end):
        summary = run_window(datetime.combine(start, datetime.min.time()), datetime.combine(end, datetime.min.time()))
        print(f"{start:%Y-%m}: {summary}")


if __name__ == "__main__":
    main()