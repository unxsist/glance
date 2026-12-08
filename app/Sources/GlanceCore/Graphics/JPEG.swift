import Foundation

/// Baseline JPEG for the board link (docs/protocol.md, section 4, encoding
/// `JPEG`) and for checking against other codecs: an encoder, a decoder that
/// gives exactly the pixels the firmware's decoder gives
/// (`firmware/lib/glance_proto/src/glance_jpeg.c`), and JFIF files in and out.
///
/// The link form of a JPEG rectangle is three header bytes (`mode`, luma
/// quality, chroma quality) and one baseline scan with the standard tables of
/// ITU T.81 Annex K, so both ends derive every table from three bytes.
public enum JPEG {
    /// Chroma sampling.
    public enum Mode: UInt8, Sendable, CaseIterable {
        /// Chroma at half resolution both ways: 16x16 pixels per MCU.
        case subsampled = 0
        /// Chroma at full resolution: 8x8 pixels per MCU. Sharper coloured
        /// edges (text), about a third more bytes.
        case full = 1

        /// MCU edge in pixels.
        public var mcu: Int { self == .subsampled ? 16 : 8 }
        var blocksPerMCU: Int { self == .subsampled ? 6 : 3 }
    }

    /// Header bytes before the scan in a DRAW: mode, luma and chroma quality.
    public static let wireHeader = 3
    /// The most pixels one JPEG DRAW may cover: the board decodes a whole
    /// DRAW into a buffer before it touches the panel.
    public static let maxWirePixels = 16384

    /// Zigzag index to natural (row-major) index.
    public static let zigzag: [Int] = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48,
        41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23,
        30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
    ]

    /// Annex K.1 tables, natural order.
    public static let lumaQuant: [UInt8] = [
        16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55,
        14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
        18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
        49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99,
    ]
    public static let chromaQuant: [UInt8] = [
        17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99,
        24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
    ] + [UInt8](repeating: 99, count: 32)

    /// IJG quality scaling (as libjpeg's `jpeg_set_quality`), in zigzag order.
    public static func quantTable(_ base: [UInt8], quality: Int) -> [Int] {
        let q = max(1, min(100, quality))
        let scale = q < 50 ? 5000 / q : 200 - q * 2
        return (0..<64).map { i in max(1, min(255, (Int(base[zigzag[i]]) * scale + 50) / 100)) }
    }

    /// A Huffman table as DHT stores it: codes per length, then symbols.
    public struct HuffmanSpec: Equatable, Sendable {
        public var bits: [UInt8]
        public var values: [UInt8]
        public init(bits: [UInt8], values: [UInt8]) {
            self.bits = bits
            self.values = values
        }
    }

    // Annex K.3.
    public static let dcLuma = HuffmanSpec(bits: [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0], values: Array(0...11))
    public static let dcChroma = HuffmanSpec(bits: [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0], values: Array(0...11))
    public static let acLuma = HuffmanSpec(bits: [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d], values: [
        0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07, 0x22, 0x71,
        0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0, 0x24, 0x33, 0x62, 0x72,
        0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x34, 0x35, 0x36, 0x37,
        0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59,
        0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83,
        0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3,
        0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
        0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
        0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
    ])
    public static let acChroma = HuffmanSpec(bits: [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77], values: [
        0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71, 0x13, 0x22,
        0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0, 0x15, 0x62, 0x72, 0xd1,
        0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x35, 0x36,
        0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58,
        0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a,
        0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a,
        0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba,
        0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
        0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
    ])

    /// The data of a JPEG DRAW: header and scan.
    public static func wire(mode: Mode, lumaQuality: Int, chromaQuality: Int, scan: [UInt8]) -> [UInt8] {
        [mode.rawValue, UInt8(max(1, min(100, lumaQuality))), UInt8(max(1, min(100, chromaQuality)))] + scan
    }

    /// A complete baseline JFIF file around a scan in the link form, so any
    /// JPEG decoder can check what the board would be sent.
    public static func jfif(width: Int, height: Int, mode: Mode, lumaQuality: Int, chromaQuality: Int, scan: [UInt8]) -> [UInt8] {
        var o: [UInt8] = [0xFF, 0xD8]
        func segment(_ marker: UInt8, _ body: [UInt8]) {
            o += [0xFF, marker, UInt8((body.count + 2) >> 8), UInt8((body.count + 2) & 0xFF)] + body
        }
        segment(0xE0, Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0])
        for (id, base, q) in [(UInt8(0), lumaQuant, lumaQuality), (1, chromaQuant, chromaQuality)] {
            segment(0xDB, [id] + quantTable(base, quality: q).map { UInt8($0) })
        }
        let hv: UInt8 = mode == .subsampled ? 0x22 : 0x11
        segment(0xC0, [8, UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8), UInt8(width & 0xFF), 3,
                       1, hv, 0, 2, 0x11, 1, 3, 0x11, 1])
        for (tc, th, spec) in [(0, 0, dcLuma), (1, 0, acLuma), (0, 1, dcChroma), (1, 1, acChroma)] {
            segment(0xC4, [UInt8(tc << 4 | th)] + spec.bits + spec.values)
        }
        segment(0xDA, [3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0])
        o += scan
        o += [0xFF, 0xD9]
        return o
    }
}

