import Foundation

/// Writes PNG files without any dependency, for simulator output, screenshots
/// and the live frames of the web studio.
///
/// The encoder picks the smallest colour type that is lossless (palette at
/// 1, 2, 4 or 8 bits when there are at most 256 colours, else RGB or RGBA),
/// filters rows adaptively and compresses with its own deflate: LZ77 over
/// hash chains, then fixed or dynamic Huffman per block, whichever is
/// smaller. Glance's flat-coloured UI shrinks to a few percent of the raw
/// size, and a 320x240 frame encodes in a few milliseconds (release build).
public enum PNG {
    /// How hard the encoder works.
    public enum Compression: Sendable {
        /// Deflate "stored" blocks: no compression at all.
        case none
        /// Short hash chains and greedy matching, for live frames.
        case fast
        /// Longer chains and lazy matching. The default.
        case best
    }

    public static func encode(_ bitmap: Bitmap) -> Data { encode(bitmap, compression: .best) }

    public static func encode(_ bitmap: Bitmap, compression: Compression) -> Data {
        let width = bitmap.width, height = bitmap.height
        let image = Prepared(bitmap)
        var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        out += chunk("IHDR", be32(UInt32(width)) + be32(UInt32(height)) + [image.bitDepth, image.colorType, 0, 0, 0])
        if let palette = image.palette {
            var plte = [UInt8]()
            plte.reserveCapacity(palette.count * 3)
            var trns = [UInt8]()
            for p in palette {
                plte += [UInt8(p >> 24), UInt8((p >> 16) & 0xFF), UInt8((p >> 8) & 0xFF)]
                trns.append(UInt8(p & 0xFF))
            }
            out += chunk("PLTE", plte)
            // Transparent entries are sorted first, so tRNS stops at the last one.
            if let last = trns.lastIndex(where: { $0 != 255 }) { out += chunk("tRNS", Array(trns[0...last])) }
        }
        out += chunk("IDAT", Zlib.compress(image.rows, compression))
        out += chunk("IEND", [])
        return Data(out)
    }

    public static func write(_ bitmap: Bitmap, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encode(bitmap).write(to: url)
    }

