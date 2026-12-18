import argparse
import sqlite3
from contextlib import closing
from datetime import date, datetime, timedelta
from typing import get_args

import pytest

from uplift_connect import cli, mcp_server
from uplift_connect.cli import _duration, _share
from uplift_connect.goals import PRESETS, StandingGoal, customized, preset, read_goal, share_percent, write_goal
from uplift_connect.mcp_server import PresetKey, _goal_dict
from uplift_connect.usage import DayUsage, UsageError, daily_usage

H = timedelta(hours=1)


def test_a_day_meets_the_goal_only_with_both_standing_time_and_share():
    goal = StandingGoal(daily_standing=2 * H, standing_share=0.25)
    assert goal.met(sitting=6 * H, standing=2 * H) is True  # exactly 2h and 25%
    assert goal.met(sitting=7 * H, standing=2 * H) is False  # 2h, but 22%
    assert goal.met(sitting=1 * H, standing=1 * H) is False  # 50%, but only 1h


def test_untracked_days_and_limit_only_goals_are_not_judged():
    assert StandingGoal(standing_share=0.5).met(timedelta(0), timedelta(0)) is None
    assert StandingGoal(sitting_limit=timedelta(minutes=30)).met(6 * H, 2 * H) is None


def test_status_calls_an_unmet_day_in_progress_behind():
    goal = StandingGoal(daily_standing=2 * H)
    assert goal.status(H, H, in_progress=True) == "behind"
    assert goal.status(H, H) == "missed"
    assert goal.status(H, 3 * H, in_progress=True) == "met"


@pytest.mark.parametrize(
    "targets",
    [
        {},
        {"standing_share": 0.0},
        {"standing_share": 1.5},
        {"daily_standing": timedelta(0)},
        {"sitting_limit": timedelta(minutes=-5)},
    ],
)
def test_rejects_a_goal_without_targets_or_out_of_range(targets):
    with pytest.raises(ValueError):
        StandingGoal(**targets)


def test_new_targets_are_kept_to_whole_minutes(monkeypatch):
    assert _duration("90.5") == timedelta(minutes=91)
    assert _duration("44.4m") == timedelta(minutes=44)
    saved = []
    monkeypatch.setattr(mcp_server, "write_goal", saved.append)  # never the real desk.db
    reported = mcp_server.set_standing_goal(daily_standing_min=90.5, sitting_limit_min=44.4)["goal"]
    assert saved == [StandingGoal(daily_standing=timedelta(minutes=91), sitting_limit=timedelta(minutes=44))]
    assert (reported["daily_standing_min"], reported["sitting_limit_min"]) == (91, 44)


def test_a_stored_goal_is_read_as_it_is_so_both_clients_judge_the_same_target(tmp_path):
    # The menu-bar app reads the stored value unrounded; a row it wrote must judge the same here.
    db = tmp_path / "desk.db"
    goal = StandingGoal(daily_standing=timedelta(minutes=90.5), sitting_limit=timedelta(seconds=20))
    write_goal(goal, db)
    assert read_goal(db) == goal
    assert goal.met(sitting=timedelta(0), standing=timedelta(minutes=90, seconds=29)) is False
    assert (_goal_dict(goal) or {})["daily_standing_min"] == 90.5


def test_share_is_shown_rounded_down_so_a_shown_target_is_met():
    assert share_percent(0.2667) == "26%"
    assert share_percent(0.27) == "27%"
    assert StandingGoal(standing_share=0.27).met(0.73 * H, 0.27 * H) is True


def test_a_fractional_share_target_shows_at_its_precision():
    assert StandingGoal(standing_share=0.305).describe() == "30.5% standing"
    assert StandingGoal(standing_share=0.3).describe() == "30% standing"
    assert share_percent(0.304, 1) == "30.4%"


def test_reads_a_goal_from_a_path_with_uri_characters(tmp_path):
    db = tmp_path / "desk#one?.db"
    write_goal(StandingGoal(standing_share=0.3), db)
    assert read_goal(db) == StandingGoal(standing_share=0.3)


def test_goal_round_trips_through_desk_db_and_clears(tmp_path):
    db = tmp_path / "support" / "desk.db"
    assert read_goal(db) is None  # no desk.db yet
    goal = preset("cornell").goal
    write_goal(goal, db)
    assert read_goal(db) == goal
    custom = StandingGoal(standing_share=0.3)
    write_goal(custom, db)  # replaces, never adds a second goal
    assert read_goal(db) == custom
    write_goal(None, db)
    assert read_goal(db) is None