// MARK: - Decoder

/// Decodes baseline scans exactly as the firmware does: same integer IDCT,
/// same colour conversion, same rules for what is malformed. See
/// `glance_jpeg.c`; the two are kept operation for operation alike.
public enum JPEGDecoder {
    /// A Huffman table ready for decoding.
    public struct Table: Sendable {
        var lut = [UInt16](repeating: 0, count: 512)
        var maxcode = [Int](repeating: -1, count: 17)
        var valptr = [Int](repeating: 0, count: 17)
        var mincode = [Int](repeating: 0, count: 17)
        var vals = [UInt8](repeating: 0, count: 256)

        /// Nil for an over-full or malformed spec.
        public init?(_ spec: JPEG.HuffmanSpec) {
            guard spec.bits.count == 16 else { return nil }
            let total = spec.bits.reduce(0) { $0 + Int($1) }
            guard total > 0, total <= 256, total <= spec.values.count else { return nil }
            for i in 0..<total { vals[i] = spec.values[i] }
            var code = 0, k = 0
            for l in 1...16 {
                let n = Int(spec.bits[l - 1])
                valptr[l] = k
                mincode[l] = code
                if n == 0 {
                    maxcode[l] = -1
                } else {
                    for _ in 0..<n {
                        guard code < 1 << l else { return nil }
                        if l <= 9 {
                            let shift = 9 - l
                            for j in 0..<(1 << shift) { lut[(code << shift) | j] = UInt16(l << 8) | UInt16(vals[k]) }
                        }
                        k += 1
                        code += 1
                    }
                    maxcode[l] = code - 1
                }
                code <<= 1
            }
        }
    }

    /// One baseline scan: Y, Cb, Cr interleaved, no restart markers.
    public struct Image {
        public var width: Int, height: Int
        public var mode: JPEG.Mode
        /// Two tables (luma, chroma) in zigzag order.
        public var quant: [[Int]]
        /// Quant table per component.
        public var componentQuant: [Int] = [0, 1, 1]
        public var dc: [Table], ac: [Table]
        public var scan: [UInt8]
    }

    static let standardTables: (dcY: Table, acY: Table, dcC: Table, acC: Table) = (
        Table(JPEG.dcLuma)!, Table(JPEG.acLuma)!, Table(JPEG.dcChroma)!, Table(JPEG.acChroma)!
    )

    /// Decodes the data of a JPEG DRAW of `width` x `height` into RGB565
    /// pixels (row-major). Nil when the firmware would refuse it.
    public static func decodeWire<C: Collection>(_ data: C, width: Int, height: Int) -> [UInt16]? where C.Element == UInt8 {
        let bytes = Array(data)
        guard wireCheck(bytes, width: width, height: height), let mode = JPEG.Mode(rawValue: bytes[0]) else { return nil }
        let t = standardTables
        let image = Image(width: width, height: height, mode: mode,
                          quant: [JPEG.quantTable(JPEG.lumaQuant, quality: Int(bytes[1])),
                                  JPEG.quantTable(JPEG.chromaQuant, quality: Int(bytes[2]))],
                          dc: [t.dcY, t.dcC, t.dcC], ac: [t.acY, t.acC, t.acC],
                          scan: Array(bytes[JPEG.wireHeader...]))
        return decode(image)
    }

    /// What can be checked without decoding (as `gj_wire_check`).
    public static func wireCheck(_ data: [UInt8], width: Int, height: Int) -> Bool {
        guard data.count >= JPEG.wireHeader, width > 0, height > 0, width * height <= JPEG.maxWirePixels else { return false }
        return data[0] <= 1 && (1...100).contains(data[1]) && (1...100).contains(data[2])
    }

    /// Decodes a scan into RGB565 pixels, or nil if it is malformed.
    public static func decode(_ img: Image) -> [UInt16]? {
        var rgb = [UInt16](repeating: 0, count: img.width * img.height)
        let ok = rgb.withUnsafeMutableBufferPointer { out in
            decode(img) { i, r, g, b in
                out[i] = UInt16(r & 0xF8) << 8 | UInt16(g & 0xFC) << 3 | UInt16(b >> 3)
            }
        }
        return ok ? rgb : nil
    }

