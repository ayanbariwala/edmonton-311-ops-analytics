"""Step 1: profile the live 311 dataset BEFORE building on it.

Uses Socrata aggregate queries (the server does the counting, so nothing big is
downloaded) and writes docs/data_profile.md. Commit that file: it shows reviewers
you looked at the data before modelling it.

    python scripts/profile_api.py
"""

from __future__ import annotations

import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from pipeline.config import FIELDS, Settings  # noqa: E402
from pipeline.extract import make_session  # noqa: E402

settings = Settings()
session = make_session(settings)


def soql(**params) -> list[dict]:
    resp = session.get(settings.resource_url, params={f"${k}": v for k, v in params.items()}, timeout=120)
    resp.raise_for_status()
    return resp.json()


def count(where: str | None = None) -> int:
    params = {"select": "count(*) AS n"}
    if where:
        params["where"] = where
    return int(soql(**params)[0]["n"])


def top(column: str, limit: int = 25) -> list[dict]:
    return soql(select=f"{column}, count(*) AS n", group=column, order="n DESC", limit=limit)


def table(rows: list[dict], cols: list[str]) -> str:
    out = ["| " + " | ".join(cols) + " |", "|" + "---|" * len(cols)]
    for r in rows:
        out.append("| " + " | ".join(str(r.get(c, "(null)")) for c in cols) + " |")
    return "\n".join(out)


def main() -> None:
    lines = [f"# Data profile: Edmonton 311 Requests ({settings.dataset_id})", f"Generated {date.today()}.", ""]

    sample = soql(limit=5)
    published = sorted({k for r in sample for k in r})
    lines += ["## Columns", f"Published by the API: `{', '.join(published)}`", ""]
    missing = [f for f in FIELDS if f not in published]
    lines.append(f"**Expected but missing:** {missing or 'none'}")
    lines.append("")

    total = count()
    span = soql(select="min(date_created) AS first, max(date_created) AS last")[0]
    lines += [
        "## Size and coverage",
        f"* Rows: **{total:,}**",
        f"* Created from {span.get('first')} to {span.get('last')}",
        "",
        "### Rows per year",
        table(soql(select="date_extract_y(date_created) AS year, count(*) AS n", group="year", order="year"),
              ["year", "n"]),
        "",
        "## Missing values (share of rows)",
    ]
    for col in ("date_closed", "ward", "neighbourhood", "service_category", "status_detail"):
        nulls = count(f"{col} IS NULL")
        lines.append(f"* `{col}`: {nulls:,} ({nulls / total:.1%})")
    lines.append("")

    for col in ("request_status", "referral_type", "interaction_channel", "ward", "service_area",
                "service_category", "status_detail"):
        lines += [f"## Top values: `{col}`", table(top(col), [col, "n"]), ""]

    lines += [
        "## Things to decide after reading this",
        "* Which `request_status` values mean closed? (the SQL load treats 'Open' and 'In Progress' as open)",
        "* Does `referral_type` separate questions answered on the phone from work sent to crews?"
        " If so, SLA analysis should focus on the referred work.",
        "* Which service categories are big enough to forecast weekly (aim for 20+ requests a week)?",
    ]

    out = ROOT / "docs" / "data_profile.md"
    out.write_text("\n".join(lines), encoding="utf-8")
    print(f"Wrote {out} ({total:,} rows profiled)")


if __name__ == "__main__":
    main()
