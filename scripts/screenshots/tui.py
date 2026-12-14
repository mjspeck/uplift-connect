"""Render the README's ``uplift history`` screenshot as SVG from a seeded sample log.

Usage: ``python scripts/screenshots/tui.py <output.svg>``. ``render.sh`` converts the SVG to ``docs/history-tui.png``.
The log and the date are fixed, so the picture only changes when the TUI does.

Textual's SVG uses Fira Code from the machine's fonts or a CDN, so the same SVG renders in different fonts on different
machines (a fallback font also leaves gaps between the chart's block characters). The screenshot embeds the copy of Fira
Code in ``fonts/`` (SIL Open Font License, ``fonts/OFL.txt``) under its own name, so every machine draws the same.
"""

import asyncio
import base64
import os
import random
import re
import sqlite3
import sys
import tempfile
from contextlib import closing
from datetime import date, datetime, timedelta
from pathlib import Path

# Textual drops colors when NO_COLOR is set; the screenshot needs them.
os.environ.pop("NO_COLOR", None)
os.environ["COLORTERM"] = "truecolor"

# Imported after the environment is set.
from uplift_connect.goals import preset, write_goal
from uplift_connect.history_tui import HistoryApp

TODAY = date(2026, 12, 8)
TERMINAL_SIZE = (110, 32)
FONTS = Path(__file__).parent / "fonts"
EMBEDDED_FAMILY = "Fira Code Screenshot"


def make_sample_log(path: Path) -> None:
    """Weekdays only, four sit/stand cycles a day from 9:00, for 200 days before ``TODAY``, and the 1:3 goal."""
    write_goal(preset("waterloo").goal, path)
    rng = random.Random(4)  # noqa: S311  # sample data, not security
    with closing(sqlite3.connect(path)) as db, db:
        db.execute('CREATE TABLE segments (id INTEGER PRIMARY KEY, start REAL, "end" REAL, height_in REAL)')
        for back in range(200):
            day = TODAY - timedelta(days=back)
            if day.weekday() >= 5:
                continue
            start = datetime.combine(day, datetime.min.time()) + timedelta(hours=9)
            for _ in range(4):
                for height, hours in ((27.5, rng.uniform(0.5, 2)), (41.4, rng.uniform(0.1, 1))):
                    end = start + timedelta(hours=hours)
                    db.execute(
                        'INSERT INTO segments (start, "end", height_in) VALUES (?, ?, ?)',
                        (start.timestamp(), end.timestamp(), height),
                    )
                    start = end


def with_embedded_font(svg: str) -> str:
    """``svg`` with Textual's Fira Code font faces replaced by the copy in ``FONTS``, embedded as data."""
    faces = "".join(
        f'@font-face {{ font-family: "{EMBEDDED_FAMILY}"; font-weight: {weight}; '
        f'src: url(data:font/woff2;base64,{base64.b64encode((FONTS / file).read_bytes()).decode()}) format("woff2"); }}\n'
        for file, weight in (("FiraCode-Regular.woff2", 400), ("FiraCode-Bold.woff2", 700))
    )
    svg = re.sub(r"@font-face \{.*?\}\s*", "", svg, flags=re.DOTALL)
    svg = svg.replace("<style>", "<style>\n" + faces, 1)
    return svg.replace("font-family: Fira Code, monospace", f'font-family: "{EMBEDDED_FAMILY}", monospace')


async def render(output: Path) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        db = Path(tmp) / "desk.db"
        make_sample_log(db)
        app = HistoryApp(db_path=db, today=TODAY)
        async with app.run_test(size=TERMINAL_SIZE) as pilot:
            await pilot.pause()
            output.write_text(with_embedded_font(app.export_screenshot()))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: tui.py <output.svg>")
    asyncio.run(render(Path(sys.argv[1])))
