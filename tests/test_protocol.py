from uplift_connect.protocol import Command, NotificationParser, encode_command

# Captured from the desk: height 27.5" and the sync reply (presets 1-4, then height).
HEIGHT_27_5 = bytes.fromhex("f2f2 0103 01130f 27 7e")
SYNC_REPLY = bytes.fromhex(
    "f2f2 2502 17e5 23 7e f2f2 2602 305a b2 7e f2f2 2702 32bf 1a 7e f2f2 2802 3502 61 7e f2f2 0103 01130f 27 7e"
)


def heights(notifications):
    return [n.height for n in notifications if n.height is not None]


def test_encode_matches_captured_commands():
    assert encode_command(Command.WAKE).hex() == "f1f10000007e"
    assert encode_command(Command.PRESET_4).hex() == "f1f12800287e"
    assert encode_command(Command.STOP).hex() == "f1f12b002b7e"


def test_several_frames_in_one_notification():
    notifications = NotificationParser().feed(SYNC_REPLY)
    assert [n.opcode for n in notifications] == [0x25, 0x26, 0x27, 0x28, 0x01]
    assert notifications[0].payload == bytes.fromhex("17e5")
    assert heights(notifications) == [27.5]


def test_trailer_byte_as_checksum():
    assert heights(NotificationParser().feed(bytes.fromhex("f2f2 0103 016a0f 7e 7e"))) == [36.2]


def test_frame_split_across_notifications():
    parser = NotificationParser()
    assert parser.feed(HEIGHT_27_5[:4]) == []
    assert heights(parser.feed(HEIGHT_27_5[4:] + HEIGHT_27_5[:2])) == [27.5]
    assert heights(parser.feed(HEIGHT_27_5[2:])) == [27.5]


def test_resyncs_after_garbage_and_bad_checksum():
    corrupt = bytearray(HEIGHT_27_5)
    corrupt[7] ^= 0xFF
    stream = b"\x00\x7e\xf2" + bytes(corrupt) + HEIGHT_27_5
    assert heights(NotificationParser().feed(stream)) == [27.5]


def test_bogus_length_does_not_stall_stream():
    assert heights(NotificationParser().feed(b"\xf2\xf2\x01\xff" + HEIGHT_27_5)) == [27.5]


def test_single_byte_header_after_first_frame():
    assert heights(NotificationParser().feed(HEIGHT_27_5 + HEIGHT_27_5[1:])) == [27.5, 27.5]
