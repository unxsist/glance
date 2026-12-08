import Foundation
import XCTest
@testable import GlanceCore

final class JPEGTests: XCTestCase {
    // MARK: Helpers

    /// A deterministic picture with what photos have: smooth gradients, fine
    /// texture, hard edges and saturated colour.
    static func photo(_ w: Int, _ h: Int, seed: UInt64 = 1) -> Bitmap {
        var s = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func noise() -> Int {
            s ^= s >> 12; s ^= s << 25; s ^= s >> 27
            return Int((s &* 2_685_821_657_736_338_717) >> 59) - 16
        }
        let b = Bitmap(width: w, height: h)
        for y in 0..<h {
            for x in 0..<w {
                let fx = Double(x) / Double(max(1, w)), fy = Double(y) / Double(max(1, h))
                var r = 128 + 100 * sin(fx * 5 + fy * 2), g = 90 + 120 * fy, bl = 200 - 150 * fx * fy
                if (x / 23 + y / 17) % 5 == 0 { r = 250; g = 40; bl = 30 } // hard-edged patches
                let n = Double(noise())
                func c(_ v: Double) -> UInt32 { UInt32(max(0, min(255, Int(v + n)))) }
                b.pixels[y * w + x] = c(r) << 24 | c(g) << 16 | c(bl) << 8 | 0xFF
            }
        }
        return b
    }

    static func rgb565(_ b: Bitmap) -> [UInt16] {
        b.pixels.map { p in UInt16((p >> 16) & 0xF800) | UInt16((p >> 13) & 0x07E0) | UInt16((p >> 11) & 0x001F) }
    }

    /// PSNR in dB between two bitmaps over RGB.
    static func psnr(_ a: Bitmap, _ b: Bitmap) -> Double {
        var se = 0.0
        for (p, q) in zip(a.pixels, b.pixels) {
            for shift in [24, 16, 8] as [UInt32] {
                let d = Double(Int((p >> shift) & 0xFF) - Int((q >> shift) & 0xFF))
                se += d * d
            }
        }
        let mse = se / Double(a.pixels.count * 3)
        return mse == 0 ? 99 : 10 * log10(255 * 255 / mse)
    }

    static func wire(_ b: Bitmap, quality: Int, mode: JPEG.Mode, chroma: Int? = nil) -> [UInt8] {
        let c = JPEGEncoder.transform(pixels: b.pixels, stride: b.width, rect: b.bounds, mode: mode,
                                      lumaQuality: quality, chromaQuality: chroma ?? quality)
        return JPEG.wire(mode: mode, lumaQuality: quality, chromaQuality: chroma ?? quality, scan: JPEGEncoder.scan(c))
    }