    /// Decodes a scan into an opaque bitmap with the full 8-bit colour.
    public static func decodeBitmap(_ img: Image) -> Bitmap? {
        // The size comes from the file: a few hundred bytes can claim
        // 65535 x 65535, which would ask for 17 GB before decoding anything.
        guard img.width > 0, img.height > 0, img.width * img.height <= maxFilePixels else { return nil }
        var px = [UInt32](repeating: 0, count: img.width * img.height)
        let ok = px.withUnsafeMutableBufferPointer { out in
            decode(img) { i, r, g, b in out[i] = UInt32(r) << 24 | UInt32(g) << 16 | UInt32(b) << 8 | 0xFF }
        }
        return ok ? Bitmap(width: img.width, height: img.height, pixels: px) : nil
    }

    /// The largest picture `decodeFile` decodes (36 megapixels, 144 MB).
    public static let maxFilePixels = 6000 * 6000

    /// The size a JPEG file declares in its frame header (any SOF marker),
    /// without decoding it, or nil when there is none.
    public static func declaredSize(_ file: [UInt8]) -> (width: Int, height: Int)? {
        guard file.count > 4, file[0] == 0xFF, file[1] == 0xD8 else { return nil }
        var i = 2
        while i + 9 < file.count {
            guard file[i] == 0xFF else { i += 1; continue }
            let marker = file[i + 1]
            if marker == 0xFF || marker == 0x01 || (0xD0...0xD8).contains(marker) { i += 2; continue }
            let length = Int(file[i + 2]) << 8 | Int(file[i + 3])
            if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
                return (Int(file[i + 7]) << 8 | Int(file[i + 8]), Int(file[i + 5]) << 8 | Int(file[i + 6]))
            }
            if marker == 0xDA || length < 2 { return nil }
            i += 2 + length
        }
        return nil
    }

    /// Decodes a baseline JFIF file of the kind `Image` describes.
    public static func decodeFile(_ file: [UInt8]) -> Bitmap? {
        parseJFIF(file).flatMap(decodeBitmap)
    }

    private struct Bits {
        var data: UnsafeBufferPointer<UInt8>
        var p = 0
        var acc: UInt32 = 0
        var nbits = 0
        var used = 0

        @inline(__always) mutating func fill() {
            while nbits <= 24 {
                var byte: UInt32 = 0
                if p < data.count {
                    byte = UInt32(data[p])
                    p += 1
                    if byte == 0xFF { p += 1 }
                }
                acc |= byte << UInt32(24 - nbits)
                nbits += 8
            }
        }

        @inline(__always) mutating func take(_ n: Int) -> UInt32 {
            if n == 0 { return 0 }
            fill()
            let v = acc >> UInt32(32 - n)
            acc <<= UInt32(n)
            nbits -= n
            used += n
            return v
        }

        @inline(__always) mutating func huffman(_ t: Table) -> Int {
            fill()
            let e = t.lut[Int(acc >> 23)]
            if e != 0 {
                let len = Int(e >> 8)
                acc <<= UInt32(len)
                nbits -= len
                used += len
                return Int(e & 0xFF)
            }
            let code16 = Int(acc >> 16)
            for l in 10...16 {
                let code = code16 >> (16 - l)
                if code <= t.maxcode[l] {
                    acc <<= UInt32(l)
                    nbits -= l
                    used += l
                    return Int(t.vals[t.valptr[l] + code - t.mincode[l]])
                }
            }
            return -1
        }
    }

    @inline(__always) static func extend(_ v: UInt32, _ s: Int) -> Int {
        s == 0 ? 0 : (v < 1 << UInt32(s - 1) ? Int(v) - (1 << s) + 1 : Int(v))
    }

    @inline(__always) static func clampCoef(_ v: Int) -> Int { v < -2048 ? -2048 : v > 2047 ? 2047 : v }
    @inline(__always) static func clamp8(_ v: Int) -> Int { v < 0 ? 0 : v > 255 ? 255 : v }

    /// Validates 0xFF stuffing; the number of data bytes, or nil.
    static func prescan(_ p: [UInt8]) -> Int? {
        var n = 0, i = 0
        while i < p.count {
            if p[i] == 0xFF {
                guard i + 1 < p.count, p[i + 1] == 0 else { return nil }
                i += 1
            }
            i += 1
            n += 1
        }
        return n
    }

    /// The decoding loop; `put(index, r, g, b)` receives every pixel.
    static func decode(_ img: Image, put: (Int, Int, Int, Int) -> Void) -> Bool {
        guard img.width > 0, img.height > 0, let nbytes = prescan(img.scan) else { return false }
        let totalBits = nbytes * 8
        let mcu = img.mode.mcu
        let cols = (img.width + mcu - 1) / mcu, rows = (img.height + mcu - 1) / mcu
        var pred = [0, 0, 0]
        var coef = [Int](repeating: 0, count: 64)
        var ys = [Int](repeating: 0, count: 256), cbs = [Int](repeating: 0, count: 64), crs = [Int](repeating: 0, count: 64)
        let q = (0..<3).map { img.quant[img.componentQuant[$0] & 1] }
        let w = img.width, h = img.height
        return img.scan.withUnsafeBufferPointer { scan -> Bool in
            var b = Bits(data: scan)

            func block(_ c: Int) -> Bool {
                for i in 0..<64 { coef[i] = 0 }
                let s = b.huffman(img.dc[c])
                guard s >= 0, s <= 11 else { return false }
                let v = pred[c] + extend(b.take(s), s)
                guard v >= -2048, v <= 2047 else { return false }
                pred[c] = v
                let qt = q[c]
                coef[0] = clampCoef(v * qt[0])
                var k = 1
                while k < 64 {
                    let rs = b.huffman(img.ac[c])
                    guard rs >= 0 else { return false }
                    let r = rs >> 4, s = rs & 15
                    if s == 0 {
                        if r != 15 { break }
                        k += 16
                        guard k <= 64 else { return false }
                        continue
                    }
                    k += r
                    guard k <= 63, s <= 10 else { return false }
                    coef[JPEG.zigzag[k]] = clampCoef(extend(b.take(s), s) * qt[k])
                    k += 1
                }
                return true
            }

            for my in 0..<rows {
                for mx in 0..<cols {
                    if img.mode == .subsampled {
                        for i in 0..<4 {
                            guard block(0) else { return false }
                            idct(coef, into: &ys, offset: (i >> 1) * 128 + (i & 1) * 8, stride: 16)
                        }
                    } else {
                        guard block(0) else { return false }
                        idct(coef, into: &ys, offset: 0, stride: 8)
                    }
                    guard block(1) else { return false }
                    idct(coef, into: &cbs, offset: 0, stride: 8)
                    guard block(2) else { return false }
                    idct(coef, into: &crs, offset: 0, stride: 8)
                    if b.used > totalBits + 64 { return false }

                    let x0 = mx * mcu, y0 = my * mcu
                    let pw = min(mcu, w - x0), ph = min(mcu, h - y0)
                    for y in 0..<ph {
                        let row = (y0 + y) * w + x0
                        for x in 0..<pw {
                            let yy: Int, cb: Int, cr: Int
                            if img.mode == .subsampled {
                                yy = ys[y * 16 + x]
                                cb = cbs[(y >> 1) * 8 + (x >> 1)] - 128
                                cr = crs[(y >> 1) * 8 + (x >> 1)] - 128
                            } else {
                                yy = ys[y * 8 + x]
                                cb = cbs[y * 8 + x] - 128
                                cr = crs[y * 8 + x] - 128
                            }
                            put(row + x,
                                clamp8(yy + ((91881 * cr + 32768) >> 16)),
                                clamp8(yy + ((-22554 * cb - 46802 * cr + 32768) >> 16)),
                                clamp8(yy + ((116130 * cb + 32768) >> 16)))
                        }
                    }
                }
            }
            return b.used <= totalBits && (b.used + 7) / 8 == nbytes
        }
    }

    /// The firmware's integer IDCT (stb_image's, after the IJG islow one).
    /// Coefficients in natural order within -2048...2047.
    static func idct(_ d: [Int], into out: inout [Int], offset: Int, stride: Int) {
        var val = [Int](repeating: 0, count: 64)
        @inline(__always) func pass(_ s0: Int, _ s1: Int, _ s2: Int, _ s3: Int, _ s4: Int, _ s5: Int, _ s6: Int, _ s7: Int)
            -> (x0: Int, x1: Int, x2: Int, x3: Int, t0: Int, t1: Int, t2: Int, t3: Int) {
            var p2 = s2, p3 = s6
            var p1 = (p2 + p3) * 2217
            var t2 = p1 + p3 * -7567
            var t3 = p1 + p2 * 3135
            p2 = s0
            p3 = s4
            var t0 = (p2 + p3) * 4096
            var t1 = (p2 - p3) * 4096
            let x0 = t0 + t3, x3 = t0 - t3, x1 = t1 + t2, x2 = t1 - t2
            t0 = s7; t1 = s5; t2 = s3; t3 = s1
            p3 = t0 + t2
            var p4 = t1 + t3
            p1 = t0 + t3
            p2 = t1 + t2
            let p5 = (p3 + p4) * 4816
            t0 = t0 * 1223
            t1 = t1 * 8410
            t2 = t2 * 12586
            t3 = t3 * 6149
            p1 = p5 + p1 * -3685
            p2 = p5 + p2 * -10497
            p3 = p3 * -8034
            p4 = p4 * -1597
            t3 += p1 + p4
            t2 += p2 + p3
            t1 += p2 + p4
            t0 += p1 + p3
            return (x0, x1, x2, x3, t0, t1, t2, t3)
        }
        for i in 0..<8 {
            if d[i + 8] == 0, d[i + 16] == 0, d[i + 24] == 0, d[i + 32] == 0, d[i + 40] == 0, d[i + 48] == 0, d[i + 56] == 0 {
                let dc = d[i] * 4
                for r in 0..<8 { val[i + r * 8] = dc }
            } else {
                let p = pass(d[i], d[i + 8], d[i + 16], d[i + 24], d[i + 32], d[i + 40], d[i + 48], d[i + 56])
                let x0 = p.x0 + 512, x1 = p.x1 + 512, x2 = p.x2 + 512, x3 = p.x3 + 512
                val[i] = (x0 + p.t3) >> 10
                val[i + 56] = (x0 - p.t3) >> 10
                val[i + 8] = (x1 + p.t2) >> 10
                val[i + 48] = (x1 - p.t2) >> 10
                val[i + 16] = (x2 + p.t1) >> 10
                val[i + 40] = (x2 - p.t1) >> 10
                val[i + 24] = (x3 + p.t0) >> 10
                val[i + 32] = (x3 - p.t0) >> 10
            }
        }
        for i in 0..<8 {
            let v = i * 8
            let p = pass(val[v], val[v + 1], val[v + 2], val[v + 3], val[v + 4], val[v + 5], val[v + 6], val[v + 7])
            let bias = 65536 + (128 << 17)
            let x0 = p.x0 + bias, x1 = p.x1 + bias, x2 = p.x2 + bias, x3 = p.x3 + bias
            let o = offset + i * stride
            out[o] = clamp8((x0 + p.t3) >> 17)
            out[o + 7] = clamp8((x0 - p.t3) >> 17)
            out[o + 1] = clamp8((x1 + p.t2) >> 17)
            out[o + 6] = clamp8((x1 - p.t2) >> 17)
            out[o + 2] = clamp8((x2 + p.t1) >> 17)
            out[o + 5] = clamp8((x2 - p.t1) >> 17)
            out[o + 3] = clamp8((x3 + p.t0) >> 17)
            out[o + 4] = clamp8((x3 - p.t0) >> 17)
        }
    }

    /// Parses a baseline JFIF file with three components, Y sampled 2x2 or
    /// 1x1, chroma 1x1, 8-bit tables and no restart interval (as
    /// `gj_parse_jfif`). Nil for anything else.
    public static func parseJFIF(_ f: [UInt8]) -> Image? {
        guard f.count >= 4, f[0] == 0xFF, f[1] == 0xD8 else { return nil }
        var quant = [[Int]?](repeating: nil, count: 4)
        var huff = [Table?](repeating: nil, count: 4) // dc0 dc1 ac0 ac1
        var ids = [-1, -1, -1], compQ = [0, 0, 0]
        var width = 0, height = 0
        var mode: JPEG.Mode?
        var i = 2
        func be16(_ at: Int) -> Int { Int(f[at]) << 8 | Int(f[at + 1]) }
        while i + 4 <= f.count {
            guard f[i] == 0xFF else { return nil }
            let marker = f[i + 1]
            if marker == 0xFF { i += 1; continue }
            let seg = be16(i + 2)
            guard seg >= 2, i + 2 + seg <= f.count else { return nil }
            let s = i + 4, n = seg - 2
            switch marker {
            case 0xDB:
                var k = 0
                while k < n {
                    let pq = f[s + k] >> 4, tq = Int(f[s + k] & 15)
                    guard pq == 0, tq <= 3, k + 65 <= n else { return nil }
                    quant[tq] = (0..<64).map { Int(f[s + k + 1 + $0]) }
                    k += 65
                }
            case 0xC4:
                var k = 0
                while k < n {
                    guard k + 17 <= n else { return nil }
                    let tc = Int(f[s + k] >> 4), th = Int(f[s + k] & 15)
                    guard tc <= 1, th <= 1 else { return nil }
                    let bits = Array(f[(s + k + 1)..<(s + k + 17)])
                    let count = bits.reduce(0) { $0 + Int($1) }
                    guard k + 17 + count <= n else { return nil }
                    guard let t = Table(JPEG.HuffmanSpec(bits: bits, values: Array(f[(s + k + 17)..<(s + k + 17 + count)]))) else { return nil }
                    huff[tc * 2 + th] = t
                    k += 17 + count
                }
            case 0xC0:
                guard n >= 15, f[s] == 8, f[s + 5] == 3 else { return nil }
                height = be16(s + 1)
                width = be16(s + 3)
                for c in 0..<3 {
                    ids[c] = Int(f[s + 6 + c * 3])
                    let hv = f[s + 7 + c * 3]
                    compQ[c] = Int(f[s + 8 + c * 3])
                    guard compQ[c] <= 3 else { return nil }
                    if c == 0 {
                        if hv == 0x22 { mode = .subsampled } else if hv == 0x11 { mode = .full } else { return nil }
                    } else if hv != 0x11 {
                        return nil
                    }
                }
            case 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF:
                return nil
            case 0xDD:
                guard n >= 2, be16(s) == 0 else { return nil }
            case 0xDA:
                guard let mode, n >= 10, f[s] == 3 else { return nil }
                var dc: [Table] = [], ac: [Table] = []
                for c in 0..<3 {
                    guard Int(f[s + 1 + c * 2]) == ids[c] else { return nil }
                    let td = Int(f[s + 2 + c * 2] >> 4), ta = Int(f[s + 2 + c * 2] & 15)
                    guard td <= 1, ta <= 1, let d = huff[td], let a = huff[2 + ta] else { return nil }
                    dc.append(d)
                    ac.append(a)
                }
                var slots: [Int?] = [nil, nil]
                var tables: [[Int]] = [[], []]
                for c in 0..<3 {
                    guard let qt = quant[compQ[c]] else { return nil }
                    let slot = c == 0 ? 0 : 1
                    if let used = slots[slot], used != compQ[c] { return nil }
                    slots[slot] = compQ[c]
                    tables[slot] = qt
                }
                if tables[1].isEmpty { tables[1] = tables[0] }
                let start = i + 2 + seg
                var end = start
                while end + 1 < f.count, !(f[end] == 0xFF && f[end + 1] != 0) { end += 1 }
                if end + 1 >= f.count { end = f.count }
                guard width > 0, height > 0 else { return nil }
                return Image(width: width, height: height, mode: mode, quant: tables, dc: dc, ac: ac, scan: Array(f[start..<end]))
            default:
                break
            }
            i += 2 + seg
        }
        return nil
    }
}

