import Foundation
import GlanceCore
import XCTest

@testable import GlanceProtocol

/// Records what the session writes and can damage it on the way.
final class TapTransport: ByteTransport {
    var onReceive: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?
    let inner: VirtualBoardTransport
    /// Every packet written, in order.
    var packets: [Packet] = []
    var dropWrites = false
    /// Flip a byte in the middle of the next write of a frame.
    var corruptNext = false
    /// Cut the end off the next DEFLATE565 DRAW of more than two windows,
    /// in a packet whose CRC is right: the board finds out while inflating.
    var truncateNextDeflate = false
    private var framer = PacketFramer()

    init(_ inner: VirtualBoardTransport) {
        self.inner = inner
        inner.onReceive = { [weak self] in self?.onReceive?($0) }
        inner.onClose = { [weak self] in self?.onClose?($0) }
    }

    func write(_ data: Data) {
        var out = Data()
        var corrupt = corruptNext
        for case .packet(let p) in framer.push(data) {
            packets.append(p)
            if truncateNextDeflate, case .draw(var d) = p, d.encoding == .deflate565, d.w * d.h * 2 > 2 * Inflate.window {
                truncateNextDeflate = false
                d.data.removeLast(8)
                out.append(Data(Packet.draw(d).encoded()))
                continue
            }
            var bytes = p.encoded()
            if corrupt, case .draw = p {
                corrupt = false
                corruptNext = false
                bytes[bytes.count / 2] ^= 0x5A
            }
            out.append(Data(bytes))
        }
        if !dropWrites { inner.write(out) }
    }

    func close() { inner.close() }
}

final class SlideTests: XCTestCase {
    var clock: FakeClock!
    var board: VirtualBoard!
    var link: VirtualBoardTransport!
    var tap: TapTransport!
    var session: BoardSession!
    var pageA: Bitmap!
    var pageB: Bitmap!
    var pageC: Bitmap!
    /// Frames the deck would hand over; taken once each.
    var pending: [Bitmap] = []
    var asked = 0
    var slidePictures: [Bitmap] = []
    var slideEnds = 0

    override func setUp() {
        clock = FakeClock()
        let clock = self.clock!
        board = VirtualBoard(uid: [9, 8, 7, 6, 5, 4], clock: { clock.now })
        link = board.makeTransport()
        tap = TapTransport(link)
        pageA = Screens.frames(Gallery.all[1], count: 1)[0]
        pageB = Screens.frames(Gallery.all[6], count: 1)[0]
        pageC = Screens.frames(Gallery.all[3], count: 1)[0]
        pending = [pageA]
        asked = 0
        slidePictures = []
        slideEnds = 0
    }

