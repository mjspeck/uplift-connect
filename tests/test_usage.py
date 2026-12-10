import sqlite3
import time
from contextlib import closing
from datetime import date, datetime, timedelta

import pytest

from uplift_connect.usage import UsageError, daily_usage, hourly_usage, usage_between

NOW = datetime(2026, 12, 8, 15, 0)


def make_db(path, segments):
    with closing(sqlite3.connect(path)) as db, db:
        db.execute('CREATE TABLE segments (id INTEGER PRIMARY KEY, start REAL, "end" REAL, height_in REAL)')
        db.executemany(
            'INSERT INTO segments (start, "end", height_in) VALUES (?, ?, ?)',
            [(start.timestamp(), end.timestamp(), height) for start, end, height in segments],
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
