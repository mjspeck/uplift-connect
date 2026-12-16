"""``uplift history``: terminal chart of sitting/standing time, hour by hour for today or per day over a range, as
totals or as a timeline of when each day you sat and stood."""

from collections.abc import Sequence
from datetime import date, timedelta
from pathlib import Path
from typing import ClassVar

from textual.app import App, ComposeResult, RenderResult
from textual.binding import BindingType
from textual.containers import Horizontal, VerticalScroll
from textual.content import Content
from textual.geometry import Size
from textual.widget import Widget
from textual.widgets import Footer, Header, Input, Label, Static
from textual_plotext import PlotextPlot

from .usage import (
    DB_PATH,
    STANDING_THRESHOLD,
    DayTimeline,
    DayUsage,
    HourUsage,
    TimelineSpan,
    UsageError,
    format_duration,
    hourly_usage,
    timeline,
    usage_between,
)

# Longer ranges are drawn as weekly bars so they stay readable.
MAX_DAILY_BARS = 92
# Longer ranges are drawn as totals: a row per day would no longer fit a terminal.
MAX_TIMELINE_DAYS = 31
MAX_X_LABELS = 12
SITTING_RGB = (59, 130, 246)
STANDING_RGB = (102, 196, 104)
DAY_SECONDS = 24 * 3600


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


def _hour_labels(hours: list[HourUsage]) -> list[str]:
    """``09`` style, or ``09:30`` style for every hour when any starts off the hour (a half-hour daylight-saving
    change)."""
    style = "%H" if all(h.start.minute == 0 for h in hours) else "%H:%M"
    return [h.start.strftime(style) for h in hours]


