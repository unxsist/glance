import Foundation
import GlanceCore

/// Why a PNG could not be read. Messages are written for the agent that sent it.
public enum PNGDecodeError: Error, Equatable, CustomStringConvertible {
    case notPNG
    case truncated
    case badChunk(String)
    case unsupported(String)
    case tooLarge(width: Int, height: Int)
    case corrupt(String)

    public var description: String {
        switch self {
        case .notPNG: return "not a PNG file (bad signature)"
        case .truncated: return "PNG data ends early"
        case .badChunk(let s): return "bad PNG chunk: \(s)"
        case .unsupported(let s): return "unsupported PNG: \(s)"
        case .tooLarge(let w, let h): return "PNG is \(w)x\(h); the limit is \(PNGDecoder.maxPixels) pixels"
        case .corrupt(let s): return "corrupt PNG data: \(s)"
        }
    }
}

extension Bitmap {
    /// Decodes a PNG: greyscale, greyscale+alpha, RGB, RGBA and palette
    /// images at 1, 2, 4, 8 or 16 bits, non-interlaced. 16-bit samples are
    /// reduced to 8 bits. Never traps on bad input; throws `PNGDecodeError`.
    public convenience init(png data: Data) throws {
        let decoded = try PNGDecoder.decode([UInt8](data))
        self.init(width: decoded.width, height: decoded.height, pixels: decoded.pixels)
    }

    /// A copy scaled down (never up) to fit inside `width` x `height`,
    /// keeping the aspect ratio. Small images are returned unchanged.
    public func fitted(width maxW: Int, height maxH: Int, allowUpscale: Bool = false) -> Bitmap {
        guard width > 0, height > 0, maxW > 0, maxH > 0 else { return self }
        if !allowUpscale, width <= maxW, height <= maxH { return self }
        let scale = min(Double(maxW) / Double(width), Double(maxH) / Double(height))
        let w = max(1, min(maxW, Int((Double(width) * scale).rounded())))
        let h = max(1, min(maxH, Int((Double(height) * scale).rounded())))
        if w == width, h == height { return self }
        return scaled(width: w, height: h)
    }
}

/// Pure-Swift PNG reader. See `Bitmap.init(png:)`.
public enum PNGDecoder {
    /// Images above this many pixels are refused before inflating anything,
    /// which also caps how much memory a hostile file can make us allocate.
    public static let maxPixels = 4096 * 4096

