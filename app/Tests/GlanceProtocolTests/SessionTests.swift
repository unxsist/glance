import Foundation
import GlanceCore
import XCTest

@testable import GlanceProtocol

/// A hand-driven clock shared by a session and its virtual board.
final class FakeClock {
    var now = 100.0
    func advance(_ seconds: Double) { now += seconds }
}

/// A transport that can lose bytes, for timeout tests.
final class LossyTransport: ByteTransport {
    var onReceive: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?
    let inner: VirtualBoardTransport
    var dropWrites = false

    init(_ inner: VirtualBoardTransport) {
        self.inner = inner
        inner.onReceive = { [weak self] in self?.onReceive?($0) }
        inner.onClose = { [weak self] in self?.onClose?($0) }
    }

    func write(_ data: Data) { if !dropWrites { inner.write(data) } }
    func close() { inner.close() }
}

final class SessionTests: XCTestCase {
    var clock: FakeClock!
    var board: VirtualBoard!
    var link: VirtualBoardTransport!
    var session: BoardSession!
    var frames: [Bitmap] = []
    var frameIndex = 0
    var logs: [String] = []

    override func setUp() {
        clock = FakeClock()
        let clock = self.clock!
        board = VirtualBoard(uid: [9, 8, 7, 6, 5, 4], clock: { clock.now })
        link = board.makeTransport()
        frames = Screens.frames(Gallery.all[0], count: 6)
    }

    private func makeSession(transport: ByteTransport? = nil) {
        let clock = self.clock!
        session = BoardSession(transport: transport ?? link, clock: { clock.now })
        session.wallClock = { (1_796_646_480, 60) }
        session.onLog = { [weak self] in self?.logs.append($0) }
        // A 10 fps animation, like a deck that only has a new frame every 0.1 s.
        var due = -Double.infinity
        session.nextFrame = { [weak self] now in
            guard let self, self.frameIndex < self.frames.count, now >= due else { return nil }
            due = now + 0.1
            defer { self.frameIndex += 1 }
            return self.frames[self.frameIndex]
        }
    }

    /// Ticks both ends and moves bytes until quiet.
    private func run(seconds: Double, step: Double = 0.02) {
        var t = 0.0
        while t < seconds {
            link.pump()
            session.tick()
            board.tick()
            link.pump()
            clock.advance(step)
            t += step
        }
    }

