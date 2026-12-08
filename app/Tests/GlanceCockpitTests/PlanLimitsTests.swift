import Foundation
import XCTest

@testable import GlanceCockpit

/// Plan limits: the window arithmetic, how reports merge, and what a
/// status-line report may and may not do to the cockpit.
final class PlanLimitsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_796_688_000)
    func after(_ seconds: Double) -> Double { now.timeIntervalSince1970 + seconds }

    // MARK: Windows

    func testLabelsAndLengths() {
        XCTAssertEqual(LimitWindow(name: "five_hour", usedPercent: 1).label, "5 HOURS")
        XCTAssertEqual(LimitWindow(name: "seven_day", usedPercent: 1).label, "WEEK")
        XCTAssertEqual(LimitWindow(name: "primary", usedPercent: 1, windowMinutes: 300).label, "5 HOURS")
        XCTAssertEqual(LimitWindow(name: "secondary", usedPercent: 1, windowMinutes: 10_080).label, "WEEK")
        XCTAssertEqual(LimitWindow(name: "x", usedPercent: 1, windowMinutes: 1440).label, "DAY")
        XCTAssertEqual(LimitWindow(name: "x", usedPercent: 1, windowMinutes: 43_200).label, "30 DAYS")
        XCTAssertEqual(LimitWindow(name: "x", usedPercent: 1, windowMinutes: 90).label, "90 MIN")
        // No length and a name that tells nothing: the name itself.
        XCTAssertEqual(LimitWindow(name: "primary", usedPercent: 1).label, "PRIMARY")
        XCTAssertNil(LimitWindow(name: "primary", usedPercent: 1).minutes)
    }

    func testPaceIsTheShareOfTheWindowThatHasPassed() throws {
        // A 5-hour window with one hour left: four fifths have passed.
        let w = LimitWindow(name: "five_hour", usedPercent: 50, resetsAt: after(3600))
        XCTAssertEqual(try XCTUnwrap(w.pace(at: now)), 0.8, accuracy: 1e-9)
        XCTAssertEqual(w.remaining(at: now), 3600)
        // Longer to go than the window is long (clock skew): the start, not below it.
        XCTAssertEqual(LimitWindow(name: "five_hour", usedPercent: 0, resetsAt: after(6 * 3600)).pace(at: now), 0)
        XCTAssertNil(LimitWindow(name: "primary", usedPercent: 5, resetsAt: after(60)).pace(at: now), "no length")
        XCTAssertNil(LimitWindow(name: "five_hour", usedPercent: 5).pace(at: now), "no reset time")
    }

    func testAWindowWhoseResetHasPassedStartsEmpty() {
        let w = LimitWindow(name: "five_hour", usedPercent: 64, resetsAt: after(-60))
        XCTAssertTrue(w.isReset(at: now))
        XCTAssertEqual(w.used(at: now), 0)
        XCTAssertNil(w.remaining(at: now))
        XCTAssertNil(w.pace(at: now))
        XCTAssertFalse(LimitWindow(name: "primary", usedPercent: 64).isReset(at: now), "no reset time: never reset")
    }

    // MARK: Merging

    func limits(_ windows: [LimitWindow], age: Double = 0) -> PlanLimits {
        PlanLimits(windows: windows, receivedAt: now.addingTimeInterval(-age))
    }

    func testWindowsAreOrderedShortestFirst() {
        let l = limits([LimitWindow(name: "seven_day", usedPercent: 1), LimitWindow(name: "five_hour", usedPercent: 2)])
        XCTAssertEqual(l.windows.map(\.name), ["five_hour", "seven_day"])
    }

    func testInOneWindowTheHigherNumberIsTheNewerOne() {
        let reset = after(3600)
        let held = limits([LimitWindow(name: "five_hour", usedPercent: 60, resetsAt: reset)], age: 30)
        // An idle session repeats what it last heard: older, lower.
        let lower = held.merging([LimitWindow(name: "five_hour", usedPercent: 23, resetsAt: reset + 20)], at: now)
        XCTAssertEqual(lower.windows[0].usedPercent, 60)
        XCTAssertEqual(lower.receivedAt, held.receivedAt, "old numbers do not make the held ones fresh")
        let higher = held.merging([LimitWindow(name: "five_hour", usedPercent: 61.5, resetsAt: reset)], at: now)
        XCTAssertEqual(higher.windows[0].usedPercent, 61.5)
        XCTAssertEqual(higher.receivedAt, now)
        // The same number again confirms it.
        XCTAssertEqual(held.merging([LimitWindow(name: "five_hour", usedPercent: 60, resetsAt: reset)], at: now).receivedAt, now)
    }

    func testALaterResetIsANewWindowAndReplaces() {
        let held = limits([LimitWindow(name: "five_hour", usedPercent: 97, resetsAt: after(-10))], age: 600)
        let merged = held.merging([LimitWindow(name: "five_hour", usedPercent: 2, resetsAt: after(5 * 3600))], at: now)
        XCTAssertEqual(merged.windows, [LimitWindow(name: "five_hour", usedPercent: 2, resetsAt: after(5 * 3600))])
    }

    func testAWindowThatIsOverNeverReplacesACurrentOne() {
        let held = limits([LimitWindow(name: "five_hour", usedPercent: 12, resetsAt: after(4 * 3600))], age: 60)
        let merged = held.merging([LimitWindow(name: "five_hour", usedPercent: 97, resetsAt: after(-3600))], at: now)
        XCTAssertEqual(merged.windows[0].usedPercent, 12)
        XCTAssertEqual(merged.receivedAt, held.receivedAt)
        // A reset that moved earlier but is still ahead is believed: newest wins.
        let moved = held.merging([LimitWindow(name: "five_hour", usedPercent: 3, resetsAt: after(3600))], at: now)
        XCTAssertEqual(moved.windows[0].usedPercent, 3)
    }

    func testWindowsTheReportDoesNotCarryAreKept() {
        let held = limits([
            LimitWindow(name: "five_hour", usedPercent: 20, resetsAt: after(3600)), LimitWindow(name: "seven_day", usedPercent: 40, resetsAt: after(86_400)),
        ], age: 60)
        let merged = held.merging([LimitWindow(name: "seven_day", usedPercent: 41, resetsAt: after(86_400))], at: now)
        XCTAssertEqual(merged.windows.map(\.usedPercent), [20, 41])
        // Without reset times there is nothing to compare: the newest report wins.
        let bare = limits([LimitWindow(name: "primary", usedPercent: 50)], age: 60).merging([LimitWindow(name: "primary", usedPercent: 10)], at: now)
        XCTAssertEqual(bare.windows[0].usedPercent, 10)
    }

    func testNegativeAndNonsenseNumbersAreTamed() {
        let merged = limits([]).merging([
            LimitWindow(name: "five_hour", usedPercent: -3), LimitWindow(name: "", usedPercent: 5), LimitWindow(name: "x", usedPercent: .nan),
        ], at: now)
        XCTAssertEqual(merged.windows, [LimitWindow(name: "five_hour", usedPercent: 0)])
    }

    func testTenMinutesMakesThemStale() {
        XCTAssertFalse(limits([], age: 599).isStale(at: now))
        XCTAssertTrue(limits([], age: 601).isStale(at: now))
    }

    // MARK: Reports

    static let documented = """
        {"agent": "claude", "session": "abc", "event": "update", "contextPercent": 8, "cost": 0.42,
         "limits": [{"name": "five_hour", "usedPercent": 23.5, "resetsAt": 1796780000, "windowMinutes": 300},
                    {"name": "seven_day", "usedPercent": 41.2, "resetsAt": 1797200000}]}
        """

    func testAReportCarriesLimitsAndContext() throws {
        let r = try AgentReport.decode(Data(Self.documented.utf8))
        XCTAssertEqual(r.limits, [
            LimitWindow(name: "five_hour", usedPercent: 23.5, resetsAt: 1_796_780_000, windowMinutes: 300),
            LimitWindow(name: "seven_day", usedPercent: 41.2, resetsAt: 1_797_200_000),
        ])
        XCTAssertEqual(r.contextPercent, 8)
        // A report without them still decodes.
        XCTAssertNil(try AgentReport.decode(Data(#"{"agent":"claude","session":"abc"}"#.utf8)).limits)
    }

    func apply(_ r: AgentReport, at: Date? = nil, to state: inout CockpitState) {
        AgentReducer.apply(r, host: "claude", at: at ?? now, local: "studio", to: &state)
    }

    func update(_ session: String, _ windows: [LimitWindow], context: Double? = nil) -> AgentReport {
        var r = AgentReport(agent: .claude, session: session, event: .update)
        r.limits = windows
        r.contextPercent = context
        return r
    }

    func testAnUpdateWithLimitsDoesNotChangeTheSessionsStatus() {
        var state = CockpitState(now: now)
        apply(AgentReport(agent: .claude, session: "s1", event: .prompt), to: &state)
        let ref = SessionRef(host: "claude", id: "s1")
        XCTAssertEqual(state.sessions[ref]?.status, .running)
        apply(update("s1", [LimitWindow(name: "five_hour", usedPercent: 23.5, resetsAt: after(3600))], context: 8), at: now.addingTimeInterval(1), to: &state)
        XCTAssertEqual(state.sessions[ref]?.status, .running)
        XCTAssertEqual(state.sessions[ref]?.contextPercent, 8)
        XCTAssertEqual(state.limits[.claude]?.windows.map(\.usedPercent), [23.5])

        var waiting = AgentReport(agent: .claude, session: "s1", event: .waiting)
        waiting.waitingFor = "approve in terminal"
        apply(waiting, at: now.addingTimeInterval(2), to: &state)
        apply(update("s1", [LimitWindow(name: "five_hour", usedPercent: 24, resetsAt: after(3600))]), at: now.addingTimeInterval(3), to: &state)
        XCTAssertEqual(state.sessions[ref]?.status, .needsYou, "still waiting")
    }

    func testAnUpdateWithLimitsForAnUnknownSessionMakesNoRow() {
        var state = CockpitState(now: now)
        apply(update("ghost", [LimitWindow(name: "five_hour", usedPercent: 23.5)]), to: &state)
        XCTAssertTrue(state.sessions.isEmpty)
        XCTAssertEqual(state.limits[.claude]?.windows.count, 1)
        // Nor does one with an empty list (a status line with no limits to report).
        apply(update("ghost", []), to: &state)
        XCTAssertTrue(state.sessions.isEmpty)
        // An update without `limits` is the generic API's and still makes one.
        apply(AgentReport(agent: .claude, session: "scripted", event: .update), to: &state)
        XCTAssertEqual(state.sessions.count, 1)
    }

    func testAnUpdateWithLimitsDoesNotBringAnEndedSessionBack() {
        var state = CockpitState(now: now)
        apply(AgentReport(agent: .claude, session: "s1", event: .start), to: &state)
        apply(AgentReport(agent: .claude, session: "s1", event: .end), at: now.addingTimeInterval(1), to: &state)
        let ended = state.sessions[SessionRef(host: "claude", id: "s1")]
        apply(update("s1", [LimitWindow(name: "five_hour", usedPercent: 5)]), at: now.addingTimeInterval(2), to: &state)
        XCTAssertEqual(state.sessions[SessionRef(host: "claude", id: "s1")], ended)
        XCTAssertEqual(ended?.ended, true)
    }

    func testTheNewestReportWinsAndOlderOnesAreIgnored() {
        var state = CockpitState(now: now)
        apply(update("a", [LimitWindow(name: "seven_day", usedPercent: 40, resetsAt: after(86_400))]), at: now, to: &state)
        // A report stamped before the held numbers (hooks arrive out of order).
        apply(update("b", [LimitWindow(name: "seven_day", usedPercent: 99, resetsAt: after(2 * 86_400))]), at: now.addingTimeInterval(-5), to: &state)
        XCTAssertEqual(state.limits[.claude]?.windows[0].usedPercent, 40)
        apply(update("b", [LimitWindow(name: "seven_day", usedPercent: 44, resetsAt: after(86_400))]), at: now.addingTimeInterval(5), to: &state)
        XCTAssertEqual(state.limits[.claude]?.windows[0].usedPercent, 44)
        XCTAssertEqual(state.limits[.claude]?.receivedAt, now.addingTimeInterval(5))
        // Limits are kept per agent.
        var codex = AgentReport(agent: .codex, session: "c", event: .update)
        codex.limits = [LimitWindow(name: "primary", usedPercent: 7)]
        AgentReducer.apply(codex, host: "codex", at: now, local: nil, to: &state)
        XCTAssertEqual(state.limitKinds, [.claude, .codex])
    }

    // MARK: The hub

    func testTheHubKeepsLimitsFromAnUnlistedSessionWithoutMakingARowOrAHost() {
        let store = CockpitStore(hosts: [], backends: [], clock: { [now] in now })
        var options = AgentHub.Options()
        options.sweepInterval = 3600
        let hub = AgentHub(store: store, options: options, clock: { [now] in now })
        defer { hub.stop() }
        let result = hub.report(update("ghost", [LimitWindow(name: "five_hour", usedPercent: 23.5, resetsAt: after(3600))]))
        XCTAssertEqual(result.status, "limits")
        XCTAssertTrue(store.state.sessions.isEmpty)
        XCTAssertTrue(store.state.hosts.isEmpty, "no Claude Code host appears for numbers alone")
        XCTAssertEqual(store.state.limits[.claude]?.windows.first?.usedPercent, 23.5)
        XCTAssertEqual(hub.report(update("ghost", [])).status, "unlisted")

        // A session the hooks reported takes the same report as an update.
        hub.report(AgentReport(agent: .claude, session: "s1", event: .prompt))
        XCTAssertEqual(hub.report(update("s1", [LimitWindow(name: "five_hour", usedPercent: 30, resetsAt: after(3600))], context: 12)).status, "ok")
        let session = store.state.session(SessionRef(host: "claude", id: "s1"))
        XCTAssertEqual(session?.status, .running)
        XCTAssertEqual(session?.contextPercent, 12)
        XCTAssertEqual(store.state.limits[.claude]?.windows.first?.usedPercent, 30)
    }

    // MARK: The file

    func testTheFileRoundTripsAndAMissingOrBrokenOneIsEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-limits-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state/limits.json")
        XCTAssertTrue(PlanLimitsFile.load(url).isEmpty)
        let limits: [AgentKind: PlanLimits] = [
            .claude: PlanLimits(windows: [LimitWindow(name: "five_hour", usedPercent: 23.5, resetsAt: 1_796_780_000, windowMinutes: 300)], receivedAt: now),
            .codex: PlanLimits(windows: [LimitWindow(name: "primary", usedPercent: 34)], receivedAt: now, plan: "plus"),
        ]
        try PlanLimitsFile.save(limits, to: url)
        XCTAssertEqual(PlanLimitsFile.load(url), limits)
        try Data("not json".utf8).write(to: url)
        XCTAssertTrue(PlanLimitsFile.load(url).isEmpty)
    }
}
