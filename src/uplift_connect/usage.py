"""Sitting/standing totals from the height log written by the menu-bar app.

The app records ``segments(start, end, height_in)``: spans during which the user was at the Mac (unlocked, awake, recent
input) and the desk height was known. Classification happens here, so the threshold can change without touching the log.
"""

import math
import sqlite3
import time
from bisect import bisect_right
from contextlib import closing
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from itertools import pairwise
from pathlib import Path

DB_PATH = Path.home() / "Library/Application Support/uplift-connect/desk.db"
STANDING_THRESHOLD = 34.5
"""Heights at or above this many inches count as standing."""

LIVE_HEARTBEAT_FRESHNESS = 90.0
"""Seconds a ``live`` heartbeat may lag before the open span is treated as abandoned.

The menu-bar writer heartbeats every 60s (5s tolerance); this leaves margin for scheduling delay.
"""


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


@dataclass(frozen=True, slots=True)
class TimelineSpan:
    """A stretch of one posture, placed on its day's 00:00–24:00 clock-time axis."""

    start: timedelta
    """Clock time since 00:00 of the span's day."""

    end: timedelta
    height_in: float
    standing: bool


@dataclass(frozen=True, slots=True)
class DayTimeline:
    day: date
    spans: tuple[TimelineSpan, ...]
    """In the order they happened."""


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
    now = now or datetime.now()
    today = now.date()
    return usage_between(today - timedelta(days=days - 1), today, threshold, db_path, now=now)


def usage_between(
    first: date,
    last: date,
    threshold: float = STANDING_THRESHOLD,
    db_path: Path = DB_PATH,
    now: datetime | None = None,
) -> list[DayUsage]:
    """Per-day totals for local calendar days ``first`` through ``last`` inclusive, oldest first."""
    if last < first:
        raise ValueError(f"end date {last} is before start date {first}")
    days = (last - first).days + 1
    # Naive datetimes are local time, so .timestamp() gives the epoch of local midnight (DST-correct).
    bounds = [_local_midnight(first + timedelta(days=i)) for i in range(days + 1)]
    sitting, standing = _bucket_totals(bounds, threshold, db_path, now=now)
    return [
        DayUsage(first + timedelta(days=i), timedelta(seconds=sitting[i]), timedelta(seconds=standing[i]))
        for i in range(days)
    ]


def hourly_usage(
    day: date,
    threshold: float = STANDING_THRESHOLD,
    db_path: Path = DB_PATH,
    now: datetime | None = None,
) -> list[HourUsage]:
    """Per-hour totals for local calendar day ``day``, oldest first.

    Daylight-saving days have 23 or 25 hours, and a day that isn't a whole number of hours ends with a shorter one.
    """
    start, end = _local_midnight(day), _local_midnight(day + timedelta(days=1))
    bounds = [start + 3600 * i for i in range(math.ceil((end - start) / 3600))] + [end]
    sitting, standing = _bucket_totals(bounds, threshold, db_path, now=now)
    return [
        HourUsage(datetime.fromtimestamp(bounds[i]), timedelta(seconds=sitting[i]), timedelta(seconds=standing[i]))
        for i in range(len(bounds) - 1)
    ]


def timeline(
    first: date,
    last: date,
    threshold: float = STANDING_THRESHOLD,
    db_path: Path = DB_PATH,
    now: datetime | None = None,
) -> list[DayTimeline]:
    """Sitting and standing spans of each local calendar day ``first`` through ``last`` inclusive, oldest first.

    A span across midnight is split between its two days. Spans sit at their clock times, so every day lines up on the
    same 00:00–24:00 axis: a day that skips an hour (or its midnight) leaves that stretch empty, and a day that repeats
    an hour draws both passes over the same stretch. A fresh ``live`` row extends Today's open span up to ``now``.
    """
    if last < first:
        raise ValueError(f"end date {last} is before start date {first}")
    days = [first + timedelta(days=i) for i in range((last - first).days + 1)]
    bounds = [_local_midnight(day) for day in days] + [_local_midnight(last + timedelta(days=1))]
    rows = _read_segments(bounds[0], bounds[-1], db_path, now=now)
    # Segments don't overlap, so ordered by start they are ordered by end too.
    ends = [end for _, end, _ in rows]
    result = []
    for day, day_start, day_end in zip(days, bounds, bounds[1:], strict=False):
        # The epoch time that 00:00 of `day` would be if local time were UTC.
        midnight = (day - date(1970, 1, 1)).days * 86400
        spans = []
        # Between UTC offset changes, clock time advances with real time: clock = epoch + offset - midnight.
        for lo, hi in pairwise([day_start, *_offset_changes(day_start, day_end), day_end]):
            clock = time.localtime(lo).tm_gmtoff - midnight
            for i in range(bisect_right(ends, lo), len(rows)):
                start, end, height = rows[i]
                if start >= hi:
                    break
                start, end = max(start, lo), min(end, hi)
                if end > start:
                    spans.append(
                        TimelineSpan(
                            timedelta(seconds=clock + start),
                            timedelta(seconds=clock + end),
                            height,
                            height >= threshold,
                        )
                    )
        result.append(DayTimeline(day, tuple(spans)))
    return result