    static func decode(_ bytes: [UInt8]) throws -> (width: Int, height: Int, pixels: [UInt32]) {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard bytes.count >= 8, Array(bytes[0..<8]) == signature else { throw PNGDecodeError.notPNG }

        var pos = 8
        var width = 0, height = 0, depth = 0, colorType = -1
        var palette: [UInt32] = []
        var transparency: [UInt8] = []
        var idat: [UInt8] = []
        var sawHeader = false, sawEnd = false

        while pos + 8 <= bytes.count {
            let length = Int(be32(bytes, pos))
            let type = String(decoding: bytes[pos + 4..<pos + 8], as: UTF8.self)
            guard length >= 0, length <= 0x7FFF_FFFF, pos + 12 + length <= bytes.count else { throw PNGDecodeError.truncated }
            let body = Array(bytes[pos + 8..<pos + 8 + length])
            pos += 12 + length
            switch type {
            case "IHDR":
                guard body.count == 13 else { throw PNGDecodeError.badChunk("IHDR length \(body.count)") }
                width = Int(be32(body, 0))
                height = Int(be32(body, 4))
                depth = Int(body[8])
                colorType = Int(body[9])
                guard body[10] == 0, body[11] == 0 else { throw PNGDecodeError.unsupported("compression or filter method") }
                guard body[12] == 0 else { throw PNGDecodeError.unsupported("interlaced images (save it non-interlaced)") }
                guard width > 0, height > 0 else { throw PNGDecodeError.badChunk("zero size") }
                guard width <= 1 << 16, height <= 1 << 16, width * height <= maxPixels else {
                    throw PNGDecodeError.tooLarge(width: width, height: height)
                }
                let allowed: [Int: [Int]] = [0: [1, 2, 4, 8, 16], 2: [8, 16], 3: [1, 2, 4, 8], 4: [8, 16], 6: [8, 16]]
                guard let depths = allowed[colorType] else { throw PNGDecodeError.unsupported("colour type \(colorType)") }
                guard depths.contains(depth) else { throw PNGDecodeError.unsupported("bit depth \(depth) for colour type \(colorType)") }
                sawHeader = true
            case "PLTE":
                guard body.count % 3 == 0, body.count <= 768 else { throw PNGDecodeError.badChunk("PLTE length \(body.count)") }
                palette = stride(from: 0, to: body.count, by: 3).map {
                    UInt32(body[$0]) << 24 | UInt32(body[$0 + 1]) << 16 | UInt32(body[$0 + 2]) << 8 | 0xFF
                }
            case "tRNS":
                transparency = body
            case "IDAT":
                guard sawHeader else { throw PNGDecodeError.badChunk("IDAT before IHDR") }
                idat += body
                guard idat.count <= 64 << 20 else { throw PNGDecodeError.corrupt("too much image data") }
            case "IEND":
                sawEnd = true
            default:
                break  // Ancillary chunks (text, gamma, ...) are ignored.
            }
            if sawEnd { break }
        }
        guard sawHeader else { throw PNGDecodeError.badChunk("missing IHDR") }
        guard !idat.isEmpty else { throw PNGDecodeError.badChunk("missing IDAT") }
        if colorType == 3, palette.isEmpty { throw PNGDecodeError.badChunk("palette image without PLTE") }

        let channels = [0: 1, 2: 3, 3: 1, 4: 2, 6: 4][colorType]!
        let bitsPerPixel = channels * depth
        let stride = (width * bitsPerPixel + 7) / 8
        let bytesPerPixel = max(1, bitsPerPixel / 8)
        let expected = (stride + 1) * height
        let raw = try Inflate.zlib(idat, expectedSize: expected)
        guard raw.count >= expected else { throw PNGDecodeError.truncated }

        // Undo the per-row filters in place.
        var current = [UInt8](repeating: 0, count: stride)
        var previous = [UInt8](repeating: 0, count: stride)
        var pixels = [UInt32](repeating: 0, count: width * height)

        // Transparent colour key for grey and RGB images (compared at full depth).
        var keyGrey: Int? = nil
        var keyRGB: (Int, Int, Int)? = nil
        if colorType == 0, transparency.count >= 2 { keyGrey = Int(transparency[0]) << 8 | Int(transparency[1]) }
        if colorType == 2, transparency.count >= 6 {
            keyRGB = (Int(transparency[0]) << 8 | Int(transparency[1]),
                      Int(transparency[2]) << 8 | Int(transparency[3]),
                      Int(transparency[4]) << 8 | Int(transparency[5]))
        }
        if colorType == 3 {
            for (i, a) in transparency.enumerated() where i < palette.count {
                palette[i] = (palette[i] & 0xFFFF_FF00) | UInt32(a)
            }
        }

        for y in 0..<height {
            let rowStart = y * (stride + 1)
            let filter = raw[rowStart]
            for x in 0..<stride {
                let v = raw[rowStart + 1 + x]
                let a = x >= bytesPerPixel ? Int(current[x - bytesPerPixel]) : 0
                let b = Int(previous[x])
                let c = x >= bytesPerPixel ? Int(previous[x - bytesPerPixel]) : 0
                let predictor: Int
                switch filter {
                case 0: predictor = 0
                case 1: predictor = a
                case 2: predictor = b
                case 3: predictor = (a + b) / 2
                case 4:
                    let p = a + b - c
                    let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                    predictor = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
                default: throw PNGDecodeError.corrupt("unknown row filter \(filter)")
                }
                current[x] = v &+ UInt8(truncatingIfNeeded: predictor)
            }

            let out = y * width
            switch (colorType, depth) {
            case (6, 8):
                for x in 0..<width {
                    let i = x * 4
                    pixels[out + x] = UInt32(current[i]) << 24 | UInt32(current[i + 1]) << 16 | UInt32(current[i + 2]) << 8 | UInt32(current[i + 3])
                }
            case (6, 16):
                for x in 0..<width {
                    let i = x * 8
                    pixels[out + x] = s16(current, i) << 24 | s16(current, i + 2) << 16 | s16(current, i + 4) << 8 | s16(current, i + 6)
                }
            case (2, 8):
                for x in 0..<width {
                    let i = x * 3
                    let r = current[i], g = current[i + 1], b = current[i + 2]
                    let alpha: UInt32 = keyRGB.map { $0 == (Int(r), Int(g), Int(b)) } == true ? 0 : 0xFF
                    pixels[out + x] = UInt32(r) << 24 | UInt32(g) << 16 | UInt32(b) << 8 | alpha
                }
            case (2, _):
                for x in 0..<width {
                    let i = x * 6
                    let full = (raw16(current, i), raw16(current, i + 2), raw16(current, i + 4))
                    let alpha: UInt32 = keyRGB.map { $0 == full } == true ? 0 : 0xFF
                    pixels[out + x] = s16(current, i) << 24 | s16(current, i + 2) << 16 | s16(current, i + 4) << 8 | alpha
                }
            case (4, 8):
                for x in 0..<width {
                    let v = UInt32(current[x * 2]), alpha = UInt32(current[x * 2 + 1])
                    pixels[out + x] = v << 24 | v << 16 | v << 8 | alpha
                }
            case (4, _):
                for x in 0..<width {
                    let v = s16(current, x * 4), alpha = s16(current, x * 4 + 2)
                    pixels[out + x] = v << 24 | v << 16 | v << 8 | alpha
                }
            case (0, 16):
                for x in 0..<width {
                    let v = s16(current, x * 2)
                    pixels[out + x] = v << 24 | v << 16 | v << 8 | (raw16(current, x * 2) == keyGrey ? 0 : 0xFF)
                }
            case (0, _), (3, _):
                // 1, 2, 4 or 8 bits per sample, packed high bit first.
                let mask = (1 << depth) - 1
                for x in 0..<width {
                    let bit = x * depth
                    let sample = (Int(current[bit >> 3]) >> (8 - depth - (bit & 7))) & mask
                    if colorType == 3 {
                        guard sample < palette.count else { throw PNGDecodeError.corrupt("palette index \(sample) out of range") }
                        pixels[out + x] = palette[sample]
                    } else {
                        let v = UInt32(sample * 255 / mask)
                        pixels[out + x] = v << 24 | v << 16 | v << 8 | (sample == keyGrey ? 0 : 0xFF)
                    }
                }
            default:
                throw PNGDecodeError.unsupported("colour type \(colorType) at depth \(depth)")
            }
            swap(&current, &previous)
        }
        return (width, height, pixels)
    }