    private static func be32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    private static func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
        let body = [UInt8](type.utf8) + data
        return be32(UInt32(data.count)) + body + be32(crc32(body))
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        crcTable.withUnsafeBufferPointer { table in
            for byte in bytes { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }

    // MARK: - Colour type and filtering

    /// The filtered scanlines of an image in its chosen colour type.
    struct Prepared {
        var colorType: UInt8
        var bitDepth: UInt8 = 8
        var palette: [UInt32]?
        var rows: [UInt8]

        init(_ bitmap: Bitmap) {
            let w = bitmap.width, h = bitmap.height
            if let (palette, indices) = Prepared.paletteOf(bitmap.pixels) {
                colorType = 3
                self.palette = palette
                let depth = palette.count <= 2 ? 1 : palette.count <= 4 ? 2 : palette.count <= 16 ? 4 : 8
                bitDepth = UInt8(depth)
                let stride = (w * depth + 7) / 8
                var rows = [UInt8](repeating: 0, count: h * (stride + 1))
                // Palette rows are left unfiltered: filters on indices only add noise.
                rows.withUnsafeMutableBufferPointer { out in
                    indices.withUnsafeBufferPointer { idx in
                        let perByte = 8 / depth
                        for y in 0..<h {
                            let row = y * (stride + 1) + 1
                            if depth == 8 {
                                for x in 0..<w { out[row + x] = idx[y * w + x] }
                            } else {
                                for x in 0..<w {
                                    let shift = (perByte - 1 - x % perByte) * depth
                                    out[row + x / perByte] |= idx[y * w + x] << shift
                                }
                            }
                        }
                    }
                }
                self.rows = rows
                return
            }
            let opaque = bitmap.pixels.allSatisfy { $0 & 0xFF == 0xFF }
            colorType = opaque ? 2 : 6
            let bpp = opaque ? 3 : 4
            rows = Prepared.filtered(bitmap.pixels, width: w, height: h, bpp: bpp)
        }

        /// The palette and per-pixel indices, or nil above 256 colours.
        /// Colours with transparency come first (see tRNS).
        static func paletteOf(_ pixels: [UInt32]) -> ([UInt32], [UInt8])? {
            guard !pixels.isEmpty else { return nil }
            let size = 1024
            var keys = [UInt32](repeating: 0, count: size)
            var slots = [Int16](repeating: -1, count: size)
            var colors = [UInt32]()
            var indices = [UInt8](repeating: 0, count: pixels.count)
            var last: UInt32 = pixels[0] &+ 1
            var lastIndex: UInt8 = 0
            let ok = pixels.withUnsafeBufferPointer { px -> Bool in
                indices.withUnsafeMutableBufferPointer { out -> Bool in
                    for i in 0..<px.count {
                        let p = px[i]
                        if p == last { out[i] = lastIndex; continue }
                        var h = Int((p &* 0x9E37_79B1) >> 22)
                        while true {
                            let s = slots[h]
                            if s < 0 {
                                if colors.count == 256 { return false }
                                slots[h] = Int16(colors.count)
                                keys[h] = p
                                colors.append(p)
                                lastIndex = UInt8(colors.count - 1)
                                break
                            }
                            if keys[h] == p { lastIndex = UInt8(s); break }
                            h = (h + 1) & (size - 1)
                        }
                        last = p
                        out[i] = lastIndex
                    }
                    return true
                }
            }
            guard ok else { return nil }
            // Transparent colours first, so the tRNS chunk can stop early.
            let order = colors.indices.sorted { a, b in
                let ta = colors[a] & 0xFF != 0xFF, tb = colors[b] & 0xFF != 0xFF
                return ta != tb ? ta : a < b
            }
            if order != Array(colors.indices) {
                var remap = [UInt8](repeating: 0, count: colors.count)
                for (new, old) in order.enumerated() { remap[old] = UInt8(new) }
                for i in 0..<indices.count { indices[i] = remap[Int(indices[i])] }
                colors = order.map { colors[$0] }
            }
            return (colors, indices)
        }

        /// RGB or RGBA scanlines, each with the filter that gives the
        /// smallest sum of absolute values (the libpng heuristic).
        static func filtered(_ pixels: [UInt32], width w: Int, height h: Int, bpp: Int) -> [UInt8] {
            let stride = w * bpp
            var raw = [UInt8](repeating: 0, count: h * stride)
            raw.withUnsafeMutableBufferPointer { r in
                pixels.withUnsafeBufferPointer { px in
                    var o = 0
                    for i in 0..<px.count {
                        let p = px[i]
                        r[o] = UInt8(p >> 24)
                        r[o + 1] = UInt8((p >> 16) & 0xFF)
                        r[o + 2] = UInt8((p >> 8) & 0xFF)
                        if bpp == 4 { r[o + 3] = UInt8(p & 0xFF) }
                        o += bpp
                    }
                }
            }
            var out = [UInt8](repeating: 0, count: h * (stride + 1))
            var candidates = [[UInt8]](repeating: [UInt8](repeating: 0, count: stride), count: 5)
            let zero = [UInt8](repeating: 0, count: stride)
            raw.withUnsafeBufferPointer { r in
                for y in 0..<h {
                    let cur = r.baseAddress! + y * stride
                    var best = 0, bestScore = Int.max
                    zero.withUnsafeBufferPointer { z in
                        let up = y > 0 ? r.baseAddress! + (y - 1) * stride : z.baseAddress!
                        for f in 0..<5 {
                            var score = 0
                            candidates[f].withUnsafeMutableBufferPointer { c in
                                for x in 0..<stride {
                                    let a = x >= bpp ? Int(cur[x - bpp]) : 0
                                    let b = Int(up[x])
                                    let cc = x >= bpp ? Int(up[x - bpp]) : 0
                                    let pred: Int
                                    switch f {
                                    case 0: pred = 0
                                    case 1: pred = a
                                    case 2: pred = b
                                    case 3: pred = (a + b) >> 1
                                    default:
                                        let p = a + b - cc
                                        let pa = abs(p - a), pb = abs(p - b), pc = abs(p - cc)
                                        pred = pa <= pb && pa <= pc ? a : pb <= pc ? b : cc
                                    }
                                    let v = UInt8(truncatingIfNeeded: Int(cur[x]) - pred)
                                    c[x] = v
                                    score += v < 128 ? Int(v) : 256 - Int(v)
                                }
                            }
                            if score < bestScore { bestScore = score; best = f }
                            if score == 0 { break }
                        }
                    }
                    let row = y * (stride + 1)
                    out[row] = UInt8(best)
                    out.replaceSubrange(row + 1..<row + 1 + stride, with: candidates[best])
                }
            }
            return out
        }
    }
}

// MARK: - zlib and deflate

/// Raw DEFLATE streams (RFC 1951, no zlib header or checksum) from the same
/// encoder, for hosts without a system zlib to make them with.
public enum RawDeflate {
    /// `bytes` as one complete raw DEFLATE stream whose matches reach back at
    /// most `1 << windowBits` bytes. `level` 0 stores, 1...3 favour speed,
    /// higher levels search longer chains with lazy matching.
    public static func compress(_ bytes: [UInt8], level: Int = 9, windowBits: Int = 15) -> [UInt8] {
        let reach = 1 << min(max(windowBits, 8), 15)
        var w = Deflate.BitWriter()
        switch level {
        case ...0:
            Deflate.writeStored(&w, bytes, 0, bytes.count, final: true)
        case 1...3:
            Deflate.LZ77.run(bytes, Deflate.Settings(chain: 8, nice: 64, lazy: false, reach: reach), &w)
        case 4...6:
            Deflate.LZ77.run(bytes, Deflate.Settings(chain: 64, nice: 160, lazy: true, reach: reach), &w)
        default:
            Deflate.LZ77.run(bytes, Deflate.Settings(chain: 512, nice: 258, lazy: true, reach: reach), &w)
        }
        return w.finish()
    }
}

/// A zlib stream (RFC 1950) around raw deflate (RFC 1951).
enum Zlib {
    static func compress(_ data: [UInt8], _ level: PNG.Compression) -> [UInt8] {
        var out: [UInt8] = level == .none ? [0x78, 0x01] : [0x78, 0x9C]
        out += Deflate.compress(data, level)
        let a = adler32(data)
        out += [UInt8(a >> 24), UInt8((a >> 16) & 0xFF), UInt8((a >> 8) & 0xFF), UInt8(a & 0xFF)]
        return out
    }

