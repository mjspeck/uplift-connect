"""The standing goal: targets for daily standing time, standing share, and the longest sitting stretch.

The goal is one row of the ``standing_goal`` table in ``desk.db``, shared with the menu-bar app. Every day is judged
against the current goal, so changing it re-judges past days too. Each row stores its targets, so a reader never needs
the presets to judge a day.
"""

import math
import sqlite3
import time
from contextlib import closing
from dataclasses import dataclass
from datetime import timedelta
from pathlib import Path

from .usage import DB_PATH, format_duration

_SCHEMA = """
CREATE TABLE IF NOT EXISTS standing_goal (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  preset TEXT,
  daily_standing_min REAL,
  standing_share REAL,
  sitting_limit_min REAL,
  set_at REAL NOT NULL
)
"""


@dataclass(frozen=True, slots=True)
class StandingGoal:
    daily_standing: timedelta | None = None
    """Standing time to reach each day."""

    standing_share: float | None = None
    """Fraction of each day's tracked time to spend standing, in ``(0, 1]``."""

    sitting_limit: timedelta | None = None
    """Longest sitting stretch; the menu-bar app's reminder fires past it.

    Doesn't decide whether a day met the goal.
    """

    preset: str | None = None
    """Key of the preset the goal came from, or None for a custom goal."""

    def __post_init__(self) -> None:
        if self.daily_standing is None and self.standing_share is None and self.sitting_limit is None:
            raise ValueError("a goal needs a standing time, a standing share, or a sitting limit")
        if self.daily_standing is not None and self.daily_standing <= timedelta(0):
            raise ValueError(f"the daily standing time must be positive, got {self.daily_standing}")
        if self.standing_share is not None and not 0 < self.standing_share <= 1:
            raise ValueError(f"the standing share must be above 0% and at most 100%, got {self.standing_share:.0%}")
        if self.sitting_limit is not None and self.sitting_limit <= timedelta(0):
            raise ValueError(f"the sitting limit must be positive, got {self.sitting_limit}")

    @property
    def judges_days(self) -> bool:
        """Whether the goal has a standing time or share target; a sitting limit alone only drives the reminder."""
        return self.daily_standing is not None or self.standing_share is not None

    def met(self, sitting: timedelta, standing: timedelta) -> bool | None:
        """Whether a day with these totals met the standing time and share targets.

        None when the goal has neither target, or the day has no tracked time.
        """
        if not self.judges_days:
            return None
        tracked = sitting + standing
        if not tracked:
            return None
        if self.daily_standing is not None and standing < self.daily_standing:
            return False
        return self.standing_share is None or standing / tracked >= self.standing_share

    def status(self, sitting: timedelta, standing: timedelta, in_progress: bool = False) -> str | None:
        """``met``, ``missed``, or ``behind`` for a day still in progress; None when :meth:`met` is None."""
        met = self.met(sitting, standing)
        if met is None:
            return None
        return "met" if met else "behind" if in_progress else "missed"

    def describe(self) -> str:
        """e.g. ``2h 00m standing a day, 25% standing, sit at most 45 min``."""
        parts = []
        if self.daily_standing is not None:
            parts.append(f"{format_duration(self.daily_standing)} standing a day")
        if self.standing_share is not None:
            parts.append(f"{share_percent(self.standing_share, share_decimals(self.standing_share))} standing")
        if self.sitting_limit is not None:
            parts.append(f"sit at most {round(self.sitting_limit.total_seconds() / 60)} min")
        return ", ".join(parts)


@dataclass(frozen=True, slots=True)
class Preset:
    key: str
    name: str
    description: str
    goal: StandingGoal


def _preset(
    key: str, name: str, description: str, share: float, sitting_min: int, standing_min: int | None = None
) -> Preset:
    goal = StandingGoal(
        None if standing_min is None else timedelta(minutes=standing_min),
        share,
        timedelta(minutes=sitting_min),
        key,
    )
    return Preset(key, name, description, goal)


# Keep in step with `StandingGoal.presets` in macos/Sources/UpliftTracking/StandingGoal.swift. When a preset sets a
# daily standing time, it is that preset's share of an 8-hour workday; `balanced` is share-only.
PRESETS = (
    _preset("starter", "Getting started", "Stand 10 minutes an hour; add a few minutes each week", 0.17, 50, 80),
    _preset("waterloo", "1:3 (Waterloo)", "15 minutes standing per 45 sitting (University of Waterloo)", 0.25, 45, 120),
    _preset("cornell", "20-8-2 (Cornell)", "Every 30 minutes: sit 20, stand 8, move 2 (Cornell)", 0.27, 20, 128),
    _preset("over-40", "Over 40", "24 minutes standing per 36 sitting", 0.40, 36, 192),
    _preset(
        "balanced",
        "1:1 balanced",
        "Stand at least as much as you sit; no daily standing floor",
        0.50,
        30,
    ),
)