    @inline(__always)
    private static func raw16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }

    /// A 16-bit sample scaled to 8 bits with rounding (not just the high byte).
    @inline(__always)
    private static func s16(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32((raw16(b, i) * 255 + 32767) / 65535) }

    private static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
}

/// DEFLATE decompressor (RFC 1951) with the zlib wrapper (RFC 1950).
/// Written for clarity and safety over speed: every read is bounds-checked
/// and output is capped so a small hostile stream cannot balloon in memory.
public enum Inflate {
    public enum Error: Swift.Error, Equatable {
        case badHeader
        case truncated
        case badData(String)
        case tooLarge
    }

    /// Inflates a zlib stream. `expectedSize` caps the output (plus a little
    /// slack); pass nil for a general cap of 256 MB.
    public static func zlib(_ input: [UInt8], expectedSize: Int? = nil) throws -> [UInt8] {
        guard input.count >= 2 else { throw Error.truncated }
        let cmf = input[0], flg = input[1]
        guard cmf & 0x0F == 8, (UInt16(cmf) << 8 | UInt16(flg)) % 31 == 0 else { throw Error.badHeader }
        guard flg & 0x20 == 0 else { throw Error.badData("preset dictionary") }
        return try raw(input, start: 2, limit: expectedSize.map { $0 + 1024 } ?? 256 << 20)
    }

    /// Inflates a raw DEFLATE stream starting at byte `start`.
    public static func raw(_ input: [UInt8], start: Int = 0, limit: Int = 256 << 20) throws -> [UInt8] {
        var reader = BitReader(bytes: input, pos: start)
        var out: [UInt8] = []
        out.reserveCapacity(min(limit, max(1024, input.count * 4)))
        var final = false
        while !final {
            final = try reader.bits(1) == 1
            let type = try reader.bits(2)
            switch type {
            case 0:
                reader.alignToByte()
                let len0 = try reader.byteValue(), len1 = try reader.byteValue()
                let nlen0 = try reader.byteValue(), nlen1 = try reader.byteValue()
                let len = len0 | len1 << 8, nlen = nlen0 | nlen1 << 8
                guard len == ~nlen & 0xFFFF else { throw Error.badData("stored block length check") }
                guard out.count + len <= limit else { throw Error.tooLarge }
                for _ in 0..<len { out.append(UInt8(try reader.byteValue())) }
            case 1:
                try inflateBlock(&reader, &out, Inflate.fixedLiteral, Inflate.fixedDistance, limit: limit)
            case 2:
                let (lit, dist) = try readDynamicTables(&reader)
                try inflateBlock(&reader, &out, lit, dist, limit: limit)
            default:
                throw Error.badData("reserved block type")
            }
        }
        return out
    }

    // MARK: Huffman tables

    /// Canonical Huffman decoding table: symbol counts per code length and
    /// the symbols ordered by code (the "puff" approach from zlib's contrib).
    struct Huffman {
        var counts: [Int]
        var symbols: [Int]

