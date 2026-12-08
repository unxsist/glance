import Foundation
import GlanceCore
import XCTest

@testable import GlanceProtocol

/// Finding the board's base rate (docs/protocol.md section 9) on a port that
/// cannot do 921600: what a CH340 under macOS did on 2026-12-08. The virtual
/// board follows the host the way the firmware does (gp_speed_undecoded).
final class BaseRateTests: XCTestCase {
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

    private func makeSession(on transport: VirtualBoardTransport? = nil, faster: [Int] = []) {
        let clock = self.clock!
        session = BoardSession(transport: transport ?? link, clock: { clock.now })
        session.fasterRates = faster
        session.onLog = { [weak self] in self?.logs.append($0) }
        var due = -Double.infinity
        session.nextFrame = { [weak self] now in
            guard let self, now >= due else { return nil }
            due = now + 0.25
            defer { self.frameIndex += 1 }
            return self.frames[self.frameIndex % self.frames.count]
        }
    }

    /// Runs both ends; returns the seconds until `until` held (nil: never).
    @discardableResult
    private func run(seconds: Double, step: Double = 0.01, until: (() -> Bool)? = nil) -> Double? {
        var t = 0.0
        while t < seconds {
            link.pump()
            session.tick()
            board.tick()
            link.pump()
            if let until, until() { return t }
            clock.advance(step)
            t += step
        }
        return nil
    }

    private func assertHealthy(at rate: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(session.state, .ready, "\(logs)", file: file, line: line)
        XCTAssertEqual(session.lineRate, rate, file: file, line: line)
        XCTAssertEqual(link.baudRate, rate, file: file, line: line)
        XCTAssertEqual(board.baudRate, rate, file: file, line: line)
        let acks = session.stats.acks
        run(seconds: 1.5)
        XCTAssertGreaterThan(session.stats.acks, acks, "frames flow", file: file, line: line)
        let expected = Pixels.rgb565(frames[(frameIndex - 1) % frames.count])
        XCTAssertTrue(board.framebuffer == expected, "board shows the last frame", file: file, line: line)
    }

    func testAPortThatDoes921600NeverLeavesIt() {
        makeSession()
        session.start()
        run(seconds: 6)
        assertHealthy(at: 921_600)
        XCTAssertEqual(session.baseRate, 921_600)
        XCTAssertEqual(session.stats.baseRateHops, 0)
        XCTAssertEqual(board.baseRate, 921_600)
        XCTAssertFalse(logs.contains { $0.contains("no answer") }, "\(logs)")
    }

    func testFindsTheBoardWhenThePortCannotDo921600() {
        link.faults.deadHostRates = [921_600]
        makeSession()
        var remembered: [Int] = []
        session.onBaseRate = { remembered.append($0) }
        board.boot()
        session.start()
        let took = run(seconds: 10) { self.session.state == .ready }
        XCTAssertNotNil(took, "\(logs)")
        XCTAssertLessThan(took ?? 99, 3.0, "one wait at 921600, then the board comes along")
        assertHealthy(at: 460_800)
        XCTAssertEqual(session.baseRate, 460_800)
        XCTAssertEqual(board.baseRate, 460_800)
        XCTAssertEqual(remembered, [460_800])
        XCTAssertTrue(logs.contains("no answer at 921600 baud; trying 460800"), "\(logs)")
        XCTAssertTrue(logs.contains("board answers at 460800 baud"), "\(logs)")
        // And it stays: no more hops while the link works.
        let hops = session.stats.baseRateHops
        run(seconds: 10)
        XCTAssertEqual(session.stats.baseRateHops, hops)
        assertHealthy(at: 460_800)
    }

    func testGoesDownToTheSlowestRate() {
        link.faults.deadHostRates = [921_600, 460_800, 230_400]
        makeSession()
        session.start()
        let took = run(seconds: 15) { self.session.state == .ready }
        XCTAssertNotNil(took, "\(logs)")
        XCTAssertLessThan(took ?? 99, 6.5)
        assertHealthy(at: 115_200)
    }

    func testARememberedRateIsTriedFirst() {
        link.faults.deadHostRates = [921_600]
        makeSession()
        session.preferredBaseRate = 460_800
        board.boot()   // the board itself starts at 921600 and has to come along
        session.start()
        let took = run(seconds: 5) { self.session.state == .ready }
        XCTAssertLessThan(took ?? 99, 1.0, "\(logs)")
        XCTAssertEqual(session.stats.baseRateHops, 0)
        assertHealthy(at: 460_800)
    }

