import asyncio
import sqlite3
from contextlib import closing
from datetime import date, datetime, timedelta

from uplift_connect.history_tui import HistoryApp, _hour_labels
from uplift_connect.usage import HourUsage


def test_refreshing_today_after_midnight_shows_the_new_day(tmp_path):
    db = tmp_path / "desk.db"
    with closing(sqlite3.connect(db)) as con, con:
        con.execute('CREATE TABLE segments (id INTEGER PRIMARY KEY, start REAL, "end" REAL, height_in REAL)')

    async def today_after_refresh() -> tuple[date, date]:
        app = HistoryApp(db_path=db, today=date(2026, 12, 8))
        async with app.run_test() as pilot:
            await pilot.press("t")
            app._fixed_today = date(2026, 12, 9)  # midnight passes while Today is shown
            await pilot.press("r")
            return app.first, app.last

    assert asyncio.run(today_after_refresh()) == (date(2026, 12, 9), date(2026, 12, 9))


def hours_starting(*starts: datetime) -> list[HourUsage]:
    return [HourUsage(start, timedelta(0), timedelta(0)) for start in starts]


def test_hour_labels_show_minutes_only_when_an_hour_starts_off_the_hour():
    whole = hours_starting(datetime(2026, 12, 8, 0), datetime(2026, 12, 8, 1))
    assert _hour_labels(whole) == ["00", "01"]
    # After a half-hour rollback (Lord Howe Island), later buckets start at :30.
    half = hours_starting(datetime(2026, 4, 5, 1), datetime(2026, 4, 5, 1, 30), datetime(2026, 4, 5, 2, 30))
    assert _hour_labels(half) == ["01:00", "01:30", "02:30"]
