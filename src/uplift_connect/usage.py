"""Sitting/standing totals from the height log written by the menu-bar app.

The app records ``segments(start, end, height_in)``: spans during which the user was at the Mac (unlocked, awake, recent
input) and the desk height was known. Classification happens here, so the threshold can change without touching the log.
"""

import math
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


@dataclass(frozen=True, slots=True)
class HourUsage:
    start: datetime
    """Local (naive) start of the hour."""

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
    days = (last - first).days + 1
    # Naive datetimes are local time, so .timestamp() gives the epoch of local midnight (DST-correct).
    bounds = [_local_midnight(first + timedelta(days=i)) for i in range(days + 1)]
    sitting, standing = _bucket_totals(bounds, threshold, db_path)
    return [
        DayUsage(first + timedelta(days=i), timedelta(seconds=sitting[i]), timedelta(seconds=standing[i]))
        for i in range(days)
    ]


def hourly_usage(
    day: date,
    threshold: float = STANDING_THRESHOLD,
    db_path: Path = DB_PATH,
) -> list[HourUsage]:
    """Per-hour totals for local calendar day ``day``, oldest first.

    Daylight-saving days have 23 or 25 hours, and a day that isn't a whole number of hours ends with a shorter one.
    """
    start, end = _local_midnight(day), _local_midnight(day + timedelta(days=1))
    bounds = [start + 3600 * i for i in range(math.ceil((end - start) / 3600))] + [end]
    sitting, standing = _bucket_totals(bounds, threshold, db_path)
    return [
        HourUsage(datetime.fromtimestamp(bounds[i]), timedelta(seconds=sitting[i]), timedelta(seconds=standing[i]))
        for i in range(len(bounds) - 1)
    ]


def _local_midnight(day: date) -> float:
    return datetime.combine(day, datetime.min.time()).timestamp()


def _bucket_totals(bounds: list[float], threshold: float, db_path: Path) -> tuple[list[float], list[float]]:
    """Seconds sitting and standing within each ``[bounds[i], bounds[i + 1])`` epoch span."""
    if not db_path.exists():
        raise UsageError(f"no height log at {db_path}; it is written by the Uplift Connect menu-bar app")
    # `with connection` only ends the transaction; closing() releases the connection.
    with closing(sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)) as db:
        rows = db.execute(
            'SELECT start, "end", height_in FROM segments WHERE "end" > ? AND start < ?',
            (bounds[0], bounds[-1]),
        ).fetchall()
    buckets = len(bounds) - 1
    sitting = [0.0] * buckets
    standing = [0.0] * buckets
    for start, end, height in rows:
        totals = standing if height >= threshold else sitting
        # Segments are short relative to the range; only visit the buckets a segment touches.
        first_bucket = max(0, bisect_right(bounds, start) - 1)
        for i in range(first_bucket, buckets):
            if bounds[i] >= end:
                break
            overlap = min(end, bounds[i + 1]) - max(start, bounds[i])
            if overlap > 0:
                totals[i] += overlap
    return sitting, standing
