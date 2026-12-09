#if canImport(CZlib)
import CZlib
#endif
import Foundation
import GlanceCore

#if canImport(CZlib)
/// The host's half of the DEFLATE565 pixel encoding (docs/protocol.md,
/// section 4.2): raw DEFLATE streams (RFC 1951, no zlib header) made by the
/// system's zlib at level 9 with the 4 KB window the board keeps.
///
/// One instance holds zlib's state (about 150 KB) and is reused for every
/// stream; it is not thread-safe.
public final class Deflater {
    /// The board's history: no match may reach further back than this.
    public static let windowBits: Int32 = 12

    // zlib keeps a pointer to its stream, so the stream must not move.
    private let stream: UnsafeMutablePointer<z_stream>
    private var buffer = [UInt8](repeating: 0, count: 8192)

    /// `windowBits` above 12 makes streams a board refuses; tests use it.
    public init(level: Int32 = 9, windowBits: Int32 = Deflater.windowBits) {
        stream = .allocate(capacity: 1)
        stream.initialize(to: z_stream())
        let status = glance_deflate_init(stream, level, windowBits, 8)
        precondition(status == Z_OK, "zlib deflateInit2 failed (\(status))")
    }

    deinit {
        deflateEnd(stream)
        stream.deinitialize(count: 1)
        stream.deallocate()
    }

    /// `bytes` as one complete raw DEFLATE stream.
    public func deflate(_ bytes: UnsafeRawBufferPointer) -> [UInt8] {
        deflateReset(stream)
        let room = Int(deflateBound(stream, UInt(bytes.count)))
        if buffer.count < room { buffer = [UInt8](repeating: 0, count: room) }
        var empty: UInt8 = 0
        let status: Int32 = buffer.withUnsafeMutableBufferPointer { out in
            withUnsafeMutablePointer(to: &empty) { none in
                // zlib wants a pointer even for no input.
                let input = bytes.baseAddress.map { UnsafeMutablePointer(mutating: $0.assumingMemoryBound(to: UInt8.self)) } ?? none
                stream.pointee.next_in = input
                stream.pointee.avail_in = UInt32(bytes.count)
                stream.pointee.next_out = out.baseAddress
                stream.pointee.avail_out = UInt32(room)
                return CZlib.deflate(stream, Z_FINISH)
            }
        }
        // With deflateBound's room, zlib always reaches the end.
        precondition(status == Z_STREAM_END, "zlib deflate failed (\(status))")
        return Array(buffer[0..<Int(stream.pointee.total_out)])
    }

    public func deflate(_ bytes: [UInt8]) -> [UInt8] {
        bytes.withUnsafeBytes { deflate($0) }
    }
}

#else
/// The host's half of the DEFLATE565 pixel encoding (docs/protocol.md,
/// section 4.2) where the system has no zlib to link (Windows): the same raw
/// DEFLATE streams with the board's 4 KB window, from GlanceCore's own
/// encoder. Any conforming stream decodes the same on a board; only the size
/// differs a little from zlib's.
public final class Deflater {
    /// The board's history: no match may reach further back than this.
    public static let windowBits: Int32 = 12

    private let level: Int
    private let windowBits: Int

    /// `windowBits` above 12 makes streams a board refuses; tests use it.
    public init(level: Int32 = 9, windowBits: Int32 = Deflater.windowBits) {
        self.level = Int(level)
        self.windowBits = Int(windowBits)
    }

    /// `bytes` as one complete raw DEFLATE stream.
    public func deflate(_ bytes: UnsafeRawBufferPointer) -> [UInt8] {
        RawDeflate.compress(Array(bytes.bindMemory(to: UInt8.self)), level: level, windowBits: windowBits)
    }

    public func deflate(_ bytes: [UInt8]) -> [UInt8] {
        RawDeflate.compress(bytes, level: level, windowBits: windowBits)
    }
}
#endif

/// Raw DEFLATE decoding exactly as the board does it: this is
/// `firmware/lib/glance_proto/src/glance_inflate.c` in Swift, function for
/// function, so that the virtual board takes and refuses the same streams
/// as a real one (`scripts/test-protocol.sh` checks that). zlib's own
/// inflate is not used for it because it is more lenient: it follows
/// matches further back than the board's 4 KB of history.
///
/// Keep the two files in step. (The C decoder builds the tables of the fixed
/// code once and keeps them; this one makes a decoder per stream. That is
/// speed, not behaviour.)
public enum Inflate {
    /// The history a match may reach back into (`GZ_WINDOW`).
    public static let window = 4096

