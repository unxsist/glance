import Foundation
import XCTest

import GlanceCockpit
import GlanceControl
@testable import GlanceRuntime

/// Plan limits in the engine: Codex's app-server (against a stand-in
/// script, never the real `codex`), the poll, the file between runs, the
/// API and the status line end to end. All in a scratch folder.
final class PlanLimitsEngineTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?

    override func setUpWithError() throws {
        dir = temporaryDirectory("glance-limits")
    }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    // A result shaped as Codex 0.174's schema says (values invented).
    static let codexResult = """
        {"rateLimits":{"limitId":"codex","planType":"plus",\
        "primary":{"usedPercent":34,"windowDurationMins":300,"resetsAt":1796780000},\
        "secondary":{"usedPercent":12,"windowDurationMins":10080,"resetsAt":1797200000},\
        "credits":{"hasCredits":false,"unlimited":false,"balance":null}}}
        """

    // MARK: Codex's answer

    func testReadingTheDocumentedResult() throws {
        let reading = CodexLimits.reading(from: try ControlJSON.parse(Data(Self.codexResult.utf8)))
        XCTAssertEqual(reading.plan, "plus")
        XCTAssertEqual(reading.windows, [
            LimitWindow(name: "primary", usedPercent: 34, resetsAt: 1_796_780_000, windowMinutes: 300),
            LimitWindow(name: "secondary", usedPercent: 12, resetsAt: 1_797_200_000, windowMinutes: 10_080),
        ])
        // The schema lets a window be null and its reset and length be missing.
        let sparse = CodexLimits.reading(from: try ControlJSON.parse(Data(#"{"rateLimits":{"primary":{"usedPercent":100},"secondary":null}}"#.utf8)))
        XCTAssertEqual(sparse.windows, [LimitWindow(name: "primary", usedPercent: 100)])
        XCTAssertNil(sparse.plan)
        XCTAssertTrue(CodexLimits.reading(from: try ControlJSON.parse(Data("{}".utf8))).windows.isEmpty)
    }

    func testOnlyTheAnswerToOurCallCounts() throws {
        XCTAssertNil(CodexLimits.answer(#"{"id":0,"result":{"userAgent":"x"}}"#), "the initialize reply")
        XCTAssertNil(CodexLimits.answer(#"{"method":"remoteControl/status/changed","params":{}}"#), "a notification")
        XCTAssertNil(CodexLimits.answer("not json"))
        // What Codex 0.174 answers without a sign-in.
        let unsigned = CodexLimits.answer(#"{"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":1}"#)
        if case .failure(let failure)? = unsigned {
            XCTAssertEqual(failure, .unavailable("codex account authentication required to read rate limits"))
        } else {
            XCTFail("expected a failure")
        }
        if case .failure(let failure)? = CodexLimits.answer(#"{"id":1,"error":{"code":-32603,"message":"boom"}}"#) {
            XCTAssertEqual(failure, .failed("boom"))
        } else {
            XCTFail("expected a failure")
        }
        XCTAssertEqual(try CodexLimits.answer(#"{"id":1,"result":\#(Self.codexResult)}"#)?.get().windows.count, 2)
        // The three lines we send are JSON objects with the documented methods.
        let sent = try CodexLimits.requests(version: "9").map { try ControlJSON.parse(Data($0.utf8)) }
        XCTAssertEqual(sent.map { $0["method"]?.string }, ["initialize", "initialized", "account/rateLimits/read"])
        XCTAssertEqual(sent[0]["params"]?["clientInfo"]?["name"]?.string, "glance")
        XCTAssertEqual(sent[0]["params"]?["clientInfo"]?["version"]?.string, "9")
        XCTAssertNil(sent[1]["id"], "a notification has no id")
    }

    /// A script that plays `codex app-server`: it answers `initialize`,
    /// sends a notification, and answers the limits call with `reply`.
    func fakeCodex(_ name: String = "codex", reply: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let script = """
            #!/bin/sh
            [ "$1" = "app-server" ] || exit 2
            echo "starting" >&2
            while IFS= read -r line; do
              case "$line" in
                *'"initialize"'*) echo '{"id":0,"result":{"userAgent":"fake"}}'; echo '{"method":"remoteControl/status/changed","params":{"status":"disabled"}}' ;;
                *'account/rateLimits/read'*) \(reply) ;;
              esac
            done
            """
        try script.write(to: url, atomically: true, encoding: .utf8)
        #if os(Windows)
        // npm installs codex as a .cmd on Windows; this one hands the same
        // script to Git for Windows' bash, so the pipes are real ones.
        let bash = (ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:\\Program Files") + "\\Git\\bin\\bash.exe"
        guard FileManager.default.fileExists(atPath: bash) else { throw XCTSkip("needs Git for Windows' bash to play codex app-server") }
        let wrapper = dir.appendingPathComponent(name + ".cmd")
        try "@\"\(bash)\" \"\(url.path)\" %*\r\n".write(to: wrapper, atomically: true, encoding: .utf8)
        return wrapper
        #else
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
        #endif
    }

    func testAskingAnAppServerOverItsPipes() throws {
        let env = ["PATH": "/usr/bin:/bin"]
        let good = try fakeCodex(reply: "echo '{\"id\":1,\"result\":\(Self.codexResult)}'")
        XCTAssertEqual(try CodexLimits.read(executable: good, environment: env, timeout: 10).get().windows.map(\.usedPercent), [34, 12])

        let unsigned = try fakeCodex("codex-unsigned", reply: #"echo '{"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":1}'"#)
        XCTAssertThrowsError(try CodexLimits.read(executable: unsigned, environment: env, timeout: 10).get()) { error in
            XCTAssertEqual(error as? CodexLimits.Failure, .unavailable("codex account authentication required to read rate limits"))
        }

        // One that never answers is given up on, and one that dies is noticed.
        let silent = try fakeCodex("codex-silent", reply: ":")
        let started = Date()
        XCTAssertThrowsError(try CodexLimits.read(executable: silent, environment: env, timeout: 1).get()) { XCTAssertEqual($0 as? CodexLimits.Failure, .timedOut) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let dying = try fakeCodex("codex-dying", reply: "exit 0")
        XCTAssertThrowsError(try CodexLimits.read(executable: dying, environment: env, timeout: 10).get()) {
            XCTAssertEqual($0 as? CodexLimits.Failure, .failed("codex app-server ended without an answer"))
        }
        XCTAssertThrowsError(try CodexLimits.read(executable: dir.appendingPathComponent("no-such-codex"), environment: env, timeout: 2).get())
    }

    // MARK: The poll

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private var time = Date(timeIntervalSince1970: 1_796_688_000)
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
        var now: Date { lock.lock(); defer { lock.unlock() }; return time }
        func advance(_ seconds: TimeInterval) { lock.lock(); time += seconds; lock.unlock() }
    }

    func testOnceAtStartThenEveryFiveMinutesWhileACodexSessionIsOpen() {
        let store = CockpitStore()
        let calls = Counter()
        let reading = CodexLimits.Reading(windows: [LimitWindow(name: "primary", usedPercent: 34, resetsAt: 1_796_780_000, windowMinutes: 300)], plan: "plus")
        let poller = CodexLimitsPoller(store: store) {
            calls.bump()
            return .success(reading)
        }
        poller.clock = { calls.now }
        poller.tick()
        XCTAssertEqual(calls.count, 1, "once at start")
        XCTAssertEqual(store.state.limits[.codex], PlanLimits(windows: reading.windows, receivedAt: calls.now, plan: "plus"))

        // No Codex session: however long it takes, nothing more is asked.
        calls.advance(3600)
        poller.tick()
        XCTAssertEqual(calls.count, 1)

        // A Claude Code session does not count; a Codex one does.
        store.update { state in
            var claude = CockpitSession(ref: SessionRef(host: "claude", id: "a"), createdAt: calls.now)
            claude.kind = .claude
            state.sessions[claude.ref] = claude
        }
        poller.tick()
        XCTAssertEqual(calls.count, 1)
        store.update { state in
            var codex = CockpitSession(ref: SessionRef(host: "codex", id: "b"), createdAt: calls.now)
            codex.kind = .codex
            state.sessions[codex.ref] = codex
        }
        poller.tick()
        XCTAssertEqual(calls.count, 2)
        calls.advance(299)
        poller.tick()
        XCTAssertEqual(calls.count, 2, "not before five minutes are over")
        calls.advance(2)
        poller.tick()
        XCTAssertEqual(calls.count, 3)

        // An ended session is not a reason to ask.
        store.update { $0.sessions[SessionRef(host: "codex", id: "b")]?.ended = true }
        calls.advance(600)
        poller.tick()
        XCTAssertEqual(calls.count, 3)
    }

    func testAFailedReadingKeepsTheLastNumbersAndNoCodexIsQuiet() {
        let store = CockpitStore()
        let held = PlanLimits(windows: [LimitWindow(name: "primary", usedPercent: 50)], receivedAt: Date(timeIntervalSince1970: 1_796_600_000))
        store.update { $0.limits[.codex] = held }
        let lines = Locked<[String]>([])
        let failing = CodexLimitsPoller(store: store) { .failure(.unavailable("not signed in")) }
        failing.log = { line in lines.mutate { $0.append(line) } }
        failing.tick()
        XCTAssertEqual(store.state.limits[.codex], held)
        XCTAssertEqual(lines.current, ["codex limits: no limits: not signed in"])
        // Codex is not installed: nothing happens and nothing is logged.
        let absent = CodexLimitsPoller(store: store) { nil }
        absent.log = { line in lines.mutate { $0.append(line) } }
        absent.tick()
        XCTAssertEqual(lines.current.count, 1)
    }

    // MARK: The engine

    func startEngine(_ configure: (inout GlanceEngine.Options) -> Void = { _ in }) throws -> (GlanceEngine, ControlClient) {
        var options = testOptions(dir)
        options.controlServer = true
        options.controlPort = 0
        options.controlToken = "limits-test-token"
        options.controlConfigURL = dir.appendingPathComponent("control.json")
        options.limitsFile = dir.appendingPathComponent("state/limits.json")
        configure(&options)
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        let port = try XCTUnwrap(e.controlServerStatus.url.flatMap { URL(string: $0)?.port })
        return (e, ControlClient(host: "127.0.0.1", port: UInt16(port), token: "limits-test-token", timeout: 20))
    }

    static let statusLineInput = """
        {"session_id":"abc","model":{"display_name":"Opus"},"context_window":{"used_percentage":8},"cost":{"total_cost_usd":0.42},
         "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":4102444800},"seven_day":{"used_percentage":41.2,"resets_at":4102444800}}}
        """

    func testTheStatusLineReachesThePageAndTheNumbersOutliveARestart() throws {
        let (first, client) = try startEngine()
        XCTAssertEqual(try client.call("GET", "/v1/agents/limits")["limits"]?.array?.count, 0)

        // Exactly what `glancectl statusline` does, against this engine.
        let line = StatusLine(chain: "printf mine", environment: ["PATH": "/usr/bin:/bin"], connect: { client })
        line.stateDirectory = dir.appendingPathComponent("stamps")
        let result = line.run(input: Data(Self.statusLineInput.utf8))
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "mine")
        XCTAssertEqual(result.outcome, "reported: limits")

        let claude = try XCTUnwrap(first.cockpit.state.limits[.claude])
        XCTAssertEqual(claude.windows.map(\.name), ["five_hour", "seven_day"])
        XCTAssertEqual(claude.windows.map(\.usedPercent), [23.5, 41.2])
        XCTAssertTrue(first.cockpit.state.sessions.isEmpty, "numbers alone make no session row")
        XCTAssertEqual(try client.call("GET", "/v1/agents/sessions")["sessions"]?.array?.count, 0)

        let listed = try XCTUnwrap(try client.call("GET", "/v1/agents/limits")["limits"]?.array?.first)
        XCTAssertEqual(listed["agent"]?.string, "claude")
        XCTAssertEqual(listed["windows"]?.array?.map { $0["label"]?.string }, ["5 HOURS", "WEEK"])
        XCTAssertEqual(listed["windows"]?.array?.first?["usedPercent"]?.double, 23.5)

        // With the hooks' session known, the same call also carries context and spend.
        _ = try client.call("POST", "/v1/agents/report", ["agent": "claude", "session": "abc", "event": "prompt"])
        line.minimumInterval = 0
        XCTAssertEqual(line.run(input: Data(Self.statusLineInput.utf8)).outcome, "reported: ok")
        let session = try XCTUnwrap(try client.call("GET", "/v1/agents/sessions")["sessions"]?.array?.first)
        XCTAssertEqual(session["status"]?.string, "running")
        XCTAssertEqual(session["contextPercent"]?.double, 8)
        XCTAssertEqual(session["cost"]?.double, 0.42)

        // The file is written, and a new engine starts with what it holds.
        let file = dir.appendingPathComponent("state/limits.json")
        let received = try XCTUnwrap(first.cockpit.state.limits[.claude]?.receivedAt)
        XCTAssertTrue(eventually { PlanLimitsFile.load(file)[.claude].map { abs($0.receivedAt.timeIntervalSince(received)) < 0.001 } ?? false })
        first.stop()
        engine = nil
        let (second, _) = try startEngine()
        let restored = try XCTUnwrap(second.cockpit.state.limits[.claude])
        XCTAssertEqual(restored.windows.map(\.usedPercent), [23.5, 41.2])
        XCTAssertEqual(restored.receivedAt.timeIntervalSince1970, received.timeIntervalSince1970, accuracy: 0.001, "as old as it was: the page says so")
    }

    func testWithoutAFileNothingIsKeptAndCodexIsOnlyAskedWhenTurnedOn() throws {
        let calls = Counter()
        let (off, _) = try startEngine {
            $0.limitsFile = nil
            $0.codexLimitsReader = { calls.bump(); return nil }
        }
        var report = AgentReport(agent: .claude, session: "x", event: .update)
        report.limits = [LimitWindow(name: "five_hour", usedPercent: 5)]
        off.agents.report(report)
        XCTAssertNotNil(off.cockpit.state.limits[.claude])
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("state").path))
        XCTAssertEqual(calls.count, 0, "an engine nobody asked does not start codex")
        off.stop()
        engine = nil

        // Turned on: one reading soon after start.
        let reading = CodexLimits.Reading(windows: [LimitWindow(name: "primary", usedPercent: 34, windowMinutes: 300)], plan: "plus")
        let (on, client) = try startEngine {
            $0.codexLimits = true
            $0.codexLimitsReader = { calls.bump(); return .success(reading) }
        }
        XCTAssertTrue(eventually { on.cockpit.state.limits[.codex]?.windows == reading.windows })
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try client.call("GET", "/v1/agents/limits")["limits"]?.array?.first?["plan"]?.string, "plus")
        on.stop()
        engine = nil

        // The switch in config.json turns the poll off.
        try Data(#"{"limits": {"codex": false}}"#.utf8).write(to: dir.appendingPathComponent("config.json"))
        let (quiet, _) = try startEngine {
            $0.limitsFile = nil
            $0.codexLimits = true
            $0.codexLimitsReader = { calls.bump(); return .success(reading) }
        }
        Thread.sleep(forTimeInterval: 2.6)
        XCTAssertEqual(calls.count, 1)
        XCTAssertNil(quiet.cockpit.state.limits[.codex])
    }

    func testTheConfigSwitch() throws {
        XCTAssertTrue(GlanceConfig().limits.codex)
        let off = GlanceConfig(json: try ControlJSON.parse(Data(#"{"limits": {"codex": false}, "theme": "amber"}"#.utf8)))
        XCTAssertFalse(off.limits.codex)
        XCTAssertEqual(off.json["limits"]?["codex"]?.bool, false)
        XCTAssertNil(GlanceConfig().json["limits"], "the default is not written")
        // A real engine's options turn both parts on.
        var options = GlanceEngine.Options()
        XCTAssertNil(options.limitsFile)
        XCTAssertFalse(options.codexLimits)
        options.usePlanLimits()
        XCTAssertEqual(options.limitsFile?.lastPathComponent, "limits.json")
        XCTAssertTrue(options.codexLimits)
    }
}
