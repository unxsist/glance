import Foundation
import GlanceCockpit
import XCTest

@testable import GlanceRuntime

/// The board's LED as a "needs you" light: the rule, the moments that
/// count as news, and what a board is actually sent.
final class AttentionLEDTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?
    let now = Date(timeIntervalSince1970: 1_796_646_480)

    override func setUp() { dir = temporaryDirectory("glance-led") }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func report(_ session: String, _ event: AgentReport.Event, waitingFor: String? = nil, parent: String? = nil) -> AgentReport {
        var r = AgentReport(agent: .claude, session: session, event: event)
        r.waitingFor = waitingFor
        r.parent = parent
        return r
    }

    func testAmberWhileSomethingWaitsRedForTenSecondsAfterAFailureOffOtherwise() {
        func color(_ enabled: Bool, _ waiting: Bool, _ since: Double?) -> [UInt8] {
            let c = AttentionLED.color(enabled: enabled, waiting: waiting, sinceFailure: since)
            return [c.r, c.g, c.b]
        }
        let off: [UInt8] = [0, 0, 0]
        let amber = [AttentionLED.waiting.r, AttentionLED.waiting.g, AttentionLED.waiting.b]
        let red = [AttentionLED.failed.r, AttentionLED.failed.g, AttentionLED.failed.b]
        XCTAssertEqual(color(true, false, nil), off, "off is the resting state")
        XCTAssertEqual(color(true, true, nil), amber)
        XCTAssertEqual(color(true, false, 0), red)
        XCTAssertEqual(color(true, false, 9.9), red)
        XCTAssertEqual(color(true, false, 10), off)
        XCTAssertEqual(color(true, true, 3), red, "the failure first")
        XCTAssertEqual(color(true, true, 10), amber, "and what waits is still there afterwards")
        XCTAssertEqual(color(false, true, 1), off, "never without the switch")
        // Dim, and amber is red with less green: no blue in either.
        XCTAssertLessThan(amber.map(Int.init).max()!, 64)
        XCTAssertLessThan(red.map(Int.init).max()!, 64)
        XCTAssertEqual(amber[2], 0)
        XCTAssertGreaterThan(amber[0], amber[1])
        XCTAssertEqual(red[1...], [0, 0])
    }

    func testSignalsNameTheMomentsNotTheHistory() {
        var state = CockpitState(now: now)
        var signals = SessionSignals()
        func apply(_ r: AgentReport) -> Set<SessionSignals.Event> {
            AgentReducer.apply(r, host: "claude", at: now, local: nil, to: &state)
            return signals.observe(state)
        }
        XCTAssertEqual(apply(report("a", .prompt)), [])
        XCTAssertEqual(apply(report("a", .failed)), [.failed])
        XCTAssertEqual(signals.observe(state), [], "said once")
        XCTAssertEqual(apply(report("a", .prompt)), [])
        XCTAssertEqual(apply(report("a", .waiting, waitingFor: "approve in terminal")), [.needsYou])
        XCTAssertEqual(apply(report("a", .tool)), [])
        XCTAssertEqual(apply(report("a", .done)), [.done])
        XCTAssertEqual(apply(report("a", .done)), [])

        // A session that is first seen already finished or failed is history.
        var old = CockpitState(now: now)
        AgentReducer.apply(report("b", .prompt), host: "claude", at: now, local: nil, to: &old)
        AgentReducer.apply(report("b", .failed), host: "claude", at: now, local: nil, to: &old)
        AgentReducer.apply(report("c", .prompt), host: "claude", at: now, local: nil, to: &old)
        AgentReducer.apply(report("c", .done), host: "claude", at: now, local: nil, to: &old)
        var fresh = SessionSignals()
        XCTAssertEqual(fresh.observe(old), [])
        // One that is first seen asking is news all the same.
        AgentReducer.apply(report("d", .waiting, waitingFor: "approve in terminal"), host: "claude", at: now, local: nil, to: &old)
        XCTAssertEqual(fresh.observe(old), [.needsYou])

        // A subagent that fails or finishes is its parent's business.
        var family = CockpitState(now: now)
        var third = SessionSignals()
        for r in [report("p", .prompt), report("kid", .prompt, parent: "p")] {
            AgentReducer.apply(r, host: "claude", at: now, local: nil, to: &family)
        }
        _ = third.observe(family)
        AgentReducer.apply(report("kid", .failed, parent: "p"), host: "claude", at: now, local: nil, to: &family)
        XCTAssertEqual(third.observe(family), [])
        AgentReducer.apply(report("p", .done), host: "claude", at: now, local: nil, to: &family)
        XCTAssertEqual(third.observe(family), [.done])
    }

    func testTheBoardsLEDFollowsWhatWaitsAndIsOffUnlessTurnedOn() throws {
        // The engine's clock, with a way to let ten seconds pass at once.
        let skipped = Locked(0.0)
        let started = ProcessInfo.processInfo.systemUptime
        var options = testOptions(dir)
        options.clock = { ProcessInfo.processInfo.systemUptime - started + skipped.current }
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        let id = e.addVirtualBoard()
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let board = try XCTUnwrap(e.virtualBoard(id))
        func led() -> [UInt8] { [board.led.r, board.led.g, board.led.b] }
        let amber = [AttentionLED.waiting.r, AttentionLED.waiting.g, AttentionLED.waiting.b]
        let red = [AttentionLED.failed.r, AttentionLED.failed.g, AttentionLED.failed.b]

        // Without the switch nothing lights, whatever waits.
        e.agents.report(report("a", .prompt))
        e.agents.report(report("a", .waiting, waitingFor: "approve in terminal"))
        XCTAssertTrue(eventually { e.board(id)?.attention == 1 })
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(led(), [0, 0, 0])

        e.setAttentionLED(id, true)
        XCTAssertTrue(eventually { led() == amber }, "amber while something waits, got \(led())")
        XCTAssertTrue(eventually { (try? GlanceConfig.load(from: options.configURL!))?.boards[id]?.attentionLED == true }, "saved")

        // The wait is over: off again.
        e.agents.report(report("a", .tool))
        XCTAssertTrue(eventually { led() == [0, 0, 0] }, "off when nothing waits, got \(led())")

        // A failure: red, and after ten seconds off by itself.
        e.agents.report(report("a", .failed))
        XCTAssertTrue(eventually { led() == red }, "red after a failure, got \(led())")
        skipped.mutate { $0 += 11 }
        XCTAssertTrue(eventually(timeout: 5) { led() == [0, 0, 0] }, "off ten seconds later, got \(led())")

        // An agent's question on this board lights it too.
        _ = try e.control.ask(["prompt": "Deploy?", "options": ["Yes", "No"], "wait": false, "focus": false, "board": .string(id)])
        XCTAssertTrue(eventually { led() == amber })
        e.setAttentionLED(id, false)
        XCTAssertTrue(eventually { led() == [0, 0, 0] }, "the switch turns it off at once")
        e.setAttentionLED(id, true)
        XCTAssertTrue(eventually { led() == amber })

        // The host leaves: the board is not left glowing.
        e.stop()
        XCTAssertTrue(eventually { led() == [0, 0, 0] }, "off when the engine stops, got \(led())")
        engine = nil
    }

    func testTheSwitchIsKeptInTheConfigAndLeftOutWhenOff() throws {
        var config = GlanceConfig()
        config.boards["a1"] = BoardSettings()
        XCTAssertFalse(config.boards["a1"]!.attentionLED, "off unless turned on")
        XCTAssertNil(config.json["boards"]?["a1"]?["attentionLED"], "the default is not written")
        config.boards["a1"]?.attentionLED = true
        XCTAssertEqual(config.json["boards"]?["a1"]?["attentionLED"]?.bool, true)
        XCTAssertEqual(GlanceConfig(json: config.json).boards["a1"]?.attentionLED, true)
    }
}
