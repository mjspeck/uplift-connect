"""MCP server (stdio) exposing the desk to agents.

Run with ``uplift-mcp``.
"""

import asyncio
from collections.abc import Awaitable, Callable
from typing import Annotated

from mcp.server.mcpserver import MCPServer
from mcp.types import ToolAnnotations
from pydantic import Field

from .desk import HEIGHT_RANGE, Desk, Direction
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
    `standing_threshold_in` inches.
    """
    usage = daily_usage(days, standing_threshold_in)
    per_day = [
        {
            "date": day.day.isoformat(),
            "sitting_min": round(day.sitting.total_seconds() / 60, 1),
            "standing_min": round(day.standing.total_seconds() / 60, 1),
        }
        for day in usage
    ]
    return {
        "standing_threshold_in": standing_threshold_in,
        "days": per_day,
        "total_sitting_min": round(sum(day.sitting.total_seconds() for day in usage) / 60, 1),
        "total_standing_min": round(sum(day.standing.total_seconds() for day in usage) / 60, 1),
    }


def main() -> None:
    server.run()
