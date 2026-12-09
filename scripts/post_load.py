"""Run the post-backfill SQL steps from the terminal.

    python scripts/post_load.py            # all three steps, in order
    python scripts/post_load.py backlog    # just one step: targets | sla | backlog

The Azure portal's Query editor stops any query after 5 minutes; these steps
touch every one of the ~3.6M requests, so run them here instead (no time limit).
Re-running is always safe.
"""

from __future__ import annotations

import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from pipeline.config import Settings  # noqa: E402
from pipeline.load import connect  # noqa: E402

STEPS = {
    "targets": ("Derive SLA targets (80th percentile per service type)", "EXEC dw.usp_refresh_sla_targets"),
    "sla": ("Stamp every request on-time / breached (month by month)", "EXEC dw.usp_apply_sla"),
    "backlog": ("Rebuild weekly backlog snapshots (week by week)", "EXEC dw.usp_rebuild_backlog @full = 1"),
}


def main(selected: list[str]) -> None:
    names = selected or list(STEPS)
    unknown = [n for n in names if n not in STEPS]
    if unknown:
        raise SystemExit(f"Unknown step(s) {unknown}; choose from {list(STEPS)}")

    conn = connect(Settings())
    cursor = conn.cursor()
    for name in names:
        label, sql = STEPS[name]
        print(f"==> {label} ...", flush=True)
        started = time.monotonic()
        cursor.execute(sql)
        while True:  # print any result sets (the targets step returns a summary)
            if cursor.description:
                cols = [c[0] for c in cursor.description]
                for row in cursor.fetchall():
                    print("    " + ", ".join(f"{c}={v}" for c, v in zip(cols, row)))
            if not cursor.nextset():
                break
        conn.commit()
        print(f"    done in {time.monotonic() - started:,.0f}s", flush=True)
    conn.close()


if __name__ == "__main__":
    main(sys.argv[1:])