    func testHandshakeThenFramesPaceOnAck() {
        board.boot()
        makeSession()
        var states: [BoardSession.State] = []
        session.onStateChange = { states.append($0) }
        session.start()
        run(seconds: 1)
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(session.info?.uid, [9, 8, 7, 6, 5, 4])
        XCTAssertEqual(session.info?.panelKind, .virtual)
        XCTAssertTrue(logs.contains { $0.contains("virtual board") }, "boot log text reaches onLog: \(logs)")
        XCTAssertEqual(frameIndex, frames.count)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(frames[frameIndex - 1]))
        XCTAssertEqual(session.stats.acks, session.stats.framesSent)
        XCTAssertEqual(session.stats.fullFrames, 1)
        XCTAssertFalse(board.isIdle)
        XCTAssertEqual(states, [.ready])
    }

    func testOnlyOneFrameInFlight() {
        makeSession()
        session.start()
        link.pump(maxRounds: 2) // HELLO reaches the board, INFO comes back, frame 1 is written
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(session.stats.framesSent, 1)
        clock.advance(0.5)
        session.tick()
        XCTAssertEqual(session.stats.framesSent, 1, "no second frame before the ACK")
        link.pump()
        XCTAssertGreaterThan(session.stats.framesSent, 1)
    }

    func testHeartbeatKeepsBoardOutOfIdle() {
        makeSession()
        session.start()
        run(seconds: 12)
        XCTAssertFalse(board.isIdle)
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(session.stats.timeouts, 0)
    }

    func testBoardGoesIdleWithoutHostAndHostRepaintsAfter() {
        makeSession()
        session.start()
        run(seconds: 0.5)
        let shown = board.framebuffer
        session.close()
        link.pump()
        XCTAssertTrue(board.isIdle, "BYE shows the idle screen")
        XCTAssertTrue(board.framebuffer != shown)

        // A new host connects: the full frame comes back.
        frameIndex = frames.count - 1
        let link2 = board.makeTransport()
        link = link2
        makeSession(transport: link2)
        session.start()
        run(seconds: 0.5)
        XCTAssertFalse(board.isIdle)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(frames[frameIndex - 1]))
    }

    func testIdleTimeoutAndWakeByDraw() {
        board.receive(Packet.time(unix: 1_796_646_480, tzMinutes: 0).encoded())
        board.receive(Packet.draw(DrawCommand(x: 0, y: 0, w: 1, h: 1, encoding: .raw565, data: [0xFF, 0xFF])).encoded())
        XCTAssertFalse(board.isIdle)
        clock.advance(4.9)
        board.tick()
        XCTAssertFalse(board.isIdle)
        clock.advance(0.2)
        board.tick()
        XCTAssertTrue(board.isIdle)
        XCTAssertEqual(board.effectiveBacklight, 255 / 4)
        var infos: [BoardInfo] = []
        var framer = PacketFramer()
        board.onSend = { for case .packet(.info(let i)) in framer.push($0) { infos.append(i) } }
        board.receive(Packet.draw(DrawCommand(x: 5, y: 5, w: 1, h: 1, encoding: .raw565, data: [0x12, 0x34])).encoded())
        XCTAssertFalse(board.isIdle)
        XCTAssertEqual(infos.count, 1)
        XCTAssertTrue(infos[0].flags.contains(.idle))
        XCTAssertTrue(infos[0].flags.contains(.timeSynced))
        XCTAssertEqual(board.framebuffer[0], 0, "screen cleared on wake")
        XCTAssertEqual(board.framebuffer[5 * 320 + 5], 0x1234)
    }

    func testLostFrameTimesOutAndResyncs() {
        let lossy = LossyTransport(link)
        makeSession(transport: lossy)
        frames = Screens.frames(Gallery.all[0], count: 40)
        session.start()
        run(seconds: 0.1)
        XCTAssertEqual(session.state, .ready)
        lossy.dropWrites = true
        run(seconds: 0.3)
        lossy.dropWrites = false
        run(seconds: 3)
        XCTAssertGreaterThanOrEqual(session.stats.timeouts, 1)
        XCTAssertEqual(session.state, .ready)
        XCTAssertGreaterThanOrEqual(session.stats.handshakes, 2)
        XCTAssertGreaterThanOrEqual(session.stats.fullFrames, 2)
        run(seconds: 5)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(frames[frameIndex - 1]))
    }

    /// The engine draws the page inside `nextFrame`, when the line is free.
    /// However long that takes, the board's time starts when the frame is
    /// written: a slow draw is not a lost frame.
    func testASlowDrawDoesNotCountAgainstTheAck() {
        makeSession()
        session.start()
        run(seconds: 1)
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(session.stats.acks, session.stats.framesSent, "nothing in flight")
        let clock = self.clock!
        let picture = Screens.frames(Gallery.all[1], count: 1)[0]  // another page: most of the panel changes
        var drawn = false
        session.nextFrame = { _ in
            guard !drawn else { return nil }
            drawn = true
            clock.advance(2)  // two seconds to draw this one
            return picture
        }
        let sent = session.stats.framesSent
        session.tick()
        XCTAssertEqual(session.stats.framesSent, sent + 1)
        // The frame left this instant; the board has had no time at all.
        session.tick()
        XCTAssertEqual(session.state, .ready, "no resync: \(logs.suffix(2))")
        XCTAssertEqual(session.stats.timeouts, 0)
        link.pump()
        XCTAssertEqual(session.stats.acks, session.stats.framesSent)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(picture))
        // Nor is the draw part of what the link took to carry the frame.
        XCTAssertLessThan(session.largeFrameSeconds ?? 0, 0.5)
    }

    func testCorruptedFrameTriggersFullRepaint() {
        let corrupting = CorruptingTransport(link)
        makeSession(transport: corrupting)
        session.start()
        run(seconds: 0.2)
        let full = session.stats.fullFrames
        corrupting.corruptNext = true
        frames.append(Screens.noise(seed: 5))
        frames.append(Screens.frames(Gallery.all[0], count: 1)[0])
        run(seconds: 1)
        XCTAssertGreaterThan(session.stats.boardErrors, 0)
        XCTAssertEqual(session.stats.fullFrames, full + 1)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(frames[frameIndex - 1]))
    }

    func testBoardResetTriggersRepaint() {
        makeSession()
        session.start()
        run(seconds: 0.3)
        board.boot() // unsolicited INFO with boot flag
        run(seconds: 0.3)
        XCTAssertEqual(session.stats.handshakes, 2)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(frames[frameIndex - 1]))
    }

    func testTouchesBecomeEvents() {
        makeSession()
        var events: [TouchEvent] = []
        session.onTouch = { events.append($0) }
        var buttons: [Packet.ButtonEvent] = []
        session.onButton = { buttons.append($1) }
        session.start()
        run(seconds: 0.1)
        board.touch(.down, at: Point(10, 20))
        board.touch(.move, at: Point(400, -5))
        board.touch(.up, at: Point(30, 40))
        board.pressBoot(long: true)
        link.pump()
        XCTAssertEqual(events.map(\.phase), [.down, .move, .up])
        XCTAssertEqual(events.map(\.point), [Point(10, 20), Point(319, 0), Point(30, 40)])
        XCTAssertEqual(events[0].time, clock.now)
        XCTAssertEqual(buttons, [.down, .up, .longPress])
        XCTAssertTrue(board.flipped)
    }

    func testSettingsAreSentAndResentAfterHandshake() {
        makeSession()
        session.setBacklight(77)
        session.setLED(r: 1, g: 2, b: 3)
        session.setFlipped(true)
        session.start()
        run(seconds: 0.1)
        XCTAssertEqual(board.backlight, 77)
        XCTAssertTrue(board.led == (1, 2, 3))
        XCTAssertTrue(board.flipped)
        board.boot()
        board.receive(Packet.backlight(10).encoded())
        run(seconds: 0.1)
        XCTAssertEqual(board.backlight, 77)
    }

    func testRotationMidSessionRepaints() {
        makeSession()
        session.start()
        run(seconds: 0.8)
        let full = session.stats.fullFrames
        session.setFlipped(true)
        run(seconds: 0.2)
        XCTAssertTrue(board.flipped)
        XCTAssertEqual(session.stats.fullFrames, full + 1)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(frames[frameIndex - 1]))
        board.pressBoot(long: true) // the user turns it back on the board
        run(seconds: 0.2)
        XCTAssertFalse(board.flipped)
        XCTAssertEqual(session.stats.fullFrames, full + 2)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(frames[frameIndex - 1]))
    }

    func testVirtualBoardOnRealQueue() {
        let queue = DispatchQueue(label: "test.link")
        let board = VirtualBoard()
        let link = board.makeTransport(queue: queue)
        let session = BoardSession(transport: link, queue: queue)
        let frame = Screens.frames(Gallery.all[0], count: 1)[0]
        var sent = false
        session.nextFrame = { _ in
            defer { sent = true }
            return sent ? nil : frame
        }
        queue.async { session.start() }
        for _ in 0..<100 where queue.sync(execute: { session.stats.acks }) == 0 {
            Thread.sleep(forTimeInterval: 0.05)
        }
        queue.sync {
            XCTAssertTrue(board.framebuffer == Pixels.rgb565(frame))
            session.close()
        }
    }
}

/// Flips one byte in the middle of the next large write.
final class CorruptingTransport: ByteTransport {
    var onReceive: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?
    let inner: VirtualBoardTransport
    var corruptNext = false

    init(_ inner: VirtualBoardTransport) {
        self.inner = inner
        inner.onReceive = { [weak self] in self?.onReceive?($0) }
    }

    func write(_ data: Data) {
        var d = data
        if corruptNext, d.count > 1000 {
            corruptNext = false
            d[d.startIndex + d.count / 2] ^= 0x5A
        }
        inner.write(d)
    }

    func close() { inner.close() }
}