// MARK: - Encoder

/// A baseline JPEG encoder: float DCT, standard tables, IJG quality scaling.
/// `transform` does the expensive part once per rectangle; `scan` then codes
/// any block of whole MCUs, so the frame encoder can cut a picture into
/// independently decodable pieces without transforming it again.
public enum JPEGEncoder {
    /// Quantised coefficients of a picture, MCU by MCU, zigzag order.
    public final class Coefficients {
        public let width: Int, height: Int
        public let mode: JPEG.Mode
        public let lumaQuality: Int, chromaQuality: Int
        public let columns: Int, rows: Int
        /// `blocksPerMCU * 64` values per MCU, MCUs row by row.
        var blocks: [Int16]

        init(width: Int, height: Int, mode: JPEG.Mode, lumaQuality: Int, chromaQuality: Int) {
            self.width = width
            self.height = height
            self.mode = mode
            self.lumaQuality = lumaQuality
            self.chromaQuality = chromaQuality
            columns = (width + mode.mcu - 1) / mode.mcu
            rows = (height + mode.mcu - 1) / mode.mcu
            blocks = [Int16](repeating: 0, count: columns * rows * mode.blocksPerMCU * 64)
        }
    }

    /// DCT basis, `cos((2x + 1) u pi / 16) * c(u) / 2`, indexed `u * 8 + x`.
    static let basis: [Float] = (0..<64).map { i in
        let u = i / 8, x = i % 8
        let c = u == 0 ? Float(1 / 2.0.squareRoot()) : 1
        return c / 2 * Float(cos(Double(2 * x + 1) * Double(u) * Double.pi / 16))
    }

