"""``uplift`` command-line interface."""

import argparse
import asyncio
import re
import sqlite3
import sys
from datetime import date, timedelta

from .desk import ADDRESS_ENV, Desk, DeskError, find_desks
from .goals import (
    PRESETS,
    StandingGoal,
    customized,
    preset,
    preset_name,
    read_goal,
    share_decimals,
    share_percent,
    whole_minutes,
    write_goal,
)
from .usage import STANDING_THRESHOLD, UsageError, daily_usage, format_duration

_DURATION = re.compile(r"(?:(\d+(?:\.\d+)?)h)?(?:(\d+(?:\.\d+)?)m)?")


def _inches(height: float) -> str:
    return f'{height:.1f}"'


def _duration(text: str) -> timedelta:
    """Minutes (``90``) or hours and minutes (``2h``, ``45m``, ``1h30m``, ``1.5h``)."""
    text = text.replace(" ", "").lower()
    try:
        try:
            span = timedelta(minutes=float(text))
        except ValueError:
            match = _DURATION.fullmatch(text)
            if not text or match is None:
                raise argparse.ArgumentTypeError(
                    f"expected a duration such as 2h, 90m, or 1h30m, got {text!r}"
                ) from None
            span = timedelta(hours=float(match[1] or 0), minutes=float(match[2] or 0))
        minutes = whole_minutes(span)
    except OverflowError:
        raise argparse.ArgumentTypeError(f"duration too long: {text!r}") from None
    if minutes < timedelta(minutes=1):
        raise argparse.ArgumentTypeError(f"goals are kept to whole minutes; expected at least 1m, got {text!r}")
    return minutes


def _share(text: str) -> float:
    """A percentage, with or without ``%``, as a fraction, kept to tenths of a percent."""
    try:
        return round(float(text.strip().removesuffix("%")), 1) / 100
    except ValueError:
        raise argparse.ArgumentTypeError(f"expected a percentage such as 30 or 30%, got {text!r}") from None


def _report(args: argparse.Namespace) -> None:
    usage = daily_usage(args.days, args.threshold)
    goal = read_goal()
    if goal:
        print(f"Goal: {preset_name(goal)} ({goal.describe()})\n")
    today = date.today()
    rows: list[tuple[str, timedelta, timedelta, str]] = []
    for day in usage:
        status = goal.status(day.sitting, day.standing, in_progress=day.day == today) if goal else None
        rows.append((day.day.strftime("%a %b %d"), day.sitting, day.standing, status or "-"))
    judged = [status for *_, status in rows if status in ("met", "missed")]
    rows.append(
        (
            "Total",
            sum((d.sitting for d in usage), timedelta()),
            sum((d.standing for d in usage), timedelta()),
            f"{judged.count('met')}/{len(judged)} met" if judged else "-",
        )
    )
    # With a share target, shares are shown like the target and rounded down, so a day shown at it has met it.
    share_target = goal.standing_share if goal else None
    goal_header = f"  {'Goal':>8}" if goal else ""
    print(f"{'':<10}  {'Sitting':>8}  {'Standing':>8}  {'Standing %':>10}{goal_header}")
    for label, sitting, standing, status in rows:
        tracked = (sitting + standing).total_seconds()
        if not tracked:
            share = "-"
        elif share_target is None:
            share = f"{standing.total_seconds() / tracked:.0%}"
        else:
            share = share_percent(standing.total_seconds() / tracked, share_decimals(share_target))
        goal_column = f"  {status:>8}" if goal else ""
        print(f"{label:<10}  {format_duration(sitting):>8}  {format_duration(standing):>8}  {share:>10}{goal_column}")


def _show_goal(goal: StandingGoal | None) -> None:
    if goal is None:
        print("No standing goal. Set one with `uplift goal set PRESET` (see `uplift goal presets`) or custom targets.")
        return
    print(f"Goal: {preset_name(goal)}")
    if goal.daily_standing is not None:
        print(f"  Standing time   {format_duration(goal.daily_standing)} a day")
    decimals = share_decimals(goal.standing_share) if goal.standing_share is not None else 0
    if goal.standing_share is not None:
        print(f"  Standing share  {share_percent(goal.standing_share, decimals)} of tracked time")
    if goal.sitting_limit is not None:
        limit = round(goal.sitting_limit.total_seconds() / 60)
        print(f"  Sitting limit   {limit} min at a stretch (the menu-bar app can remind you)")
    try:
        [today] = daily_usage(1)
    except UsageError:
        return
    tracked = today.sitting + today.standing
    share = f" ({share_percent(today.standing / tracked, decimals)})" if tracked else ""
    status = goal.status(today.sitting, today.standing, in_progress=True)
    print(f"Today: standing {format_duration(today.standing)}{share}" + (f", {status}" if status else ""))