    func testFirmwareBefore032OnAGoodPortIsUnaffected() {
        board.followsHostRate = false
        makeSession()
        session.start()
        run(seconds: 3)
        assertHealthy(at: 921_600)
        XCTAssertEqual(session.stats.baseRateHops, 0)
    }

    /// Old firmware only listens at 921600; on a port that cannot do it there
    /// is nothing to find. The session keeps looking without flooding the log.
    func testFirmwareBefore032OnADeadPortKeepsLookingQuietly() {
        board.followsHostRate = false
        link.faults.deadHostRates = [921_600]
        makeSession()
        session.start()
        run(seconds: 30)
        XCTAssertEqual(session.state, .connecting)
        XCTAssertGreaterThan(session.stats.baseRateHops, 10)
        XCTAssertLessThanOrEqual(logs.filter { $0.contains("no answer at") }.count, 4, "\(logs)")
        XCTAssertEqual(logs.filter { $0.contains("still looking") }.count, 1)
        XCTAssertEqual(board.baudRate, 921_600)
    }

    /// The board restarts (back at 921600) under a session that runs at
    /// 460800: it comes along again and says it restarted, so the host sends
    /// its settings and a whole picture again.
    func testABoardThatRestartsComesBackAndSaysSo() {
        link.faults.deadHostRates = [921_600]
        makeSession()
        session.setBacklight(77)
        session.start()
        run(seconds: 5)
        assertHealthy(at: 460_800)
        let handshakes = session.stats.handshakes

        board.boot()
        XCTAssertEqual(board.baudRate, 921_600)
        run(seconds: 3)
        XCTAssertGreaterThan(session.stats.handshakes, handshakes, "the host saw the restart: \(logs)")
        XCTAssertEqual(board.backlight, 77, "settings sent again")
        assertHealthy(at: 460_800)
    }

    /// The same with a host that has nothing to draw: only its heartbeat
    /// reaches the board.
    func testAnIdleHostsBoardComesBackAfterARestart() {
        link.faults.deadHostRates = [921_600]
        makeSession()
        session.start()
        run(seconds: 5)
        assertHealthy(at: 460_800)
        session.nextFrame = { _ in nil }
        run(seconds: 2)
        board.boot()
        run(seconds: 8)
        XCTAssertEqual(session.state, .ready, "\(logs)")
        XCTAssertEqual(board.baudRate, 460_800)
        XCTAssertFalse(board.isIdle && session.stats.acks == 0)
    }

    func testFasterRatesStartFromTheBaseRate() {
        link.faults.deadHostRates = [921_600]
        makeSession(faster: [2_000_000, 1_500_000])
        session.start()
        run(seconds: 6)
        assertHealthy(at: 2_000_000)
        XCTAssertEqual(session.baseRate, 460_800)
    }

    func testAFailedFasterRateFallsBackToTheBaseRate() {
        link.faults.deadHostRates = [921_600]
        link.faults.maxWorkingBaud = 1_000_000
        makeSession(faster: [2_000_000, 1_500_000])
        session.start()
        run(seconds: 20)
        assertHealthy(at: 460_800)
        XCTAssertEqual(session.stats.speedFallbacks, 2)
        XCTAssertEqual(session.baseRate, 460_800)
    }

    /// A board left at 460800 by one host is found by the next host, which
    /// starts at 921600 on a port that can do it.
    func testTheNextHostFindsABoardLeftAtAnotherRate() {
        link.faults.deadHostRates = [921_600]
        makeSession()
        session.start()
        run(seconds: 5)
        assertHealthy(at: 460_800)
        session.close()
        link.pump()   // BYE reaches the board

        link = board.makeTransport()
        makeSession()
        session.start()
        let took = run(seconds: 10) { self.session.state == .ready }
        XCTAssertNotNil(took, "\(logs)")
        assertHealthy(at: 921_600)
    }

    /// Without BYE (the app was killed) the board is still locked at 460800.
    func testTheNextHostFindsALockedBoardToo() {
        link.faults.deadHostRates = [921_600]
        makeSession()
        session.start()
        run(seconds: 5)
        assertHealthy(at: 460_800)
        session.nextFrame = nil

        link = board.makeTransport()
        makeSession()
        session.start()
        let took = run(seconds: 12) { self.session.state == .ready }
        XCTAssertNotNil(took, "\(logs)")
        XCTAssertLessThan(took ?? 99, 4.0)
        assertHealthy(at: session.baseRate)
    }
}