    /// Transforms and quantises the `rect` of `pixels` (packed RGBA, row
    /// length `stride`). Pixels past the rectangle's right and bottom edges
    /// repeat the last column and row, as decoders crop them anyway.
    public static func transform(pixels: [UInt32], stride: Int, rect: Rect, mode: JPEG.Mode,
                                 lumaQuality: Int, chromaQuality: Int) -> Coefficients {
        let c = Coefficients(width: rect.w, height: rect.h, mode: mode, lumaQuality: lumaQuality, chromaQuality: chromaQuality)
        let qy = JPEG.quantTable(JPEG.lumaQuant, quality: lumaQuality).map { 1 / Float($0) }
        let qc = JPEG.quantTable(JPEG.chromaQuant, quality: chromaQuality).map { 1 / Float($0) }
        let mcu = mode.mcu
        // Planes for one MCU: Y at full resolution, chroma averaged when subsampled.
        var yPlane = [Float](repeating: 0, count: mcu * mcu)
        var cbFull = [Float](repeating: 0, count: mcu * mcu), crFull = [Float](repeating: 0, count: mcu * mcu)
        var cb = [Float](repeating: 0, count: 64), cr = [Float](repeating: 0, count: 64)
        var block = [Float](repeating: 0, count: 64)
        var out = 0
        pixels.withUnsafeBufferPointer { px in
            c.blocks.withUnsafeMutableBufferPointer { dst in
                for my in 0..<c.rows {
                    for mx in 0..<c.columns {
                        for y in 0..<mcu {
                            let sy = rect.y + min(my * mcu + y, rect.h - 1)
                            for x in 0..<mcu {
                                let sx = rect.x + min(mx * mcu + x, rect.w - 1)
                                let p = px[sy * stride + sx]
                                let r = Float(p >> 24), g = Float((p >> 16) & 0xFF), b = Float((p >> 8) & 0xFF)
                                let i = y * mcu + x
                                yPlane[i] = 0.299 * r + 0.587 * g + 0.114 * b - 128
                                cbFull[i] = -0.168736 * r - 0.331264 * g + 0.5 * b
                                crFull[i] = 0.5 * r - 0.418688 * g - 0.081312 * b
                            }
                        }
                        if mode == .subsampled {
                            for y in 0..<8 {
                                for x in 0..<8 {
                                    let i = 2 * y * 16 + 2 * x
                                    cb[y * 8 + x] = (cbFull[i] + cbFull[i + 1] + cbFull[i + 16] + cbFull[i + 17]) / 4
                                    cr[y * 8 + x] = (crFull[i] + crFull[i + 1] + crFull[i + 16] + crFull[i + 17]) / 4
                                }
                            }
                            for b in 0..<4 {
                                let ox = (b & 1) * 8, oy = (b >> 1) * 8
                                for y in 0..<8 { for x in 0..<8 { block[y * 8 + x] = yPlane[(oy + y) * 16 + ox + x] } }
                                fdctQuantize(&block, qy, into: dst, at: out)
                                out += 64
                            }
                        } else {
                            for i in 0..<64 { block[i] = yPlane[i] }
                            fdctQuantize(&block, qy, into: dst, at: out)
                            out += 64
                            for i in 0..<64 { cb[i] = cbFull[i]; cr[i] = crFull[i] }
                        }
                        fdctQuantize(&cb, qc, into: dst, at: out)
                        out += 64
                        fdctQuantize(&cr, qc, into: dst, at: out)
                        out += 64
                    }
                }
            }
        }
        return c
    }

