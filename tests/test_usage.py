import sqlite3
import time
from contextlib import closing
from datetime import date, datetime, timedelta

import pytest

from uplift_connect.usage import UsageError, daily_usage, hourly_usage, timeline, usage_between

NOW = datetime(2026, 12, 8, 15, 0)


def make_db(path, segments, live=None):
    """Build a desk.db.

    ``live`` is ``(segment_id, heartbeat_datetime)`` for an open span.
    """
    with closing(sqlite3.connect(path)) as db, db:
        db.execute('CREATE TABLE segments (id INTEGER PRIMARY KEY, start REAL, "end" REAL, height_in REAL)')
        db.execute(
            "CREATE TABLE live (id INTEGER PRIMARY KEY CHECK (id = 1), segment_id INTEGER NOT NULL, heartbeat REAL NOT NULL)"
        )
        db.executemany(
            'INSERT INTO segments (start, "end", height_in) VALUES (?, ?, ?)',
            [(start.timestamp(), end.timestamp(), height) for start, end, height in segments],
        )
        if live is not None:
            segment_id, heartbeat = live
            db.execute(
                "INSERT INTO live (id, segment_id, heartbeat) VALUES (1, ?, ?)",
                (segment_id, heartbeat.timestamp()),
            )
    return path


def test_splits_at_local_midnight_and_classifies(tmp_path):
    db = make_db(
        tmp_path / "desk.db",
        [
            (datetime(2026, 12, 7, 23, 30), datetime(2026, 12, 8, 0, 45), 41.4),  # standing across midnight
            (datetime(2026, 12, 8, 9, 0), datetime(2026, 12, 8, 11, 0), 27.5),
            (datetime(2026, 12, 8, 11, 0), datetime(2026, 12, 8, 11, 20), 34.5),  # threshold counts as standing
        ],
    )
    yesterday, today = daily_usage(2, db_path=db, now=NOW)
    assert yesterday.day == date(2026, 12, 7)
    assert (yesterday.sitting, yesterday.standing) == (timedelta(0), timedelta(minutes=30))
    assert (today.sitting, today.standing) == (timedelta(hours=2), timedelta(minutes=65))


def test_ignores_segments_outside_window_and_respects_threshold(tmp_path):
    db = make_db(
        tmp_path / "desk.db",
        [
            (datetime(2026, 12, 1, 9), datetime(2026, 12, 1, 10), 41.4),
            (datetime(2026, 12, 8, 9), datetime(2026, 12, 8, 10), 36.0),
        ],
    )
    [today] = daily_usage(1, db_path=db, now=NOW)
    assert (today.sitting, today.standing) == (timedelta(0), timedelta(hours=1))
    [today] = daily_usage(1, threshold=38.0, db_path=db, now=NOW)
    assert (today.sitting, today.standing) == (timedelta(hours=1), timedelta(0))


def test_custom_range_splits_multi_day_segment_starting_before_range(tmp_path):
    db = make_db(tmp_path / "desk.db", [(datetime(2026, 12, 1, 12), datetime(2026, 12, 4, 6), 41.4)])
    usage = usage_between(date(2026, 12, 2), date(2026, 12, 5), db_path=db)
    assert [u.standing for u in usage] == [timedelta(hours=24), timedelta(hours=24), timedelta(hours=6), timedelta(0)]


def test_custom_range_rejects_reversed_dates(tmp_path):
    db = make_db(tmp_path / "desk.db", [])
    with pytest.raises(ValueError, match="before"):
        usage_between(date(2026, 12, 5), date(2026, 12, 2), db_path=db)


def test_missing_log_explains_where_it_comes_from(tmp_path):
    with pytest.raises(UsageError, match="menu-bar app"):
        daily_usage(db_path=tmp_path / "missing.db")


def test_hourly_splits_a_day_into_hours(tmp_path):
    db = make_db(
        tmp_path / "desk.db",
        [
            (datetime(2026, 12, 7, 23, 30), datetime(2026, 12, 8, 0, 45), 41.4),  # from the day before
            (datetime(2026, 12, 8, 9, 50), datetime(2026, 12, 8, 11, 10), 27.5),
        ],
    )
    hours = hourly_usage(date(2026, 12, 8), db_path=db)
    assert [h.start for h in hours] == [datetime(2026, 12, 8, h) for h in range(24)]
    assert hours[0].standing == timedelta(minutes=45)
    assert [h.sitting for h in hours[9:12]] == [timedelta(minutes=10), timedelta(hours=1), timedelta(minutes=10)]
    assert all(not h.sitting and not h.standing for h in hours[12:])