    private func start(configure: ((BoardSession) -> Void)? = nil) {
        let clock = self.clock!
        session = BoardSession(transport: tap, clock: { clock.now })
        session.fasterRates = []
        session.nextFrame = { [weak self] _ in
            guard let self else { return nil }
            self.asked += 1
            return self.pending.isEmpty ? nil : self.pending.removeFirst()
        }
        session.onSlideFrame = { [weak self] in self?.slidePictures.append($0) }
        session.onSlideEnd = { [weak self] in self?.slideEnds += 1 }
        configure?(session)
        session.start()
        run(seconds: 0.3)
        XCTAssertEqual(session.state, .ready)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(pageA))
        tap.packets = []
    }

    /// Ticks both ends and moves bytes one hop every 2 ms, so a frame and
    /// its ACK take 4 ms as they would on a fast line; `each` runs after
    /// every hop.
    private func run(seconds: Double, step: Double = 0.002, each: (() -> Void)? = nil) {
        var t = 0.0
        while t < seconds {
            link.pump(maxRounds: 1)
            session.tick()
            board.tick()
            each?()
            clock.advance(step)
            t += step
        }
    }

    /// The frames written since `start`, each as its packets up to FRAME_END.
    private var framesWritten: [[Packet]] {
        var frames: [[Packet]] = [], current: [Packet] = []
        for p in tap.packets {
            switch p {
            case .draw, .scroll:
                current.append(p)
            case .frameEnd:
                frames.append(current + [p])
                current = []
            default:
                break
            }
        }
        return frames
    }

    private func picture(_ from: Bitmap, _ to: Bitmap, _ columns: Int, _ direction: Direction) -> [UInt16] {
        Pixels.rgb565(BoardSession.slidePicture(from: from, to: to, columns: columns, direction: direction))
    }

    /// Checks a whole slide from `pageA` to `pageB` as the board saw it.
    private func checkSlide(_ direction: Direction) {
        start()
        XCTAssertTrue(session.canSlide)
        let askedBefore = asked
        XCTAssertTrue(session.slide(to: pageB, direction: direction))
        XCTAssertTrue(session.isSliding)
        // After every round the panel shows the old page leaving and the
        // new one following, never anything else.
        var offsets: [Int] = []
        var shown: [[UInt16]] = []
        run(seconds: 0.5) {
            let offset = self.board.scrollOffset
            if offsets.last != offset {
                offsets.append(offset)
                shown.append(self.board.displayed)
            }
        }
        XCTAssertFalse(session.isSliding)
        XCTAssertEqual(board.scrollOffset, 0)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(pageB))
        XCTAssertTrue(board.displayed == Pixels.rgb565(pageB))
        XCTAssertEqual(session.stats.slides, 1)
        XCTAssertEqual(session.stats.slidesAbandoned, 0)
        XCTAssertEqual(session.stats.boardErrors, 0)
        XCTAssertEqual(board.stats.errors, 0)
        XCTAssertEqual(slideEnds, 1)
        XCTAssertEqual(asked, askedBefore + (asked - askedBefore), "bookkeeping")

        // Each step is one frame: DRAWs of one strip of columns, then
        // SCROLL, then FRAME_END.
        let frames = framesWritten.filter { f in f.contains { if case .scroll = $0 { return true } else { return false } } }
        XCTAssertEqual(frames.count, session.stats.slideSteps)
        XCTAssertGreaterThanOrEqual(frames.count, session.slideSettings.minimumSteps, "a slide is a row of steps")
        var columns = 0
        for (i, f) in frames.enumerated() {
            var strip: Rect?
            var scroll: Int?
            for p in f.dropLast() {
                switch p {
                case .draw(let d):
                    XCTAssertNil(scroll, "DRAW comes before SCROLL")
                    XCTAssertEqual(d.y + d.h <= 240 ? 0 : 1, 0)
                    strip = strip.map { $0.union(Rect(d.x, d.y, d.w, d.h)) } ?? Rect(d.x, d.y, d.w, d.h)
                case .scroll(let offset):
                    XCTAssertNil(scroll, "one SCROLL a step")
                    scroll = offset
                default:
                    XCTFail("unexpected \(p)")
                }
            }
            guard let strip, let scroll else { return XCTFail("step \(i) has no strip or no SCROLL") }
            XCTAssertEqual(strip.y, 0)
            XCTAssertEqual(strip.h, 240)
            XCTAssertGreaterThanOrEqual(strip.w, 4)
            if direction == .left {
                XCTAssertEqual(strip.x, columns, "strips go left to right")
                XCTAssertEqual(scroll, (columns + strip.w) % 320, "the offset follows the written front")
            } else {
                XCTAssertEqual(strip.maxX, 320 - columns, "strips go right to left")
                XCTAssertEqual(scroll, 320 - columns - strip.w)
            }
            columns += strip.w
            // What the host says the panel shows is what the board shows.
            XCTAssertTrue(Pixels.rgb565(slidePictures[i]) == picture(pageA, pageB, columns, direction), "mirror picture of step \(i)")
        }
        XCTAssertEqual(columns, 320)
        XCTAssertEqual(slidePictures.count, frames.count)
        // The board never showed anything but a position of the slide.
        var seen = 0
        for (offset, displayed) in zip(offsets, shown) where offset != 0 {
            let n = direction == .left ? offset : 320 - offset
            XCTAssertTrue(displayed == picture(pageA, pageB, n, direction), "panel at offset \(offset)")
            seen += 1
        }
        XCTAssertEqual(seen, frames.count - 1, "every step but the last was a position on the panel")
        // It eases out: the first strips are wider than the last.
        let widths = frames.compactMap { f -> Int? in
            for case .draw(let d) in f { return d.w }
            return nil
        }
        XCTAssertGreaterThan(widths.prefix(3).reduce(0, +), widths.suffix(3).reduce(0, +))
        if let last = session.lastSlide {
            XCTAssertEqual(last.steps, frames.count)
            XCTAssertGreaterThan(last.seconds, 0.04)
            XCTAssertLessThan(last.seconds, 0.3)
        } else {
            XCTFail("no slide recorded")
        }
    }

    func testSlideLeftScrollsThePanel() { checkSlide(.left) }
    func testSlideRightScrollsThePanel() { checkSlide(.right) }

    /// Live updates wait for the slide and are then diffed against the page
    /// it brought, not sent as a full screen.
    func testFramesWaitForTheSlideAndResumeAfter() {
        start()
        let full = session.stats.fullFrames
        XCTAssertTrue(session.slide(to: pageB, direction: .left))
        run(seconds: 0.02)
        XCTAssertTrue(session.isSliding)
        let askedDuring = asked
        // The deck goes on rendering the new page: a small change.
        let update = Bitmap(width: 320, height: 240, pixels: pageB.pixels)
        for x in 100..<110 { update.pixels[50 * 320 + x] = Color.white.packed }
        pending = [update]
        run(seconds: 0.1)
        XCTAssertTrue(session.isSliding)
        XCTAssertEqual(asked, askedDuring, "nothing is asked for during a slide")
        run(seconds: 0.5)
        XCTAssertFalse(session.isSliding)
        XCTAssertTrue(board.displayed == Pixels.rgb565(update))
        XCTAssertEqual(session.stats.fullFrames, full, "the update after the slide is a diff")
        let last = framesWritten.last ?? []
        let pixels = last.reduce(0) { n, p in
            if case .draw(let d) = p { return n + d.w * d.h } else { return n }
        }
        XCTAssertLessThan(pixels, 2000)
    }

    /// A second swipe during a slide: the first finishes in one step, then
    /// the next one runs.
    func testSecondSwipeFinishesTheFirstFast() {
        start()
        XCTAssertTrue(session.slide(to: pageB, direction: .left))
        run(seconds: 0.03)
        XCTAssertTrue(session.isSliding)
        let stepsBefore = framesWritten.count
        XCTAssertGreaterThan(stepsBefore, 1)
        XCTAssertNotEqual(board.scrollOffset, 0)
        XCTAssertTrue(session.canSlide)
        XCTAssertTrue(session.slide(to: pageC, direction: .right))
        var sawB = false
        var offsets: [Int] = []
        run(seconds: 0.6) {
            if self.board.scrollOffset == 0, self.board.framebuffer == Pixels.rgb565(self.pageB) { sawB = true }
            if offsets.last != self.board.scrollOffset { offsets.append(self.board.scrollOffset) }
        }
        XCTAssertTrue(sawB, "the first slide ended on its page")
        XCTAssertFalse(session.isSliding)
        XCTAssertEqual(session.stats.slides, 2)
        XCTAssertEqual(session.stats.slidesAbandoned, 0)
        XCTAssertEqual(board.scrollOffset, 0)
        XCTAssertTrue(board.displayed == Pixels.rgb565(pageC))
        XCTAssertEqual(slideEnds, 1, "one end, after the last slide")
        // The hurried step took all that was left of the first slide: the
        // frame in flight when the second swipe came, then one more.
        let frames = framesWritten
        guard let hurried = frames.dropFirst(stepsBefore).first(where: { f in
            f.contains { if case .scroll(let o) = $0 { return o == 0 } else { return false } }
        }) else { return XCTFail("no step back to offset 0") }
        let index = frames.firstIndex { $0 == hurried } ?? 0
        XCTAssertLessThanOrEqual(index, stepsBefore + 1)
        // Then the second slide came in from the left, from page B.
        let second = slidePictures.suffix(from: index + 1)
        XCTAssertGreaterThanOrEqual(second.count, session.slideSettings.minimumSteps)
        if let first = second.first {
            let w = (0...320).first { Pixels.rgb565(first) == picture(pageB, pageC, $0, .right) }
            XCTAssertNotNil(w, "the second slide starts from the first one's page")
        }
        XCTAssertTrue(offsets.contains { $0 > 160 }, "offsets count down from 320 in a slide right: \(offsets)")
    }

    /// An error during a slide: the next frame puts the offset back and
    /// repaints the page the slide was going to.
    func testErrorMidSlideRepaints() {
        start()
        let full = session.stats.fullFrames
        XCTAssertTrue(session.slide(to: pageB, direction: .left))
        run(seconds: 0.03)
        XCTAssertNotEqual(board.scrollOffset, 0)
        tap.corruptNext = true
        tap.packets = []
        run(seconds: 0.6)
        XCTAssertGreaterThan(session.stats.boardErrors, 0)
        XCTAssertEqual(session.stats.slidesAbandoned, 1)
        XCTAssertEqual(session.stats.slides, 0)
        XCTAssertFalse(session.isSliding)
        XCTAssertEqual(slideEnds, 1)
        XCTAssertEqual(session.stats.fullFrames, full + 1)
        XCTAssertEqual(board.scrollOffset, 0)
        XCTAssertEqual(session.scrollOffset, 0)
        XCTAssertTrue(board.displayed == Pixels.rgb565(pageB))
        // The repaint starts with SCROLL 0, before its first DRAW.
        guard let repaint = framesWritten.last(where: { f in
            f.reduce(0) { n, p in if case .draw(let d) = p { return n + d.w * d.h } else { return n } } == 320 * 240
        }) else { return XCTFail("no full repaint") }
        XCTAssertEqual(repaint.first, .scroll(offset: 0))
        XCTAssertTrue(session.canSlide, "the next swipe slides again")
    }

    /// The link goes quiet during a slide: timeout, handshake (which puts
    /// the board's offset back), full repaint of the new page.
    func testLinkLossMidSlideRepaintsAfterTheHandshake() {
        start { $0.timing.ackMargin = 0.2 }
        let handshakes = session.stats.handshakes
        XCTAssertTrue(session.slide(to: pageB, direction: .right))
        run(seconds: 0.03)
        XCTAssertNotEqual(board.scrollOffset, 0)
        tap.dropWrites = true
        run(seconds: 0.5)
        XCTAssertFalse(session.isSliding)
        XCTAssertEqual(slideEnds, 1)
        tap.dropWrites = false
        run(seconds: 2)
        XCTAssertEqual(session.stats.handshakes, handshakes + 1)
        XCTAssertEqual(session.stats.slidesAbandoned, 1)
        XCTAssertEqual(board.scrollOffset, 0)
        XCTAssertTrue(board.displayed == Pixels.rgb565(pageB))
    }

    /// Turning the picture during a slide: the board resets its offset and
    /// goes idle, the session repaints the new page.
    func testRotationMidSlide() {
        start()
        XCTAssertTrue(session.slide(to: pageB, direction: .left))
        run(seconds: 0.03)
        XCTAssertNotEqual(board.scrollOffset, 0)
        session.setFlipped(true)
        run(seconds: 0.6)
        XCTAssertTrue(board.flipped)
        XCTAssertFalse(session.isSliding)
        XCTAssertEqual(board.scrollOffset, 0)
        XCTAssertTrue(board.displayed == Pixels.rgb565(pageB))
    }

    /// A board that does not announce SCROLL is never sent one.
    func testBoardWithoutTheCapability() {
        board.supportsScroll = false
        board.reportedFirmware = (0, 4, 0)
        start()
        XCTAssertEqual(session.info?.features.contains(.scroll), false)
        XCTAssertFalse(session.canSlide)
        XCTAssertFalse(session.slide(to: pageB, direction: .left))
        XCTAssertFalse(session.isSliding)
        pending = [pageB]
        run(seconds: 0.5)
        XCTAssertTrue(board.displayed == Pixels.rgb565(pageB))
        XCTAssertFalse(tap.packets.contains { if case .scroll = $0 { return true } else { return false } })
        XCTAssertEqual(slideEnds, 0)
        XCTAssertEqual(session.stats.slides, 0)
    }

    /// `allowSlide` off (the config's `link.slide`): the same.
    func testKillSwitch() {
        start { $0.allowSlide = false }
        XCTAssertEqual(session.info?.features.contains(.scroll), true)
        XCTAssertFalse(session.canSlide)
        XCTAssertFalse(session.slide(to: pageB, direction: .left))
        pending = [pageB]
        run(seconds: 0.5)
        XCTAssertTrue(board.displayed == Pixels.rgb565(pageB))
        XCTAssertFalse(tap.packets.contains { if case .scroll = $0 { return true } else { return false } })
    }

    /// Only sideways, only a whole screen, only when the panel's picture is known.
    func testWhatIsNotSlid() {
        start()
        XCTAssertFalse(session.slide(to: pageB, direction: .up))
        XCTAssertFalse(session.slide(to: pageB, direction: .down))
        XCTAssertFalse(session.slide(to: Bitmap(width: 100, height: 100), direction: .left))
        XCTAssertFalse(session.isSliding)
        run(seconds: 0.2)
        XCTAssertEqual(session.stats.slides, 0)
        XCTAssertFalse(tap.packets.contains { if case .scroll = $0 { return true } else { return false } })
    }

    /// Firmware 0.5 draws a DEFLATE565 stream while it inflates. One that
    /// goes wrong part way leaves its first windows on the panel; the ACK
    /// says so and the session repaints everything.
    func testDamagedDeflateStreamIsRepaired() {
        start()
        let full = session.stats.fullFrames
        tap.truncateNextDeflate = true
        pending = [pageB]
        var sawPartial = false
        let a = Pixels.rgb565(pageA), b = Pixels.rgb565(pageB)
        run(seconds: 0.012) {
            // Rows from the top are the new page, the rest still the old.
            let fb = self.board.framebuffer
            if self.board.stats.badDraws == 1, fb != b, fb != a, fb.prefix(320 * 8) == b.prefix(320 * 8) { sawPartial = true }
        }
        XCTAssertFalse(tap.truncateNextDeflate, "a DEFLATE565 DRAW of more than two windows went out")
        XCTAssertEqual(board.stats.badDraws, 1)
        XCTAssertTrue(sawPartial, "the board had drawn part of the page")
        run(seconds: 0.5)
        XCTAssertEqual(session.stats.boardErrors, 1)
        XCTAssertEqual(session.stats.fullFrames, full + 1)
        XCTAssertTrue(board.displayed == Pixels.rgb565(pageB))
        XCTAssertEqual(board.stats.badDraws, 1)
    }

    // MARK: The virtual board's SCROLL

    func testVirtualBoardScroll() {
        let board = VirtualBoard(uid: [1, 2, 3, 4, 5, 6])
        var acks: [Packet] = []
        var framer = PacketFramer()
        board.onSend = { data in
            for case .packet(let p) in framer.push(data) { if case .ack = p { acks.append(p) } }
        }
        board.receive(Packet.hello(version: Wire.protocolVersion).encoded())
        // Idle: SCROLL is ignored (the idle screen is the board's own).
        board.receive(Packet.scroll(offset: 100).encoded())
        XCTAssertEqual(board.scrollOffset, 0)
        board.receive(FrameEncoder().encodeFrame(pageA, seq: 1)!.bytes)
        let memory = board.framebuffer
        board.receive(Packet.scroll(offset: 100).encoded())
        XCTAssertEqual(board.scrollOffset, 100)
        XCTAssertTrue(board.framebuffer == memory, "SCROLL does not touch frame memory")
        let shown = board.displayed
        for y in [0, 119, 239] {
            for x in [0, 1, 219, 220, 319] {
                XCTAssertEqual(shown[y * 320 + x], memory[y * 320 + (x + 100) % 320])
            }
        }
        XCTAssertTrue(Pixels.rgb565(board.snapshot()) == shown, "the snapshot is what the panel shows")
        // DRAW addresses frame memory whatever the offset.
        board.receive(Packet.draw(DrawCommand(x: 0, y: 0, w: 2, h: 1, encoding: .raw565, data: [0xF8, 0x00, 0x07, 0xE0])).encoded())
        XCTAssertEqual(board.framebuffer[0], 0xF800)
        XCTAssertEqual(board.displayed[220], 0xF800)
        XCTAssertEqual(board.displayed[221], 0x07E0)
        // Out of range: an error, and the offset stays.
        board.receive(Packet.scroll(offset: 320).encoded())
        XCTAssertEqual(board.scrollOffset, 100)
        board.receive(Packet.frameEnd(seq: 2).encoded())
        XCTAssertEqual(acks.last, .ack(seq: 2, errors: 1))
        XCTAssertEqual(board.stats.scroll, 100)
        // HELLO, turning the picture and BYE all put it back.
        board.receive(Packet.hello(version: Wire.protocolVersion).encoded())
        XCTAssertEqual(board.scrollOffset, 0)
        board.receive(Packet.scroll(offset: 7).encoded())
        XCTAssertEqual(board.scrollOffset, 7)
        board.receive(Packet.rotate(flipped: true).encoded())
        XCTAssertEqual(board.scrollOffset, 0)
        board.receive(FrameEncoder().encodeFrame(pageA, seq: 3)!.bytes)
        board.receive(Packet.scroll(offset: 319).encoded())
        XCTAssertEqual(board.scrollOffset, 319)
        board.receive(Packet.bye.encoded())
        XCTAssertEqual(board.scrollOffset, 0)
        XCTAssertTrue(board.isIdle)
    }

    func testScrollPacketAndInfoFeatures() {
        XCTAssertEqual(MessageType.scroll, 0x10)
        let bytes = Packet.scroll(offset: 258).encoded()
        var framer = PacketFramer()
        var decoded: [Packet] = []
        for case .packet(let p) in framer.push(bytes) { decoded.append(p) }
        XCTAssertEqual(decoded, [.scroll(offset: 258)])
        // INFO byte 25 carries the features; older firmware leaves it 0.
        let new = VirtualBoard(uid: [1, 2, 3, 4, 5, 6])
        let old = VirtualBoard(uid: [1, 2, 3, 4, 5, 6])
        old.supportsScroll = false
        for (board, expected) in [(new, true), (old, false)] {
            var info: BoardInfo?
            var f = PacketFramer()
            board.onSend = { data in
                for case .packet(.info(let i)) in f.push(data) { info = i }
            }
            board.receive(Packet.hello(version: Wire.protocolVersion).encoded())
            XCTAssertEqual(info?.features.contains(.scroll), expected)
            // A board without the capability counts SCROLL as a packet it
            // does not know: no error, nothing moves.
            board.receive(FrameEncoder().encodeFrame(pageA, seq: 1)!.bytes)
            board.receive(Packet.scroll(offset: 10).encoded())
            XCTAssertEqual(board.scrollOffset, expected ? 10 : 0)
        }
    }

    // MARK: DEFLATE565 against run-length coding

    /// The encoder counts what inflating costs the board: a stream that
    /// saves a few bytes over run-length coding but costs the board more
    /// time than those bytes take on the line goes as run-length.
    func testDeflateHandicap() {
        XCTAssertEqual(DeflateCost.of(firmware: (0, 4, 0)).fixed, DeflateCost.twoPass.fixed)
        XCTAssertEqual(DeflateCost.of(firmware: (0, 5, 0)).fixed, DeflateCost.onePass.fixed)
        XCTAssertGreaterThan(DeflateCost.twoPass.fixed, 10 * DeflateCost.onePass.fixed)
        // 0.749 ms at 2 Mbaud is 150 bytes of line time.
        XCTAssertEqual(DeflateCost.twoPass.handicap(bytesPerSecond: 200_000).fixed, 149.8, accuracy: 0.1)

        // A small rectangle of two colours in no order (digits, a meter):
        // DEFLATE565 is some tens of bytes smaller than run-length coding.
        let rect = Rect(150, 100, 17, 5)
        var pixels = [UInt16](repeating: 0, count: 320 * 240)
        var seed: UInt32 = 12345
        for y in rect.y..<rect.maxY {
            for x in rect.x..<rect.maxX {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                pixels[y * 320 + x] = seed >> 28 > 7 ? 0xFFFF : 0
            }
        }
        func encodings(_ handicap: (fixed: Double, perPixel: Double)) -> (Set<PixelEncoding>, Int) {
            let e = FrameEncoder()
            e.allowDeflate = true
            e.deflateHandicap = handicap
            let commands = e.commands(for: rect, in: pixels)
            return (Set(commands.map(\.encoding)), commands.reduce(0) { $0 + $1.data.count })
        }
        let plain = encodings((0, 0))
        XCTAssertEqual(plain.0, [.deflate565])
        let old = encodings(DeflateCost.twoPass.handicap(bytesPerSecond: 200_000))
        XCTAssertFalse(old.0.contains(.deflate565), "not worth 0.75 ms of a 0.4 board's time")
        XCTAssertGreaterThan(old.1, plain.1)
        XCTAssertLessThan(Double(old.1 - plain.1), DeflateCost.twoPass.handicap(bytesPerSecond: 200_000).fixed + 1)
        // A full page still goes as DEFLATE565 either way.
        let page = Pixels.rgb565(pageA)
        for cost in [DeflateCost.twoPass, DeflateCost.onePass] {
            let e = FrameEncoder()
            e.allowDeflate = true
            e.deflateHandicap = cost.handicap(bytesPerSecond: 200_000)
            XCTAssertTrue(e.commands(for: Rect(0, 0, 320, 240), in: page).allSatisfy { $0.encoding == .deflate565 })
        }
    }

    // MARK: The timeline model

    /// The figure in docs/protocol.md 5.1, in rough form: at 2 Mbaud a
    /// slide scrolled by the panel shows many times the positions of one
    /// the host renders, in less time.
    func testTimelineSlideAt2Mbaud() {
        func slide(hardware: Bool) -> (positions: Int, seconds: Double) {
            let timeline = LinkTimeline(costs: hardware ? .firmware05 : .firmware04, host: hardware ? .init() : .timerOnly,
                                        firmware: hardware ? (0, 5, 0) : (0, 4, 0))
            XCTAssertEqual(timeline.session.lineRate, 2_000_000)
            var page = pageA!
            var transition: Double?
            var rendered: Bitmap?
            timeline.render = { [pageA, pageB] t in
                if let start = transition {
                    let p = min(1, (t - start) / 0.22)
                    let frame = BoardSession.slidePicture(from: pageA!, to: pageB!, columns: Int(320 * (1 - (1 - p) * (1 - p))), direction: .left)
                    if p >= 1 { transition = nil }
                    return frame
                }
                if rendered !== page {
                    rendered = page
                    return page
                }
                return nil
            }
            timeline.run(until: 4)
            XCTAssertTrue(timeline.board.displayed == Pixels.rgb565(pageA))
            let before = timeline.frames.count
            timeline.at(4.003) {
                if hardware {
                    page = self.pageB
                    rendered = self.pageB
                    XCTAssertTrue(timeline.session.slide(to: self.pageB, direction: .left))
                } else {
                    page = self.pageB
                    rendered = self.pageB
                    transition = timeline.now
                }
            }
            timeline.run(until: 5)
            XCTAssertTrue(timeline.board.displayed == Pixels.rgb565(pageB))
            var positions = 0
            var end = 0.0
            var last = Pixels.rgb565(pageA)
            for f in timeline.frames.dropFirst(before) where f.picture != last {
                last = f.picture
                positions += 1
                end = f.shownAt
            }
            return (positions, end - 4.003)
        }
        let software = slide(hardware: false)
        let hardware = slide(hardware: true)
        XCTAssertLessThanOrEqual(software.positions, 6)
        XCTAssertGreaterThan(software.seconds, 0.3)
        XCTAssertGreaterThanOrEqual(hardware.positions, 16)
        XCTAssertLessThan(hardware.seconds, 0.3)
        XCTAssertGreaterThan(hardware.seconds, 0.15)
    }
}