def test_reads_the_row_the_menu_bar_app_writes(tmp_path):
    # Same columns and units as UsageStore.setStandingGoal: minutes and a fraction, NULL for no target.
    db = tmp_path / "desk.db"
    with closing(sqlite3.connect(db)) as con, con:
        con.execute(
            "CREATE TABLE standing_goal (id INTEGER PRIMARY KEY CHECK (id = 1), preset TEXT, daily_standing_min REAL,"
            " standing_share REAL, sitting_limit_min REAL, set_at REAL NOT NULL)"
        )
        con.execute("INSERT INTO standing_goal VALUES (1, NULL, 90, NULL, 45, 0)")
    assert read_goal(db) == StandingGoal(daily_standing=timedelta(minutes=90), sitting_limit=timedelta(minutes=45))


def test_a_database_from_before_goals_has_no_goal(tmp_path):
    db = tmp_path / "desk.db"
    with closing(sqlite3.connect(db)) as con, con:
        con.execute('CREATE TABLE segments (id INTEGER PRIMARY KEY, start REAL, "end" REAL, height_in REAL)')
    assert read_goal(db) is None


def test_a_failed_read_is_not_reported_as_no_goal(tmp_path):
    db = tmp_path / "desk.db"
    with closing(sqlite3.connect(db)) as con, con:
        con.execute("CREATE TABLE standing_goal (id INTEGER PRIMARY KEY, preset TEXT)")  # not the expected columns
    with pytest.raises(sqlite3.OperationalError):
        read_goal(db)


def test_usage_explains_a_desk_db_that_holds_only_a_goal(tmp_path):
    db = tmp_path / "desk.db"
    write_goal(StandingGoal(standing_share=0.3), db)
    with pytest.raises(UsageError, match="menu-bar app"):
        daily_usage(db_path=db, now=datetime(2026, 12, 8, 12))


def test_customized_replaces_preset_targets_and_drops_the_preset():
    base = preset("balanced").goal
    assert customized(base) == base
    changed = customized(base, daily_standing=3 * H)
    assert changed == StandingGoal(3 * H, base.standing_share, base.sitting_limit, preset=None)
    assert customized(None, standing_share=0.3) == StandingGoal(standing_share=0.3)


def test_balanced_is_share_only_with_no_daily_standing_floor():
    goal = preset("balanced").goal
    assert goal.daily_standing is None
    assert goal.standing_share == 0.5
    assert goal.sitting_limit == timedelta(minutes=30)
    assert goal.describe() == "50% standing, sit at most 30 min"
    assert goal.met(timedelta(minutes=20), timedelta(minutes=20)) is True
    assert goal.met(3 * H, 2 * H) is False


def test_mcp_preset_keys_match_the_presets():
    assert set(get_args(PresetKey)) == {p.key for p in PRESETS}


@pytest.mark.parametrize(
    ("text", "minutes"), [("90", 90), ("2h", 120), ("45m", 45), ("1h30m", 90), ("1.5h", 90), ("1h 30m", 90)]
)
def test_cli_reads_durations(text, minutes):
    assert _duration(text) == timedelta(minutes=minutes)


@pytest.mark.parametrize("text", ["", "h", "2x", "30s", "0.4", "0h", "1e400", "99999999999h", "1439999999999.6", "nan"])
def test_cli_rejects_other_durations(text):
    with pytest.raises(argparse.ArgumentTypeError):
        _duration(text)


def test_report_shows_a_share_just_under_the_target_below_it(monkeypatch, capsys):
    day = DayUsage(date(2026, 12, 7), sitting=timedelta(minutes=754), standing=timedelta(minutes=246))  # 24.6%
    monkeypatch.setattr(cli, "daily_usage", lambda days, threshold: [day])
    monkeypatch.setattr(cli, "read_goal", lambda: StandingGoal(standing_share=0.25))
    cli._report(argparse.Namespace(days=1, threshold=None))
    [row] = [line for line in capsys.readouterr().out.splitlines() if line.startswith("Mon Dec 07")]
    assert row.split()[-2:] == ["24%", "missed"]


def test_cli_reads_percentages_with_or_without_the_sign():
    assert _share("30") == _share("30%") == pytest.approx(0.3)
    assert _share("30.55") == pytest.approx(0.306)  # kept to tenths, so every client can show it
    with pytest.raises(argparse.ArgumentTypeError):
        _share("thirty")