@pytest.fixture
def set_zone(monkeypatch):
    """Set the process's local time zone for the test."""

    def set_zone(name):
        monkeypatch.setenv("TZ", name)
        time.tzset()

    yield set_zone
    monkeypatch.undo()
    time.tzset()


def test_hourly_follows_daylight_saving_days(tmp_path, set_zone):
    set_zone("America/Los_Angeles")
    db = make_db(tmp_path / "desk.db", [])
    assert len(hourly_usage(date(2026, 11, 1), db_path=db)) == 25
    assert len(hourly_usage(date(2026, 3, 8), db_path=db)) == 23


def test_hourly_ends_a_half_hour_rollback_day_with_a_half_hour(tmp_path, set_zone):
    # Lord Howe Island turns its clocks back 30 minutes on 2026-04-05, a 24.5-hour day.
    set_zone("Australia/Lord_Howe")
    db = make_db(tmp_path / "desk.db", [(datetime(2026, 4, 5, 22, 30), datetime(2026, 4, 6), 41.4)])
    hours = hourly_usage(date(2026, 4, 5), db_path=db)
    assert len(hours) == 25
    assert hours[-1].start == datetime(2026, 4, 5, 23, 30)
    assert [h.standing for h in hours[-2:]] == [timedelta(hours=1), timedelta(minutes=30)]


def test_hourly_starts_a_day_that_skips_midnight_at_the_first_real_hour(tmp_path, set_zone):
    # Santiago moves its clocks from 00:00 to 01:00 on 2026-09-06, so that day starts at 01:00.
    set_zone("America/Santiago")
    db = make_db(tmp_path / "desk.db", [(datetime(2026, 9, 7), datetime(2026, 9, 7, 1), 41.4)])  # the next day
    hours = hourly_usage(date(2026, 9, 6), db_path=db)
    assert len(hours) == 23
    assert hours[0].start == datetime(2026, 9, 6, 1)
    assert all(not h.sitting and not h.standing for h in hours)


def clock_spans(day):
    """``(start, end)`` clock times of a day's timeline spans, as ``HH:MM`` strings."""

    def hhmm(offset):
        minutes = round(offset.total_seconds() / 60)
        return f"{minutes // 60:02d}:{minutes % 60:02d}"

    return [(hhmm(span.start), hhmm(span.end)) for span in day.spans]


def test_timeline_splits_spans_at_midnight_and_classifies(tmp_path):
    db = make_db(
        tmp_path / "desk.db",
        [
            (datetime(2026, 12, 6, 23), datetime(2026, 12, 7, 0, 30), 41.4),  # from before the range
            (datetime(2026, 12, 7, 9), datetime(2026, 12, 7, 9, 0, 3), 27.5),  # a few seconds
            (datetime(2026, 12, 7, 23, 30), datetime(2026, 12, 8, 0, 45), 34.5),  # across midnight; standing
        ],
    )
    monday, tuesday, wednesday = timeline(date(2026, 12, 7), date(2026, 12, 9), db_path=db)
    assert [d.day for d in (monday, tuesday, wednesday)] == [date(2026, 12, 7), date(2026, 12, 8), date(2026, 12, 9)]
    assert monday.spans[0].start == timedelta(0) and monday.spans[1].end == timedelta(hours=9, seconds=3)
    assert clock_spans(monday) == [("00:00", "00:30"), ("09:00", "09:00"), ("23:30", "24:00")]
    assert [(s.standing, s.height_in) for s in monday.spans] == [(True, 41.4), (False, 27.5), (True, 34.5)]
    assert clock_spans(tuesday) == [("00:00", "00:45")]
    assert wednesday.spans == ()


def test_timeline_respects_threshold_and_rejects_reversed_dates(tmp_path):
    db = make_db(tmp_path / "desk.db", [(datetime(2026, 12, 8, 9), datetime(2026, 12, 8, 10), 36.0)])
    [day] = timeline(date(2026, 12, 8), date(2026, 12, 8), threshold=38.0, db_path=db)
    assert not day.spans[0].standing
    with pytest.raises(ValueError, match="before"):
        timeline(date(2026, 12, 9), date(2026, 12, 8), db_path=db)


def test_timeline_draws_a_repeated_hour_twice_over_the_same_stretch(tmp_path, set_zone):
    # Los Angeles turns its clocks back from 02:00 to 01:00 on 2026-11-01, a 25-hour day.
    set_zone("America/Los_Angeles")
    db = make_db(
        tmp_path / "desk.db",
        [
            (datetime(2026, 11, 1, 0, 30), datetime(2026, 11, 1, 2, 30), 27.5),  # three hours
            (datetime(2026, 11, 1, 23), datetime(2026, 11, 2, 1), 41.4),
        ],
    )
    [day] = timeline(date(2026, 11, 1), date(2026, 11, 1), db_path=db)
    assert clock_spans(day) == [("00:30", "02:00"), ("01:00", "02:30"), ("23:00", "24:00")]


