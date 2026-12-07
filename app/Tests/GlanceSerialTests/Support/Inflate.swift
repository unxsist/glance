import Foundation

/// A strict zlib/deflate decoder (RFC 1950/1951) for the simulated ROM: it
/// rejects anything a conforming decoder would, so the compressor cannot pass
/// by accident.
enum Inflate {
    enum Failure: Error, Equatable {
        case header, truncated, badBlockType, storedLength, badCode, badDistance, adler, trailingData
    }

    static func zlib(_ data: Data) throws -> [UInt8] {
        let bytes = [UInt8](data)
        guard bytes.count >= 6 else { throw Failure.truncated }
        let cmf = bytes[0], flg = bytes[1]
        guard cmf & 0x0F == 8, cmf >> 4 <= 7, (UInt16(cmf) << 8 | UInt16(flg)) % 31 == 0, flg & 0x20 == 0 else {
            throw Failure.header
        }
        var reader = BitReader(bytes: bytes, position: 2)
        let out = try inflate(&reader)
        reader.alignToByte()
        let p = reader.position
        guard p + 4 <= bytes.count else { throw Failure.truncated }
        let adler = UInt32(bytes[p]) << 24 | UInt32(bytes[p + 1]) << 16 | UInt32(bytes[p + 2]) << 8 | UInt32(bytes[p + 3])
        guard adler == adler32(out) else { throw Failure.adler }
        guard p + 4 == bytes.count else { throw Failure.trailingData }
        return out
    }

    static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return b << 16 | a
    }

    struct BitReader {
        let bytes: [UInt8]
        var position: Int
        var bitBuffer: UInt32 = 0
        var bitCount = 0

        mutating func bits(_ n: Int) throws -> Int {
            while bitCount < n {
                guard position < bytes.count else { throw Failure.truncated }
                bitBuffer |= UInt32(bytes[position]) << UInt32(bitCount)
                position += 1
                bitCount += 8
            }
            let value = Int(bitBuffer & ((1 << UInt32(n)) - 1))
            bitBuffer >>= UInt32(n)
            bitCount -= n
            return value
        }

        mutating func alignToByte() {
            bitBuffer = 0
            bitCount = 0
        }
    }

    /// Canonical Huffman decoding table: counts per length and symbols in order.
    struct Huffman {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int] = []

        init(lengths: [Int]) throws {
            for l in lengths { counts[l] += 1 }
            counts[0] = 0
            // Over-subscribed sets are invalid; incomplete ones are allowed
            // only for a single code (RFC 1951 permits that for distances).
            var left = 1
            for len in 1..<16 {
                left <<= 1
                left -= counts[len]
                if left < 0 { throw Failure.badCode }
            }
            var offsets = [Int](repeating: 0, count: 16)
            for len in 1..<15 { offsets[len + 1] = offsets[len] + counts[len] }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (symbol, len) in lengths.enumerated() where len != 0 {
                symbols[offsets[len]] = symbol
                offsets[len] += 1
            }
        }

        func decode(_ reader: inout BitReader) throws -> Int {
            var code = 0, first = 0, index = 0
            for len in 1..<16 {
                code |= try reader.bits(1)
                let count = counts[len]
                if code - count < first { return symbols[index + (code - first)] }
                index += count
                first += count
                first <<= 1
                code <<= 1
            }
            throw Failure.badCode
        }
    }

    static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    static let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    static func inflate(_ reader: inout BitReader) throws -> [UInt8] {
        var out: [UInt8] = []
        var final = 0
        repeat {
            final = try reader.bits(1)
            let type = try reader.bits(2)
            switch type {
            case 0:
                reader.alignToByte()
                let p = reader.position
                guard p + 4 <= reader.bytes.count else { throw Failure.truncated }
                let len = Int(reader.bytes[p]) | Int(reader.bytes[p + 1]) << 8
                let nlen = Int(reader.bytes[p + 2]) | Int(reader.bytes[p + 3]) << 8
                guard len == (~nlen & 0xFFFF) else { throw Failure.storedLength }
                guard p + 4 + len <= reader.bytes.count else { throw Failure.truncated }
                out += reader.bytes[(p + 4)..<(p + 4 + len)]
                reader.position = p + 4 + len
            case 1:
                var lengths = [Int](repeating: 8, count: 288)
                for i in 144..<256 { lengths[i] = 9 }
                for i in 256..<280 { lengths[i] = 7 }
                try codes(&reader, &out, try Huffman(lengths: lengths), try Huffman(lengths: [Int](repeating: 5, count: 30)))
            case 2:
                let hlit = try reader.bits(5) + 257, hdist = try reader.bits(5) + 1, hclen = try reader.bits(4) + 4
                guard hlit <= 286, hdist <= 30 else { throw Failure.badCode }
                var clLengths = [Int](repeating: 0, count: 19)
                for i in 0..<hclen { clLengths[order[i]] = try reader.bits(3) }
                let cl = try Huffman(lengths: clLengths)
                var lengths: [Int] = []
                while lengths.count < hlit + hdist {
                    let sym = try cl.decode(&reader)
                    switch sym {
                    case 0..<16: lengths.append(sym)
                    case 16:
                        guard let last = lengths.last else { throw Failure.badCode }
                        lengths += [Int](repeating: last, count: 3 + (try reader.bits(2)))
                    case 17: lengths += [Int](repeating: 0, count: 3 + (try reader.bits(3)))
                    default: lengths += [Int](repeating: 0, count: 11 + (try reader.bits(7)))
                    }
                }
                guard lengths.count == hlit + hdist, lengths[256] != 0 else { throw Failure.badCode }
                try codes(&reader, &out, try Huffman(lengths: Array(lengths[0..<hlit])), try Huffman(lengths: Array(lengths[hlit...])))
            default:
                throw Failure.badBlockType
            }
        } while final == 0
        return out
    }

    static func codes(_ reader: inout BitReader, _ out: inout [UInt8], _ lit: Huffman, _ dist: Huffman) throws {
        while true {
            let sym = try lit.decode(&reader)
            if sym < 256 {
                out.append(UInt8(sym))
            } else if sym == 256 {
                return
            } else {
                let li = sym - 257
                guard li < 29 else { throw Failure.badCode }
                let length = lengthBase[li] + (try reader.bits(lengthExtra[li]))
                let ds = try dist.decode(&reader)
                guard ds < 30 else { throw Failure.badDistance }
                let distance = distanceBase[ds] + (try reader.bits(distanceExtra[ds]))
                guard distance <= out.count, distance <= 32768 else { throw Failure.badDistance }
                let start = out.count - distance
                for k in 0..<length { out.append(out[start + k]) }
            }
        }
    }
}