    /// The bytes of `data` if it is one complete raw DEFLATE stream that
    /// inflates to exactly `count` bytes: every block well formed, every
    /// distance inside the window and inside what was produced, the final
    /// block ending in the last byte of `data`. Nil otherwise.
    public static func inflate(_ data: [UInt8], count: Int) -> [UInt8]? {
        guard count >= 0 else { return nil }
        var out = [UInt8](repeating: 0, count: count)
        let ok = data.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                var decoder = Decoder(input: input, output: output)
                return decoder.run()
            }
        }
        return ok ? out : nil
    }

    /// What a board draws of a DEFLATE565 stream. It inflates straight to
    /// the panel, a window at a time (`gz_inflate` with firmware 0.5's one
    /// pass), so a stream that turns out bad has by then drawn every full
    /// window before the fault: `bytes` is those, `complete` false. A good
    /// stream gives all `count` bytes.
    public static func inflateDrawn(_ data: [UInt8], count: Int) -> (bytes: [UInt8], complete: Bool) {
        guard count >= 0 else { return ([], false) }
        var out = [UInt8](repeating: 0, count: count)
        let (ok, produced): (Bool, Int) = data.withUnsafeBufferPointer { input in
            out.withUnsafeMutableBufferPointer { output in
                var decoder = Decoder(input: input, output: output)
                let ok = decoder.run()
                return (ok, decoder.produced)
            }
        }
        if ok { return (out, true) }
        return (Array(out[0..<(produced / window * window)]), false)
    }

    static let lengthBase: [UInt16] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27,
                                       31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lengthExtra: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let distBase: [UInt16] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129,
                                     193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    static let distExtra: [UInt8] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    /// The order code length code lengths are sent in.
    static let codeLengthOrder: [UInt8] = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    /// Which code a set of lengths is for: the rules for an incomplete set differ.
    enum Kind { case codeLengths, literals, distances }

    /// A Huffman code: a lookup table for the short codes (`(length << 9) |
    /// symbol`, 0 = longer code or none) and the canonical form for the rest.
    struct Code {
        let fastBits: Int
        var fast: [UInt16]
        var count = [UInt16](repeating: 0, count: 16)
        var symbol: [UInt16]

        init(fastBits: Int, symbols: Int) {
            self.fastBits = fastBits
            fast = [UInt16](repeating: 0, count: 1 << fastBits)
            symbol = [UInt16](repeating: 0, count: symbols)
        }

        /// `build` in glance_inflate.c: false for an over-subscribed set and
        /// for an incomplete one, except a literal or distance code that is
        /// a single code of one bit, and a distance code with no codes.
        mutating func build(_ lens: ArraySlice<UInt8>, kind: Kind) -> Bool {
            for i in 0..<16 { count[i] = 0 }
            for l in lens { count[Int(l & 15)] += 1 }
            count[0] = 0
            var longest = 0
            var left = 1
            for len in 1...15 {
                left = left * 2 - Int(count[len])
                if left < 0 { return false }
                if count[len] != 0 { longest = len }
            }
            if longest == 0 {
                if kind != .distances { return false }
            } else if left > 0 && (kind == .codeLengths || longest != 1) {
                return false
            }
            var next = [UInt32](repeating: 0, count: 16), offset = [Int](repeating: 0, count: 16)
            var code: UInt32 = 0, slot = 0
            for len in 1...15 {
                code = (code + UInt32(count[len - 1])) << 1
                next[len] = code
                offset[len] = slot
                slot += Int(count[len])
            }
            for i in fast.indices { fast[i] = 0 }
            for (sym, l) in lens.enumerated() {
                let len = Int(l & 15)
                if len == 0 { continue }
                symbol[offset[len]] = UInt16(sym)
                offset[len] += 1
                let c = next[len]
                next[len] += 1
                if len > fastBits { continue }
                var r: UInt32 = 0
                for b in 0..<len { r |= ((c >> UInt32(b)) & 1) << UInt32(len - 1 - b) }
                let entry = UInt16(len << 9 | sym)
                var at = Int(r)
                while at < 1 << fastBits {
                    fast[at] = entry
                    at += 1 << len
                }
            }
            return true
        }
    }

    struct Decoder {
        let input: UnsafeBufferPointer<UInt8>
        let output: UnsafeMutableBufferPointer<UInt8>
        var at = 0
        var bits: UInt32 = 0
        var nbits = 0
        var produced = 0
        var fixedBuilt = false
        var literals = Code(fastBits: 10, symbols: 288)
        /// Also the code length code while a dynamic header is read.
        var distances = Code(fastBits: 8, symbols: 32)
        var lens = [UInt8](repeating: 0, count: 288 + 32)

        init(input: UnsafeBufferPointer<UInt8>, output: UnsafeMutableBufferPointer<UInt8>) {
            self.input = input
            self.output = output
        }

        mutating func refill() {
            while nbits <= 24 && at < input.count {
                bits |= UInt32(input[at]) << UInt32(nbits)
                at += 1
                nbits += 8
            }
        }

        /// Takes n bits (n <= 16); nil when the input has run out.
        mutating func take(_ n: Int) -> Int? {
            refill()
            if nbits < n { return nil }
            let value = bits & ((1 << UInt32(n)) - 1)
            bits >>= UInt32(n)
            nbits -= n
            return Int(value)
        }

        /// One symbol; nil for a bit pattern no code owns, or when the input
        /// ends inside the code.
        mutating func decode(_ code: Code) -> Int? {
            refill()
            let entry = code.fast[Int(bits) & ((1 << code.fastBits) - 1)]
            if entry != 0 {
                let len = Int(entry >> 9)
                if len > nbits { return nil }
                bits >>= UInt32(len)
                nbits -= len
                return Int(entry & 511)
            }
            var value = 0, first = 0, index = 0
            for len in 1...15 {
                value |= Int((bits >> UInt32(len - 1)) & 1)
                let count = Int(code.count[len])
                if value - first >= 0 && value - first < count {
                    if len > nbits { return nil }
                    bits >>= UInt32(len)
                    nbits -= len
                    return Int(code.symbol[index + value - first])
                }
                index += count
                first = (first + count) << 1
                value <<= 1
            }
            return nil
        }

        mutating func putLiteral(_ byte: UInt8) -> Bool {
            if produced >= output.count { return false }
            output[produced] = byte
            produced += 1
            return true
        }

        mutating func putMatch(distance: Int, length: Int) -> Bool {
            if distance > produced || distance > Inflate.window { return false }
            if length > output.count - produced { return false }
            // Byte by byte: a match may overlap what it writes (a run).
            for i in produced..<produced + length { output[i] = output[i - distance] }
            produced += length
            return true
        }

        mutating func storedBlock() -> Bool {
            let pad = nbits & 7
            bits >>= UInt32(pad)
            nbits -= pad
            guard let len = take(16), let nlen = take(16), len ^ 0xFFFF == nlen else { return false }
            for _ in 0..<len {
                guard let byte = take(8), putLiteral(UInt8(byte)) else { return false }
            }
            return true
        }

        mutating func fixedTables() -> Bool {
            if fixedBuilt { return true }
            for i in 0..<144 { lens[i] = 8 }
            for i in 144..<256 { lens[i] = 9 }
            for i in 256..<280 { lens[i] = 7 }
            for i in 280..<288 { lens[i] = 8 }
            for i in 288..<320 { lens[i] = 5 }
            // Symbols 286, 287 and distances 30, 31 take part in the code
            // but are errors when they occur.
            guard literals.build(lens[0..<288], kind: .literals), distances.build(lens[288..<320], kind: .distances) else { return false }
            fixedBuilt = true
            return true
        }

        mutating func dynamicTables() -> Bool {
            fixedBuilt = false
            guard var nlit = take(5), var ndist = take(5), var nclen = take(4) else { return false }
            nlit += 257
            ndist += 1
            nclen += 4
            if nlit > 286 || ndist > 30 { return false }
            var clens = [UInt8](repeating: 0, count: 19)
            for i in 0..<nclen {
                guard let v = take(3) else { return false }
                clens[Int(Inflate.codeLengthOrder[i])] = UInt8(v)
            }
            guard distances.build(clens[...], kind: .codeLengths) else { return false }
            let total = nlit + ndist
            var have = 0
            while have < total {
                guard let sym = decode(distances) else { return false }
                if sym < 16 {
                    lens[have] = UInt8(sym)
                    have += 1
                    continue
                }
                var value: UInt8 = 0
                var times: Int
                if sym == 16 {
                    if have == 0 { return false }
                    value = lens[have - 1]
                    guard let r = take(2) else { return false }
                    times = r + 3
                } else if sym == 17 {
                    guard let r = take(3) else { return false }
                    times = r + 3
                } else {
                    guard let r = take(7) else { return false }
                    times = r + 11
                }
                if times > total - have { return false }
                while times > 0 {
                    lens[have] = value
                    have += 1
                    times -= 1
                }
            }
            if lens[256] == 0 { return false }
            guard literals.build(lens[0..<nlit], kind: .literals) else { return false }
            return distances.build(lens[nlit..<nlit + ndist], kind: .distances)
        }

        mutating func codedBlock() -> Bool {
            while true {
                guard var sym = decode(literals) else { return false }
                if sym < 256 {
                    if !putLiteral(UInt8(sym)) { return false }
                    continue
                }
                if sym == 256 { return true }
                sym -= 257
                if sym >= 29 { return false }
                guard let lengthBits = take(Int(Inflate.lengthExtra[sym])) else { return false }
                let length = Int(Inflate.lengthBase[sym]) + lengthBits
                guard let dsym = decode(distances), dsym < 30 else { return false }
                guard let distBits = take(Int(Inflate.distExtra[dsym])) else { return false }
                if !putMatch(distance: Int(Inflate.distBase[dsym]) + distBits, length: length) { return false }
            }
        }

        mutating func run() -> Bool {
            var last = 0
            repeat {
                guard let l = take(1), let type = take(2) else { return false }
                last = l
                switch type {
                case 0: if !storedBlock() { return false }
                case 1: if !fixedTables() || !codedBlock() { return false }
                case 2: if !dynamicTables() || !codedBlock() { return false }
                default: return false
                }
            } while last == 0
            // The stream must end in the last byte of the data and give
            // exactly the bytes asked for.
            return at == input.count && nbits < 8 && produced == output.count
        }
    }
}
