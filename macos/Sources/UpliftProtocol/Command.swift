/// Command opcodes understood by the Uplift BLE adapter. All commands carry an empty payload.
public enum Opcode: UInt8, Sendable, CaseIterable {
    case wake = 0x00
    case up = 0x01
    case down = 0x02
    case preset1 = 0x05
    case preset2 = 0x06
    case sync = 0x07
    case preset3 = 0x27
    case preset4 = 0x28
    case stop = 0x2B

    /// The go-to-preset opcode for preset `number` (1–4).
    public static func preset(_ number: Int) -> Opcode? {
        switch number {
        case 1: .preset1
        case 2: .preset2
        case 3: .preset3
        case 4: .preset4
        default: nil
        }
    }

    /// Host → desk frame: `F1 F1 | opcode | 00 | checksum | 7E`.
    public var frame: [UInt8] {
        [Frame.commandHeader, Frame.commandHeader, rawValue, 0, Frame.checksum(opcode: rawValue, payload: []), Frame.trailer]
    }
}

public enum Frame {
    public static let commandHeader: UInt8 = 0xF1
    public static let notificationHeader: UInt8 = 0xF2
    public static let trailer: UInt8 = 0x7E

    /// `(opcode + len + sum(payload)) & 0xFF`
    public static func checksum(opcode: UInt8, payload: some Collection<UInt8>) -> UInt8 {
        payload.reduce(opcode &+ UInt8(truncatingIfNeeded: payload.count)) { $0 &+ $1 }
    }
}
