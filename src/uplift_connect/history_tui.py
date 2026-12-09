"""``uplift history``: terminal chart of daily sitting/standing time."""

from datetime import date, timedelta
from pathlib import Path
from typing import ClassVar

from textual.app import App, ComposeResult
from textual.binding import BindingType
from textual.containers import Horizontal
from textual.widgets import Footer, Header, Input, Label, Static
from textual_plotext import PlotextPlot

from .usage import DB_PATH, STANDING_THRESHOLD, DayUsage, UsageError, format_duration, usage_between

# Longer ranges are drawn as weekly bars so they stay readable.
MAX_DAILY_BARS = 92
MAX_X_LABELS = 12
SITTING_RGB = (59, 130, 246)
STANDING_RGB = (102, 196, 104)


def _weekly(usage: list[DayUsage]) -> list[DayUsage]:
    weeks: dict[date, DayUsage] = {}
    for day in usage:
        monday = day.day - timedelta(days=day.day.weekday())
        week = weeks.get(monday)
        weeks[monday] = (
            DayUsage(monday, week.sitting + day.sitting, week.standing + day.standing)
            if week
            else DayUsage(monday, day.sitting, day.standing)
        )
    return list(weeks.values())


class HistoryApp(App[None]):
    TITLE = "Desk History"
    # Otherwise Textual focuses the first input even while it is hidden, and it swallows the range keys.
    AUTO_FOCUS = None
    CSS = """
    #custom { height: auto; padding: 0 1; display: none; }
    #custom.visible { display: block; }
    #custom Label { padding: 1 1 0 1; }
    #custom Input { width: 16; }
    #summary { height: auto; padding: 0 2 1 2; }
    """
    BINDINGS: ClassVar[list[BindingType]] = [
        ("1", "range(7)", "7 days"),
        ("2", "range(30)", "30 days"),
        ("3", "range(90)", "90 days"),
        ("4", "range(365)", "1 year"),
        ("c", "custom", "Custom"),
        ("r", "refresh", "Refresh"),
        ("escape", "close_custom", "Close custom"),
        ("q", "quit", "Quit"),
    ]

    def __init__(self, threshold: float = STANDING_THRESHOLD, db_path: Path = DB_PATH, today: date | None = None):
        super().__init__()
        self.threshold = threshold
        self.db_path = db_path
        self._fixed_today = today
        self.last = self._today()
        self.first = self.last - timedelta(days=6)

    def _today(self) -> date:
        return self._fixed_today or date.today()

    def compose(self) -> ComposeResult:
        yield Header()
        with Horizontal(id="custom"):
            yield Label("From")
            yield Input(placeholder="YYYY-MM-DD", id="from")
            yield Label("To")
            yield Input(placeholder="YYYY-MM-DD", id="to")
        yield PlotextPlot(id="chart")
        yield Static(id="summary")
        yield Footer()

    def on_mount(self) -> None:
        self.reload()

    def action_range(self, days: int) -> None:
        self.last = self._today()
        self.first = self.last - timedelta(days=days - 1)
        self.action_close_custom()
        self.reload()

    def action_custom(self) -> None:
        self.query_one("#custom").add_class("visible")
        self.query_one("#from", Input).value = self.first.isoformat()
        self.query_one("#to", Input).value = self.last.isoformat()
        self.query_one("#from", Input).focus()

    def action_close_custom(self) -> None:
        self.query_one("#custom").remove_class("visible")
        self.set_focus(None)

    def action_refresh(self) -> None:
        self.reload()

    def on_input_submitted(self, event: Input.Submitted) -> None:
        try:
            first = date.fromisoformat(self.query_one("#from", Input).value.strip())
            last = date.fromisoformat(self.query_one("#to", Input).value.strip())
        except ValueError as e:
            self.notify(f"Dates must be YYYY-MM-DD ({e})", severity="error")
            return
        if last < first:
            self.notify("The end date is before the start date", severity="error")
            return
        self.first, self.last = first, last
        self.reload()

    def reload(self) -> None:
        chart = self.query_one("#chart", PlotextPlot)
        summary = self.query_one("#summary", Static)
        plt = chart.plt
        plt.clear_data()
        plt.clear_figure()
        try:
            usage = usage_between(self.first, self.last, self.threshold, self.db_path)
        except (UsageError, ValueError) as e:
            summary.update(f"[red]{e}[/red]")
            chart.refresh()
            return

        weekly = len(usage) > MAX_DAILY_BARS
        bars = _weekly(usage) if weekly else usage
        labels = [(f"{b.day:%a %d}" if len(bars) <= 14 and not weekly else f"{b.day:%b %d}") for b in bars]
        positions = [float(i) for i in range(len(bars))]
        plt.stacked_bar(
            positions,
            [[b.sitting.total_seconds() / 3600 for b in bars], [b.standing.total_seconds() / 3600 for b in bars]],
            labels=["Sitting", "Standing"],  # ty: ignore[unknown-argument]  # plotext's stubs omit it; runtime accepts it
            # RGB, not color names: Textual remaps ANSI palette colors to its theme (they render grey).
            # One color per series; plotext's stubs only allow a single color.
            color=[SITTING_RGB, STANDING_RGB],  # ty: ignore[invalid-argument-type]
            width=0.7,
        )
        step = max(1, -(-len(bars) // MAX_X_LABELS))
        plt.xticks(positions[::step], labels[::step])
        plt.ylabel("hours per week" if weekly else "hours per day")
        plt.title(f'{self.first:%b %d, %Y} – {self.last:%b %d, %Y}  (standing ≥ {self.threshold:g}")')
        chart.refresh()

        sitting = sum((d.sitting for d in usage), timedelta())
        standing = sum((d.standing for d in usage), timedelta())
        tracked = (sitting + standing).total_seconds()
        tracked_days = sum(1 for d in usage if d.sitting or d.standing)
        share = f"{standing.total_seconds() / tracked:.0%}" if tracked else "–"
        average = format_duration(standing / tracked_days) if tracked_days else "–"
        summary.update(
            f"[b]Sitting[/b] {format_duration(sitting)}   [b]Standing[/b] {format_duration(standing)}   "
            f"[b]Standing share[/b] {share}   [b]Avg standing / tracked day[/b] {average}"
        )
