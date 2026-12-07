import Foundation
import GlanceCore
import XCTest

@testable import GlanceProtocol

/// Renders gallery screens through a Deck, the way the app will.
enum Screens {
    static let date = Date(timeIntervalSince1970: 1_796_646_480)

    static func frames(_ entry: Gallery.Entry, count: Int, fps: Double = 10) -> [Bitmap] {
        let deck = Deck(screens: [entry.make()])
        return (0..<count).map { i in
            let t = 1 + Double(i) / fps
            let canvas = Canvas(width: Display.width, height: Display.height)
            deck.render(into: canvas, time: t, date: date.addingTimeInterval(t))
            return canvas.bitmap
        }
    }

    static func noise(seed: UInt64) -> Bitmap {
        var state = seed
        let b = Bitmap(width: Display.width, height: Display.height)
        for i in b.pixels.indices {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            b.pixels[i] = UInt32(truncatingIfNeeded: state >> 32) | 0xFF
        }
        return b
    }
}

final class EncoderTests: XCTestCase {
    func testRLERoundTripAndSize() {
        let cases: [[UInt16]] = [
            [], [1], [1, 1], [1, 2], [5, 5, 5, 6, 7, 7],
            [UInt16](repeating: 9, count: 300),
            (0..<400).map { UInt16($0) },
            (0..<400).map { UInt16($0 / 3) },
        ]
        for px in cases where !px.isEmpty {
            var data = [UInt8]()
            Pixels.appendRLE(px[...], to: &data)
            XCTAssertEqual(data.count, Pixels.rleSize(px[...]))
            let d = DrawCommand(x: 0, y: 0, w: px.count, h: 1, encoding: .rle565, data: data)
            XCTAssertTrue(Pixels.validate(d, width: 1000))
            var fb = [UInt16](repeating: 0xFFFF, count: px.count)
            Pixels.apply(d, to: &fb, width: px.count)
            XCTAssertEqual(fb, px)
        }
    }

    func testRGB565MatchesColor() {
        let b = Bitmap(width: 3, height: 1)
        let colors = [Color(r: 255, g: 128, b: 7), Color(r: 3, g: 255, b: 250), Color(0x00F0FF)]
        for (i, c) in colors.enumerated() { b[i, 0] = c }
        XCTAssertEqual(Pixels.rgb565(b), colors.map(\.rgb565))
    }

    func testValidateRejectsBadDraws() {
        let ok = DrawCommand(x: 318, y: 239, w: 2, h: 1, encoding: .rle565, data: [0x80, 0xF8, 0x00])
        XCTAssertTrue(Pixels.validate(ok))
        var d = ok; d.x = 319
        XCTAssertFalse(Pixels.validate(d))
        d = ok; d.data = [0x81, 0xF8, 0x00]
        XCTAssertFalse(Pixels.validate(d))
        d = ok; d.data = [0x00, 0xF8, 0x00]
        XCTAssertFalse(Pixels.validate(d))
        d = ok; d.encoding = .jpeg
        XCTAssertFalse(Pixels.validate(d))
        d = ok; d.encoding = .raw565; d.data = [1, 2, 3]
        XCTAssertFalse(Pixels.validate(d))
        d = ok; d.w = 0
        XCTAssertFalse(Pixels.validate(d))
    }

    func testFullFramesReproduceExactlyAndFitPackets() {
        for entry in Gallery.all {
            let bitmap = Screens.frames(entry, count: 1)[0]
            checkRoundTrip([bitmap], name: entry.id)
        }
        checkRoundTrip([Screens.noise(seed: 1)], name: "noise")
        checkRoundTrip([Bitmap(width: 320, height: 240, fill: Color(0x102030))], name: "flat")
    }

