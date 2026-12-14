"""MCP server (stdio) exposing the desk to agents.

Run with ``uplift-mcp``.
"""

import asyncio
from collections.abc import Awaitable, Callable
from datetime import date, timedelta
from typing import Annotated, Literal

from mcp.server.mcpserver import MCPServer
from mcp.types import ToolAnnotations
from pydantic import Field

from .desk import HEIGHT_RANGE, Desk, Direction
from .goals import PRESETS, StandingGoal, customized, preset, preset_name, read_goal, whole_minutes, write_goal
from .usage import STANDING_THRESHOLD, daily_usage

server = MCPServer(
    "uplift-desk",
    instructions=(
        "Controls a physical Uplift standing desk over Bluetooth. Movement tools physically move "
        "the desk a person may be sitting at; only move it when the user asked for it. Heights "
        "are in inches. Each call connects, waits until the desk stops, and disconnects."
    ),
)

# Calls run one at a time so two moves never fight over the desk.
_lock = asyncio.Lock()
_MOVES = ToolAnnotations(read_only_hint=False, destructive_hint=False, idempotent_hint=True, open_world_hint=False)
_SETTINGS = ToolAnnotations(read_only_hint=False, destructive_hint=False, idempotent_hint=True, open_world_hint=False)
PresetKey = Literal["starter", "waterloo", "cornell", "over-40", "balanced"]


def _minutes(span: timedelta | None) -> float | None:
    # Exact, so a client sees the target the goal is judged against.
    return None if span is None else span.total_seconds() / 60


def _goal_dict(goal: StandingGoal | None) -> dict | None:
    if goal is None:
        return None
    return {
        "preset": goal.preset,
        "name": preset_name(goal),
        "daily_standing_min": _minutes(goal.daily_standing),
        "standing_share_pct": None if goal.standing_share is None else round(goal.standing_share * 100, 1),
        "sitting_limit_min": _minutes(goal.sitting_limit),
        "description": goal.describe(),
    }


async def _with_desk(action: Callable[[Desk], Awaitable[float]]) -> dict[str, float]:
    async with _lock, Desk.connect() as desk:
        return {"height_in": await action(desk)}


async def _current(desk: Desk) -> float:
    return desk.height


@server.tool(annotations=ToolAnnotations(read_only_hint=True, open_world_hint=False))
async def get_desk_height() -> dict[str, float]:
    """Read the desk's current height in inches."""
    return await _with_desk(_current)


@server.tool(annotations=_MOVES)
async def move_desk_to_preset(preset: Annotated[int, Field(ge=1, le=4)]) -> dict[str, float]:
    """Move the desk to a memory preset (1-4, the keypad's preset buttons) and return the final height in inches."""
    return await _with_desk(lambda desk: desk.go_to_preset(preset))


@server.tool(annotations=_MOVES)
async def move_desk_to_height(
    height_in: Annotated[float, Field(ge=HEIGHT_RANGE[0], le=HEIGHT_RANGE[1])],
) -> dict[str, float]:
    """Move the desk to a height in inches (lands within about 0.3") and return the final height."""
    return await _with_desk(lambda desk: desk.move_to_height(height_in))


@server.tool(annotations=ToolAnnotations(read_only_hint=False, destructive_hint=False, open_world_hint=False))
async def nudge_desk(direction: Direction) -> dict[str, float]:
    """Move the desk one step (about 1.3 inches) up or down and return the final height in inches."""
    return await _with_desk(lambda desk: desk.nudge(direction))


@server.tool(annotations=ToolAnnotations(read_only_hint=True, open_world_hint=False))
def get_desk_usage(
    days: Annotated[int, Field(ge=1, le=366)] = 7,
    standing_threshold_in: Annotated[float, Field(ge=HEIGHT_RANGE[0], le=HEIGHT_RANGE[1])] = STANDING_THRESHOLD,
) -> dict:
    """Minutes spent sitting and standing per local calendar day, ending today, from the height log the menu-bar app
    records.

    Only time the user was at the Mac (unlocked, recently active) counts; the desk counts as standing at or above
    `standing_threshold_in` inches. When the user has a standing goal, each day's `goal` is `met`, `missed`, `behind`
    (today, not met yet), or null (no tracked time).
    """
    usage = daily_usage(days, standing_threshold_in)
    goal = read_goal()
    today = date.today()
    per_day = [
        {
            "date": day.day.isoformat(),
            "sitting_min": round(day.sitting.total_seconds() / 60, 1),
            "standing_min": round(day.standing.total_seconds() / 60, 1),
            **({"goal": goal.status(day.sitting, day.standing, in_progress=day.day == today)} if goal else {}),
        }
        for day in usage
    ]
    return {
        "standing_threshold_in": standing_threshold_in,
        "goal": _goal_dict(goal),
        "days": per_day,
        "total_sitting_min": round(sum(day.sitting.total_seconds() for day in usage) / 60, 1),
        "total_standing_min": round(sum(day.standing.total_seconds() for day in usage) / 60, 1),
    }


@server.tool(annotations=ToolAnnotations(read_only_hint=True, open_world_hint=False))
def get_standing_goal() -> dict:
    """The user's standing goal (null when none is set) and the preset goals they can choose from.

    A day meets the goal when its standing time and standing share reach the targets. The sitting limit is the longest
    sitting stretch; the menu-bar app can remind the user past it. Every day is judged against the current goal.
    """
    return {
        "goal": _goal_dict(read_goal()),
        "presets": [{**(_goal_dict(p.goal) or {}), "about": p.description} for p in PRESETS],
    }


@server.tool(annotations=_SETTINGS)
def set_standing_goal(
    preset_key: PresetKey | None = None,
    daily_standing_min: Annotated[float | None, Field(ge=1, le=24 * 60)] = None,
    standing_share_pct: Annotated[float | None, Field(gt=0, le=100)] = None,
    sitting_limit_min: Annotated[float | None, Field(ge=1, le=24 * 60)] = None,
) -> dict:
    """Set the standing goal shared by the menu-bar app, CLI, and this server, and return it.

    Start from `preset_key` (see get_standing_goal), give custom targets, or both: targets replace the preset's values.
    Durations are rounded to whole minutes and the share to tenths of a percent. Only set the goal when the user asked
    for it.
    """
    if preset_key is None and daily_standing_min is None and standing_share_pct is None and sitting_limit_min is None:
        raise ValueError("give preset_key or at least one target")
    goal = customized(
        preset(preset_key).goal if preset_key else None,
        None if daily_standing_min is None else whole_minutes(timedelta(minutes=daily_standing_min)),
        # Kept to tenths of a percent, like the CLI, so every client can show the target exactly.
        None if standing_share_pct is None else round(standing_share_pct, 1) / 100,
        None if sitting_limit_min is None else whole_minutes(timedelta(minutes=sitting_limit_min)),
    )
    write_goal(goal)
    return {"goal": _goal_dict(goal)}


@server.tool(annotations=_SETTINGS)
def clear_standing_goal() -> dict:
    """Remove the standing goal.

    Only clear it when the user asked for it.
    """
    write_goal(None)
    return {"goal": None}


def main() -> None:
    server.run()