def preset(key: str) -> Preset:
    for candidate in PRESETS:
        if candidate.key == key:
            return candidate
    raise ValueError(f"unknown preset {key!r}; choose one of {', '.join(p.key for p in PRESETS)}")


def preset_name(goal: StandingGoal) -> str:
    """The preset's name, or ``Custom``."""
    return next((p.name for p in PRESETS if p.key == goal.preset), "Custom")


def whole_minutes(span: timedelta) -> timedelta:
    """``span`` rounded half-up to whole minutes.

    New targets are kept to whole minutes, as the menu-bar app's Custom… window sets them, so every client shows the
    target it judges against. Stored goals are read as they are, so both clients judge the same target.
    """
    return timedelta(minutes=math.floor(span / timedelta(minutes=1) + 0.5))


def share_percent(share: float, decimals: int = 0) -> str:
    """``27%`` (or ``27.5%`` with one decimal), rounded down so a day shown at the target's percentage has met it."""
    scale = 10**decimals
    return f"{math.floor(share * 100 * scale + 1e-9) / scale:.{decimals}f}%"


def share_decimals(target: float) -> int:
    """Decimals that show a share target exactly: 0 for a whole percentage, else 1 (targets are kept to tenths)."""
    return 0 if abs(target * 100 - round(target * 100)) < 1e-6 else 1


def customized(
    base: StandingGoal | None,
    daily_standing: timedelta | None = None,
    standing_share: float | None = None,
    sitting_limit: timedelta | None = None,
) -> StandingGoal:
    """``base`` (a preset's goal, or None) with the given targets replaced.

    Changing any target makes it custom.
    """
    if base is None:
        return StandingGoal(daily_standing, standing_share, sitting_limit)
    if daily_standing is None and standing_share is None and sitting_limit is None:
        return base
    return StandingGoal(
        base.daily_standing if daily_standing is None else daily_standing,
        base.standing_share if standing_share is None else standing_share,
        base.sitting_limit if sitting_limit is None else sitting_limit,
    )


def read_goal(db_path: Path = DB_PATH) -> StandingGoal | None:
    """The current goal, or None when none is set (or there is no ``desk.db`` yet)."""
    if not db_path.exists():
        return None
    # as_uri() percent-encodes the path, so a `#` or `?` in it isn't read as part of the URI.
    with closing(sqlite3.connect(f"{db_path.absolute().as_uri()}?mode=ro", uri=True)) as db:
        try:
            row = db.execute(
                "SELECT daily_standing_min, standing_share, sitting_limit_min, preset FROM standing_goal WHERE id = 1"
            ).fetchone()
        except sqlite3.OperationalError as error:
            # A database from before goals has no table yet; any other failure is a failed read, not "no goal".
            if "no such table" not in str(error):
                raise
            return None
    if row is None:
        return None
    standing, share, sitting, key = row
    return StandingGoal(
        None if standing is None else timedelta(minutes=standing),
        share,
        None if sitting is None else timedelta(minutes=sitting),
        key,
    )


def write_goal(goal: StandingGoal | None, db_path: Path = DB_PATH) -> None:
    """Sets the goal, or clears it when ``goal`` is None.

    Creates ``desk.db`` if the menu-bar app hasn't yet.
    """
    db_path.parent.mkdir(parents=True, exist_ok=True)
    # The menu-bar app writes usage to the same file; wait out its short write transactions.
    with closing(sqlite3.connect(db_path, timeout=2)) as db, db:
        db.execute(_SCHEMA)
        if goal is None:
            db.execute("DELETE FROM standing_goal")
            return
        db.execute(
            "INSERT OR REPLACE INTO standing_goal "
            "(id, preset, daily_standing_min, standing_share, sitting_limit_min, set_at) VALUES (1, ?, ?, ?, ?, ?)",
            (
                goal.preset,
                _minutes(goal.daily_standing),
                goal.standing_share,
                _minutes(goal.sitting_limit),
                time.time(),
            ),
        )


def _minutes(span: timedelta | None) -> float | None:
    return None if span is None else span.total_seconds() / 60