    func testAnimatedDiffsReproduceExactly() {
        for entry in Gallery.all {
            checkRoundTrip(Screens.frames(entry, count: 12), name: entry.id)
        }
        // Random sparse changes, including single pixels at the edges.
        var frames = [Bitmap(width: 320, height: 240, fill: .black)]
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            let next = frames.last!.copy()
            for _ in 0..<Int.random(in: 1...40, using: &rng) {
                let x = Int.random(in: 0..<320, using: &rng), y = Int.random(in: 0..<240, using: &rng)
                let w = Int.random(in: 1...30, using: &rng), h = Int.random(in: 1...20, using: &rng)
                let c = Color(UInt32.random(in: 0...0xFFFFFF, using: &rng))
                for yy in y..<min(240, y + h) { for xx in x..<min(320, x + w) { next[xx, yy] = c } }
            }
            next[0, 0] = Color(UInt32.random(in: 0...0xFFFFFF, using: &rng))
            next[319, 239] = Color(UInt32.random(in: 0...0xFFFFFF, using: &rng))
            frames.append(next)
        }
        checkRoundTrip(frames, name: "sparse")
    }

    func testUnchangedFrameSendsNothing() {
        let encoder = FrameEncoder()
        let b = Screens.frames(Gallery.all[0], count: 1)[0]
        XCTAssertNotNil(encoder.encodeFrame(b, seq: 1))
        XCTAssertNil(encoder.encodeFrame(b.copy(), seq: 2))
        // A change below RGB565 precision is not a change.
        let c = b.copy()
        c.pixels[100] ^= 0x0100_0000
        XCTAssertNil(encoder.encodeFrame(c, seq: 3))
        encoder.invalidate()
        XCTAssertEqual(encoder.encodeFrame(c, seq: 4)?.rects, [Rect(0, 0, 320, 240)])
    }

    func testDirtyRectsAreTight() {
        let old = [UInt16](repeating: 0, count: 320 * 240)
        var new = old
        new[10 * 320 + 5] = 1 // one pixel
        for y in 100..<130 { for x in 200..<260 { new[y * 320 + x] = 2 } }
        let rects = FrameEncoder.dirtyRects(old: old, new: new, width: 320, height: 240)
        XCTAssertEqual(rects, [Rect(5, 10, 1, 1), Rect(200, 100, 60, 30)])
    }

    func testEncodedSizeIsCheapAndConsistent() {
        let flat = Bitmap(width: 320, height: 240, fill: .black)
        let size = FrameEncoder.encodedSize(of: flat)
        XCTAssertLessThan(size, 3000)
        let noise = FrameEncoder.encodedSize(of: Screens.noise(seed: 2))
        XCTAssertGreaterThan(noise, 153_600)
        XCTAssertLessThan(noise, 153_600 + 40 * 32) // RAW plus per-packet overhead
    }

    /// Encodes each frame against the previous one, feeds the bytes to a
    /// VirtualBoard and checks its framebuffer equals the source after every
    /// frame.
    private func checkRoundTrip(_ frames: [Bitmap], name: String, file: StaticString = #filePath, line: UInt = #line) {
        let encoder = FrameEncoder()
        let board = VirtualBoard(uid: [1, 2, 3, 4, 5, 6])
        var acks: [Packet] = []
        var framer = PacketFramer()
        board.onSend = { data in
            for case .packet(let p) in framer.push(data) { if case .ack = p { acks.append(p) } }
        }
        for (i, frame) in frames.enumerated() {
            guard let encoded = encoder.encodeFrame(frame, seq: UInt16(i)) else { continue }
            for c in encoded.commands {
                XCTAssertLessThanOrEqual(Wire.drawHeader + c.data.count, Wire.maxPayload, name, file: file, line: line)
            }
            board.receive(encoded.bytes)
            XCTAssertTrue(board.framebuffer == Pixels.rgb565(frame), "\(name) frame \(i)", file: file, line: line)
            XCTAssertEqual(acks.last, .ack(seq: UInt16(i), errors: 0), file: file, line: line)
        }
        XCTAssertEqual(board.stats.errors, 0, file: file, line: line)
        XCTAssertEqual(board.stats.badDraws, 0, file: file, line: line)
    }
}
