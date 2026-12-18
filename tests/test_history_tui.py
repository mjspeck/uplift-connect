import asyncio
import re
import sqlite3
from contextlib import closing
from datetime import date, datetime, timedelta

from textual.widgets import Static
from textual_plotext import PlotextPlot

from uplift_connect.goals import StandingGoal, write_goal
from uplift_connect.history_tui import HistoryApp, TimelineChart, _hour_labels, timeline_cells
from uplift_connect.usage import HourUsage, TimelineSpan


def empty_log(tmp_path):
    db = tmp_path / "desk.db"
    with closing(sqlite3.connect(db)) as con, con:
        con.execute('CREATE TABLE segments (id INTEGER PRIMARY KEY, start REAL, "end" REAL, height_in REAL)')
    return db


def test_refreshing_today_after_midnight_shows_the_new_day(tmp_path):
    db = empty_log(tmp_path)

    async def today_after_refresh() -> tuple[date, date]:
        app = HistoryApp(db_path=db, today=date(2026, 12, 8))
        async with app.run_test() as pilot:
            await pilot.press("t")
            app._fixed_today = date(2026, 12, 9)  # midnight passes while Today is shown
            await pilot.press("r")
            return app.first, app.last

    assert asyncio.run(today_after_refresh()) == (date(2026, 12, 9), date(2026, 12, 9))


def test_summary_shows_total_time_at_desk(tmp_path):
    db = empty_log(tmp_path)
    nine = datetime(2026, 12, 8, 9).timestamp()
    with closing(sqlite3.connect(db)) as con, con:
        con.executemany(
            'INSERT INTO segments (start, "end", height_in) VALUES (?, ?, ?)',
            [(nine, nine + 40 * 60, 27.5), (nine + 40 * 60, nine + 90 * 60, 41.4)],
        )

    async def summary_text() -> str:
        app = HistoryApp(db_path=db, today=date(2026, 12, 8))
        async with app.run_test() as pilot:
            await pilot.press("t")
            return str(app.query_one("#summary", Static).render())

    text = asyncio.run(summary_text())
    assert "Sitting 0h 40m" in text
    assert "Standing 0h 50m" in text
    assert "Total Time at Desk 1h 30m" in text


def test_every_day_with_time_shows_a_bar_of_the_same_width(tmp_path):
    db = empty_log(tmp_path)
    with closing(sqlite3.connect(db)) as con, con:
        con.executemany(
            'INSERT INTO segments (start, "end", height_in) VALUES (?, ?, ?)',
            [
                # 4 h sitting on two days with a day between them, then 6 min standing alone.
                (datetime(2026, 12, 5, 9).timestamp(), datetime(2026, 12, 5, 13).timestamp(), 27.5),
                (datetime(2026, 12, 7, 9).timestamp(), datetime(2026, 12, 7, 13).timestamp(), 27.5),
                (datetime(2026, 12, 8, 9).timestamp(), datetime(2026, 12, 8, 9, 6).timestamp(), 41.4),
            ],
        )

    async def chart_lines() -> list[str]:
        app = HistoryApp(db_path=db, today=date(2026, 12, 8))
        async with app.run_test(size=(100, 30)) as pilot:
            await pilot.press("1")
            return re.sub(r"\x1b\[[0-9;]*m", "", app.query_one(PlotextPlot).plt.build()).splitlines()

    lines = asyncio.run(chart_lines())
    labels = next(line for line in lines if "Tue 08" in line)
    bottom = next(line for line in lines if line.startswith("0.00"))
    column = labels.index("Tue 08")
    # Less than one row of the 4-hour scale, on a day with no sitting bar under it.
    assert "█" in bottom[column : column + len("Tue 08")]
    widths = [len(run) for run in re.findall("█+", bottom.split("┤", 1)[1])]
    # Bars land on whole cells, so their widths can differ by one.
    assert len(widths) == 3 and max(widths) - min(widths) <= 1


def hours_starting(*starts: datetime) -> list[HourUsage]:
    return [HourUsage(start, timedelta(0), timedelta(0)) for start in starts]


def test_hour_labels_show_minutes_only_when_an_hour_starts_off_the_hour():
    whole = hours_starting(datetime(2026, 12, 8, 0), datetime(2026, 12, 8, 1))
    assert _hour_labels(whole) == ["00", "01"]
    # After a half-hour rollback (Lord Howe Island), later buckets start at :30.
    half = hours_starting(datetime(2026, 4, 5, 1), datetime(2026, 4, 5, 1, 30), datetime(2026, 4, 5, 2, 30))
    assert _hour_labels(half) == ["01:00", "01:30", "02:30"]