def test_timeline_leaves_a_skipped_hour_empty(tmp_path, set_zone):
    # Los Angeles moves its clocks from 02:00 to 03:00 on 2026-03-08, a 23-hour day.
    set_zone("America/Los_Angeles")
    db = make_db(tmp_path / "desk.db", [(datetime(2026, 3, 8, 1, 30), datetime(2026, 3, 8, 3, 30), 41.4)])  # one hour
    [day] = timeline(date(2026, 3, 8), date(2026, 3, 8), db_path=db)
    assert clock_spans(day) == [("01:30", "02:00"), ("03:00", "03:30")]


def test_timeline_places_a_half_hour_rollback_on_the_clock(tmp_path, set_zone):
    # Lord Howe Island turns its clocks back from 02:00 to 01:30 on 2026-04-05, a 24.5-hour day.
    set_zone("Australia/Lord_Howe")
    db = make_db(
        tmp_path / "desk.db",
        [
            (datetime(2026, 4, 5, 1, 45), datetime(2026, 4, 5, 1, 45, fold=1), 41.4),
            (datetime(2026, 4, 5, 23), datetime(2026, 4, 6), 27.5),
        ],
    )
    [day] = timeline(date(2026, 4, 5), date(2026, 4, 5), db_path=db)
    assert clock_spans(day) == [("01:45", "02:00"), ("01:30", "01:45"), ("23:00", "24:00")]


def test_timeline_starts_a_day_that_skips_midnight_at_the_first_real_hour(tmp_path, set_zone):
    # Santiago moves its clocks from 00:00 to 01:00 on 2026-09-06, so that day starts at 01:00.
    set_zone("America/Santiago")
    db = make_db(tmp_path / "desk.db", [(datetime(2026, 9, 5, 23), datetime(2026, 9, 6, 2), 41.4)])  # two hours
    saturday, sunday = timeline(date(2026, 9, 5), date(2026, 9, 6), db_path=db)
    assert clock_spans(saturday) == [("23:00", "24:00")]
    assert clock_spans(sunday) == [("01:00", "02:00")]


def test_timeline_extends_a_fresh_live_span_to_now(tmp_path):
    # Stored end still equals start (pre-heartbeat); the live row marks it open.
    start = datetime(2026, 12, 8, 9, 0, 10)
    db = make_db(tmp_path / "desk.db", [(start, start, 41.4)], live=(1, start))
    [day] = timeline(date(2026, 12, 8), date(2026, 12, 8), db_path=db, now=datetime(2026, 12, 8, 9, 0, 20))
    assert clock_spans(day) == [("09:00", "09:00")]
    assert day.spans[0].end == timedelta(hours=9, seconds=20)
    assert day.spans[0].standing


def test_timeline_extends_a_lagging_live_span_but_not_a_stale_or_closed_one(tmp_path):
    now = datetime(2026, 12, 8, 10, 0)
    open_start = datetime(2026, 12, 8, 9, 0)
    # Heartbeat 30s ago: still fresh, so the span runs to `now`.
    db = make_db(
        tmp_path / "fresh.db",
        [(open_start, datetime(2026, 12, 8, 9, 59, 30), 27.5)],
        live=(1, datetime(2026, 12, 8, 9, 59, 30)),
    )
    [day] = timeline(date(2026, 12, 8), date(2026, 12, 8), db_path=db, now=now)
    assert day.spans[0].end == timedelta(hours=10)

    # Heartbeat 2 minutes ago: abandoned; stop at the stored end.
    stale = make_db(
        tmp_path / "stale.db",
        [(open_start, datetime(2026, 12, 8, 9, 58), 27.5)],
        live=(1, datetime(2026, 12, 8, 9, 58)),
    )
    [day] = timeline(date(2026, 12, 8), date(2026, 12, 8), db_path=stale, now=now)
    assert day.spans[0].end == timedelta(hours=9, minutes=58)

    # Closed 30s ago (no live row): do not extend, even though the end is recent.
    closed = make_db(tmp_path / "closed.db", [(open_start, datetime(2026, 12, 8, 9, 59, 30), 27.5)])
    [day] = timeline(date(2026, 12, 8), date(2026, 12, 8), db_path=closed, now=now)
    assert day.spans[0].end == timedelta(hours=9, minutes=59, seconds=30)
