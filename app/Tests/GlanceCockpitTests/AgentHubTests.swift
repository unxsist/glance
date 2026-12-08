import Foundation
import XCTest

@testable import GlanceCockpit

/// Sessions reported by agent hooks: the store path, board requests and
/// their every ending, and aging out. Time is a fake clock.
final class AgentHubTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_796_688_000)
        var now: Date { lock.lock(); defer { lock.unlock() }; return value }
        func advance(_ seconds: TimeInterval) { lock.lock(); value += seconds; lock.unlock() }
    }

    var clock: Clock!
    var store: CockpitStore!
    var hub: AgentHub!

    override func setUp() {
        clock = Clock()
        let clock = self.clock!
        store = CockpitStore(hosts: [], backends: [], clock: { clock.now })
        var options = AgentHub.Options()
        options.sweepInterval = 3600  // tests call sweep() themselves
        hub = AgentHub(store: store, options: options, clock: { clock.now })
        hub.audience = { true }
        hub.localMachine = "studio"
        hub.processAlive = { _ in true }
    }

    override func tearDown() {
        hub.stop()
    }

    /// A Claude Code report for session `s1`.
    @discardableResult
    func report(_ event: AgentReport.Event, _ fill: (inout AgentReport) -> Void = { _ in }) -> AgentHub.ReportResult {
        report(.claude, "s1", event, fill)
    }

    @discardableResult
    func report(_ kind: AgentKind, _ session: String, _ event: AgentReport.Event, _ fill: (inout AgentReport) -> Void = { _ in }) -> AgentHub.ReportResult {
        var r = AgentReport(agent: kind, session: session, event: event)
        r.at = clock.now.timeIntervalSince1970
        r.machine = "studio"
        fill(&r)
        return hub.report(r)
    }

    func session(_ kind: AgentKind = .claude, _ id: String = "s1") -> CockpitSession? {
        store.state.session(SessionRef(host: kind.rawValue, id: id))
    }

    func bash(_ command: String) -> JSONValue { .object(["command": .string(command)]) }

    // MARK: Store path

    func testReportsBuildASessionTheCockpitReads() throws {
        report(.start) { $0.directory = "/Users/sam/code/app"; $0.model = "claude-sonnet-5"; $0.pid = 4242 }
        var s = try XCTUnwrap(session())
        XCTAssertEqual(s.kind, .claude)
        XCTAssertEqual(s.capabilities, [.approve, .answer], "Claude Code hooks can approve and answer, nothing else")
        XCTAssertEqual(s.projectName, "app")
        XCTAssertEqual(s.model?.id, "claude-sonnet-5")
        XCTAssertEqual(s.model?.providerID, "anthropic")
        XCTAssertNil(s.machine, "this computer")
        XCTAssertEqual(s.processID, 4242)
        XCTAssertEqual(store.state.host("claude")?.name, "Claude Code")
        XCTAssertFalse(s.isRunning)

        clock.advance(1)
        report(.prompt) { $0.prompt = "Fix the flaky webhook test\nand tell me why" }
        clock.advance(1)
        report(.tool) { $0.tool = .init(name: "Bash", id: "t1", input: self.bash("swift test")) }
        s = try XCTUnwrap(session())
        XCTAssertTrue(s.isRunning)
        XCTAssertEqual(s.status, .running)
        XCTAssertEqual(s.title, "Fix the flaky webhook test", "the first line names it until the agent does")
        XCTAssertEqual(s.tool?.name, "bash")
        XCTAssertTrue(s.activityLine.contains("swift test"), s.activityLine)

        clock.advance(1)
        report(.toolDone) { $0.tool = .init(name: "Bash", id: "t1", input: self.bash("swift test")) }
        report(.update) {
            $0.title = "Flaky webhook test"
            $0.cost = 0.12
            $0.usage = [.init(id: "m1", input: 10, output: 100), .init(id: "m1", input: 10, output: 100), .init(id: "m2", input: 5, output: 50)]
        }
        // The same usage again (a later transcript scan) counts once.
        report(.update) { $0.usage = [.init(id: "m2", input: 5, output: 50)] }
        s = try XCTUnwrap(session())
        XCTAssertNil(s.tool)
        XCTAssertEqual(s.title, "Flaky webhook test")
        XCTAssertEqual(s.cost, 0.12)
        XCTAssertTrue(s.capabilities.contains(.reportsCost))
        XCTAssertEqual(s.tokens.output, 150)

        clock.advance(1)
        report(.done) { $0.message = "Fixed: a race in the retry timer." }
        s = try XCTUnwrap(session())
        XCTAssertFalse(s.isRunning)
        XCTAssertEqual(s.status, .done)
        XCTAssertEqual(s.textTail, "Fixed: a race in the retry timer.")
        XCTAssertTrue(store.state.showsAgentKinds)
    }

    func testCodexTokensWithoutDollars() throws {
        report(.codex, "c1", .start) { $0.model = "gpt-6-luna" }
        report(.codex, "c1", .update) { $0.tokens = .init(input: 3613, output: 33, cacheRead: 11392, messages: ["resp_1"]) }
        report(.codex, "c1", .update) { $0.tokens = .init(input: 3613, output: 33, cacheRead: 11392, messages: ["resp_1"]) }
        report(.codex, "c1", .update) { $0.tokens = .init(input: 100, output: 7, messages: ["resp_2"]) }
        let s = try XCTUnwrap(session(.codex, "c1"))
        XCTAssertEqual(s.capabilities, [.approve])
        XCTAssertEqual(s.model?.providerID, "openai")
        XCTAssertEqual(s.tokens.output, 40, "each response counted once")
        XCTAssertEqual(s.cost, 0)
        XCTAssertFalse(s.capabilities.contains(.reportsCost))
    }

    func testLateReportsDoNotReviveAFinishedRun() throws {
        report(.prompt) { $0.prompt = "go" }
        clock.advance(2)
        report(.done)
        // A PreToolUse that raced the Stop hook arrives late, stamped earlier.
        report(.tool) { $0.at = self.clock.now.timeIntervalSince1970 - 1; $0.tool = .init(name: "Read", id: "t9", input: nil) }
        XCTAssertFalse(try XCTUnwrap(session()).isRunning)
        // A tool start after its own finish (async hooks) is ignored too.
        clock.advance(1)
        report(.prompt) { $0.prompt = "again" }
        report(.toolDone) { $0.tool = .init(name: "Read", id: "t10", input: nil) }
        report(.tool) { $0.tool = .init(name: "Read", id: "t10", input: nil) }
        XCTAssertNil(try XCTUnwrap(session()).tool)
    }

    func testRemoteMachinesAreNamed() throws {
        report(.start) { $0.machine = "buildbox" }
        XCTAssertEqual(try XCTUnwrap(session()).machine, "buildbox")
    }

    // MARK: Requests

    func testPermissionShowsOnTheBoardAndTheAnswerReachesTheReporter() async throws {
        report(.prompt) { $0.prompt = "push it" }
        let result = report(.permission) {
            $0.permission = .init(action: "Bash", input: self.bash("git push"), always: ["Bash(git push:*)"])
            $0.wait = true
            $0.timeout = 600
        }
        XCTAssertEqual(result.status, "pending")
        let id = try XCTUnwrap(result.request)
        let permission = try XCTUnwrap(session()?.permissions.first)
        XCTAssertEqual(permission.id, id)
        XCTAssertEqual(permission.action, "bash")
        XCTAssertEqual(permission.detail, "git push")
        XCTAssertEqual(permission.options, [.once, .always, .reject])
        XCTAssertEqual(permission.savePatterns, ["Bash(git push:*)"])
        XCTAssertEqual(permission.expiresAt, clock.now.addingTimeInterval(600))
        XCTAssertEqual(store.state.attention.count, 1)
        XCTAssertEqual(hub.poll(id, wait: 0), .pending)

        try await store.reply(to: permission, .always)
        XCTAssertEqual(hub.poll(id, wait: 0), .done(.allowed(always: true)))
        XCTAssertTrue(try XCTUnwrap(session()).permissions.isEmpty)
        do {
            try await store.reply(to: permission, .reject)
            XCTFail("answered twice")
        } catch {}
    }

    func testCodexPermissionHasNoAlwaysAndDenyCarriesThrough() async throws {
        let result = report(.codex, "c1", .permission) {
            $0.permission = .init(action: "Bash", input: self.bash("rm -rf build"))
            $0.wait = true
            $0.timeout = 20
        }
        let permission = try XCTUnwrap(session(.codex, "c1")?.permissions.first)
        XCTAssertEqual(permission.options, [.once, .reject])
        try await store.reply(to: permission, .reject)
        XCTAssertEqual(hub.poll(try XCTUnwrap(result.request), wait: 0), .done(.denied(message: nil)))
    }

    func testQuestionAnsweredOnTheBoard() async throws {
        let result = report(.question) {
            $0.question = .init(questions: [.init(question: "Which colour?", header: "Colour", options: [.init(label: "Red"), .init(label: "Blue")])])
            $0.wait = true
        }
        let question = try XCTUnwrap(session()?.questions.first)
        XCTAssertEqual(question.fields.first?.key, "Which colour?")
        XCTAssertEqual(question.fields.first?.options?.map(\.value), ["Red", "Blue"])
        try await store.answer(question, choosing: ["Blue"])
        XCTAssertEqual(hub.poll(try XCTUnwrap(result.request), wait: 0), .done(.answered(["Which colour?": ["Blue"]])))
    }

    func testDismissingAQuestionDeniesIt() async throws {
        let result = report(.question) {
            $0.question = .init(questions: [.init(question: "Name?", options: [])])
            $0.wait = true
        }
        try await store.cancel(try XCTUnwrap(session()?.questions.first))
        guard case .done(.denied) = hub.poll(try XCTUnwrap(result.request), wait: 0) else { return XCTFail("not denied") }
    }

    func testNoBoardMeansWaitingInTheTerminal() throws {
        hub.audience = { false }
        let result = report(.permission) {
            $0.permission = .init(action: "Bash", input: self.bash("ls"))
            $0.wait = true
        }
        XCTAssertEqual(result.status, "unseen")
        XCTAssertNil(result.request)
        let s = try XCTUnwrap(session())
        XCTAssertTrue(s.permissions.isEmpty)
        XCTAssertNotNil(s.waitingFor)
        XCTAssertEqual(s.status, .needsYou)
        XCTAssertEqual(store.state.attentionCount, 1, "it still needs you")
    }

    func testTheToolFinishingOrTheRunEndingWithdrawsTheRequest() throws {
        report(.prompt) { $0.prompt = "x" }
        let a = report(.permission) { $0.permission = .init(action: "Bash", input: self.bash("make")); $0.wait = true }
        // Answered in the terminal: the tool runs, and its PostToolUse arrives.
        report(.toolDone) { $0.tool = .init(name: "Bash", id: "t1", input: self.bash("make")) }
        XCTAssertEqual(hub.poll(try XCTUnwrap(a.request), wait: 0), .done(.withdrawn))
        XCTAssertTrue(try XCTUnwrap(session()).permissions.isEmpty)

        // A different tool finishing leaves it alone; the run ending does not.
        let b = report(.permission) { $0.permission = .init(action: "Bash", input: self.bash("make install")); $0.wait = true }
        report(.toolDone) { $0.tool = .init(name: "Bash", id: "t2", input: self.bash("make")) }
        XCTAssertEqual(hub.poll(try XCTUnwrap(b.request), wait: 0), .pending)
        report(.done)
        XCTAssertEqual(hub.poll(try XCTUnwrap(b.request), wait: 0), .done(.withdrawn))
    }

    func testWithdrawnByTheReporter() throws {
        report(.prompt) { $0.prompt = "x" }
        let a = report(.permission) { $0.permission = .init(action: "Bash", input: self.bash("a")); $0.wait = true }
        hub.withdraw(try XCTUnwrap(a.request), inTerminal: true)
        XCTAssertEqual(try XCTUnwrap(session()).waitingFor, "approve in terminal")
        XCTAssertTrue(try XCTUnwrap(session()).permissions.isEmpty)

        // Killed by the agent: nothing left waiting.
        report(.prompt) { $0.prompt = "y" }
        let b = report(.permission) { $0.permission = .init(action: "Bash", input: self.bash("b")); $0.wait = true }
        hub.withdraw(try XCTUnwrap(b.request))
        XCTAssertNil(try XCTUnwrap(session()).waitingFor)
        XCTAssertEqual(hub.poll("ag_nonexistent", wait: 0), .unknown)
    }

    func testRequestsExpireAndAbandonedOnesAreWithdrawn() throws {
        report(.prompt) { $0.prompt = "x" }
        let a = report(.permission) { $0.permission = .init(action: "Bash", input: self.bash("a")); $0.wait = true; $0.timeout = 20 }
        let id = try XCTUnwrap(a.request)
        clock.advance(10)
        XCTAssertEqual(hub.poll(id, wait: 0), .pending)  // still polled
        clock.advance(11)
        hub.sweep()
        XCTAssertEqual(hub.poll(id, wait: 0), .done(.expired))
        XCTAssertEqual(try XCTUnwrap(session()).waitingFor, "approve in terminal")

        // Nobody polls (the hook was SIGKILLed): withdrawn after the grace.
        let b = report(.permission) { $0.permission = .init(action: "Bash", input: self.bash("b")); $0.wait = true; $0.timeout = 600 }
        clock.advance(46)
        hub.sweep()
        XCTAssertEqual(hub.poll(try XCTUnwrap(b.request), wait: 0), .done(.withdrawn))
    }

    func testLongPollWakesOnTheAnswerAndStoppingLetsEveryoneGo() throws {
        let a = report(.permission) { $0.permission = .init(action: "Bash", input: self.bash("a")); $0.wait = true }
        let id = try XCTUnwrap(a.request)
        let hub = self.hub!
        let got = expectation(description: "poll returns")
        DispatchQueue.global().async {
            let status = hub.poll(id, wait: 10)
            XCTAssertEqual(status, .done(.withdrawn))
            got.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.1)
        hub.stop()  // the engine is shutting down
        wait(for: [got], timeout: 2)
    }

    // MARK: Aging

    func testSessionsAgeOut() throws {
        report(.prompt) { $0.pid = 999_999; $0.prompt = "x" }
        report(.codex, "c1", .start) { $0.pid = 4242 }
        report(.codex, "remote", .start) { $0.machine = "buildbox"; $0.pid = 1 }
        report(.claude, "quiet", .prompt) { $0.prompt = "y" }

        // The claude process is gone: its session ends (after a grace period).
        hub.processAlive = { $0 != 999_999 }
        clock.advance(2)
        hub.sweep()
        XCTAssertFalse(try XCTUnwrap(session()).ended, "within the grace period")
        clock.advance(4)
        hub.sweep()
        var s = try XCTUnwrap(session())
        XCTAssertTrue(s.ended)
        XCTAssertFalse(s.isRunning)
        XCTAssertEqual(s.activityLine, "ended")
        XCTAssertNotNil(session(.codex, "remote"), "a pid on another machine means nothing here")

        // Silent runs stop showing as running after 30 minutes.
        clock.advance(31 * 60)
        hub.sweep()
        XCTAssertFalse(try XCTUnwrap(session(.claude, "quiet")).isRunning)
        XCTAssertNil(session(), "ended sessions go after 15 minutes")

        // Idle sessions go after two hours.
        clock.advance(2 * 3600)
        hub.sweep()
        XCTAssertNil(session(.codex, "c1"))
        XCTAssertTrue(hub.sessions.isEmpty)
    }

    func testEndAndRemove() throws {
        report(.prompt) { $0.prompt = "x" }
        report(.end)
        let s = try XCTUnwrap(session())
        XCTAssertTrue(s.ended)
        XCTAssertFalse(s.isRunning)
        XCTAssertTrue(hub.remove(kind: .claude, session: "s1"))
        XCTAssertNil(session())
        XCTAssertFalse(hub.remove(kind: .claude, session: "s1"))
    }

    func testTheBoardCannotSteerHookSessions() async throws {
        report(.prompt) { $0.prompt = "x" }
        let ref = SessionRef(host: "claude", id: "s1")
        do {
            try await store.send("hello", to: ref)
            XCTFail("a hook cannot take a message")
        } catch {}
        do {
            try await store.interrupt(ref)
            XCTFail("a hook cannot stop the agent")
        } catch {}
    }

    // MARK: Reports from JSON (the generic interface)

    func testGenericReportJSONIsTolerant() throws {
        let json = #"{"agent": "Aider", "session": "a1", "event": "somethingNew", "title": "Refactor", "cost": 0.5, "extra": {"ignored": true}, "capabilities": ["approve", "nonsense"]}"#
        let r = try AgentReport.decode(Data(json.utf8))
        XCTAssertEqual(r.agent.rawValue, "aider")
        XCTAssertEqual(r.event, .update)
        hub.report(r)
        let s = try XCTUnwrap(store.state.session(SessionRef(host: "aider", id: "a1")))
        XCTAssertEqual(s.title, "Refactor")
        XCTAssertEqual(s.capabilities, [.approve, .reportsCost])
        XCTAssertThrowsError(try AgentReport.decode(Data(#"{"session": "x"}"#.utf8)), "agent is required")
    }
}