def span(start_hours: float, end_hours: float, standing: bool) -> TimelineSpan:
    return TimelineSpan(timedelta(hours=start_hours), timedelta(hours=end_hours), 41.4 if standing else 27.5, standing)


def test_timeline_cells_take_the_posture_with_more_time():
    # 24 cells of an hour: sit 1:00-2:40, stand 2:40-3:00, then 10 seconds standing at 5:00.
    spans = [span(1, 2 + 2 / 3, False), span(2 + 2 / 3, 3, True), span(5, 5 + 10 / 3600, True)]
    cells = timeline_cells(spans, 24)
    assert cells[:6] == [None, False, False, None, None, True]  # the 10-second span still shows
    assert cells[6:] == [None] * 18


def test_timeline_cells_end_a_span_at_midnight_in_the_last_cell():
    assert timeline_cells([span(23.5, 24, True)], 96)[-3:] == [None, True, True]


def test_toggle_shows_the_timeline_up_to_31_days(tmp_path):
    db = empty_log(tmp_path)

    async def shown_after(*keys: str) -> tuple[bool, bool]:
        app = HistoryApp(db_path=db, today=date(2026, 12, 8))
        async with app.run_test() as pilot:
            await pilot.press(*keys)
            return app.query_one("#timeline-box").display, app.query_one(PlotextPlot).display

    assert asyncio.run(shown_after()) == (False, True)
    assert asyncio.run(shown_after("v")) == (True, False)
    assert asyncio.run(shown_after("v", "t")) == (True, False)
    assert asyncio.run(shown_after("v", "2")) == (True, False)
    assert asyncio.run(shown_after("v", "3")) == (False, True)  # 90 days fall back to totals
    assert asyncio.run(shown_after("v", "v")) == (False, True)


def test_goal_marks_met_days_and_counts_finished_ones(tmp_path):
    db = empty_log(tmp_path)
    with closing(sqlite3.connect(db)) as con, con:
        con.executemany(
            'INSERT INTO segments (start, "end", height_in) VALUES (?, ?, ?)',
            [
                (datetime(2026, 12, 6, 9).timestamp(), datetime(2026, 12, 6, 11).timestamp(), 41.4),  # met
                (datetime(2026, 12, 7, 9).timestamp(), datetime(2026, 12, 7, 10).timestamp(), 41.4),  # missed
                (datetime(2026, 12, 8, 9).timestamp(), datetime(2026, 12, 8, 9, 30).timestamp(), 41.4),  # today: behind
            ],
        )
    write_goal(StandingGoal(daily_standing=timedelta(hours=2)), db)

    async def shown() -> tuple[set[date], str]:
        app = HistoryApp(db_path=db, today=date(2026, 12, 8))
        async with app.run_test() as pilot:
            await pilot.press("v")
            return app.query_one(TimelineChart).met, str(app.query_one("#summary").render())

    met, summary = asyncio.run(shown())
    assert met == {date(2026, 12, 6)}
    assert "met 1 of 2 days" in summary
    assert "✓ met" in summary and "line:" not in summary  # the timeline draws marks, not the goal line


def test_a_sitting_limit_alone_says_days_are_not_judged(tmp_path):
    db = empty_log(tmp_path)
    with closing(sqlite3.connect(db)) as con, con:
        con.execute(
            'INSERT INTO segments (start, "end", height_in) VALUES (?, ?, ?)',
            (datetime(2026, 12, 8, 9).timestamp(), datetime(2026, 12, 8, 11).timestamp(), 30.0),
        )
    write_goal(StandingGoal(sitting_limit=timedelta(minutes=45)), db)

    async def summary(*keys: str) -> str:
        app = HistoryApp(db_path=db, today=date(2026, 12, 8))
        async with app.run_test() as pilot:
            await pilot.press(*keys)
            return str(app.query_one("#summary").render())

    for keys in [(), ("t",)]:
        text = asyncio.run(summary(*keys))
        assert "days aren't judged" in text
        assert "no tracked time" not in text and "✓ met" not in text


def test_reload_error_clears_a_previous_timeline(tmp_path):
    db = empty_log(tmp_path)

    async def timeline_days_after_missing_log() -> list:
        app = HistoryApp(db_path=db, today=date(2026, 12, 8))
        async with app.run_test() as pilot:
            await pilot.press("v")
            chart = app.query_one(TimelineChart)
            assert chart.days  # empty log still yields one row per day
            app.db_path = tmp_path / "missing.db"
            await pilot.press("r")
            return chart.days

    assert asyncio.run(timeline_days_after_missing_log()) == []
