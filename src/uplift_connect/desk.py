"""Async control of an Uplift desk through its BLE adapter.

Heights are in inches (the desk's display unit). The adapter stops advertising while a client is connected, so connect
only for the duration of an operation.
"""

import asyncio
import os
import time
from collections.abc import AsyncGenerator, AsyncIterator, Callable
from contextlib import asynccontextmanager
from dataclasses import dataclass
from typing import Literal

from bleak import BleakAdapter, BleakClient, BleakScanner
from bleak.backends.device import BLEDevice

from .protocol import (
    COMMAND_CHAR_UUID,
    NOTIFY_CHAR_UUID,
    PRESET_COMMANDS,
    SERVICE_UUID,
    Command,
    NotificationParser,
    encode_command,
)

ADDRESS_ENV = "UPLIFT_DESK_ADDRESS"
"""Environment variable naming the desk to use (on macOS, the CoreBluetooth UUID)."""

HEIGHT_RANGE = (20.0, 55.0)
"""Targets outside this range are rejected as likely unit mistakes; the desk enforces its own limits."""

Direction = Literal["up", "down"]

_POLL = 0.05
_WAKE_INTERVAL = 0.1
_RESEND_INTERVAL = 0.2  # resending a move command this often keeps the desk moving
_MOTION_START_TIMEOUT = 2.0  # desk starts moving 0.3-0.7 s after a command
_SETTLE_QUIET = 1.0  # no height change for this long means the desk has stopped
_STALL_TIMEOUT = 1.5  # commanded motion with no height change: limit or obstruction
_STOP_LEAD = 0.7  # the desk coasts ~0.5-0.9" after a stop command
_MAX_MOTION = 60.0  # full travel takes ~20 s


class DeskError(Exception):
    pass


class DeskNotFoundError(DeskError):
    pass


class DeskBlockedError(DeskError):
    """The desk stopped short of the requested height (travel limit or obstruction)."""

    def __init__(self, height: float, target: float) -> None:
        super().__init__(f'desk stopped at {height:.1f}" before reaching {target:.1f}"')
        self.height = height
        self.target = target


@dataclass(frozen=True, slots=True)
class DeskInfo:
    address: str
    name: str | None
    rssi: int | None
    """``None`` when the desk is already connected to this computer (it does not advertise then)."""


async def _connected_desks() -> list[BLEDevice]:
    try:
        adapter = await BleakAdapter.get()
    except NotImplementedError:
        return []
    return await adapter.get_connected_devices([SERVICE_UUID])


async def find_desks(timeout: float = 5.0) -> list[DeskInfo]:
    """List desks connected to this computer or advertising within ``timeout`` seconds."""
    desks = [DeskInfo(d.address, d.name, None) for d in await _connected_desks()]
    seen = {d.address for d in desks}
    found = await BleakScanner.discover(timeout, return_adv=True, service_uuids=[SERVICE_UUID])
    desks += [
        DeskInfo(device.address, device.name or adv.local_name, adv.rssi)
        for device, adv in found.values()
        if device.address not in seen
    ]
    return desks


async def _resolve(address: str | None, timeout: float) -> BLEDevice:
    connected = await _connected_desks()
    if address:
        match = next((d for d in connected if d.address.lower() == address.lower()), None)
        match = match or await BleakScanner.find_device_by_address(address, timeout)
    else:
        match = (
            connected[0]
            if connected
            else await BleakScanner.find_device_by_filter(
                lambda _, adv: SERVICE_UUID in adv.service_uuids, timeout, service_uuids=[SERVICE_UUID]
            )
        )
    if match is None:
        target = f"desk {address}" if address else "an Uplift desk (BLE service FE60)"
        raise DeskNotFoundError(f"could not find {target} within {timeout:.0f}s")
    return match


