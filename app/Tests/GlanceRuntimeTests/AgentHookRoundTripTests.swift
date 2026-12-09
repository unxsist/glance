import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceScreens
import XCTest

@testable import GlanceRuntime


/// The hook path end to end: a real engine with its control server and a
/// virtual board, `HookRunner` doing exactly what `glancectl hook` does, and
/// taps on the board. Every way it can end, and how long that takes.
final class AgentHookRoundTripTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine!
    var client: ControlClient!
    var board: String!

    let attended = ["CLAUDE_CODE_SESSION_ATTENDED": "1", "CLAUDE_CODE_ENTRYPOINT": "cli"]

    override func setUpWithError() throws {
        dir = temporaryDirectory("glance-hooks")
        try startEngine(withBoard: true)
    }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func startEngine(withBoard: Bool, configure: (inout GlanceEngine.Options) -> Void = { _ in }) throws {
        var options = testOptions(dir)
        options.controlServer = true
        options.controlPort = 0
        options.controlToken = "hook-test-token"
        options.controlConfigURL = dir.appendingPathComponent("control.json")
        configure(&options)
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        if withBoard {
            board = e.addVirtualBoard(name: "Desk")
            XCTAssertTrue(eventually { e.board(self.board)?.status == .live })
        }
        let port = try XCTUnwrap(e.controlServerStatus.url.flatMap { URL(string: $0)?.port })
        client = ControlClient(host: "127.0.0.1", port: UInt16(port), token: "hook-test-token", timeout: 20)
    }

    // Payloads as Claude Code 2.1.337 and Codex 0.174.0 send them (trimmed).
    func claude(_ event: String, session: String = "cc-1", _ extra: [String: ControlJSON] = [:]) -> Data {
        var p: [String: ControlJSON] = ["session_id": .string(session), "cwd": "/home/dev/proj", "hook_event_name": .string(event), "permission_mode": "default"]
        p.merge(extra) { $1 }
        return Data(ControlJSON.object(p).serialized().utf8)
    }

    func bashPermission(_ command: String, session: String = "cc-1") -> Data {
        claude("PermissionRequest", session: session, ["tool_name": "Bash", "tool_input": ["command": .string(command), "description": "run it"]])
    }

    func codex(_ event: String, _ extra: [String: ControlJSON] = [:]) -> Data {
        var p: [String: ControlJSON] = ["session_id": "cx-1", "cwd": "/home/dev/cproj", "hook_event_name": .string(event), "model": "gpt-6-luna", "turn_id": "t1"]
        p.merge(extra) { $1 }
        return Data(ControlJSON.object(p).serialized().utf8)
    }

    /// What Glance's OpenCode plugin hands to `glancectl hook opencode`
    /// (OpenCode 2.4.5 events, trimmed). The pid is the OpenCode server's,
    /// which is running: here this process stands in for it. The hub ends a
    /// local session whose process is gone after five quiet seconds and
    /// withdraws what it asked, so a made-up number is a request that lasts
    /// only as long as the test is fast.
    func opencode(_ type: String, session: String = "ses_oc1", _ data: [String: ControlJSON] = [:]) -> Data {
        var d = data
        d["sessionID"] = .string(session)
        let p: ControlJSON = [
            "hook_event_name": .string(type), "server": ["pid": .number(Double(ProcessInfo.processInfo.processIdentifier)), "version": "2.4.5"],
            "event": ["id": .string("evt_\(UUID().uuidString)"), "type": .string(type), "location": ["directory": "/home/dev/oproj"], "data": .object(d)],
        ]
        return Data(p.serialized().utf8)
    }

    func shellPermission(_ command: String, save: [ControlJSON] = ["echo *"]) -> Data {
        opencode("permission.asked", [
            "id": "per_1", "action": "shell", "resources": [.string(command)], "save": .array(save),
            "source": ["type": "tool", "messageID": "msg_1", "id": "call_1"],
        ])
    }

    func runner(_ adapter: HookAdapter, env: [String: String]? = nil) -> HookRunner {
        let client = self.client!
        return HookRunner(adapter: adapter, environment: env ?? attended, connect: { client })
    }

    /// Runs the hook in the background, as the agent would.
    func start(_ runner: HookRunner, _ input: Data) -> (XCTestExpectation, Locked<HookRunner.Result?>) {
        let done = expectation(description: "hook returns")
        let box = Locked<HookRunner.Result?>(nil)
        DispatchQueue.global().async {
            let r = runner.run(input: input)
            box.mutate { $0 = r }
            done.fulfill()
        }
        return (done, box)
    }

    /// Taps the attention marker until the request is open on the board.
    /// Waits for the screen instead of a fixed time: a busy CI runner can
    /// take longer than any sleep chosen here.
    func openRequest(file: StaticString = #filePath, line: UInt = #line) {
        var open = false
        for _ in 0..<5 where !open {
            engine.tap(board, at: Point(Display.width - 20, 12))
            open = eventually(timeout: 3) {
                self.engine.sync { (self.engine.controllers[self.board]?.screenCache["cockpit"] as? CockpitScreen)?.isAnswering ?? false }
            }
        }
        XCTAssertTrue(open, "the request opened on the board", file: file, line: line)
        // One more frame, so the pane has laid out its buttons.
        Thread.sleep(forTimeInterval: 0.4)
    }

    /// An answer key takes a tap only once the pane has drawn the whole
    /// request, which a slow runner may not have done yet: tap until the
    /// hook has its answer.
    func tapUntilAnswered(_ point: Point, _ result: Locked<HookRunner.Result?>) {
        for _ in 0..<10 where result.current == nil {
            engine.tap(board, at: point)
            _ = eventually(timeout: 1) { result.current != nil }
        }
    }

    var store: CockpitStore { engine.cockpit }

    func pendingPermission(_ host: String = "claude") -> PendingPermission? {
        store.state.attention.compactMap { item -> PendingPermission? in
            if case .permission(let p) = item, p.session.host == host { return p }
            return nil
        }.first
    }

    // MARK: Decisions

    func testAllowByTappingTheBoard() throws {
        XCTAssertEqual(runner(ClaudeHook()).run(input: claude("UserPromptSubmit", ["prompt": "clean up"])).outcome, "reported")
        let (done, result) = start(runner(ClaudeHook()), bashPermission("rm -rf build"))
        XCTAssertTrue(eventually { self.pendingPermission() != nil }, "the request reached the board")
        XCTAssertTrue(eventually { self.engine.board(self.board)?.attention == 1 })

        // The attention marker opens the request; ALLOW is the first answer.
        openRequest()
        tapUntilAnswered(Point(118, 212), result)
        wait(for: [done], timeout: 20)
        let out = try XCTUnwrap(result.current)
        XCTAssertEqual(out.outcome, "decided: allow")
        let json = try ControlJSON.parse(out.stdout)
        XCTAssertEqual(json["hookSpecificOutput"]?["decision"]?["behavior"]?.string, "allow")
        XCTAssertNil(pendingPermission())
    }

    func testDenyByTappingTheBoardForCodex() throws {
        let (done, result) = start(runner(CodexHook(), env: [:]), codex("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "rm notes.txt"]]))
        XCTAssertTrue(eventually { self.pendingPermission("codex") != nil })
        XCTAssertEqual(pendingPermission("codex")?.options, [.once, .reject], "no ALWAYS for Codex")
        XCTAssertTrue(eventually { self.engine.board(self.board)?.attention == 1 })
        openRequest()
        tapUntilAnswered(Point(250, 212), result)
        wait(for: [done], timeout: 20)
        let out = try XCTUnwrap(result.current)
        XCTAssertEqual(out.outcome, "decided: deny")
        XCTAssertEqual(try ControlJSON.parse(out.stdout)["hookSpecificOutput"]?["decision"]?["behavior"]?.string, "deny")
    }

    func testOpenCodeAllowByTappingTheBoard() throws {
        XCTAssertEqual(runner(OpenCodeHook(), env: [:]).run(input: opencode("session.inbox.enqueued", ["item": ["type": "user", "payload": ["text": "tidy up"]]])).outcome, "reported")
        let (done, result) = start(runner(OpenCodeHook(), env: [:]), shellPermission("echo tidy"))
        XCTAssertTrue(eventually { self.pendingPermission("opencode") != nil }, "the request reached the board")
        XCTAssertEqual(pendingPermission("opencode")?.options, [.once, .always, .reject], "OpenCode offered a pattern to remember")
        XCTAssertEqual(pendingPermission("opencode")?.detail, "echo tidy")
        XCTAssertTrue(eventually { self.engine.board(self.board)?.attention == 1 })

        openRequest()
        tapUntilAnswered(Point(118, 212), result)
        wait(for: [done], timeout: 20)
        let out = try XCTUnwrap(result.current)
        XCTAssertEqual(out.outcome, "decided: allow")
        // The plugin does exactly this, through OpenCode's own API.
        let op = try ControlJSON.parse(out.stdout)
        XCTAssertEqual(op["op"]?.string, "permission.reply")
        XCTAssertEqual(op["sessionID"]?.string, "ses_oc1")
        XCTAssertEqual(op["requestID"]?.string, "per_1")
        XCTAssertEqual(op["decision"]?.string, "once")
        XCTAssertNil(pendingPermission("opencode"))
        let session = try XCTUnwrap(store.state.session(SessionRef(host: "opencode", id: "ses_oc1")))
        XCTAssertEqual(session.kind, .openCode)
        XCTAssertEqual(session.projectName, "oproj")
    }

    func testOpenCodeAlwaysAndAnswerFromTheBoard() async throws {
        let (allowed, permission) = start(runner(OpenCodeHook(), env: [:]), shellPermission("echo tidy"))
        XCTAssertTrue(eventually { self.pendingPermission("opencode") != nil })
        try await store.reply(to: XCTUnwrap(pendingPermission("opencode")), .always)
        await fulfillment(of: [allowed], timeout: 10)
        XCTAssertEqual(try ControlJSON.parse(XCTUnwrap(permission.current).stdout)["decision"]?.string, "always")

        let form: ControlJSON = [
            "id": "frm_1", "sessionID": "ses_oc1", "title": "Questions", "metadata": ["kind": "question", "tool": ["id": "call_q"]],
            "fields": [["key": "q0", "title": "Runner", "description": "Which test runner?", "type": "string", "options": [["value": "vitest", "label": "vitest"], ["value": "jest", "label": "jest"]]]],
        ]
        let (answered, question) = start(runner(OpenCodeHook(), env: [:]), opencode("form.created", ["form": form]))
        XCTAssertTrue(eventually { self.store.state.attention.count == 1 })
        guard case .question(let asked)? = store.state.attention.first else { return XCTFail("no question") }
        try await store.answer(asked, choosing: ["jest"])
        await fulfillment(of: [answered], timeout: 10)
        let op = try ControlJSON.parse(XCTUnwrap(question.current).stdout)
        XCTAssertEqual(op["op"]?.string, "form.reply")
        XCTAssertEqual(op["formID"]?.string, "frm_1")
        XCTAssertEqual(op["answer"]?["q0"]?.string, "jest")
    }

    func testOpenCodeSessionItsServerAlreadyShowsIsLeftToThatCopy() throws {
        // The cockpit follows this OpenCode server over its API and has the session.
        let followed = SessionRef(host: "local", id: "ses_oc1")
        store.update {
            var host = HostState(id: "local", name: "This Mac", isLocal: true)
            host.connection = .live
            $0.hosts.append(host)
            $0.sessions[followed] = CockpitSession(ref: followed, createdAt: Date())
        }
        let started = Date()
        let out = runner(OpenCodeHook(), env: [:]).run(input: shellPermission("echo tidy"))
        XCTAssertEqual(out.stdout, "", "the plugin does nothing: the server copy has the request")
        XCTAssertEqual(out.outcome, "no board: elsewhere")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "and does not wait")
        XCTAssertNil(store.state.session(SessionRef(host: "opencode", id: "ses_oc1")), "one tile, not two")
    }

    func testQuestionAnsweredOnTheBoard() async throws {
        let input = claude("PermissionRequest", ["tool_name": "AskUserQuestion", "tool_input": ["questions": [[
            "question": "Which color?", "header": "Color", "multiSelect": false,
            "options": [["label": "Red", "description": "warm"], ["label": "Blue", "description": "cool"]],
        ]]]])
        let (done, result) = start(runner(ClaudeHook()), input)
        XCTAssertTrue(eventually { self.store.state.attention.count == 1 })
        guard case .question(let question)? = store.state.attention.first else { return XCTFail("no question") }
        try await store.answer(question, choosing: ["Blue"])
        await fulfillment(of: [done], timeout: 10)
        let out = try XCTUnwrap(result.current)
        let decision = try XCTUnwrap(try ControlJSON.parse(out.stdout)["hookSpecificOutput"]?["decision"])
        XCTAssertEqual(decision["behavior"]?.string, "allow")
        XCTAssertEqual(decision["updatedInput"]?["answers"]?["Which color?"]?.string, "Blue")
    }

    // MARK: A board that is out of step for a moment

    /// Makes the line to the virtual board carry nothing readable, either
    /// way, and waits until the session has noticed and started over: what
    /// a lost frame does on a real cable, held for as long as the test wants.
    func cutTheLine() throws {
        let transport = try XCTUnwrap(engine.sync { engine.controllers[board]?.link?.transport as? VirtualBoardTransport })
        engine.sync {
            engine.controllers[board]?.link?.session.timing.silenceTimeout = 0.2
            transport.faults.maxWorkingBaud = 0
        }
        XCTAssertTrue(eventually { self.engine.board(self.board)?.status == .connecting }, "the session is finding the board again")
    }

    func mendTheLine() throws {
        let transport = try XCTUnwrap(engine.sync { engine.controllers[board]?.link?.transport as? VirtualBoardTransport })
        engine.sync {
            transport.faults.maxWorkingBaud = nil
            engine.controllers[board]?.link?.session.timing.silenceTimeout = 5
        }
        XCTAssertTrue(eventually { self.engine.board(self.board)?.status == .live }, "the board is back")
    }

    /// A fresh engine and board with other options than `setUp` gave.
    func restartEngine(_ configure: (inout GlanceEngine.Options) -> Void) throws {
        engine.stop()
        try? FileManager.default.removeItem(at: dir)
        dir = temporaryDirectory("glance-hooks")  // the old config remembers the board
        try startEngine(withBoard: true, configure: configure)
    }

    func testARequestThatArrivesDuringAResyncStillGoesToTheBoard() throws {
        // Longer than any runner takes from the cut to the hook's report.
        try restartEngine { $0.resyncGrace = 60 }
        try cutTheLine()
        let (done, result) = start(runner(ClaudeHook()), bashPermission("make"))
        // Told "no board" here, the hook would return at once and the
        // request would only ever be in the terminal.
        let offered = eventually(timeout: 5) { self.pendingPermission() != nil }
        XCTAssertTrue(offered, "offered although the board is out of step right now: \(result.current?.outcome ?? "still waiting")")
        try mendTheLine()
        if offered {
            XCTAssertTrue(eventually { self.engine.board(self.board)?.attention == 1 })
            openRequest()
            tapUntilAnswered(Point(118, 212), result)
        }
        wait(for: [done], timeout: 20)
        XCTAssertEqual(result.current?.outcome, "decided: allow")
    }

    func testABoardThatStaysOutOfStepIsNotAskedForLong() throws {
        try restartEngine { $0.resyncGrace = 0.3 }
        try cutTheLine()
        Thread.sleep(forTimeInterval: 0.5)
        let started = Date()
        let out = runner(ClaudeHook()).run(input: bashPermission("make"))
        XCTAssertEqual(out.stdout, "")
        XCTAssertEqual(out.outcome, "no board: unseen")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "no waiting on a board that did not come back")
        XCTAssertNil(pendingPermission())
    }

    // MARK: Every way it can fail: the agent's own prompt stays in charge

    func testNobodyTapsInTime() throws {
        let started = Date()
        let out = runner(ClaudeHook(), env: attended.merging(["GLANCE_HOOK_WAIT": "1"]) { $1 }).run(input: bashPermission("make"))
        XCTAssertEqual(out.stdout, "")
        // Our window and the engine's expiry are the same second; either may close it.
        XCTAssertTrue(["timed out", "no decision: expired"].contains(out.outcome), out.outcome)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertNil(pendingPermission(), "taken off the board")
        XCTAssertEqual(store.state.session(SessionRef(host: "claude", id: "cc-1"))?.waitingFor, "approve in terminal")
    }

    func testAnsweredInTheTerminal() throws {
        let hook = runner(ClaudeHook())
        let (done, result) = start(hook, bashPermission("make"))
        XCTAssertTrue(eventually { self.pendingPermission() != nil })
        // The user picks "Yes" in Claude Code: the tool runs and reports.
        _ = runner(ClaudeHook()).run(input: claude("PostToolUse", ["tool_name": "Bash", "tool_input": ["command": "make", "description": "run it"], "tool_response": "ok"]))
        wait(for: [done], timeout: 5)
        XCTAssertEqual(result.current?.stdout, "")
        XCTAssertEqual(result.current?.outcome, "no decision: withdrawn")
        XCTAssertNil(pendingPermission())
    }

    func testTheAgentKillsTheHook() throws {
        let hook = runner(ClaudeHook())
        let (done, result) = start(hook, bashPermission("make"))
        XCTAssertTrue(eventually { self.pendingPermission() != nil })
        // The board has the request a moment before the hook has read the
        // engine's reply and knows what it waits for; kill it after that.
        XCTAssertTrue(eventually { hook.abandon() }, "what the SIGTERM handler does")
        wait(for: [done], timeout: 5)
        XCTAssertEqual(result.current?.stdout, "")
        XCTAssertNil(pendingPermission())
        let session = try XCTUnwrap(store.state.session(SessionRef(host: "claude", id: "cc-1")))
        XCTAssertFalse(session.isRunning, "Esc in Claude Code ended the turn")
        XCTAssertNil(session.waitingFor)
    }

    func testTheEngineStopsWhileTheHookWaits() throws {
        let (done, result) = start(runner(ClaudeHook()), bashPermission("make"))
        XCTAssertTrue(eventually { self.pendingPermission() != nil })
        let stopped = Date()
        engine.stop()
        wait(for: [done], timeout: 5)
        XCTAssertLessThan(Date().timeIntervalSince(stopped), 3)
        XCTAssertEqual(result.current?.stdout, "")
    }

    func testNoBoardShowsTheCockpit() throws {
        engine.stop()
        dir = temporaryDirectory("glance-hooks")  // the old config remembers the board
        try startEngine(withBoard: false)
        let started = Date()
        let out = runner(ClaudeHook()).run(input: bashPermission("make"))
        XCTAssertEqual(out.stdout, "")
        XCTAssertEqual(out.outcome, "no board: unseen")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "no waiting when nobody can tap")
        XCTAssertEqual(store.state.session(SessionRef(host: "claude", id: "cc-1"))?.status, .needsYou)
    }

    func testEngineDownBadTokenAndJunk() throws {
        // Wrong token: the server refuses; no decision.
        let port = client.http.port
        let bad = HookRunner(adapter: ClaudeHook(), environment: attended, connect: { ControlClient(host: "127.0.0.1", port: port, token: "wrong", timeout: 5) })
        XCTAssertEqual(bad.run(input: bashPermission("make")).stdout, "")
        XCTAssertNil(pendingPermission())

        for junk in ["", "{", "[]", #"{"hook_event_name":"PermissionRequest"}"#, #"{"session_id":7,"hook_event_name":"PermissionRequest"}"#] {
            let out = runner(ClaudeHook()).run(input: Data(junk.utf8))
            XCTAssertEqual(out.stdout, "", junk)
        }

        engine.stop()
        Thread.sleep(forTimeInterval: 0.5)  // the listener closes within 150 ms
        let started = Date()
        let down = runner(ClaudeHook()).run(input: bashPermission("make"))
        XCTAssertEqual(down.stdout, "")
        XCTAssertTrue(down.outcome.hasPrefix("engine unreachable"), down.outcome)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    // MARK: The HTTP API for other agents

    func testGenericHTTPInterface() throws {
        let reply = try client.call("POST", "/v1/agents/report", [
            "agent": "aider", "session": "a-1", "event": "tool", "directory": "/home/dev/site",
            "title": "Tidy CSS", "tool": ["name": "edit", "input": ["filePath": "/home/dev/site/main.css"]], "cost": 0.03,
        ])
        XCTAssertEqual(reply["status"]?.string, "ok")
        XCTAssertEqual(reply["host"]?.string, "aider")
        let list = try client.call("GET", "/v1/agents/sessions")
        let row = try XCTUnwrap(list["sessions"]?.array?.first { $0["session"]?.string == "a-1" })
        XCTAssertEqual(row["title"]?.string, "Tidy CSS")
        XCTAssertEqual(row["status"]?.string, "running")

        // Ask, poll, answer from the store, poll again.
        let ask = try client.call("POST", "/v1/agents/report", [
            "agent": "aider", "session": "a-1", "event": "permission", "wait": true, "timeout": 30,
            "permission": ["action": "bash", "detail": "npm publish"],
        ])
        XCTAssertEqual(ask["status"]?.string, "pending")
        let id = try XCTUnwrap(ask["request"]?.string)
        XCTAssertEqual(try client.call("GET", "/v1/agents/requests/\(id)?wait=0")["status"]?.string, "pending")
        let permission = try XCTUnwrap(pendingPermission("aider"))
        let answered = expectation(description: "answered")
        let store = self.store
        Task {
            try await store.reply(to: permission, .once)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 5)
        XCTAssertEqual(try client.call("GET", "/v1/agents/requests/\(id)?wait=5")["status"]?.string, "allow")

        // Without the token: refused.
        let anonymous = ControlClient(host: "127.0.0.1", port: client.http.port, token: "", timeout: 5)
        XCTAssertThrowsError(try anonymous.call("POST", "/v1/agents/report", ["agent": "x", "session": "y"]))
        // Malformed reports are refused without side effects.
        XCTAssertThrowsError(try client.call("POST", "/v1/agents/report", ["session": "no-agent"]))

        XCTAssertNoThrow(try client.call("DELETE", "/v1/agents/sessions/aider/a-1"))
        XCTAssertNil(store.state.session(SessionRef(host: "aider", id: "a-1")))
    }

    func testManyHooksAtOnce() throws {
        // Right after installing, every running session fires at once.
        let group = DispatchGroup()
        let failures = Locked(0)
        let client = self.client!
        let started = Date()
        for i in 0..<64 {
            group.enter()
            DispatchQueue.global().async {
                let r = HookRunner(adapter: ClaudeHook(), environment: self.attended, connect: { client })
                let out = r.run(input: self.claude("PreToolUse", session: "storm-\(i)", ["tool_name": "Read", "tool_input": ["file_path": "/x"]]))
                if out.outcome != "reported" { failures.mutate { $0 += 1 } }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 20), .success)
        XCTAssertEqual(failures.current, 0)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        XCTAssertEqual(engine.agents.sessions.count, 64)
    }
}
