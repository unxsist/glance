import Foundation
import GlanceCore
import XCTest

@testable import GlanceControl

/// Decodes PNGs written by ImageMagick (an independent encoder) and compares
/// every pixel with ImageMagick's own RGBA readout of the same file.
final class PNGDecoderTests: XCTestCase {
    static var dir: URL!
    static var magick: String?

    override class func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-png-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        magick = ["/usr/bin/magick", "/usr/local/bin/magick", "/opt/homebrew/bin/magick"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    override class func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    func run(_ args: [String]) throws -> Data {
        guard let magick = Self.magick else { throw XCTSkip("ImageMagick not installed") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: magick)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, args.joined(separator: " "))
        return data
    }

    /// Writes `source` through `magick` with `options` to a PNG, decodes it, and
    /// checks it against magick's RGBA dump.
    func check(_ name: String, source: [String], options: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        let url = Self.dir.appendingPathComponent("\(name).png")
        try run(source + options + [url.path])
        let bitmap = try Bitmap(png: try Data(contentsOf: url))
        let rgba = try run([url.path, "-depth", "8", "RGBA:-"])
        XCTAssertEqual(rgba.count, bitmap.width * bitmap.height * 4, "\(name): size", file: file, line: line)
        var mismatches = 0
        for i in 0..<min(bitmap.pixels.count, rgba.count / 4) {
            let p = bitmap.pixels[i]
            let expected = UInt32(rgba[i * 4]) << 24 | UInt32(rgba[i * 4 + 1]) << 16 | UInt32(rgba[i * 4 + 2]) << 8 | UInt32(rgba[i * 4 + 3])
            // Fully transparent pixels may carry any colour.
            if p != expected, !(p & 0xFF == 0 && expected & 0xFF == 0) { mismatches += 1 }
        }
        XCTAssertEqual(mismatches, 0, "\(name): \(mismatches) pixels differ", file: file, line: line)
    }

    let photo = ["-seed", "7", "-size", "97x61", "plasma:fractal"]
    let alpha = ["-size", "83x47", "gradient:#ff000000-#00ffffff", "-swirl", "120"]

    func testRGB8() throws { try check("rgb8", source: photo, options: ["-define", "png:color-type=2", "-depth", "8"]) }
    func testRGBA8() throws { try check("rgba8", source: alpha, options: ["-define", "png:color-type=6", "-depth", "8"]) }
    func testGrey8() throws { try check("grey8", source: photo + ["-colorspace", "gray"], options: ["-define", "png:color-type=0", "-depth", "8"]) }
    func testGreyAlpha8() throws { try check("greyalpha8", source: alpha + ["-colorspace", "gray"], options: ["-define", "png:color-type=4", "-depth", "8"]) }
    func testPalette8() throws { try check("palette8", source: photo + ["-colors", "200"], options: ["-define", "png:color-type=3"]) }
    func testPaletteTransparent() throws { try check("palette-trns", source: alpha + ["-colors", "40"], options: []) }
    func testPalette4bit() throws { try check("palette4", source: photo + ["-colors", "12"], options: ["-define", "png:bit-depth=4", "-define", "png:color-type=3"]) }
    func testPalette1bit() throws { try check("palette1", source: photo + ["-monochrome"], options: ["-define", "png:bit-depth=1", "-define", "png:color-type=3"]) }
    func testRGB16() throws { try check("rgb16", source: photo, options: ["-depth", "16", "-define", "png:color-type=2"]) }
    func testRGBA16() throws { try check("rgba16", source: alpha, options: ["-depth", "16", "-define", "png:color-type=6"]) }
    func testUncompressed() throws { try check("level0", source: photo, options: ["-define", "png:compression-level=0", "-define", "png:color-type=2"]) }
    func testFixedHuffman() throws {
        // zlib uses fixed Huffman codes for tiny inputs; Z_FIXED forces it.
        try check("fixed", source: photo, options: ["-define", "png:compression-strategy=4", "-define", "png:color-type=2"])
    }
    func testEveryFilter() throws {
        for filter in 0...4 {
            try check("filter\(filter)", source: photo, options: ["-define", "png:compression-filter=\(filter)", "-define", "png:color-type=2"])
        }
    }