    /// Separable float DCT, then division by the quantiser rounded to the
    /// nearest integer; writes zigzag order.
    static func fdctQuantize(_ block: inout [Float], _ reciprocal: [Float], into dst: UnsafeMutableBufferPointer<Int16>, at base: Int) {
        var tmp = [Float](repeating: 0, count: 64)
        basis.withUnsafeBufferPointer { cb in
            // Rows: tmp[y][u] = sum_x block[y][x] * basis[u][x].
            for y in 0..<8 {
                for u in 0..<8 {
                    var s: Float = 0
                    for x in 0..<8 { s += block[y * 8 + x] * cb[u * 8 + x] }
                    tmp[y * 8 + u] = s
                }
            }
            // Columns: F[v][u] = sum_y tmp[y][u] * basis[v][y].
            for v in 0..<8 {
                for u in 0..<8 {
                    var s: Float = 0
                    for y in 0..<8 { s += tmp[y * 8 + u] * cb[v * 8 + y] }
                    block[v * 8 + u] = s
                }
            }
        }
        for k in 0..<64 {
            let q = (block[JPEG.zigzag[k]] * reciprocal[k]).rounded()
            // DC within -1024...1023 keeps every DC difference in category
            // 11 or less; AC within 1023 is category 10 or less (baseline).
            let lo: Float = k == 0 ? -1024 : -1023
            dst[base + k] = Int16(max(lo, min(1023, q)))
        }
    }