def _local_midnight(day: date) -> float:
    return datetime.combine(day, datetime.min.time()).timestamp()


def _offset_changes(start: float, end: float) -> list[float]:
    """Whole-second instants in ``(start, end)`` at which the local UTC offset changes, assuming it doesn't change and
    change back in between (time zones change it at most twice a year)."""
    lo, hi = int(start), math.ceil(end) - 1
    before = time.localtime(lo).tm_gmtoff
    if time.localtime(hi).tm_gmtoff == before:
        return []
    # Invariant: the offset at lo is `before`, the offset at hi isn't.
    while hi - lo > 1:
        mid = (lo + hi) // 2
        if time.localtime(mid).tm_gmtoff == before:
            lo = mid
        else:
            hi = mid
    return [float(hi), *_offset_changes(hi, end)]


def _read_segments(
    start: float,
    end: float,
    db_path: Path,
    now: datetime | None = None,
) -> list[tuple[float, float, float]]:
    """``(start, end, height_in)`` of the segments overlapping the ``[start, end)`` epoch span, ordered by start.

    When the writer left a fresh ``live`` row, that segment's end is raised to ``now`` so Today's open span reaches the
    present even if its stored end still equals its start (pre-heartbeat) or lags the heartbeat.
    """
    if not db_path.exists():
        raise UsageError(f"no height log at {db_path}; it is written by the Uplift Connect menu-bar app")
    now_epoch = (now or datetime.now()).timestamp()
    # `with connection` only ends the transaction; closing() releases the connection.
    with closing(sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)) as db:
        # `uplift goal set` creates desk.db with only the goal when the menu-bar app hasn't run yet.
        if db.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'segments'").fetchone() is None:
            raise UsageError(f"no height log in {db_path} yet; it is written by the Uplift Connect menu-bar app")
        # One deferred read transaction so live and segments agree if the writer commits between them.
        db.execute("BEGIN")
        live_id, live_end = _fresh_live(db, now_epoch)
        rows = db.execute(
            'SELECT id, start, "end", height_in FROM segments WHERE start < ? AND ("end" > ? OR id = ?) ORDER BY start',
            (end, start, live_id),
        ).fetchall()
        db.execute("COMMIT")
    return [
        (seg_start, live_end if seg_id == live_id else seg_end, height) for seg_id, seg_start, seg_end, height in rows
    ]


def _fresh_live(db: sqlite3.Connection, now: float) -> tuple[int, float]:
    """``(segment_id, end_epoch)`` of a fresh live span, or ``(-1, now)`` when none."""
    try:
        row = db.execute("SELECT segment_id, heartbeat FROM live WHERE id = 1").fetchone()
    except sqlite3.OperationalError:
        # Pre-live-schema databases have no table yet.
        return -1, now
    if row is None:
        return -1, now
    segment_id, heartbeat = row
    if now - heartbeat > LIVE_HEARTBEAT_FRESHNESS:
        return -1, now
    return int(segment_id), now


def _bucket_totals(
    bounds: list[float],
    threshold: float,
    db_path: Path,
    now: datetime | None = None,
) -> tuple[list[float], list[float]]:
    """Seconds sitting and standing within each ``[bounds[i], bounds[i + 1])`` epoch span."""
    rows = _read_segments(bounds[0], bounds[-1], db_path, now=now)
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