def timeline_cells(spans: Sequence[TimelineSpan], columns: int) -> list[bool | None]:
    """A day's 00:00–24:00 row as ``columns`` equal cells: True standing, False sitting, None away.

    A cell takes the posture with more time in it, however little, so a span shorter than a cell still shows as one
    cell; standing wins a tie.
    """
    width = DAY_SECONDS / columns
    sitting = [0.0] * columns
    standing = [0.0] * columns
    for span in spans:
        start, end = span.start.total_seconds(), span.end.total_seconds()
        totals = standing if span.standing else sitting
        for i in range(int(start // width), min(columns, int(end // width) + 1)):
            totals[i] += max(0.0, min(end, (i + 1) * width) - max(start, i * width))
    return [None if not (sit or stand) else stand >= sit for sit, stand in zip(sitting, standing, strict=True)]


class TimelineChart(Widget):
    """One row per day on a 00:00–24:00 axis, scaled to the widget's width.

    As tall as its rows; put it in a scrolling container.
    """

    DEFAULT_CSS = "TimelineChart { height: auto; padding: 0 1; }"
    LABEL_WIDTH = 11  # "Mon Dec 07 "

    def __init__(self, id: str | None = None) -> None:
        super().__init__(id=id)
        self.days: list[DayTimeline] = []
        self.heading = ""

    def show(self, days: list[DayTimeline], heading: str) -> None:
        self.days, self.heading = days, heading
        self.refresh(layout=True)

    def _lines_per_day(self, height: int) -> int:
        """Up to two lines per day and a blank line between days, when ``height`` lines allow."""
        return max(1, min(3, (height - 3) // max(1, len(self.days))))  # 3: title, axis, legend

    def get_content_height(self, container: Size, viewport: Size, width: int) -> int:
        return 3 + len(self.days) * self._lines_per_day(container.height)

    def render(self) -> RenderResult:
        columns = max(2, self.content_size.width - self.LABEL_WIDTH)
        step = 3 if columns >= 40 else 6 if columns >= 20 else 12
        ticks = {round(hour * columns / 24): hour for hour in range(0, 25, step)}
        axis = [" "] * columns
        for column, hour in ticks.items():
            start = min(column, columns - 2)
            axis[start : start + 2] = f"{hour:02d}"
        lines = [Content.styled(self.heading, "bold"), Content(" " * self.LABEL_WIDTH + "".join(axis))]

        per_day = self._lines_per_day(self.container_size.height)
        # RGB, not color names: Textual remaps ANSI palette colors to its theme.
        sitting, standing = "rgb({},{},{})".format(*SITTING_RGB), "rgb({},{},{})".format(*STANDING_RGB)
        for day in self.days:
            bar = Content.assemble(
                *(
                    ("┊" if column in ticks and 0 < column < columns else " ", "dim")
                    if cell is None
                    else ("█", standing if cell else sitting)
                    for column, cell in enumerate(timeline_cells(day.spans, columns))
                )
            )
            lines.append(Content(f"{day.day:%a %b %d}".ljust(self.LABEL_WIDTH)) + bar)
            if per_day == 3:
                lines.append(Content(" " * self.LABEL_WIDTH) + bar)
            if per_day > 1:
                lines.append(Content())

        lines.append(
            Content.assemble(
                " " * self.LABEL_WIDTH,
                ("█", sitting),
                " sitting  ",
                ("█", standing),
                " standing  ",
                ("(blank: away or no data)", "dim"),
            )
        )
        return Content("\n").join(lines)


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
    #timeline-box { height: 1fr; }
    """
    BINDINGS: ClassVar[list[BindingType]] = [
        ("t", "today", "Today"),
        ("1", "range(7)", "7 days"),
        ("2", "range(30)", "30 days"),
        ("3", "range(90)", "90 days"),
        ("4", "range(365)", "1 year"),
        ("c", "custom", "Custom"),
        # One `v` binding is enabled at a time, so the footer names the view `v` switches to.
        ("v", "view('timeline')", "Timeline"),
        ("v", "view('totals')", "Totals"),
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
        self.hourly = False
        self.show_timeline = False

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
        with VerticalScroll(id="timeline-box"):
            yield TimelineChart(id="timeline")
        yield Static(id="summary")
        yield Footer()

    def on_mount(self) -> None:
        self.reload()

    def action_today(self) -> None:
        self.hourly = True
        self.action_close_custom()
        self.reload()

    def action_range(self, days: int) -> None:
        self.last = self._today()
        self.first = self.last - timedelta(days=days - 1)
        self.hourly = False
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

    def check_action(self, action: str, parameters: tuple[object, ...]) -> bool | None:
        if action == "view":
            return parameters[0] != ("timeline" if self.show_timeline else "totals")
        return True

    def action_view(self, view: str) -> None:
        self.show_timeline = view == "timeline"
        self.refresh_bindings()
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
        self.hourly = False
        self.reload()

    def reload(self) -> None:
        chart = self.query_one("#chart", PlotextPlot)
        timeline_chart = self.query_one("#timeline", TimelineChart)
        summary = self.query_one("#summary", Static)
        plt = chart.plt
        plt.clear_data()
        plt.clear_figure()
        try:
            if self.hourly:
                # Today moves at midnight, so a refresh after midnight shows the new day.
                self.first = self.last = self._today()
                title = f"Today, {self.last:%b %d, %Y}"
            else:
                title = f"{self.first:%b %d, %Y} – {self.last:%b %d, %Y}"
            use_timeline = self.show_timeline and (self.last - self.first).days < MAX_TIMELINE_DAYS
            # One read for the visible chart: timeline spans, or the totals buckets. Mixing two reads
            # can disagree when the menu-bar heartbeats between them.
            if use_timeline:
                days_shown = timeline(self.first, self.last, self.threshold, self.db_path)
                sitting = sum(
                    (span.end - span.start for day in days_shown for span in day.spans if not span.standing),
                    timedelta(),
                )
                standing = sum(
                    (span.end - span.start for day in days_shown for span in day.spans if span.standing),
                    timedelta(),
                )
                tracked_days = sum(1 for day in days_shown if day.spans)
                bars: Sequence[DayUsage | HourUsage] = []
                labels: list[str] = []
                unit, ylabel = 3600, ""
            elif self.hourly:
                hours = hourly_usage(self.last, self.threshold, self.db_path)
                bars, labels = hours, _hour_labels(hours)
                unit, ylabel = 60, "minutes per hour"
                sitting = sum((b.sitting for b in bars), timedelta())
                standing = sum((b.standing for b in bars), timedelta())
                tracked_days = 1 if any(h.sitting or h.standing for h in hours) else 0
                days_shown = []
            else:
                days = usage_between(self.first, self.last, self.threshold, self.db_path)
                weekly = len(days) > MAX_DAILY_BARS
                periods = _weekly(days) if weekly else days
                short = len(periods) <= 14 and not weekly
                bars, labels = periods, [f"{p.day:%a %d}" if short else f"{p.day:%b %d}" for p in periods]
                unit, ylabel = 3600, "hours per week" if weekly else "hours per day"
                sitting = sum((b.sitting for b in bars), timedelta())
                standing = sum((b.standing for b in bars), timedelta())
                tracked_days = sum(1 for d in days if d.sitting or d.standing)
                days_shown = []
        except (UsageError, ValueError) as e:
            summary.update(f"[red]{e}[/red]")
            timeline_chart.show([], "")
            chart.refresh()
            return

        chart.display = not use_timeline
        self.query_one("#timeline-box").display = use_timeline
        title = f'{title}  (standing ≥ {self.threshold:g}")'
        if use_timeline:
            timeline_chart.show(days_shown, title)
        else:
            if self.show_timeline:
                title += f"  · timeline shows up to {MAX_TIMELINE_DAYS} days"
            positions = [float(i) for i in range(len(bars))]
            plt.stacked_bar(
                positions,
                [[b.sitting.total_seconds() / unit for b in bars], [b.standing.total_seconds() / unit for b in bars]],
                labels=["Sitting", "Standing"],  # ty: ignore[unknown-argument]  # plotext's stubs omit it; runtime accepts it
                # RGB, not color names: Textual remaps ANSI palette colors to its theme (they render grey).
                # One color per series; plotext's stubs only allow a single color.
                color=[SITTING_RGB, STANDING_RGB],  # ty: ignore[invalid-argument-type]
                width=0.7,
            )
            step = max(1, -(-len(bars) // MAX_X_LABELS))
            plt.xticks(positions[::step], labels[::step])
            plt.ylabel(ylabel)
            plt.title(title)
            chart.refresh()

        tracked = (sitting + standing).total_seconds()
        share = f"{standing.total_seconds() / tracked:.0%}" if tracked else "–"
        average = format_duration(standing / tracked_days) if tracked_days else "–"
        summary.update(
            f"[b]Sitting[/b] {format_duration(sitting)}   [b]Standing[/b] {format_duration(standing)}   "
            f"[b]Total Time at Desk[/b] {format_duration(sitting + standing)}\n"
            f"[b]Standing share[/b] {share}   [b]Avg standing / tracked day[/b] {average}"
        )