class Desk:
    """A connected desk.

    Obtain one with ``async with Desk.connect() as desk``.
    """

    def __init__(self, client: BleakClient) -> None:
        self._client = client
        self._parser = NotificationParser()
        self._height: float | None = None
        self._changed_at = 0.0
        self._listeners: set[asyncio.Queue[float]] = set()

    @classmethod
    @asynccontextmanager
    async def connect(cls, address: str | None = None, timeout: float = 10.0) -> AsyncGenerator["Desk"]:
        """Find, connect, and read the current height.

        ``address`` defaults to ``$UPLIFT_DESK_ADDRESS``, else the first desk found.
        """
        device = await _resolve(address or os.environ.get(ADDRESS_ENV), timeout)
        async with BleakClient(device, services=[SERVICE_UUID], timeout=timeout) as client:
            desk = cls(client)
            await client.start_notify(NOTIFY_CHAR_UUID, desk._on_notify)
            await desk._wake()
            await desk._send(Command.SYNC)
            await desk._wait_for(lambda: desk._height is not None, 3.0, "desk did not report its height")
            yield desk

    @property
    def address(self) -> str:
        return self._client.address

    @property
    def height(self) -> float:
        """Last reported height in inches."""
        if self._height is None:
            raise DeskError("height not known yet; obtain the desk with Desk.connect()")
        return self._height

    async def heights(self) -> AsyncIterator[float]:
        """Yield the height each time it changes, including changes made from the keypad."""
        queue: asyncio.Queue[float] = asyncio.Queue()
        self._listeners.add(queue)
        try:
            while True:
                yield await queue.get()
        finally:
            self._listeners.discard(queue)

    async def go_to_preset(self, preset: int) -> float:
        """Move to memory preset 1-4 and return the final height."""
        if preset not in PRESET_COMMANDS:
            raise ValueError(f"preset must be 1-4, got {preset}")
        await self._wake()
        await self._send(PRESET_COMMANDS[preset])
        return await self._wait_settled()

    async def nudge(self, direction: Direction) -> float:
        """Move one step (about 1.3") and return the final height."""
        await self._wake()
        await self._send(Command.MOVE_UP if direction == "up" else Command.MOVE_DOWN)
        return await self._wait_settled()

    async def stop(self) -> float:
        """Stop any motion and return the final height."""
        await self._send(Command.STOP)
        return await self._wait_settled()

    async def move_to_height(self, target: float, tolerance: float = 0.3) -> float:
        """Move to ``target`` inches and return the final height (typically within ~0.3").

        Raises ``DeskBlockedError`` if the desk stops moving before getting close.
        """
        low, high = HEIGHT_RANGE
        if not low <= target <= high:
            raise ValueError(f'target must be between {low:.0f}" and {high:.0f}", got {target}"')
        if abs(target - self.height) <= tolerance:
            return self.height
        sign = 1 if target > self.height else -1
        command = Command.MOVE_UP if sign > 0 else Command.MOVE_DOWN
        await self._wake()
        started = last_send = progress_at = time.monotonic()
        last_height = self.height
        await self._send(command)
        while (target - self.height) * sign > _STOP_LEAD:
            now = time.monotonic()
            if self.height != last_height:
                last_height, progress_at = self.height, now
            elif now - progress_at > _STALL_TIMEOUT or now - started > _MAX_MOTION:
                await self._send(Command.STOP)
                raise DeskBlockedError(await self._wait_settled(), target)
            if now - last_send >= _RESEND_INTERVAL:
                await self._send(command)
                last_send = now
            await asyncio.sleep(_POLL)
        await self._send(Command.STOP)
        return await self._wait_settled()

    def _on_notify(self, _characteristic: object, data: bytearray) -> None:
        for notification in self._parser.feed(bytes(data)):
            height = notification.height
            if height is None or height == self._height:
                continue
            self._height = height
            self._changed_at = time.monotonic()
            for queue in self._listeners:
                queue.put_nowait(height)

    async def _send(self, command: Command) -> None:
        await self._client.write_gatt_char(COMMAND_CHAR_UUID, encode_command(command), response=False)

    async def _wake(self) -> None:
        for _ in range(3):
            await self._send(Command.WAKE)
            await asyncio.sleep(_WAKE_INTERVAL)

    async def _wait_for(self, condition: Callable[[], bool], timeout: float, message: str) -> None:
        deadline = time.monotonic() + timeout
        while not condition():
            if time.monotonic() > deadline:
                raise DeskError(message)
            await asyncio.sleep(_POLL)

    async def _wait_settled(self) -> float:
        """Wait until motion triggered by the last command has finished."""
        sent_at = time.monotonic()
        changed_at = self._changed_at
        while self._changed_at == changed_at:
            if time.monotonic() - sent_at > _MOTION_START_TIMEOUT:
                return self.height
            await asyncio.sleep(_POLL)
        await self._wait_for(
            lambda: time.monotonic() - self._changed_at >= _SETTLE_QUIET,
            _MAX_MOTION,
            "desk kept moving",
        )
        return self.height
