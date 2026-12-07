import Foundation

/// Turns a byte stream into packets. Resynchronises on the next 0x00 after
/// garbage, a CRC failure or an over-long frame, the same way the firmware's
/// `gp_framer_push` does.
public struct PacketFramer {
    public enum Event: Equatable {
        case packet(Packet)
        /// A frame was dropped (bad COBS, too short, CRC, malformed payload).
        case error(FrameError)
        /// Plain text that arrived outside packets, e.g. the firmware's boot
        /// log before the link starts. Reported alongside `.error`.
        case text(String)
    }

    public enum FrameError: Equatable {
        case tooLong, badCOBS, tooShort, badCRC, malformed(type: UInt8)
    }

    private var buffer: [UInt8] = []
    private var overflow = false
    /// Frames that passed the CRC (including malformed payloads, which the
    /// caller decides about) and frames dropped by the framing layer, since
    /// creation. The same counters as the firmware's `gp_framer_t`.
    public private(set) var packets = 0
    public private(set) var errors = 0

    public init() {
        buffer.reserveCapacity(Wire.maxEncoded)
    }

    /// Feeds bytes; returns what they completed, in order.
    public mutating func push<S: Sequence>(_ bytes: S) -> [Event] where S.Element == UInt8 {
        var events: [Event] = []
        for byte in bytes {
            if byte != 0 {
                if overflow { continue }
                if buffer.count >= Wire.maxEncoded {
                    overflow = true
                    if let text = Self.text(buffer) { events.append(.text(text)) }
                    buffer.removeAll(keepingCapacity: true)
                    continue
                }
                buffer.append(byte)
                continue
            }
            if overflow {
                overflow = false
                errors += 1
                events.append(.error(.tooLong))
                continue
            }
            if buffer.isEmpty { continue }
            let event = Self.parse(buffer)
            switch event {
            case .packet, .error(.malformed):
                packets += 1
            default:
                errors += 1
                if let text = Self.text(buffer) { events.append(.text(text)) }
            }
            events.append(event)
            buffer.removeAll(keepingCapacity: true)
        }
        return events
    }

    private static func parse(_ frame: [UInt8]) -> Event {
        guard let raw = COBS.decode(frame) else { return .error(.badCOBS) }
        guard raw.count >= 3 else { return .error(.tooShort) }
        let n = raw.count
        let want = UInt16(raw[n - 2]) << 8 | UInt16(raw[n - 1])
        guard CRC16.checksum(raw[0..<n - 2]) == want else { return .error(.badCRC) }
        guard let packet = Packet.decode(type: raw[0], payload: Array(raw[1..<n - 2])) else {
            return .error(.malformed(type: raw[0]))
        }
        return .packet(packet)
    }

    /// The printable part of a rejected frame, if it is mostly text.
    private static func text(_ bytes: [UInt8]) -> String? {
        guard bytes.count >= 4 else { return nil }
        let printable = bytes.filter { ($0 >= 0x20 && $0 < 0x7F) || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
        guard printable.count * 10 >= bytes.count * 8 else { return nil }
        let s = String(decoding: printable, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
}