def _goal(args: argparse.Namespace) -> None:
    match args.goal_command:
        case "presets":
            for p in PRESETS:
                print(f"{p.key:<9}  {p.name:<17}  {p.goal.describe()}\n{'':<9}  {p.description}")
        case "set":
            base = preset(args.preset).goal if args.preset else None
            if base is None and args.standing is None and args.share is None and args.sit_limit is None:
                raise ValueError("name a preset or give --standing, --share, or --sit-limit")
            goal = customized(base, args.standing, args.share, args.sit_limit)
            write_goal(goal)
            _show_goal(goal)
        case "clear":
            write_goal(None)
            print("Standing goal cleared.")
        case _:
            _show_goal(read_goal())


async def _scan(args: argparse.Namespace) -> None:
    desks = await find_desks(args.timeout)
    if not desks:
        raise DeskError("no desks found")
    for desk in desks:
        signal = "connected" if desk.rssi is None else f"{desk.rssi} dBm"
        print(f"{desk.address}  {desk.name or '-'}  ({signal})")


async def _run(args: argparse.Namespace) -> None:
    async with Desk.connect(args.address, args.timeout) as desk:
        match args.command:
            case "status":
                height = desk.height
            case "preset":
                height = await desk.go_to_preset(args.number)
            case "height":
                height = await desk.move_to_height(args.inches)
            case "up" | "down":
                height = await desk.nudge(args.command)
            case "stop":
                height = await desk.stop()
            case "watch":
                print(_inches(desk.height), flush=True)
                async for height in desk.heights():
                    print(_inches(height), flush=True)
        print(_inches(height))


def main() -> None:
    parser = argparse.ArgumentParser(prog="uplift", description="Control an Uplift standing desk over Bluetooth.")
    parser.add_argument("--address", help=f"desk address/UUID (default: ${ADDRESS_ENV}, else first desk found)")
    parser.add_argument("--timeout", type=float, default=10.0, help="seconds to search for the desk (default: 10)")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("scan", help="list nearby desks")
    commands.add_parser("status", help="print the current height")
    preset = commands.add_parser("preset", help="move to memory preset 1-4")
    preset.add_argument("number", type=int, choices=range(1, 5))
    height = commands.add_parser("height", help="move to a height in inches")
    height.add_argument("inches", type=float)
    commands.add_parser("up", help='move up one step (~1.3")')
    commands.add_parser("down", help='move down one step (~1.3")')
    commands.add_parser("stop", help="stop moving")
    commands.add_parser("watch", help="print the height whenever it changes (Ctrl-C to quit)")
    report = commands.add_parser("report", help="daily sitting/standing time recorded by the menu-bar app")
    report.add_argument("--days", type=int, default=7, help="number of days ending today (default: 7)")
    threshold_help = f"standing at or above this height in inches (default: {STANDING_THRESHOLD})"
    report.add_argument("--threshold", type=float, default=STANDING_THRESHOLD, help=threshold_help)
    history = commands.add_parser("history", help="interactive chart of sitting/standing time (TUI)")
    history.add_argument("--threshold", type=float, default=STANDING_THRESHOLD, help=threshold_help)
    goal = commands.add_parser("goal", help="show or set the standing goal (shared with the menu-bar app)")
    goal_commands = goal.add_subparsers(dest="goal_command")
    goal_commands.add_parser("show", help="show the goal and today's progress (the default)")
    goal_commands.add_parser("presets", help="list the preset goals")
    goal_set = goal_commands.add_parser(
        "set",
        help="set the goal from a preset, custom targets, or a preset with targets replaced",
        description="A day meets the goal when it reaches the standing time and the standing share. "
        "The sitting limit drives the menu-bar app's reminder.",
    )
    goal_set.add_argument("preset", nargs="?", choices=[p.key for p in PRESETS], help="start from this preset")
    goal_set.add_argument("--standing", type=_duration, help="standing time per day, e.g. 2h, 90m, 1h30m")
    goal_set.add_argument("--share", type=_share, help="standing share of tracked time in percent, e.g. 30")
    goal_set.add_argument("--sit-limit", type=_duration, help="longest sitting stretch, e.g. 45m or 1h")
    goal_commands.add_parser("clear", help="remove the goal")
    args = parser.parse_args()
    try:
        match args.command:
            case "report":
                _report(args)
            case "goal":
                _goal(args)
            case "history":
                # Imported here so desk commands don't pay for loading Textual.
                from .history_tui import HistoryApp

                HistoryApp(args.threshold).run()
            case "scan":
                asyncio.run(_scan(args))
            case _:
                asyncio.run(_run(args))
    except (DeskError, UsageError, ValueError, sqlite3.Error) as e:
        sys.exit(f"uplift: {e}")
    except KeyboardInterrupt:
        pass