    func testInterlacedIsRefusedClearly() throws {
        let url = Self.dir.appendingPathComponent("interlaced.png")
        try run(photo + ["-interlace", "PNG", url.path])
        XCTAssertThrowsError(try Bitmap(png: try Data(contentsOf: url))) { error in
            XCTAssertEqual(error as? PNGDecodeError, .unsupported("interlaced images (save it non-interlaced)"))
        }
    }

    func testOwnEncoderRoundTrip() throws {
        let canvas = Canvas(width: 33, height: 17, fill: .clear)
        canvas.fillCircle(center: Point(16, 8), radius: 7, Color(0x00E5FF, alpha: 200))
        let decoded = try Bitmap(png: PNG.encode(canvas.bitmap))
        XCTAssertEqual(decoded.pixels, canvas.bitmap.pixels)
    }

    func testLargeImageIsScaledToFit() throws {
        let url = Self.dir.appendingPathComponent("large.png")
        try run(["-size", "1600x900", "gradient:red-blue", url.path])
        let bitmap = try Bitmap(png: try Data(contentsOf: url))
        XCTAssertEqual(bitmap.width, 1600)
        let fitted = bitmap.fitted(width: Display.width, height: Display.height)
        XCTAssertEqual(fitted.width, 320)
        XCTAssertEqual(fitted.height, 180)
        let small = Bitmap(width: 10, height: 10)
        XCTAssertTrue(small.fitted(width: 320, height: 240) === small)
    }

    func testCorruptInputThrows() throws {
        XCTAssertThrowsError(try Bitmap(png: Data()))
        XCTAssertThrowsError(try Bitmap(png: Data("hello world, not a png".utf8)))
        let good = PNG.encode(Bitmap(width: 20, height: 20, fill: Color(0x123456)))
        for cut in [9, 20, 33, 40, good.count - 13] {
            XCTAssertThrowsError(try Bitmap(png: good.prefix(cut)), "cut at \(cut)")
        }
        // Random corruption of the compressed data either decodes or throws, never traps.
        var rng = SystemRandomNumberGenerator()
        let url = Self.dir.appendingPathComponent("fuzz.png")
        if Self.magick != nil {
            try run(photo + [url.path])
            let original = [UInt8](try Data(contentsOf: url))
            for _ in 0..<300 {
                var bytes = original
                for _ in 0..<Int.random(in: 1...6, using: &rng) {
                    bytes[Int.random(in: 33..<bytes.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
                }
                _ = try? Bitmap(png: Data(bytes))
            }
        }
    }

    func testHugeDimensionsAreRefusedBeforeAllocating() {
        // A valid header claiming 60000x60000 pixels.
        var ihdr: [UInt8] = [0, 0, 0xEA, 0x60, 0, 0, 0xEA, 0x60, 8, 6, 0, 0, 0]
        let body = [UInt8]("IHDR".utf8) + ihdr
        ihdr = [0, 0, 0, 13] + body + [0, 0, 0, 0]
        let data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + ihdr)
        XCTAssertThrowsError(try Bitmap(png: data)) { error in
            XCTAssertEqual(error as? PNGDecodeError, .tooLarge(width: 60000, height: 60000))
        }
    }

    func testInflateRejectsZipBomb() {
        // A stored block bigger than the declared limit.
        var stream: [UInt8] = [0x78, 0x01, 0x01, 0xFF, 0xFF, 0x00, 0x00]
        stream += [UInt8](repeating: 0, count: 65535)
        XCTAssertThrowsError(try Inflate.zlib(stream, expectedSize: 100))
    }
}