    func run(_ tool: String, _ arguments: [String], input: Data? = nil) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = [tool] + arguments
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }

    func available(_ tool: String) -> Bool {
        (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin").split(separator: ":").contains {
            FileManager.default.isExecutableFile(atPath: "\($0)/\(tool)")
        }
    }

    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-jpeg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Largest per-channel difference in RGB565 units, and the share of
    /// channels that differ at all.
    static func diff565(_ a: [UInt16], _ b: [UInt16]) -> (max: Int, share: Double) {
        var mx = 0, n = 0
        for (p, q) in zip(a, b) {
            for (shift, mask) in [(11, 0x1F), (5, 0x3F), (0, 0x1F)] {
                let d = abs(Int(p >> UInt16(shift)) & mask - Int(q >> UInt16(shift)) & mask)
                mx = max(mx, d)
                if d > 0 { n += 1 }
            }
        }
        return (mx, Double(n) / Double(max(1, a.count * 3)))
    }

    // MARK: Tables

    func testQuantTablesFollowIJGScaling() {
        XCTAssertEqual(JPEG.quantTable(JPEG.lumaQuant, quality: 50)[0], 16)
        XCTAssertEqual(JPEG.quantTable(JPEG.lumaQuant, quality: 100), [Int](repeating: 1, count: 64))
        XCTAssertEqual(JPEG.quantTable(JPEG.lumaQuant, quality: 1).max(), 255)
        // Zigzag is a permutation.
        XCTAssertEqual(Set(JPEG.zigzag), Set(0..<64))
    }

    func testTablesMatchLibjpegByteForByte() throws {
        guard available("magick") else { throw XCTSkip("ImageMagick not installed") }
        let dir = try tempDir()
        let src = dir.appendingPathComponent("p.png")
        try PNG.encode(Self.photo(40, 24)).write(to: src)
        for q in [20, 75, 93] {
            let out = dir.appendingPathComponent("m\(q).jpg")
            _ = run("magick", [src.path, "-quality", "\(q)", "-sampling-factor", "2x2", "-define", "jpeg:optimize-coding=false", out.path])
            let theirs = [UInt8](try Data(contentsOf: out))
            let ours = JPEG.jfif(width: 40, height: 24, mode: .subsampled, lumaQuality: q, chromaQuality: q, scan: [])
            // Every DQT and DHT table we write appears verbatim in libjpeg's file.
            func tables(_ f: [UInt8], _ marker: UInt8) -> [[UInt8]] {
                var out: [[UInt8]] = [], i = 2
                while i + 4 <= f.count, f[i] == 0xFF {
                    let m = f[i + 1], n = Int(f[i + 2]) << 8 | Int(f[i + 3])
                    if m == 0xDA { break }
                    if m == marker { out.append(Array(f[(i + 4)..<(i + 2 + n)])) }
                    i += 2 + n
                }
                return out
            }
            let theirDQT = tables(theirs, 0xDB).joined(), theirDHT = tables(theirs, 0xC4).joined()
            for t in tables(ours, 0xDB) { XCTAssertTrue(Data(theirDQT).range(of: Data(t)) != nil, "DQT q\(q)") }
            for t in tables(ours, 0xC4) { XCTAssertTrue(Data(theirDHT).range(of: Data(t)) != nil, "DHT q\(q)") }
        }
    }

    // MARK: Round trips

    func testRoundTripsAtEdgeSizesBothModes() {
        let sizes = [(1, 1), (1, 17), (17, 1), (7, 9), (8, 8), (15, 15), (16, 16), (17, 17), (33, 31), (320, 51), (64, 256)]
        for (w, h) in sizes {
            for mode in JPEG.Mode.allCases {
                let src = Self.photo(w, h, seed: UInt64(w * 1000 + h))
                let data = Self.wire(src, quality: 85, mode: mode)
                guard w * h <= JPEG.maxWirePixels else {
                    XCTAssertNil(JPEGDecoder.decodeWire(data, width: w, height: h), "\(w)x\(h) is over the DRAW limit")
                    continue
                }
                guard let px = JPEGDecoder.decodeWire(data, width: w, height: h) else {
                    XCTFail("\(w)x\(h) \(mode) did not decode")
                    continue
                }
                XCTAssertEqual(px.count, w * h)
                // Compare in 565 against the source: q85 is close everywhere.
                let back = Bitmap(width: w, height: h, pixels: px.map { v in
                    let r = UInt32(v >> 11) << 3, g = UInt32((v >> 5) & 0x3F) << 2, b = UInt32(v & 0x1F) << 3
                    return r << 24 | g << 16 | b << 8 | 0xFF
                })
                let p = Self.psnr(src, back)
                // The test picture's saturated patches are hard on 4:2:0 (libjpeg
                // scores the same on it); full chroma is close to the source.
                XCTAssertGreaterThan(p, mode == .subsampled ? 21 : 27, "\(w)x\(h) \(mode): \(p) dB")
            }
        }
    }

    func testQualityTradesSizeForFidelity() {
        let src = Self.photo(160, 96)
        var lastSize = 0, lastPSNR = 0.0
        for q in [5, 25, 50, 75, 90, 100] {
            let data = Self.wire(src, quality: q, mode: .full)
            let c = JPEGEncoder.transform(pixels: src.pixels, stride: 160, rect: src.bounds, mode: .full, lumaQuality: q, chromaQuality: q)
            let file = JPEG.jfif(width: 160, height: 96, mode: .full, lumaQuality: q, chromaQuality: q, scan: JPEGEncoder.scan(c))
            guard let back = JPEGDecoder.decodeFile(file) else { return XCTFail("q\(q) did not decode") }
            let p = Self.psnr(src, back)
            XCTAssertGreaterThan(data.count, lastSize, "q\(q) should be bigger")
            XCTAssertGreaterThan(p, lastPSNR, "q\(q) should be closer")
            lastSize = data.count
            lastPSNR = p
        }
        XCTAssertGreaterThan(lastPSNR, 45)
    }

    func testFlatColourIsTinyAndExact() {
        let flat = Bitmap(width: 64, height: 32, fill: Color(0x204060))
        let data = Self.wire(flat, quality: 75, mode: .subsampled)
        XCTAssertLessThan(data.count, 40)
        let px = JPEGDecoder.decodeWire(data, width: 64, height: 32)!
        let d = Self.diff565(px, Self.rgb565(flat))
        XCTAssertLessThanOrEqual(d.max, 1)
    }

    // MARK: Against other codecs

    func testImageMagickDecodesOurFilesLikeWeDo() throws {
        guard available("magick") else { throw XCTSkip("ImageMagick not installed") }
        let dir = try tempDir()
        for (w, h, q, mode) in [(97, 61, 80, JPEG.Mode.subsampled), (40, 40, 30, .full), (320, 48, 92, .subsampled), (13, 5, 60, .full)] {
            let src = Self.photo(w, h, seed: UInt64(q))
            let file = JPEGEncoder.jfif(src, quality: q, mode: mode)
            let url = dir.appendingPathComponent("o.jpg")
            try Data(file).write(to: url)
            // libjpeg without fancy upsampling: the same pixels as ours give or take rounding.
            guard let raw = run("magick", ["-define", "jpeg:fancy-upsampling=off", url.path, "-depth", "8", "rgb:-"]) else {
                return XCTFail("magick could not read our \(w)x\(h) q\(q) file")
            }
            let theirs = Bitmap(width: w, height: h, pixels: stride(from: 0, to: raw.count, by: 3).map { i in
                UInt32(raw[i]) << 24 | UInt32(raw[i + 1]) << 16 | UInt32(raw[i + 2]) << 8 | 0xFF
            })
            let ours = JPEGDecoder.decodeFile(file)!
            let d = Self.diff565(Self.rgb565(ours), Self.rgb565(theirs))
            XCTAssertLessThanOrEqual(d.max, 1, "\(w)x\(h) q\(q) \(mode)")
            XCTAssertLessThan(d.share, 0.05)
            // And our encoder is in the same league as libjpeg's at the same quality.
            let src2 = dir.appendingPathComponent("s.png")
            try PNG.encode(src).write(to: src2)
            let lj = dir.appendingPathComponent("lj.jpg")
            _ = run("magick", [src2.path, "-quality", "\(q)", "-sampling-factor", mode == .subsampled ? "2x2" : "1x1",
                               "-define", "jpeg:optimize-coding=false", lj.path])
            let ljSize = try Data(contentsOf: lj).count
            XCTAssertLessThan(Double(file.count), Double(ljSize) * 1.1 + 50, "\(w)x\(h) q\(q): ours \(file.count), libjpeg \(ljSize)")
        }
    }

    func testDecodesImageMagickFiles() throws {
        guard available("magick") else { throw XCTSkip("ImageMagick not installed") }
        let dir = try tempDir()
        let png = dir.appendingPathComponent("p.png")
        for (w, h) in [(97, 61), (8, 8), (1, 1), (33, 17)] {
            try PNG.encode(Self.photo(w, h, seed: 9)).write(to: png)
            for (q, sampling, optimize) in [(30, "2x2", false), (75, "1x1", false), (95, "2x2", true), (60, "1x1", true)] {
                let jpg = dir.appendingPathComponent("m.jpg")
                _ = run("magick", [png.path, "-quality", "\(q)", "-sampling-factor", sampling,
                                   "-define", "jpeg:optimize-coding=\(optimize)", jpg.path])
                let file = [UInt8](try Data(contentsOf: jpg))
                guard let ours = JPEGDecoder.decodeFile(file) else {
                    XCTFail("\(w)x\(h) q\(q) \(sampling) optimize \(optimize) did not decode")
                    continue
                }
                let raw = run("magick", ["-define", "jpeg:fancy-upsampling=off", jpg.path, "-depth", "8", "rgb:-"])!
                let theirs = Bitmap(width: w, height: h, pixels: stride(from: 0, to: raw.count, by: 3).map { i in
                    UInt32(raw[i]) << 24 | UInt32(raw[i + 1]) << 16 | UInt32(raw[i + 2]) << 8 | 0xFF
                })
                let d = Self.diff565(Self.rgb565(ours), Self.rgb565(theirs))
                XCTAssertLessThanOrEqual(d.max, 1, "\(w)x\(h) q\(q) \(sampling)")
            }
        }
    }

    func testRefusesWhatItCannotDecode() throws {
        guard available("magick") else { throw XCTSkip("ImageMagick not installed") }
        let dir = try tempDir()
        let png = dir.appendingPathComponent("p.png")
        try PNG.encode(Self.photo(32, 32)).write(to: png)
        for extra in [["-interlace", "JPEG"], ["-sampling-factor", "2x1"], ["-colorspace", "Gray"], ["-define", "jpeg:restart-interval=1"]] {
            let jpg = dir.appendingPathComponent("x.jpg")
            _ = run("magick", [png.path] + extra + [jpg.path])
            XCTAssertNil(JPEGDecoder.decodeFile([UInt8](try Data(contentsOf: jpg))), "\(extra)")
        }
    }

    // MARK: Malformed input

    func testMalformedWireDataIsRefused() {
        let src = Self.photo(48, 32)
        let good = Self.wire(src, quality: 70, mode: .subsampled)
        XCTAssertNotNil(JPEGDecoder.decodeWire(good, width: 48, height: 32))
        // Header.
        XCTAssertNil(JPEGDecoder.decodeWire([2] + good.dropFirst(), width: 48, height: 32), "unknown mode")
        XCTAssertNil(JPEGDecoder.decodeWire([0, 0] + good.dropFirst(2), width: 48, height: 32), "quality 0")
        XCTAssertNil(JPEGDecoder.decodeWire([0, 101] + good.dropFirst(2), width: 48, height: 32), "quality 101")
        XCTAssertNil(JPEGDecoder.decodeWire(good.prefix(2), width: 48, height: 32), "no scan")
        // Size: the scan describes 48x32; other sizes run short or long.
        XCTAssertNil(JPEGDecoder.decodeWire(good, width: 48, height: 48), "too few MCUs in the data")
        XCTAssertNil(JPEGDecoder.decodeWire(good, width: 32, height: 32), "data left over")
        XCTAssertNil(JPEGDecoder.decodeWire(good, width: 0, height: 32))
        // Truncated, padded, bad stuffing.
        XCTAssertNil(JPEGDecoder.decodeWire(good.dropLast(), width: 48, height: 32))
        XCTAssertNil(JPEGDecoder.decodeWire(good + [0x55], width: 48, height: 32))
        XCTAssertNil(JPEGDecoder.decodeWire(good + [0xFF], width: 48, height: 32))
        XCTAssertNil(JPEGDecoder.decodeWire(good + [0xFF, 0xD9], width: 48, height: 32))
        // Random damage never crashes and never decodes to the wrong size.
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var bad = good
            for _ in 0..<Int.random(in: 1...6, using: &rng) {
                let i = Int.random(in: 0..<bad.count, using: &rng)
                bad[i] = UInt8.random(in: 0...255, using: &rng)
            }
            if let px = JPEGDecoder.decodeWire(bad, width: 48, height: 32) { XCTAssertEqual(px.count, 48 * 32) }
        }
    }

    func testDCOutOfRangeIsRefused() {
        // A 4:4:4 8x8 block whose DC difference says +2047 then a second
        // block that adds another +2047: the second leaves -2048...2047.
        let c = JPEGEncoder.Coefficients(width: 16, height: 8, mode: .full, lumaQuality: 50, chromaQuality: 50)
        c.blocks[0] = 1023
        c.blocks[3 * 64] = 1023
        var w = JPEGEncoder.ScanWriter(c)
        w.addRow(0)
        XCTAssertNotNil(JPEGDecoder.decodeWire(JPEG.wire(mode: .full, lumaQuality: 50, chromaQuality: 50, scan: w.finished()), width: 16, height: 8))
        // Hand-made: DC category 11 value 2047 twice (pred 4094).
        var bits: [(UInt32, Int)] = []
        let dc = JPEGEncoder.codes.dcY, ac = JPEGEncoder.codes.acY, dcc = JPEGEncoder.codes.dcC, acc = JPEGEncoder.codes.acC
        for _ in 0..<2 {
            bits.append((dc.code[11], dc.length[11])); bits.append((2047, 11)); bits.append((ac.code[0], ac.length[0]))
            for _ in 0..<2 { bits.append((dcc.code[0], dcc.length[0])); bits.append((acc.code[0], acc.length[0])) }
        }
        var acc32: UInt64 = 0, n = 0
        var bytes: [UInt8] = []
        for (v, l) in bits {
            acc32 = acc32 << UInt64(l) | UInt64(v)
            n += l
            while n >= 8 { let b = UInt8((acc32 >> UInt64(n - 8)) & 0xFF); bytes.append(b); if b == 0xFF { bytes.append(0) }; n -= 8 }
        }
        if n > 0 { bytes.append(UInt8(((acc32 << UInt64(8 - n)) | ((1 << UInt64(8 - n)) - 1)) & 0xFF)) }
        XCTAssertNil(JPEGDecoder.decodeWire([1, 50, 50] + bytes, width: 16, height: 8))
    }
}
