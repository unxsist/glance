import Foundation
import GlanceCore
import XCTest

@testable import GlanceProtocol

/// Photograph-like test pictures: smooth shapes, fine texture and grain,
/// many colours and hardly a run of equal pixels.
enum Photo {
    static func make(width: Int = Display.width, height: Int = Display.height, seed: UInt64 = 1, shift: Double = 0) -> Bitmap {
        var state = seed
        let b = Bitmap(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let grain = Double(Int(state >> 59)) - 16
                let fx = Double(x) + shift, fy = Double(y)
                let r = 128 + 90 * sin(fx / 23 + fy / 41) + grain
                let g = 120 + 80 * cos(fx / 31 - fy / 17) + 40 * sin(fx * fy / 900) + grain
                let bl = 110 + 100 * sin((fx + fy) / 50) + grain
                func c(_ v: Double) -> UInt32 { UInt32(max(0, min(255, v))) }
                b.pixels[y * width + x] = c(r) << 24 | c(g) << 16 | c(bl) << 8 | 0xFF
            }
        }
        return b
    }

    /// Peak signal-to-noise ratio between two RGB565 frames over `rect`, in
    /// 8-bit units.
    static func psnr(_ a: [UInt16], _ b: [UInt16], width: Int = Display.width, rect: Rect) -> Double {
        var sum = 0.0, n = 0.0
        for y in rect.y..<rect.maxY {
            for x in rect.x..<rect.maxX {
                let p = a[y * width + x], q = b[y * width + x]
                let d = [(Int(p >> 11) - Int(q >> 11)) * 255 / 31, (Int(p >> 5 & 63) - Int(q >> 5 & 63)) * 255 / 63, (Int(p & 31) - Int(q & 31)) * 255 / 31]
                for v in d { sum += Double(v * v); n += 1 }
            }
        }
        return sum == 0 ? 99 : 10 * log10(255 * 255 / (sum / n))
    }
}

/// Feeds encoded frames to a virtual board, the way a session does.
final class Wire2Board {
    let board = VirtualBoard(uid: [1, 2, 3, 4, 5, 6])
    var seq: UInt16 = 0

    init(jpeg: Bool = true) {
        board.supportsJPEG = jpeg
        board.receive(Packet.hello(version: Wire.protocolVersion).encoded())
    }

    @discardableResult
    func send(_ frame: EncodedFrame?) -> EncodedFrame? {
        if let frame { board.receive(frame.bytes) }
        return frame
    }

    func next() -> UInt16 {
        seq &+= 1
        return seq
    }
}

final class LossyEncoderTests: XCTestCase {
    /// HUD pages are flat art: with JPEG allowed they must produce exactly
    /// the same bytes as without, frame after frame.
    func testFlatScreensAreByteIdenticalWithJPEGAllowed() {
        for entry in Gallery.all {
            let frames = Screens.frames(entry, count: 8)
            let exact = FrameEncoder(), lossy = FrameEncoder()
            lossy.allowJPEG = true
            for (i, frame) in frames.enumerated() {
                let a = exact.encodeFrame(frame, seq: UInt16(i), time: Double(i) / 10)
                let b = lossy.encodeFrame(frame, seq: UInt16(i), time: Double(i) / 10)
                XCTAssertEqual(a?.bytes, b?.bytes, "\(entry.id) frame \(i)")
            }
            XCTAssertNil(lossy.refinementFrame(seq: 99, time: 100), entry.id)
            XCTAssertEqual(lossy.stats.jpegDraws, 0, entry.id)
        }
    }

    /// Flat UI cut out of a hinted photo stays exact: the hint alone does
    /// not make flat tiles lossy when JPEG would not pay.
    func testHintOnFlatAreaStaysExact() {
        let canvas = Canvas(width: Display.width, height: Display.height, fill: .black)
        canvas.fill(Rect(20, 20, 200, 100), Color(r: 40, g: 200, b: 90))
        canvas.markPhoto(Rect(0, 0, 320, 240))
        let encoder = FrameEncoder()
        encoder.allowJPEG = true
        let frame = encoder.encodeFrame(canvas.bitmap, seq: 1)!
        XCTAssertFalse(frame.commands.contains { $0.encoding == .jpeg })
    }