    /// Huffman codes per symbol: (code, length).
    struct Codes {
        var code = [UInt32](repeating: 0, count: 256)
        var length = [Int](repeating: 0, count: 256)

        init(_ spec: JPEG.HuffmanSpec) {
            var c: UInt32 = 0, k = 0
            for l in 1...16 {
                for _ in 0..<Int(spec.bits[l - 1]) {
                    code[Int(spec.values[k])] = c
                    length[Int(spec.values[k])] = l
                    c += 1
                    k += 1
                }
                c <<= 1
            }
        }
    }

    static let codes = (dcY: Codes(JPEG.dcLuma), acY: Codes(JPEG.acLuma), dcC: Codes(JPEG.dcChroma), acC: Codes(JPEG.acChroma))

    /// Entropy coder for one scan; MCU rows can be added and taken back.
    public struct ScanWriter {
        public private(set) var bytes: [UInt8] = []
        var acc: UInt32 = 0
        var nbits = 0
        var pred = [0, 0, 0]
        let coefficients: Coefficients
        let columns: Range<Int>

        public init(_ c: Coefficients, columns: Range<Int>? = nil) {
            coefficients = c
            self.columns = columns ?? 0..<c.columns
            bytes.reserveCapacity(4096)
        }

        /// Bytes the scan would take if it ended now (with padding).
        public var size: Int { bytes.count + (nbits > 0 ? 1 : 0) }

