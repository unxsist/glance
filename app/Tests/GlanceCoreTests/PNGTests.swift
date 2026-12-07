import Foundation
import XCTest

@testable import GlanceCore

/// The PNG encoder against decoders that share no code with it: Python's
/// zlib with a small unfilter written here, and ImageMagick when installed.
/// Both are strict about deflate (complete Huffman codes, exact lengths).
final class PNGTests: XCTestCase {
    /// Prints the image as raw RGBA bytes. Refuses trailing data after the
    /// zlib stream, bad CRCs and wrong scanline lengths.
    static let pythonDecoder = #"""
    import sys, zlib, struct
    b = open(sys.argv[1], 'rb').read()
    assert b[:8] == b'\x89PNG\r\n\x1a\n'
    i = 8; idat = b''; plte = b''; trns = b''
    while i < len(b):
        n, = struct.unpack('>I', b[i:i+4]); t = b[i+4:i+8]; d = b[i+8:i+8+n]
        assert zlib.crc32(t + d) & 0xffffffff == struct.unpack('>I', b[i+8+n:i+12+n])[0], 'crc'
        if t == b'IHDR': w, h, depth, ct, _, _, il = struct.unpack('>IIBBBBB', d)
        elif t == b'PLTE': plte = d
        elif t == b'tRNS': trns = d
        elif t == b'IDAT': idat += d
        i += 12 + n
    z = zlib.decompressobj(); raw = z.decompress(idat)
    assert z.eof and not z.unused_data, 'zlib stream'
    ch = {2: 3, 6: 4, 3: 1}[ct]; bpp = max(1, ch * depth // 8); stride = (w * ch * depth + 7) // 8
    assert len(raw) == h * (stride + 1), 'length'
    prev = bytearray(stride); out = bytearray()
    for y in range(h):
        f = raw[y * (stride + 1)]; line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0; c = prev[x - bpp] if x >= bpp else 0; u = prev[x]
            if f == 0: p = 0
            elif f == 1: p = a
            elif f == 2: p = u
            elif f == 3: p = (a + u) // 2
            elif f == 4:
                q = a + u - c; pa, pb, pc = abs(q - a), abs(q - u), abs(q - c)
                p = a if pa <= pb and pa <= pc else (u if pb <= pc else c)
            else: raise Exception('filter')
            line[x] = (line[x] + p) & 255
        prev = line
        if ct == 3:
            per = 8 // depth
            for x in range(w):
                v = (line[x // per] >> ((per - 1 - x % per) * depth)) & ((1 << depth) - 1)
                out += plte[3 * v:3 * v + 3] + bytes([trns[v] if v < len(trns) else 255])
        elif ct == 2:
            for x in range(w): out += line[3 * x:3 * x + 3] + b'\xff'
        else: out += line
    sys.stdout.buffer.write(out)
    """#

    func rgba(_ bitmap: Bitmap) -> [UInt8] {
        bitmap.pixels.flatMap { [UInt8($0 >> 24), UInt8(($0 >> 16) & 0xFF), UInt8(($0 >> 8) & 0xFF), UInt8($0 & 0xFF)] }
    }

    func run(_ tool: String, _ arguments: [String]) -> Data? {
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

    /// Images that exercise each colour type, bit depth and filter.
    func samples() -> [(String, Bitmap)] {
        var rng = SystemRandomNumberGenerator()
        var out: [(String, Bitmap)] = []
        out.append(("1x1", Bitmap(width: 1, height: 1, fill: Color(0x123456))))
        let two = Bitmap(width: 37, height: 5)
        for i in 0..<two.pixels.count { two.pixels[i] = i % 3 == 0 ? 0xFFFF_FFFF : 0x0000_00FF }
        out.append(("2 colours, 1 bit", two))
        let sixteen = Bitmap(width: 33, height: 17)
        for i in 0..<sixteen.pixels.count { sixteen.pixels[i] = UInt32((i * 7) % 16) * 0x1010_1000 | 0xFF }
        out.append(("16 colours, 4 bit", sixteen))
        let alpha = Bitmap(width: 50, height: 20)
        for i in 0..<alpha.pixels.count { alpha.pixels[i] = UInt32(i % 200) << 24 | UInt32(i % 5 * 60) }
        out.append(("palette with transparency", alpha))
        let ui = Canvas(width: 320, height: 240)
        ui.clear(Color(0x05070D))
        ui.fill(Rect(10, 10, 300, 40), Color(0x0C1220))
        for x in 0..<320 { ui.fill(Rect(x, 120 + Int(30 * sin(Double(x) / 20)), 1, 3), Color(0x00E5FF)) }
        for y in 0..<240 { ui.fill(Rect(250, y, 60, 1), Color(r: UInt8(y), g: UInt8(255 - y), b: 128)) }
        out.append(("UI with a gradient (RGB)", ui.bitmap))
        let noise = Bitmap(width: 64, height: 48)
        for i in 0..<noise.pixels.count { noise.pixels[i] = UInt32.random(in: 0...UInt32.max, using: &rng) }
        out.append(("noise (RGBA, stored blocks)", noise))
        let opaqueNoise = Bitmap(width: 300, height: 7)
        for i in 0..<opaqueNoise.pixels.count { opaqueNoise.pixels[i] = UInt32.random(in: 0...UInt32.max, using: &rng) | 0xFF }
        out.append(("noise (RGB)", opaqueNoise))
        // Long enough for several deflate blocks and matches at the far end of the window.
        let big = Bitmap(width: 700, height: 300)
        for i in 0..<big.pixels.count {
            let x = i % 700, y = i / 700
            big.pixels[i] = (x / 9 + y / 7) % 5 == 0 ? UInt32.random(in: 0...UInt32.max, using: &rng) | 0xFF : UInt32(x * y) << 8 | 0xFF
        }
        out.append(("large mixed", big))
        return out
    }

    func testRoundTripsThroughPython() throws {
        guard available("python3") else { throw XCTSkip("python3 not installed") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-png-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("decode.py")
        try PNGTests.pythonDecoder.write(to: script, atomically: true, encoding: .utf8)
        for (name, bitmap) in samples() {
            for compression in [PNG.Compression.none, .fast, .best] {
                let file = dir.appendingPathComponent("x.png")
                try PNG.encode(bitmap, compression: compression).write(to: file)
                let decoded = run("python3", ["-I", script.path, file.path])
                XCTAssertNotNil(decoded, "\(name) \(compression): Python refused it")
                XCTAssertEqual(decoded.map { [UInt8]($0) }, rgba(bitmap), "\(name) \(compression)")
            }
        }
    }

    func testImageMagickReadsTheSamePixels() throws {
        guard available("magick") else { throw XCTSkip("ImageMagick not installed") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-png-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, bitmap) in samples() {
            let file = dir.appendingPathComponent("x.png")
            try PNG.encode(bitmap).write(to: file)
            let decoded = run("magick", ["-regard-warnings", file.path, "-depth", "8", "rgba:-"])
            XCTAssertEqual(decoded.map { [UInt8]($0) }, rgba(bitmap), name)
        }
    }

    func testFlatUIShrinksALot() {
        let ui = samples().first { $0.0.hasPrefix("UI") }!.1
        let stored = PNG.encode(ui, compression: .none).count
        let packed = PNG.encode(ui).count
        XCTAssertLessThan(packed * 20, stored, "\(packed) vs \(stored) bytes")
    }

    func testCodeLengthsAreLimitedAndComplete() {
        // Fibonacci weights give the deepest possible Huffman tree.
        var fib = [1, 1]
        while fib.count < 30 { fib.append(fib[fib.count - 1] + fib[fib.count - 2]) }
        for limit in [7, 15] {
            let lengths = Deflate.codeLengths(fib, limit: limit)
            XCTAssertLessThanOrEqual(Int(lengths.max()!), limit)
            let kraft = lengths.filter { $0 > 0 }.reduce(0.0) { $0 + pow(2, -Double($1)) }
            XCTAssertEqual(kraft, 1, accuracy: 1e-12, "limit \(limit)")
            // Rarer symbols never get shorter codes.
            for i in 1..<fib.count where fib[i] > fib[i - 1] { XCTAssertLessThanOrEqual(lengths[i], lengths[i - 1]) }
        }
        let one = Deflate.codeLengths([0, 0, 5, 0], limit: 15)
        XCTAssertEqual(one.filter { $0 > 0 }.count, 2, "a lone symbol is paired so the code is complete")
        XCTAssertEqual(Deflate.codeLengths([0, 0, 0], limit: 15).filter { $0 > 0 }.count, 2)
    }
}