    func testHintedPhotoGoesAsJPEGInIndependentBands() {
        let canvas = Canvas(width: Display.width, height: Display.height, fill: .black)
        let photo = Photo.make(width: 256, height: 200)
        canvas.draw(photo, at: Point(32, 20))
        canvas.markPhoto(Rect(32, 20, 256, 200))
        // A caption over the picture, kept sharp.
        canvas.fill(Rect(40, 200, 120, 14), .black)
        canvas.text("CAPTION 12:34", at: Point(44, 202), font: Assets.shared.font("pixel-5x8"), .white)
        canvas.markExact(Rect(40, 200, 120, 14))
        XCTAssertEqual(canvas.bitmap.photoRegions.count, 4)

        let encoder = FrameEncoder()
        encoder.allowJPEG = true
        let link = Wire2Board()
        let frame = link.send(encoder.encodeFrame(canvas.bitmap, seq: link.next()))!
        let exactSize = FrameEncoder.encodedSize(of: canvas.bitmap)
        XCTAssertLessThan(frame.bytes.count * 3, exactSize, "JPEG should save at least two thirds")

        let jpeg = frame.commands.filter { $0.encoding == .jpeg }
        XCTAssertFalse(jpeg.isEmpty)
        for c in jpeg {
            XCTAssertLessThanOrEqual(c.data.count + Wire.drawHeader, Wire.maxPayload)
            XCTAssertLessThanOrEqual(c.w * c.h, JPEG.maxWirePixels)
            // Every band decodes by itself.
            XCTAssertNotNil(JPEGDecoder.decodeWire(c.data, width: c.w, height: c.h))
            XCTAssertEqual(c.data[0], JPEG.Mode.subsampled.rawValue)
        }
        XCTAssertEqual(link.board.stats.badDraws, 0)
        XCTAssertEqual(link.board.stats.frames, 1)

        // The board: close to the photo inside it, exact everywhere else.
        let shown = link.board.framebuffer
        let source = Pixels.rgb565(canvas.bitmap)
        XCTAssertGreaterThan(Photo.psnr(shown, source, rect: Rect(48, 32, 224, 160)), 27)
        let lossyArea = jpeg.map(\.rect)
        for y in 0..<Display.height {
            for x in 0..<Display.width where !lossyArea.contains(where: { $0.contains(Point(x, y)) }) {
                XCTAssertEqual(shown[y * Display.width + x], source[y * Display.width + x], "(\(x), \(y))")
            }
        }
        // The caption's tiles went exact.
        XCTAssertFalse(lossyArea.contains { !$0.intersection(Rect(48, 208, 96, 2)).isEmpty })
    }

    /// The board's copy of a lossy tile is approximate, so when such a tile
    /// changes it must be resent whole, not only the pixels that differ.
    func testChangedLossyTileIsResentWhole() {
        let first = Photo.make()
        first.photoRegions = [Rect(0, 0, 320, 240)]
        let encoder = FrameEncoder()
        encoder.allowJPEG = true
        let link = Wire2Board()
        link.send(encoder.encodeFrame(first, seq: link.next(), time: 0))
        XCTAssertTrue(encoder.tileQuality.allSatisfy { $0 > 0 })

        // Same picture, no longer marked, one pixel changed: everything left
        // lossy stays as it is; the changed tile must become exact whole.
        let second = first.copy()
        second.photoRegions = []
        encoder.lossy.minTiles = 1000  // and not photographic by itself
        second.pixels[100 * 320 + 100] = 0xFFFF_FFFF
        let frame = link.send(encoder.encodeFrame(second, seq: link.next(), time: 0.1))!
        XCTAssertTrue(frame.commands.allSatisfy { $0.encoding != .jpeg })
        let tile = Rect(96, 96, 16, 16)
        XCTAssertTrue(frame.rects.contains { $0.intersection(tile) == tile }, "\(frame.rects)")
        let shown = link.board.framebuffer, source = Pixels.rgb565(second)
        for y in tile.y..<tile.maxY {
            for x in tile.x..<tile.maxX { XCTAssertEqual(shown[y * 320 + x], source[y * 320 + x]) }
        }
        XCTAssertEqual(encoder.tileQuality[6 * 20 + 6], 0)
        XCTAssertGreaterThan(encoder.tileQuality[0], 0)
    }

