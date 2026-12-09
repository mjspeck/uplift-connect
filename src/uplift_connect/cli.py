"""``uplift`` command-line interface."""

import argparse
import asyncio
import sys
from datetime import timedelta

from .desk import ADDRESS_ENV, Desk, DeskError, find_desks
from .usage import STANDING_THRESHOLD, UsageError, daily_usage, format_duration


def _inches(height: float) -> str:
    return f'{height:.1f}"'


def _report(args: argparse.Namespace) -> None:
    usage = daily_usage(args.days, args.threshold)
    rows = [(day.day.strftime("%a %b %d"), day.sitting, day.standing) for day in usage]
    rows.append(("Total", sum((d.sitting for d in usage), timedelta()), sum((d.standing for d in usage), timedelta())))
    print(f"{'':<10}  {'Sitting':>8}  {'Standing':>8}  {'Standing %':>10}")
    for label, sitting, standing in rows:
        tracked = (sitting + standing).total_seconds()
        share = f"{standing.total_seconds() / tracked:.0%}" if tracked else "-"
        print(f"{label:<10}  {format_duration(sitting):>8}  {format_duration(standing):>8}  {share:>10}")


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
    args = parser.parse_args()
    try:
        match args.command:
            case "report":
                _report(args)
            case "history":
                # Imported here so desk commands don't pay for loading Textual.
                from .history_tui import HistoryApp

                HistoryApp(args.threshold).run()
            case "scan":
                asyncio.run(_scan(args))
            case _:
                asyncio.run(_run(args))
    except (DeskError, UsageError, ValueError) as e:
        sys.exit(f"uplift: {e}")
    except KeyboardInterrupt:
        pass
