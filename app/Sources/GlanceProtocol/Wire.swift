import Foundation

/// Constants of the wire protocol. `docs/protocol.md` is the specification.
public enum Wire {
    public static let protocolVersion: UInt8 = 1
    public static let width = 320
    public static let height = 240
    public static let baudRate = 921_600
    /// Rates a board listens for a host at, in the order both ends go
    /// through them (docs/protocol.md section 9): a board starts at the
    /// first and follows the host to the others.
    public static let baseRates = [921_600, 460_800, 230_400, 115_200]
    /// Payload bytes per second at 921600 baud 8N1.
    public static let bytesPerSecond = 92_160
    public static let maxPayload = 4096
    /// type + payload + CRC.
    public static let maxDecoded = 1 + maxPayload + 2
    public static let maxEncoded = maxDecoded + (maxDecoded + 253) / 254
    /// Size of a DRAW payload header (x, y, w, h, encoding).
    public static let drawHeader = 9

    /// Bytes on the wire of a packet with `payload` payload bytes: type,
    /// payload and CRC, COBS overhead (the data's zero bytes can make it a
    /// byte or two less) and the delimiter.
    public static func framedSize(payload: Int) -> Int {
        let raw = payload + 3
        return raw + (raw + 253) / 254 + 1
    }

    /// Seconds the link needs for `bytes` bytes.
    public static func transferTime(bytes: Int) -> Double {
        Double(bytes) / Double(bytesPerSecond)
    }
}

/// CRC-16/CCITT-FALSE: poly 0x1021, init 0xFFFF, no reflection, no final xor.
public enum CRC16 {
    private static let table: [UInt16] = (0..<256).map { i in
        var crc = UInt16(i) << 8
        for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        return crc
    }

    public static func checksum<C: Collection>(_ bytes: C, initial: UInt16 = 0xFFFF) -> UInt16 where C.Element == UInt8 {
        var crc = initial
        for byte in bytes { crc = (crc << 8) ^ table[Int((crc >> 8) ^ UInt16(byte))] }
        return crc
    }
}

/// Consistent Overhead Byte Stuffing: removes every 0x00 so 0x00 can
/// delimit packets.
public enum COBS {
    public static func encode(_ input: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(input.count + input.count / 254 + 2)
        encode(input, into: &out)
        return out
    }

    /// Appends the encoding of `input` (without delimiter) to `out`.
    public static func encode(_ input: [UInt8], into out: inout [UInt8]) {
        var codeAt = out.count
        out.append(0)
        var code: UInt8 = 1
        for byte in input {
            if byte == 0 {
                out[codeAt] = code
                codeAt = out.count
                out.append(0)
                code = 1
            } else {
                out.append(byte)
                code += 1
                if code == 0xFF {
                    out[codeAt] = code
                    codeAt = out.count
                    out.append(0)
                    code = 1
                }
            }
        }
        out[codeAt] = code
    }

    /// Returns nil for input that is not valid COBS.
    public static func decode<C: Collection>(_ input: C) -> [UInt8]? where C.Element == UInt8, C.Index == Int {
        var out = [UInt8]()
        out.reserveCapacity(input.count)
        var i = input.startIndex
        let end = input.endIndex
        while i < end {
            let code = input[i]
            i += 1
            if code == 0 { return nil }
            let n = Int(code) - 1
            if i + n > end { return nil }
            for k in i..<i + n {
                if input[k] == 0 { return nil }
                out.append(input[k])
            }
            i += n
            if code != 0xFF && i < end { out.append(0) }
        }
        return out
    }
}

/// Little-endian writer for payloads.
struct ByteWriter {
    var bytes: [UInt8] = []

    mutating func u8(_ v: UInt8) { bytes.append(v) }
    mutating func u16(_ v: UInt16) { bytes += [UInt8(v & 0xFF), UInt8(v >> 8)] }
    mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
    mutating func u32(_ v: UInt32) { bytes += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }
    mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
}

/// Little-endian reader; every read returns nil once the payload runs out.
struct ByteReader {
    let bytes: [UInt8]
    var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var remaining: [UInt8] { offset < bytes.count ? Array(bytes[offset...]) : [] }

    mutating func u8() -> UInt8? {
        guard offset < bytes.count else { return nil }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func u16() -> UInt16? {
        guard offset + 2 <= bytes.count else { return nil }
        defer { offset += 2 }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    mutating func i16() -> Int16? { u16().map { Int16(bitPattern: $0) } }

    mutating func u32() -> UInt32? {
        guard offset + 4 <= bytes.count else { return nil }
        defer { offset += 4 }
        return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    mutating func i32() -> Int32? { u32().map { Int32(bitPattern: $0) } }

    mutating func take(_ n: Int) -> [UInt8]? {
        guard offset + n <= bytes.count else { return nil }
        defer { offset += n }
        return Array(bytes[offset..<offset + n])
    }
}