    func testRefinementSharpensStillPictures() {
        let photo = Photo.make()
        photo.photoRegions = [Rect(0, 0, 320, 240)]
        let encoder = FrameEncoder()
        encoder.allowJPEG = true
        encoder.lossy.quality = 40
        let link = Wire2Board()
        link.send(encoder.encodeFrame(photo, seq: link.next(), time: 0))
        let before = Photo.psnr(link.board.framebuffer, Pixels.rgb565(photo), rect: Rect(0, 0, 320, 240))
        XCTAssertNil(encoder.refinementFrame(seq: 9, time: 0.2), "too soon")

        var refinements = 0
        var t = 0.5
        while let frame = encoder.refinementFrame(seq: link.next(), time: t) {
            XCTAssertTrue(frame.isRefinement)
            XCTAssertLessThan(frame.bytes.count, encoder.lossy.refineBudget + 8000)
            link.send(frame)
            refinements += 1
            t += 0.1
            XCTAssertLessThan(refinements, 20)
        }
        XCTAssertGreaterThan(refinements, 1, "a full-screen picture refines in strips")
        XCTAssertTrue(encoder.tileQuality.allSatisfy { $0 == 0 || $0 == UInt8(encoder.lossy.refineQuality) })
        let after = Photo.psnr(link.board.framebuffer, Pixels.rgb565(photo), rect: Rect(0, 0, 320, 240))
        XCTAssertGreaterThan(after, before + 3)
        XCTAssertEqual(link.board.stats.badDraws, 0)
    }

    func testQualityFollowsTheLink() {
        let encoder = FrameEncoder()
        encoder.allowJPEG = true
        let photo = Photo.make()
        photo.photoRegions = [Rect(0, 0, 320, 240)]
        let frame = encoder.encodeFrame(photo, seq: 1)!
        let size = Double(frame.bytes.count)
        // Slow: a frame takes 0.5 s, far from 10 fps.
        for _ in 0..<10 { encoder.noteDelivered(frame, seconds: 0.5) }
        XCTAssertEqual(encoder.lossy.quality, encoder.lossy.minQuality)
        // Fast: it would arrive in a tenth of the frame time.
        for _ in 0..<40 { encoder.noteDelivered(frame, seconds: 0.01) }
        XCTAssertEqual(encoder.lossy.quality, encoder.lossy.maxQuality)
        XCTAssertEqual(encoder.linkRate!, size / 0.01, accuracy: size)
        // Refinements and exact frames do not move it.
        let q = encoder.lossy.quality
        encoder.noteDelivered(EncodedFrame(seq: 1, commands: [], rects: [], bytes: frame.bytes, lossyBytes: 0, isRefinement: false), seconds: 1)
        XCTAssertEqual(encoder.lossy.quality, q)
    }

    /// Moving pictures through the modelled link: the frame rate holds near
    /// the target while quality gives way, and a slower link gets lower
    /// quality rather than fewer frames.
    func testPacingAdaptsToTheLink() {
        let render: (Double) -> Bitmap? = { t in
            let b = Photo.make(seed: UInt64(t * 1000), shift: t * 60)
            b.photoRegions = [Rect(0, 0, 320, 240)]
            return b
        }
        let exact = LinkSimulator(jpeg: false).run(seconds: 4, fps: 15, render: render)
        let fast = LinkSimulator(jpeg: true).run(seconds: 4, fps: 15, render: render)
        let slow = LinkSimulator(bytesPerSecond: Double(Wire.bytesPerSecond) / 2, jpeg: true).run(seconds: 4, fps: 15, render: render)
        XCTAssertLessThan(exact.framesPerSecond, 2)
        XCTAssertGreaterThan(fast.framesPerSecond, 7)
        XCTAssertGreaterThan(slow.framesPerSecond, 4)
        XCTAssertLessThan(slow.meanQuality, fast.meanQuality)
        XCTAssertGreaterThanOrEqual(slow.meanQuality, Double(FrameEncoder.LossySettings().minQuality))
        // Nothing the board got was refused.
        XCTAssertEqual(fast.stats.frames, fast.frames + fast.refinements)
    }

    /// The virtual board refuses JPEG when it says it cannot take it, and a
    /// session never sends it JPEG.
    func testBoardWithoutJPEGNeverGetsIt() {
        let link = Wire2Board(jpeg: false)
        let photo = Photo.make()
        photo.photoRegions = [Rect(0, 0, 320, 240)]
        let encoder = FrameEncoder()
        encoder.allowJPEG = true
        link.send(encoder.encodeFrame(photo, seq: link.next()))
        XCTAssertGreaterThan(link.board.stats.badDraws, 0)

        let board = VirtualBoard(uid: [1, 1, 1, 1, 1, 1])
        board.supportsJPEG = false
        let transport = board.makeTransport()
        let session = BoardSession(transport: transport)
        XCTAssertTrue(session.allowJPEG)
        var sent = 0
        session.nextFrame = { _ in sent += 1; return sent < 4 ? photo : nil }
        session.start()
        for _ in 0..<50 {
            transport.pump()
            session.tick()
            transport.pump()
        }
        XCTAssertEqual(session.state, .ready)
        XCTAssertGreaterThan(board.stats.frames, 0)
        XCTAssertEqual(board.stats.badDraws, 0)
        XCTAssertEqual(Photo.psnr(board.framebuffer, Pixels.rgb565(photo), rect: Rect(0, 0, 320, 240)), 99)
    }