        /// A copy of the state, to roll an MCU row back.
        public struct Mark { let count: Int; let acc: UInt32; let nbits: Int; let pred: [Int] }
        public var mark: Mark { Mark(count: bytes.count, acc: acc, nbits: nbits, pred: pred) }
        public mutating func reset(to m: Mark) {
            bytes.removeSubrange(m.count...)
            acc = m.acc
            nbits = m.nbits
            pred = m.pred
        }

        @inline(__always) mutating func put(_ code: UInt32, _ length: Int) {
            guard length > 0 else { return }
            acc = (acc << UInt32(length)) | (code & ((1 << UInt32(length)) - 1))
            nbits += length
            while nbits >= 8 {
                let byte = UInt8((acc >> UInt32(nbits - 8)) & 0xFF)
                bytes.append(byte)
                if byte == 0xFF { bytes.append(0) }
                nbits -= 8
            }
        }

        /// Adds one row of MCUs.
        public mutating func addRow(_ row: Int) {
            let c = coefficients
            let per = c.mode.blocksPerMCU
            for mx in columns {
                let mcuBase = (row * c.columns + mx) * per * 64
                for b in 0..<per {
                    let comp = b < per - 2 ? 0 : b == per - 2 ? 1 : 2
                    encodeBlock(at: mcuBase + b * 64, component: comp)
                }
            }
        }

        mutating func encodeBlock(at base: Int, component comp: Int) {
            let dcCodes = comp == 0 ? JPEGEncoder.codes.dcY : JPEGEncoder.codes.dcC
            let acCodes = comp == 0 ? JPEGEncoder.codes.acY : JPEGEncoder.codes.acC
            let blocks = coefficients.blocks
            let dc = Int(blocks[base])
            let diff = dc - pred[comp]
            pred[comp] = dc
            putValue(diff, dcCodes, run: 0)
            var run = 0
            for k in 1..<64 {
                let v = Int(blocks[base + k])
                if v == 0 { run += 1; continue }
                while run >= 16 {
                    put(acCodes.code[0xF0], acCodes.length[0xF0])
                    run -= 16
                }
                putValue(v, acCodes, run: run)
                run = 0
            }
            if run > 0 { put(acCodes.code[0x00], acCodes.length[0x00]) }
        }

        @inline(__always) mutating func putValue(_ v: Int, _ codes: Codes, run: Int) {
            let mag = abs(v)
            let s = mag == 0 ? 0 : Int.bitWidth - mag.leadingZeroBitCount
            let symbol = run << 4 | s
            put(codes.code[symbol], codes.length[symbol])
            if s > 0 { put(UInt32(truncatingIfNeeded: v < 0 ? v - 1 : v), s) }
        }

        /// The finished scan: the last byte padded with one bits.
        public func finished() -> [UInt8] {
            var w = self
            if w.nbits > 0 { w.put((1 << UInt32(8 - w.nbits)) - 1, 8 - w.nbits) }
            return w.bytes
        }
    }

    /// The whole picture as one scan.
    public static func scan(_ c: Coefficients) -> [UInt8] {
        var w = ScanWriter(c)
        for r in 0..<c.rows { w.addRow(r) }
        return w.finished()
    }

    /// A JFIF file of a bitmap, for looking at and for other decoders.
    public static func jfif(_ bitmap: Bitmap, quality: Int = 80, mode: JPEG.Mode = .subsampled) -> [UInt8] {
        let c = transform(pixels: bitmap.pixels, stride: bitmap.width, rect: Rect(0, 0, bitmap.width, bitmap.height),
                          mode: mode, lumaQuality: quality, chromaQuality: quality)
        return JPEG.jfif(width: bitmap.width, height: bitmap.height, mode: mode, lumaQuality: quality, chromaQuality: quality, scan: scan(c))
    }
}
