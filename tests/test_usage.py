import sqlite3
from contextlib import closing
from datetime import date, datetime, timedelta

import pytest

from uplift_connect.usage import UsageError, daily_usage, usage_between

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