    static func adler32(_ data: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        data.withUnsafeBufferPointer { p in
            var i = 0
            while i < p.count {
                // 5552 is the most bytes that cannot overflow b before the modulo.
                let end = min(p.count, i + 5552)
                while i < end {
                    a &+= UInt32(p[i])
                    b &+= a
                    i += 1
                }
                a %= 65_521
                b %= 65_521
            }
        }
        return b << 16 | a
    }
}

enum Deflate {
    struct Settings {
        var chain: Int
        var nice: Int
        var lazy: Bool
        /// The farthest back a match may reach (at most `LZ77.window`).
        var reach = LZ77.window
    }

    static func compress(_ data: [UInt8], _ level: PNG.Compression) -> [UInt8] {
        var w = BitWriter()
        switch level {
        case .none:
            writeStored(&w, data, 0, data.count, final: true)
            return w.finish()
        case .fast:
            LZ77.run(data, Settings(chain: 8, nice: 64, lazy: false), &w)
        case .best:
            LZ77.run(data, Settings(chain: 64, nice: 160, lazy: true), &w)
        }
        return w.finish()
    }

    // Length and distance code tables (RFC 1951, 3.2.5).
    static let lengthBase: [Int] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lengthExtra: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let distBase: [Int] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    static let distExtra: [Int] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    /// Length 3...258 to its code index 0...28.
    static let lengthCode: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 259)
        for code in 0..<29 {
            let start = lengthBase[code]
            let end = code == 28 ? 258 : lengthBase[code + 1] - 1
            for len in start...end { t[len] = UInt8(code) }
        }
        t[258] = 28
        return t
    }()

    /// Distance 1...32768 to its code index 0...29, via (d-1) for d <= 256
    /// and 256 + ((d-1) >> 7) above.
    static let distCodeTable: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 512)
        for code in 0..<30 {
            let start = distBase[code]
            let end = code == 29 ? 32768 : distBase[code + 1] - 1
            for d in start...end {
                if d <= 256 { t[d - 1] = UInt8(code) } else { t[256 + ((d - 1) >> 7)] = UInt8(code) }
            }
        }
        return t
    }()

    @inline(__always) static func distCode(_ d: Int) -> Int {
        Int(d <= 256 ? distCodeTable[d - 1] : distCodeTable[256 + ((d - 1) >> 7)])
    }

    static let fixedLitLengths: [UInt8] = (0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 }
    static let fixedDistLengths = [UInt8](repeating: 5, count: 30)

    /// The LZ77 pass: matches over hash chains, flushed as Huffman blocks
    /// of `blockTokens` tokens. A token is a literal byte (< 256) or
    /// `length << 16 | distance`.
    enum LZ77 {
        static let window = 1 << 15
        static let hashBits = 15
        static let blockTokens = 1 << 15

        static func run(_ data: [UInt8], _ settings: Settings, _ w: inout BitWriter) {
            let n = data.count
            var tokens = [UInt32]()
            tokens.reserveCapacity(blockTokens + 2)
            var blockStart = 0
            if n == 0 {
                Deflate.writeBlock(&w, [], data, 0, 0, final: true)
                return
            }
            var head = [Int32](repeating: -1, count: 1 << hashBits)
            var prev = [Int32](repeating: -1, count: window)
            let mask = window - 1
            let chainLimit = settings.chain, nice = settings.nice, lazy = settings.lazy
            let reach = min(settings.reach, window)

            /// Adds a token; `end` is the input position after it.
            func emit(_ token: UInt32, upTo end: Int) {
                tokens.append(token)
                if tokens.count >= blockTokens, end < n {
                    Deflate.writeBlock(&w, tokens, data, blockStart, end, final: false)
                    tokens.removeAll(keepingCapacity: true)
                    blockStart = end
                }
            }

            data.withUnsafeBufferPointer { dp in
                let d = dp.baseAddress!
                head.withUnsafeMutableBufferPointer { headp in
                    prev.withUnsafeMutableBufferPointer { prevp in
                        @inline(__always) func hash(_ i: Int) -> Int {
                            let v = UInt32(d[i]) << 16 | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2])
                            return Int((v &* 2_654_435_761) >> UInt32(32 - hashBits))
                        }
                        @inline(__always) func insert(_ i: Int) {
                            guard i + 3 <= n else { return }
                            let h = hash(i)
                            prevp[i & mask] = headp[h]
                            headp[h] = Int32(i)
                        }
                        @inline(__always) func find(_ i: Int) -> (Int, Int) {
                            let maxLen = min(258, n - i)
                            guard maxLen >= 3 else { return (0, 0) }
                            var cand = Int(headp[hash(i)])
                            var best = 2, bestDist = 0, chain = chainLimit
                            while cand >= 0, i - cand <= reach, chain > 0 {
                                if d[cand + best] == d[i + best], d[cand] == d[i], d[cand + 1] == d[i + 1] {
                                    var l = 2
                                    while l < maxLen, d[cand + l] == d[i + l] { l += 1 }
                                    if l > best {
                                        best = l
                                        bestDist = i - cand
                                        if l >= nice || l == maxLen { break }
                                    }
                                }
                                cand = Int(prevp[cand & mask])
                                chain -= 1
                            }
                            return best >= 3 ? (best, bestDist) : (0, 0)
                        }

                        var i = 0
                        var havePrev = false, prevLen = 0, prevDist = 0
                        while i < n {
                            let (len, dist) = find(i)
                            insert(i)
                            if lazy && havePrev {
                                if len > prevLen {
                                    // A longer match one byte on: the previous byte goes out as a literal.
                                    emit(UInt32(d[i - 1]), upTo: i)
                                    prevLen = len
                                    prevDist = dist
                                    i += 1
                                } else {
                                    let end = i - 1 + prevLen
                                    emit(UInt32(prevLen) << 16 | UInt32(prevDist), upTo: end)
                                    for p in (i + 1)..<end { insert(p) }
                                    i = end
                                    havePrev = false
                                }
                            } else if len >= 3 {
                                if lazy && len < 32 {
                                    havePrev = true
                                    prevLen = len
                                    prevDist = dist
                                    i += 1
                                } else {
                                    emit(UInt32(len) << 16 | UInt32(dist), upTo: i + len)
                                    for p in (i + 1)..<(i + len) { insert(p) }
                                    i += len
                                }
                            } else {
                                emit(UInt32(d[i]), upTo: i + 1)
                                i += 1
                            }
                        }
                    }
                }
            }
            Deflate.writeBlock(&w, tokens, data, blockStart, n, final: true)
        }
    }

    /// Writes one block of tokens as stored, fixed or dynamic Huffman,
    /// whichever is smallest. `data[start..<end]` is the input it covers.
    static func writeBlock(_ w: inout BitWriter, _ tokens: [UInt32], _ data: [UInt8], _ start: Int, _ end: Int, final: Bool) {
        var litFreq = [Int](repeating: 0, count: 286)
        var distFreq = [Int](repeating: 0, count: 30)
        var extraBits = 0
        for t in tokens {
            if t < 256 {
                litFreq[Int(t)] += 1
            } else {
                let lc = Int(lengthCode[Int(t >> 16)])
                let dc = distCode(Int(t & 0xFFFF))
                litFreq[257 + lc] += 1
                distFreq[dc] += 1
                extraBits += lengthExtra[lc] + distExtra[dc]
            }
        }
        litFreq[256] = 1

        let litLens = codeLengths(litFreq, limit: 15)
        let distLens = codeLengths(distFreq, limit: 15)
        let header = DynamicHeader(litLens, distLens)

        func cost(_ ll: [UInt8], _ dl: [UInt8]) -> Int {
            var bits = extraBits
            for i in 0..<286 where litFreq[i] > 0 { bits += litFreq[i] * Int(ll[i]) }
            for i in 0..<30 where distFreq[i] > 0 { bits += distFreq[i] * Int(dl[i]) }
            return bits
        }
        let dynamicBits = 3 + header.bits + cost(litLens, distLens)
        let fixedBits = 3 + cost(fixedLitLengths, fixedDistLengths)
        let storedBits = (end - start) * 8 + ((end - start) / 65_535 + 1) * 40 + 7

        if storedBits < min(dynamicBits, fixedBits) {
            writeStored(&w, data, start, end, final: final)
            return
        }
        w.put(final ? 1 : 0, 1)
        let ll: [UInt8], dl: [UInt8]
        if fixedBits <= dynamicBits {
            w.put(1, 2)
            ll = fixedLitLengths
            dl = fixedDistLengths
        } else {
            w.put(2, 2)
            header.write(&w)
            ll = litLens
            dl = distLens
        }
        let lc = canonicalCodes(ll), dc = canonicalCodes(dl)
        for t in tokens {
            if t < 256 {
                w.put(UInt32(lc[Int(t)]), Int(ll[Int(t)]))
            } else {
                let len = Int(t >> 16), dist = Int(t & 0xFFFF)
                let l = Int(lengthCode[len])
                w.put(UInt32(lc[257 + l]), Int(ll[257 + l]))
                if lengthExtra[l] > 0 { w.put(UInt32(len - lengthBase[l]), lengthExtra[l]) }
                let dcode = distCode(dist)
                w.put(UInt32(dc[dcode]), Int(dl[dcode]))
                if distExtra[dcode] > 0 { w.put(UInt32(dist - distBase[dcode]), distExtra[dcode]) }
            }
        }
        w.put(UInt32(lc[256]), Int(ll[256]))
    }

    static func writeStored(_ w: inout BitWriter, _ data: [UInt8], _ start: Int, _ end: Int, final: Bool) {
        var offset = start
        repeat {
            let count = min(65_535, end - offset)
            let last = offset + count >= end
            w.put(final && last ? 1 : 0, 1)
            w.put(0, 2)
            w.align()
            w.putBytes([UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8((~count >> 8) & 0xFF)])
            w.putBytes(data[offset..<offset + count])
            offset += count
        } while offset < end
    }

    /// The code-length part of a dynamic block header.
    struct DynamicHeader {
        static let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
        var hlit: Int, hdist: Int, hclen: Int
        /// (symbol, extra value, extra bit count) for the run-length coded lengths.
        var symbols: [(Int, Int, Int)] = []
        var clLens: [UInt8]
        var bits: Int

        init(_ litLens: [UInt8], _ distLens: [UInt8]) {
            hlit = max(257, (litLens.lastIndex { $0 != 0 } ?? 0) + 1)
            hdist = max(1, (distLens.lastIndex { $0 != 0 } ?? 0) + 1)
            let all = Array(litLens[0..<hlit]) + Array(distLens[0..<hdist])
            var i = 0
            var syms: [(Int, Int, Int)] = []
            while i < all.count {
                let v = all[i]
                var run = 1
                while i + run < all.count, all[i + run] == v { run += 1 }
                i += run
                if v == 0 {
                    while run >= 11 { let k = min(run, 138); syms.append((18, k - 11, 7)); run -= k }
                    if run >= 3 { syms.append((17, run - 3, 3)); run = 0 }
                    while run > 0 { syms.append((0, 0, 0)); run -= 1 }
                } else {
                    syms.append((Int(v), 0, 0))
                    run -= 1
                    while run >= 3 { let k = min(run, 6); syms.append((16, k - 3, 2)); run -= k }
                    while run > 0 { syms.append((Int(v), 0, 0)); run -= 1 }
                }
            }
            symbols = syms
            var freq = [Int](repeating: 0, count: 19)
            for s in syms { freq[s.0] += 1 }
            clLens = Deflate.codeLengths(freq, limit: 7)
            var n = 19
            while n > 4, clLens[DynamicHeader.order[n - 1]] == 0 { n -= 1 }
            hclen = n
            var b = 5 + 5 + 4 + 3 * hclen
            for s in syms { b += Int(clLens[s.0]) + s.2 }
            bits = b
        }

        func write(_ w: inout BitWriter) {
            w.put(UInt32(hlit - 257), 5)
            w.put(UInt32(hdist - 1), 5)
            w.put(UInt32(hclen - 4), 4)
            for k in 0..<hclen { w.put(UInt32(clLens[DynamicHeader.order[k]]), 3) }
            let codes = Deflate.canonicalCodes(clLens)
            for s in symbols {
                w.put(UInt32(codes[s.0]), Int(clLens[s.0]))
                if s.2 > 0 { w.put(UInt32(s.1), s.2) }
            }
        }
    }

    /// Huffman code lengths for `freq`, none longer than `limit`. Unused
    /// symbols get 0. Fewer than two used symbols are padded to two so the
    /// code is always complete (strict decoders reject incomplete codes).
    static func codeLengths(_ freq: [Int], limit: Int) -> [UInt8] {
        var used = freq.indices.filter { freq[$0] > 0 }
        var weights = freq
        if used.count < 2 {
            for s in 0..<freq.count where !used.contains(s) {
                weights[s] = 1
                used.append(s)
                if used.count == 2 { break }
            }
            used.sort()
        }
        let n = used.count
        // Two-queue Huffman: leaves sorted by weight, internal nodes in creation order.
        let leaves = used.sorted { weights[$0] != weights[$1] ? weights[$0] < weights[$1] : $0 < $1 }
        var nodeWeight = leaves.map { weights[$0] }
        var parent = [Int](repeating: -1, count: 2 * n - 1)
        nodeWeight.reserveCapacity(2 * n - 1)
        var qa = 0, qb = n
        func take() -> Int {
            if qa < n && (qb >= nodeWeight.count || nodeWeight[qa] <= nodeWeight[qb]) {
                qa += 1
                return qa - 1
            }
            qb += 1
            return qb - 1
        }
        for _ in 0..<(n - 1) {
            let a = take(), b = take()
            let id = nodeWeight.count
            nodeWeight.append(nodeWeight[a] + nodeWeight[b])
            parent[a] = id
            parent[b] = id
        }
        var depth = [Int](repeating: 0, count: 2 * n - 1)
        for id in stride(from: 2 * n - 3, through: 0, by: -1) { depth[id] = depth[parent[id]] + 1 }
        var count = [Int](repeating: 0, count: max(limit, depth.max() ?? 0) + 1)
        for i in 0..<n { count[depth[i]] += 1 }
        // Too deep: move leaves up (the JPEG Annex K.3 adjustment), which keeps the code complete.
        var maxLen = count.count - 1
        while maxLen > limit {
            while count[maxLen] > 0 {
                var j = maxLen - 2
                while count[j] == 0 { j -= 1 }
                count[maxLen] -= 2
                count[maxLen - 1] += 1
                count[j + 1] += 2
                count[j] -= 1
            }
            maxLen -= 1
        }
        // Longest codes to the rarest symbols (`leaves` is rarest first).
        var lengths = [UInt8](repeating: 0, count: freq.count)
        var k = 0
        for len in stride(from: limit, through: 1, by: -1) {
            for _ in 0..<count[len] {
                lengths[leaves[k]] = UInt8(len)
                k += 1
            }
        }
        return lengths
    }

    /// Canonical codes for `lengths`, bit-reversed for LSB-first output.
    static func canonicalCodes(_ lengths: [UInt8]) -> [UInt16] {
        var count = [Int](repeating: 0, count: 16)
        for l in lengths where l > 0 { count[Int(l)] += 1 }
        var next = [Int](repeating: 0, count: 16)
        var code = 0
        for bits in 1..<16 {
            code = (code + count[bits - 1]) << 1
            next[bits] = code
        }
        var codes = [UInt16](repeating: 0, count: lengths.count)
        for (sym, l) in lengths.enumerated() where l > 0 {
            var c = next[Int(l)]
            next[Int(l)] += 1
            var r = 0
            for _ in 0..<Int(l) { r = (r << 1) | (c & 1); c >>= 1 }
            codes[sym] = UInt16(r)
        }
        return codes
    }

    struct BitWriter {
        var out: [UInt8] = []
        var acc: UInt64 = 0
        var count = 0

        @inline(__always) mutating func put(_ value: UInt32, _ bits: Int) {
            acc |= UInt64(value) << UInt64(count)
            count += bits
            if count >= 32 {
                out.append(UInt8(truncatingIfNeeded: acc))
                out.append(UInt8(truncatingIfNeeded: acc >> 8))
                out.append(UInt8(truncatingIfNeeded: acc >> 16))
                out.append(UInt8(truncatingIfNeeded: acc >> 24))
                acc >>= 32
                count -= 32
            }
        }

        mutating func align() {
            while count > 0 {
                out.append(UInt8(truncatingIfNeeded: acc))
                acc >>= 8
                count = max(0, count - 8)
            }
            acc = 0
        }

        mutating func putBytes<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
            precondition(count == 0)
            out.append(contentsOf: bytes)
        }

        mutating func finish() -> [UInt8] {
            align()
            return out
        }
    }
}