        init(lengths: [Int]) throws {
            counts = [Int](repeating: 0, count: 16)
            for l in lengths { counts[l] += 1 }
            counts[0] = 0
            var left = 1
            for len in 1..<16 {
                left <<= 1
                left -= counts[len]
                if left < 0 { throw Error.badData("over-subscribed code") }
            }
            var offsets = [Int](repeating: 0, count: 16)
            for len in 1..<15 { offsets[len + 1] = offsets[len] + counts[len] }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (symbol, l) in lengths.enumerated() where l != 0 {
                symbols[offsets[l]] = symbol
                offsets[l] += 1
            }
        }
    }

    static let fixedLiteral: Huffman = {
        var lengths = [Int](repeating: 8, count: 288)
        for i in 144..<256 { lengths[i] = 9 }
        for i in 256..<280 { lengths[i] = 7 }
        return try! Huffman(lengths: lengths)
    }()

    static let fixedDistance: Huffman = try! Huffman(lengths: [Int](repeating: 5, count: 30))

    static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    static let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    static func readDynamicTables(_ reader: inout BitReader) throws -> (Huffman, Huffman) {
        let nlen = try reader.bits(5) + 257
        let ndist = try reader.bits(5) + 1
        let ncode = try reader.bits(4) + 4
        guard nlen <= 286, ndist <= 30 else { throw Error.badData("too many codes") }
        let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
        var codeLengths = [Int](repeating: 0, count: 19)
        for i in 0..<ncode { codeLengths[order[i]] = try reader.bits(3) }
        let codeTable = try Huffman(lengths: codeLengths)

        var lengths: [Int] = []
        lengths.reserveCapacity(nlen + ndist)
        while lengths.count < nlen + ndist {
            let symbol = try decode(&reader, codeTable)
            switch symbol {
            case 0..<16:
                lengths.append(symbol)
            case 16:
                guard let last = lengths.last else { throw Error.badData("repeat with no previous length") }
                lengths += [Int](repeating: last, count: 3 + (try reader.bits(2)))
            case 17:
                lengths += [Int](repeating: 0, count: 3 + (try reader.bits(3)))
            default:
                lengths += [Int](repeating: 0, count: 11 + (try reader.bits(7)))
            }
        }
        guard lengths.count == nlen + ndist else { throw Error.badData("code lengths overrun") }
        guard lengths[256] != 0 else { throw Error.badData("no end-of-block code") }
        return (try Huffman(lengths: Array(lengths[0..<nlen])), try Huffman(lengths: Array(lengths[nlen...])))
    }

    static func decode(_ reader: inout BitReader, _ h: Huffman) throws -> Int {
        var code = 0, first = 0, index = 0
        for len in 1..<16 {
            code |= try reader.bits(1)
            let count = h.counts[len]
            if code - count < first { return h.symbols[index + (code - first)] }
            index += count
            first += count
            first <<= 1
            code <<= 1
        }
        throw Error.badData("invalid Huffman code")
    }

    static func inflateBlock(_ reader: inout BitReader, _ out: inout [UInt8], _ lit: Huffman, _ dist: Huffman, limit: Int) throws {
        while true {
            let symbol = try decode(&reader, lit)
            if symbol < 256 {
                guard out.count < limit else { throw Error.tooLarge }
                out.append(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                let li = symbol - 257
                guard li < 29 else { throw Error.badData("bad length symbol") }
                let length = lengthBase[li] + (try reader.bits(lengthExtra[li]))
                let di = try decode(&reader, dist)
                guard di < 30 else { throw Error.badData("bad distance symbol") }
                let distance = distBase[di] + (try reader.bits(distExtra[di]))
                guard distance <= out.count else { throw Error.badData("distance too far back") }
                guard out.count + length <= limit else { throw Error.tooLarge }
                let from = out.count - distance
                for k in 0..<length { out.append(out[from + k]) }
            }
        }
    }

    struct BitReader {
        let bytes: [UInt8]
        var pos: Int
        var bitBuffer = 0
        var bitCount = 0

        init(bytes: [UInt8], pos: Int) {
            self.bytes = bytes
            self.pos = pos
        }

        mutating func bits(_ n: Int) throws -> Int {
            while bitCount < n {
                guard pos < bytes.count else { throw Error.truncated }
                bitBuffer |= Int(bytes[pos]) << bitCount
                pos += 1
                bitCount += 8
            }
            let value = bitBuffer & ((1 << n) - 1)
            bitBuffer >>= n
            bitCount -= n
            return value
        }

        mutating func alignToByte() {
            bitBuffer = 0
            bitCount = 0
        }

        mutating func byteValue() throws -> Int {
            guard pos < bytes.count else { throw Error.truncated }
            pos += 1
            return Int(bytes[pos - 1])
        }
    }
}
