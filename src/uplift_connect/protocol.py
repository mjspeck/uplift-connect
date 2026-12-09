"""Wire protocol of the Uplift BLE adapter (Lierda module, GATT service ``FE60``).

Commands go to ``FE61`` and notifications arrive on ``FE62``. Both use the frame
``HDR HDR | opcode | len | payload… | checksum | 7E`` with header ``F1`` for commands
and ``F2`` for notifications; ``checksum = (opcode + len + sum(payload)) & 0xFF``.
``7E`` can occur inside a frame (e.g. as the checksum), so framing is length-based.
"""

from dataclasses import dataclass
from enum import IntEnum
from typing import Literal

SERVICE_UUID = "0000fe60-0000-1000-8000-00805f9b34fb"
COMMAND_CHAR_UUID = "0000fe61-0000-1000-8000-00805f9b34fb"
NOTIFY_CHAR_UUID = "0000fe62-0000-1000-8000-00805f9b34fb"

_COMMAND_HEADER = 0xF1
_NOTIFY_HEADER = 0xF2
_TRAILER = 0x7E
# Longest payload seen from this adapter family is 4 bytes. A larger length byte means we
# are not at a real frame start, and waiting for that many bytes would stall the stream.
_MAX_PAYLOAD = 32


class Command(IntEnum):
    WAKE = 0x00
    MOVE_UP = 0x01
    MOVE_DOWN = 0x02
    PRESET_1 = 0x05
    PRESET_2 = 0x06
    SYNC = 0x07
    PRESET_3 = 0x27
    PRESET_4 = 0x28
    STOP = 0x2B


PRESET_COMMANDS = {
    1: Command.PRESET_1,
    2: Command.PRESET_2,
    3: Command.PRESET_3,
    4: Command.PRESET_4,
}

HEIGHT_OPCODE = 0x01


def _checksum(opcode: int, payload: bytes) -> int:
    return (opcode + len(payload) + sum(payload)) & 0xFF


def encode_command(command: Command, payload: bytes = b"") -> bytes:
    return bytes(
        [_COMMAND_HEADER, _COMMAND_HEADER, command, len(payload), *payload, _checksum(command, payload), _TRAILER]
    )


@dataclass(frozen=True, slots=True)
class Notification:
    opcode: int
    payload: bytes

    @property
    def height(self) -> float | None:
        """Desk height in inches for a height notification, else ``None``."""
        if self.opcode != HEIGHT_OPCODE or len(self.payload) != 3:
            return None
        return int.from_bytes(self.payload[:2], "big") / 10


class NotificationParser:
    """Reassembles notification frames from a BLE byte stream.

    One BLE notification may carry several frames, and a frame may in principle be split across notifications, so bytes
    are buffered between calls. Invalid bytes are skipped one at a time until a frame validates. Some adapters send a
    single ``F2`` header after the first frame of a burst; that is accepted when length, checksum, and trailer validate.
    """

    def __init__(self) -> None:
        self._buffer = bytearray()

    def feed(self, data: bytes) -> list[Notification]:
        buf = self._buffer
        buf += data
        notifications = []
        while buf:
            if buf[0] != _NOTIFY_HEADER:
                del buf[0]
                continue
            result = self._try_frame(buf, 2) if buf[1:2] == b"\xf2" else False
            if result is False:
                result = self._try_frame(buf, 1)
            if result is None:
                break
            if result is False:
                del buf[0]
                continue
            notification, size = result
            del buf[:size]
            notifications.append(notification)
        return notifications

    @staticmethod
    def _try_frame(buf: bytearray, header_len: int) -> tuple[Notification, int] | Literal[False] | None:
        """Return ``(notification, size)``, ``False`` if invalid, ``None`` if more bytes are needed."""
        if len(buf) < header_len + 2:
            return None
        opcode = buf[header_len]
        length = buf[header_len + 1]
        if length > _MAX_PAYLOAD:
            return False
        size = header_len + 2 + length + 2
        if len(buf) < size:
            return None
        payload = bytes(buf[header_len + 2 : header_len + 2 + length])
        if buf[size - 1] != _TRAILER or buf[size - 2] != _checksum(opcode, payload):
            return False
        return Notification(opcode, payload), size
