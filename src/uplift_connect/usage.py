"""Sitting/standing totals from the height log written by the menu-bar app.

The app records ``segments(start, end, height_in)``: spans during which the user was at the Mac (unlocked, awake, recent
input) and the desk height was known. Classification happens here, so the threshold can change without touching the log.
"""

import sqlite3
from bisect import bisect_right
from contextlib import closing
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from pathlib import Path

DB_PATH = Path.home() / "Library/Application Support/uplift-connect/desk.db"
STANDING_THRESHOLD = 34.5
"""Heights at or above this many inches count as standing."""


class UsageError(Exception):
    pass


@dataclass(frozen=True, slots=True)
class DayUsage:
    day: date
    sitting: timedelta
    standing: timedelta


def format_duration(span: timedelta) -> str:
    """``3h 12m`` style, rounded to the minute."""
    minutes = round(span.total_seconds() / 60)
    return f"{minutes // 60}h {minutes % 60:02d}m"


def daily_usage(
    days: int = 7,
    threshold: float = STANDING_THRESHOLD,
    db_path: Path = DB_PATH,
    now: datetime | None = None,
) -> list[DayUsage]:
    """Per-day totals for the last ``days`` local calendar days, oldest first, ending today."""
    if days < 1:
        raise ValueError(f"days must be at least 1, got {days}")
    today = (now or datetime.now()).date()
    return usage_between(today - timedelta(days=days - 1), today, threshold, db_path)


def usage_between(
    first: date,
    last: date,
    threshold: float = STANDING_THRESHOLD,
    db_path: Path = DB_PATH,
) -> list[DayUsage]:
    """Per-day totals for local calendar days ``first`` through ``last`` inclusive, oldest first."""
    if last < first:
        raise ValueError(f"end date {last} is before start date {first}")
    if not db_path.exists():
        raise UsageError(f"no height log at {db_path}; it is written by the Uplift Connect menu-bar app")
    days = (last - first).days + 1
    # Naive datetimes are local time, so .timestamp() gives the epoch of local midnight (DST-correct).
    bounds = [datetime.combine(first + timedelta(days=i), datetime.min.time()).timestamp() for i in range(days + 1)]
    # `with connection` only ends the transaction; closing() releases the connection.
    with closing(sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)) as db:
        rows = db.execute(
            'SELECT start, "end", height_in FROM segments WHERE "end" > ? AND start < ?',
            (bounds[0], bounds[-1]),
        ).fetchall()
    sitting = [0.0] * days
    standing = [0.0] * days
    for start, end, height in rows:
        totals = standing if height >= threshold else sitting
        # Segments are short relative to the range; only visit the days a segment touches.
        first_day = max(0, bisect_right(bounds, start) - 1)
        for i in range(first_day, days):
            if bounds[i] >= end:
                break
            overlap = min(end, bounds[i + 1]) - max(start, bounds[i])
            if overlap > 0:
                totals[i] += overlap
    return [
        DayUsage(first + timedelta(days=i), timedelta(seconds=sitting[i]), timedelta(seconds=standing[i]))
        for i in range(days)
    ]
