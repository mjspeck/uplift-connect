/// Desk height in tenths of an inch, as reported by notification opcode `01`.
public struct DeskHeight: Equatable, Hashable, Sendable {
    public let tenthsOfInch: Int

    public init(tenthsOfInch: Int) {
        self.tenthsOfInch = tenthsOfInch
    }

    public var inches: Double { Double(tenthsOfInch) / 10 }

    /// e.g. `27.5″`
    public var displayString: String { "\(tenthsOfInch / 10).\(tenthsOfInch % 10)\u{2033}" }
}

public enum DeskNotification: Equatable, Sendable {
    case height(DeskHeight)
    /// Any other opcode (e.g. presets `25`–`28` as raw motor counts).
    case other(opcode: UInt8, payload: [UInt8])

    static let heightOpcode: UInt8 = 0x01

    init(opcode: UInt8, payload: ArraySlice<UInt8>) {
        if opcode == Self.heightOpcode, payload.count >= 2 {
            let start = payload.startIndex
            self = .height(DeskHeight(tenthsOfInch: Int(payload[start]) << 8 | Int(payload[start + 1])))
        } else {
            self = .other(opcode: opcode, payload: Array(payload))
        }
    }
}

/// Streaming parser for desk → host notification frames: `F2 F2 | opcode | len | payload… | checksum | 7E`.
///
/// Bytes are buffered across BLE notifications and frames are delimited by the len byte (never by
/// splitting on `7E`, which can be a checksum value). A candidate frame that fails validation is
/// discarded one byte at a time until a valid frame lines up. A single `F2` header is accepted when
/// len, checksum and trailer validate, since some adapters send one after the first frame of a burst.
public struct NotificationParser: Sendable {
    /// Larger len values are treated as garbage so a stray `F2` cannot stall the stream for long.
    public static let maxPayloadLength = 32

    private var buffer: [UInt8] = []

    public init() {}

    public mutating func feed(_ bytes: some Sequence<UInt8>) -> [DeskNotification] {
        buffer.append(contentsOf: bytes)
        var notifications: [DeskNotification] = []
        var start = 0
        while start < buffer.count {
            guard buffer[start] == Frame.notificationHeader else {
                start += 1
                continue
            }
            // Need the byte after the first F2 to know whether the header is single or double.
            guard start + 1 < buffer.count else { break }
            let headerLength = buffer[start + 1] == Frame.notificationHeader ? 2 : 1
            let opcodeIndex = start + headerLength
            guard opcodeIndex + 1 < buffer.count else { break }
            let length = Int(buffer[opcodeIndex + 1])
            guard length <= Self.maxPayloadLength else {
                start += 1
                continue
            }
            let payloadStart = opcodeIndex + 2
            let checksumIndex = payloadStart + length
            guard checksumIndex + 1 < buffer.count else { break }

            let opcode = buffer[opcodeIndex]
            let payload = buffer[payloadStart..<checksumIndex]
            if buffer[checksumIndex] == Frame.checksum(opcode: opcode, payload: payload),
               buffer[checksumIndex + 1] == Frame.trailer {
                notifications.append(DeskNotification(opcode: opcode, payload: payload))
                start = checksumIndex + 2
            } else {
                start += 1
            }
        }
        buffer.removeFirst(start)
        return notifications
    }
}