    /// Edge sizes: rects at the screen border and narrow strips cut into
    /// valid bands.
    func testBandsAtEdgesAndOddSizes() {
        let encoder = FrameEncoder()
        encoder.allowJPEG = true
        let photo = Photo.make(seed: 7)
        for rect in [Rect(0, 0, 320, 240), Rect(304, 0, 16, 240), Rect(0, 224, 320, 16), Rect(16, 16, 16, 16), Rect(0, 0, 320, 64)] {
            guard let jpeg = encoder.jpegCommands(rect, frame: Pixels.rgb565(photo), source: photo.pixels, quality: 85) else {
                XCTFail("\(rect)")
                continue
            }
            var covered = 0
            for c in jpeg.commands {
                XCTAssertLessThanOrEqual(c.data.count + Wire.drawHeader, Wire.maxPayload)
                XCTAssertLessThanOrEqual(c.w * c.h, JPEG.maxWirePixels)
                XCTAssertTrue(rect.contains(Point(c.x, c.y)))
                XCTAssertNotNil(JPEGDecoder.decodeWire(c.data, width: c.w, height: c.h))
                covered += c.w * c.h
            }
            XCTAssertEqual(covered, rect.w * rect.h, "\(rect)")
        }
    }
}

/// A link with a line rate: bytes reach the board only after their transfer
/// time on the fake clock.
final class TimedTransport: ByteTransport {
    var onReceive: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?
    let inner: VirtualBoardTransport
    let clock: FakeClock
    let bytesPerSecond: Double
    private var queue: [(due: Double, data: Data)] = []
    private var busyUntil = 0.0

    init(_ inner: VirtualBoardTransport, clock: FakeClock, bytesPerSecond: Double = Double(Wire.bytesPerSecond)) {
        self.inner = inner
        self.clock = clock
        self.bytesPerSecond = bytesPerSecond
        inner.onReceive = { [weak self] in self?.onReceive?($0) }
    }

    func write(_ data: Data) {
        busyUntil = max(busyUntil, clock.now) + Double(data.count) / bytesPerSecond
        queue.append((busyUntil, data))
    }

    func pump() {
        while let first = queue.first, first.due <= clock.now {
            queue.removeFirst()
            inner.write(first.data)
        }
        inner.pump()
    }

    func close() { inner.close() }
}

final class PacingSessionTests: XCTestCase {
    /// The session measures what the link carries, so a video source can
    /// be told how many frames per second are worth sending.
    func testCapacityFollowsTheLink() {
        for (rate, expected) in [(92_160.0, 1.0), (46_080.0, 0.5)] {
            let clock = FakeClock()
            let board = VirtualBoard(uid: [7, 7, 7, 7, 7, 7], clock: { clock.now })
            let link = TimedTransport(board.makeTransport(), clock: clock, bytesPerSecond: rate)
            let session = BoardSession(transport: link, clock: { clock.now })
            var i = 0
            session.nextFrame = { _ in
                i += 1
                let p = Photo.make(seed: UInt64(i), shift: Double(i) * 5)
                p.photoRegions = [Rect(0, 0, 320, 240)]
                return p
            }
            XCTAssertNil(session.capacityFPS)
            session.start()
            for _ in 0..<400 {
                link.pump()
                session.tick()
                board.tick()
                link.pump()
                clock.advance(0.01)
            }
            let fps = try! XCTUnwrap(session.capacityFPS)
            // About rate / frame size: ~10 fps at 921600 for these frames.
            XCTAssertGreaterThan(fps, 3 * expected, "\(rate)")
            XCTAssertLessThan(fps, 20 * expected, "\(rate)")
            XCTAssertEqual(board.stats.badDraws, 0)
            print("capacity at \(Int(rate)) B/s: \(fps) frames/s, quality \(session.encoder.lossy.quality)")
        }
    }
}
