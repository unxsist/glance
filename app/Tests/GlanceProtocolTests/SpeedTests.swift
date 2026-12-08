import Foundation
import GlanceCore
import XCTest

@testable import GlanceProtocol

/// Line speed negotiation (docs/protocol.md section 9) between a session and
/// a virtual board whose transport models the line rate: bytes sent at one
/// rate and read at another arrive as garbage, and faults make rates unusable.
final class SpeedTests: XCTestCase {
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
        board = VirtualBoard(uid: [1, 2, 3, 4, 5, 6], clock: { clock.now })
        link = board.makeTransport()
        frames = Screens.frames(Gallery.all[0], count: 4)
    }

    private func makeSession(rates: [Int] = [2_000_000, 1_500_000]) {
        let clock = self.clock!
        session = BoardSession(transport: link, clock: { clock.now })
        session.fasterRates = rates
        session.onLog = { [weak self] in self?.logs.append($0) }
        // A slow animation that keeps going, so frames flow the whole time.
        var due = -Double.infinity
        session.nextFrame = { [weak self] now in
            guard let self, now >= due else { return nil }
            due = now + 0.25
            defer { self.frameIndex += 1 }
            return self.frames[self.frameIndex % self.frames.count]
        }
    }

    private func run(seconds: Double, step: Double = 0.01, ticking host: Bool = true) {
        var t = 0.0
        while t < seconds {
            link.pump()
            if host { session.tick() }
            board.tick()
            link.pump()
            clock.advance(step)
            t += step
        }
    }

    /// The board shows what the session last sent, and both ends agree.
    private func assertHealthy(at rate: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(session.state, .ready, "\(logs)", file: file, line: line)
        XCTAssertEqual(session.lineRate, rate, file: file, line: line)
        XCTAssertEqual(link.baudRate, rate, file: file, line: line)
        XCTAssertEqual(board.baudRate, rate, file: file, line: line)
        // Frames keep arriving and acknowledging.
        let acks = session.stats.acks
        run(seconds: 1.5)
        XCTAssertGreaterThan(session.stats.acks, acks, "frames flow", file: file, line: line)
        let expected = Pixels.rgb565(frames[(frameIndex - 1) % frames.count])
        XCTAssertTrue(board.framebuffer == expected, "board shows the last frame", file: file, line: line)
    }

    func testOffByDefault() {
        makeSession(rates: [])
        session.start()
        run(seconds: 2)
        XCTAssertFalse(logs.contains { $0.contains("asking") })
        assertHealthy(at: 921_600)
        XCTAssertEqual(BoardSession(transport: link).fasterRates, [], "off unless configured")
    }

    func testSwitchesToTheFastestRateTheBoardOffers() {
        makeSession()
        session.start()
        run(seconds: 2)
        XCTAssertEqual(session.stats.speedSwitches, 1)
        XCTAssertEqual(session.stats.speedFallbacks, 0)
        XCTAssertEqual(session.stats.handshakes, 1, "no second handshake for the switch")
        assertHealthy(at: 2_000_000)
        // Stays there: the heartbeat keeps the board from falling back.
        run(seconds: 10)
        assertHealthy(at: 2_000_000)
    }

    func testOnlyRatesTheBoardOffers() {
        board.maxBaud = 1_500_000
        makeSession()
        session.start()
        run(seconds: 2)
        assertHealthy(at: 1_500_000)
    }

    func testOldFirmwareIsNeverAsked() {
        board.maxBaud = 0  // like firmware 0.1: no max_baud in INFO, SPEED unknown
        makeSession()
        session.start()
        run(seconds: 3)
        XCTAssertEqual(session.info?.maxBaud, 0)
        XCTAssertFalse(logs.contains { $0.contains("asking") })
        assertHealthy(at: 921_600)
    }

    func testBoardRefusesARate() {
        makeSession(rates: [3_000_000, 2_000_000])
        board.maxBaud = 4_000_000  // advertises more than it can switch to
        session.start()
        run(seconds: 2)
        XCTAssertTrue(logs.contains { $0.contains("does not offer 3000000") }, "\(logs)")
        assertHealthy(at: 2_000_000)
    }

    /// The cable or bridge cannot carry 2 Mbaud: that attempt falls back and
    /// the next rate is tried.
    func testFallsBackWhenTheLineCannotCarryARate() {
        link.faults.maxWorkingBaud = 1_500_000
        makeSession()
        session.start()
        run(seconds: 8)
        XCTAssertEqual(session.stats.speedFallbacks, 1, "\(logs)")
        XCTAssertEqual(session.stats.speedSwitches, 1)
        assertHealthy(at: 1_500_000)
    }

    /// The owner hears which rates carried and which never did, so it can
    /// leave the dead ones out next time.
    func testReportsWhichRatesCarried() {
        link.faults.maxWorkingBaud = 1_500_000
        makeSession()
        var results: [String] = []
        session.onFasterRate = { rate, carried in results.append("\(rate) \(carried)") }
        session.start()
        run(seconds: 8)
        XCTAssertEqual(results, ["2000000 false", "1500000 true"], "\(logs)")
    }

    /// Nothing faster works: two strikes, then the session stays at 921600
    /// and stops asking.
    func testGivesUpAfterTwoStrikes() {
        link.faults.maxWorkingBaud = 921_600
        makeSession()
        session.start()
        run(seconds: 12)
        XCTAssertEqual(session.stats.speedFallbacks, 2, "\(logs)")
        XCTAssertEqual(session.stats.speedSwitches, 0)
        assertHealthy(at: 921_600)
        let asked = logs.filter { $0.contains("asking") }.count
        run(seconds: 10)
        XCTAssertEqual(logs.filter { $0.contains("asking") }.count, asked, "no more attempts")
    }

    /// Host to board works at 2 Mbaud but not back: the board passes its
    /// probation (HELLO arrived) yet the host never hears INFO. The host
    /// falls back; the board, receiving garbage, falls back after 2.5 s.
    func testOneWayFailureRecovers() {
        link.faults.maxWorkingBaudToHost = 921_600
        makeSession()
        session.start()
        run(seconds: 15)
        XCTAssertEqual(session.stats.speedFallbacks, 2, "\(logs)")
        assertHealthy(at: 921_600)
    }

    /// The host's driver refuses the rate after the board switched.
    func testHostPortRefusesTheRate() {
        link.faults.maxHostBaud = 921_600
        makeSession()
        session.start()
        run(seconds: 10)
        XCTAssertTrue(logs.contains { $0.contains("cannot run at") }, "\(logs)")
        assertHealthy(at: 921_600)
    }

    /// The board resets while at a fast rate (it boots at 921600). The host
    /// hears garbage, resyncs, falls back, and reconnects.
    func testBoardResetAtAFastRate() {
        makeSession(rates: [2_000_000])
        session.start()
        run(seconds: 2)
        XCTAssertEqual(board.baudRate, 2_000_000)
        board.boot()
        XCTAssertEqual(board.baudRate, 921_600)
        run(seconds: 10)
        XCTAssertEqual(session.stats.speedFallbacks, 1, "\(logs)")
        assertHealthy(at: 921_600)
    }

    /// The host vanishes without BYE (app killed, cable pulled): the board
    /// is back at 921600 within 2.5 s, so the next host finds it.
    func testBoardFallsBackWhenTheHostVanishes() {
        makeSession()
        session.start()
        run(seconds: 2)
        XCTAssertEqual(board.baudRate, 2_000_000)
        run(seconds: VirtualBoard.speedSilence + 0.1, ticking: false)
        XCTAssertEqual(board.baudRate, 921_600)
        // A new host at the default rate connects.
        let clock = self.clock!
        link = board.makeTransport()
        session = BoardSession(transport: link, clock: { clock.now })
        session.nextFrame = { [weak self] _ in self?.frames[0] }
        frameIndex = 1
        session.start()
        run(seconds: 1)
        XCTAssertEqual(session.state, .ready)
        XCTAssertTrue(board.framebuffer == Pixels.rgb565(frames[0]))
    }

    func testByeReturnsTheBoardToTheDefaultRate() {
        makeSession()
        session.start()
        run(seconds: 2)
        XCTAssertEqual(board.baudRate, 2_000_000)
        session.close()
        link.pump()
        XCTAssertEqual(board.baudRate, 921_600)
    }

    /// A SPEED reply that never comes (lost, or a board that switched
    /// without answering): the session times out, resyncs at 921600 and the
    /// board, after its probation, is found there.
    func testLostReplyRecovers() {
        makeSession(rates: [2_000_000])
        session.start()
        // Let the handshake happen, then break the line back to the host
        // just for the reply.
        for _ in 0..<20 {
            if case .requested = session.speedPhase { break }
            link.pump(maxRounds: 1)
        }
        XCTAssertEqual(session.state, .ready)
        if case .requested = session.speedPhase {} else { XCTFail("SPEED not sent: \(session.speedPhase)") }
        link.faults.maxWorkingBaudToHost = 0  // everything to the host is lost
        link.pump(maxRounds: 2)
        link.faults.maxWorkingBaudToHost = nil
        XCTAssertEqual(board.baudRate, 2_000_000, "the board switched")
        run(seconds: 6)
        XCTAssertTrue(logs.contains { $0.contains("no reply to SPEED") }, "\(logs)")
        assertHealthy(at: 921_600)
    }

    func testSpeedPacketsRoundTrip() {
        for p in [Packet.speed(baud: 2_000_000), .speedReply(baud: 1_500_000, status: 1)] {
            var framer = PacketFramer()
            XCTAssertEqual(framer.push(p.encoded()), [.packet(p)])
        }
        var info = BoardInfo()
        XCTAssertEqual(info.payload.count, 34, "older INFO layout without max_baud")
        info.maxBaud = 2_000_000
        XCTAssertEqual(info.payload.count, 38)
        XCTAssertEqual(BoardInfo(payload: info.payload)?.maxBaud, 2_000_000)
        XCTAssertEqual(BoardInfo(payload: Array(info.payload.prefix(34)))?.maxBaud, 0)
    }
}
