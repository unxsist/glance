import Foundation

/// SLIP framing (RFC 1055) as the ESP ROM bootloader uses it: every packet
/// starts and ends with 0xC0; inside, 0xC0 is sent as DB DC and 0xDB as DB DD.
public enum SLIP {
    public static let end: UInt8 = 0xC0
    public static let escape: UInt8 = 0xDB
    public static let escapedEnd: UInt8 = 0xDC
    public static let escapedEscape: UInt8 = 0xDD

    /// Frames one packet.
    public static func encode(_ payload: Data) -> Data {
        var out = [UInt8]()
        out.reserveCapacity(payload.count + payload.count / 32 + 2)
        out.append(end)
        for byte in payload {
            switch byte {
            case end: out += [escape, escapedEnd]
            case escape: out += [escape, escapedEscape]
            default: out.append(byte)
            }
        }
        out.append(end)
        return Data(out)
    }
}

/// Splits a byte stream into SLIP packets.
///
/// 0xC0 works as a delimiter in both directions, so a lost end byte costs one
/// packet, not the rest of the stream. Bytes outside any packet (the ROM's
/// boot log, line noise) are collected in `noise` rather than treated as an
/// error, so the caller can show them.
public struct SLIPDecoder {
    public enum Event: Equatable {
        case packet(Data)
        /// A packet was dropped because it held DB followed by something other
        /// than DC or DD.
        case badEscape
    }

    private var buffer = [UInt8]()
    private var inPacket = false
    private var inEscape = false
    private var corrupt = false
    /// Bytes seen between packets, most recent last (capped at 4 KiB).
    public private(set) var noise = [UInt8]()

    public init() {}

    public mutating func reset() {
        buffer.removeAll()
        inPacket = false
        inEscape = false
        corrupt = false
        noise.removeAll()
    }

    /// Feeds received bytes and returns the packets they complete.
    public mutating func feed<S: Sequence>(_ bytes: S) -> [Event] where S.Element == UInt8 {
        var events: [Event] = []
        for byte in bytes {
            if byte == SLIP.end {
                if inPacket {
                    if corrupt {
                        events.append(.badEscape)
                    } else if !buffer.isEmpty && !inEscape {
                        events.append(.packet(Data(buffer)))
                    }
                    // An empty packet means this 0xC0 was really a start byte
                    // right after another packet's end: stay in a packet.
                    if !buffer.isEmpty || corrupt {
                        inPacket = false
                    }
                } else {
                    inPacket = true
                }
                buffer.removeAll(keepingCapacity: true)
                inEscape = false
                corrupt = false
                continue
            }
            guard inPacket else {
                noise.append(byte)
                if noise.count > 4096 { noise.removeFirst(noise.count - 4096) }
                continue
            }
            if corrupt { continue }
            if inEscape {
                inEscape = false
                switch byte {
                case SLIP.escapedEnd: buffer.append(SLIP.end)
                case SLIP.escapedEscape: buffer.append(SLIP.escape)
                default: corrupt = true
                }
            } else if byte == SLIP.escape {
                inEscape = true
            } else {
                buffer.append(byte)
            }
        }
        return events
    }
}
