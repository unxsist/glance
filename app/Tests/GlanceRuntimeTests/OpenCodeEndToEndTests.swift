import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceScreens
import XCTest

@testable import GlanceRuntime

/// The OpenCode path with the real program: a real `opencode serve`, the
/// plugin as `HookInstaller` writes it, the built `glancectl`, a real engine
/// with a virtual board, and a model that is a stub on localhost.
///
/// Everything OpenCode reads or writes lives in a temporary HOME; no
/// provider is logged in and no tokens are spent. Skipped when `opencode`
/// is not installed (set `GLANCE_TEST_OPENCODE` to point at one) or
/// `glancectl` has not been built next to the tests.
final class OpenCodeEndToEndTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine!
    var board: String!
    var stub: HTTPServer!
    var server: Process?
    var api: OpenCodeClient!
    var installer: HookInstaller!
    /// What the stub model was told the tools returned.
    let toolResults = ToolResults()

    var store: CockpitStore { engine.cockpit }
    var serverLog: URL { dir.appendingPathComponent("opencode.log") }
    var hookLog: URL { dir.appendingPathComponent("hooks.log") }

    override func setUpWithError() throws {
        dir = temporaryDirectory("glance-opencode")
        guard let glancectl = Self.builtTool("glancectl") else { throw XCTSkip("glancectl is not built next to the tests") }
        let environment = sandbox()
        guard let (opencode, version) = Self.findOpenCode(environment) else {
            throw XCTSkip("no opencode on PATH that runs in a temporary HOME (GLANCE_TEST_OPENCODE names one)")
        }
        guard version.hasPrefix("2.") else { throw XCTSkip("the plugin is written for OpenCode 2.x; found \(version)") }

        // The model: an OpenAI-compatible stub on this machine.
        let results = toolResults
        stub = HTTPServer { request in Self.stubModel(request, results) }
        try stub.start()

        // Glance: the engine, its control server and one board.
        var options = testOptions(dir)
        options.controlServer = true
        options.controlPort = 0
        options.controlToken = "opencode-test-token"
        options.controlConfigURL = dir.appendingPathComponent("control.json")
        engine = GlanceEngine(options: options)
        engine.start()
        board = engine.addVirtualBoard(name: "Desk")
        XCTAssertTrue(eventually { self.engine.board(self.board)?.status == .live })

        // OpenCode's configuration, then our plugin exactly as Install writes it.
        let config = environment["XDG_CONFIG_HOME"]! + "/opencode"
        try FileManager.default.createDirectory(atPath: config, withIntermediateDirectories: true)
        let settings: ControlJSON = [
            "model": "stub/stub-1", "share": "disabled", "autoupdate": false,
            "providers": ["stub": [
                "name": "Stub", "env": ["STUB_API_KEY"], "package": "@opencode/ai/providers/openai-compatible",
                "settings": ["baseURL": .string("http://127.0.0.1:\(stub.port)/v1")],
                "models": ["stub-1": ["name": "Stub One", "cost": ["input": 3, "output": 15]]],
            ]],
            "permissions": [["action": "shell", "resource": "*", "effect": "ask"]],
        ]
        try settings.serialized().write(toFile: config + "/opencode.json", atomically: true, encoding: .utf8)
        installer = HookInstaller(agent: .opencode, executable: glancectl, environment: environment)
        XCTAssertEqual(installer.place, config + "/plugins/glance.js")
        try HookInstaller.apply(try installer.plan())

        // A free port: take one, give it back.
        let probe = HTTPServer { _ in HTTPResponse(status: 404) }
        try probe.start()
        let port = probe.port
        probe.stop()

        _ = FileManager.default.createFile(atPath: serverLog.path, contents: nil)
        let log = try FileHandle(forWritingTo: serverLog)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: opencode)
        process.arguments = ["serve", "--port", "\(port)", "--hostname", "127.0.0.1"]
        process.environment = environment
        process.currentDirectoryURL = dir
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        try process.run()
        server = process
        api = OpenCodeClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, password: environment["OPENCODE_SERVER_PASSWORD"])
    }

    override func tearDown() {
        if let server, server.isRunning {
            server.terminate()
            #if os(Windows)
            // terminate() is TerminateProcess there: nothing softer to wait out.
            #else
            if !eventually(timeout: 5, { !server.isRunning }) { kill(server.processIdentifier, SIGKILL) }
            #endif
            server.waitUntilExit()
        }
        server = nil
        stub?.stop()
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// The environment OpenCode runs in: nothing of the user's own.
    func sandbox() -> [String: String] {
        let home = dir.appendingPathComponent("home").path
        let own = ProcessInfo.processInfo.environment
        var env = [
            "PATH": own["PATH"] ?? "/usr/bin:/bin", "HOME": home,
            "XDG_CONFIG_HOME": home + "/.config", "XDG_DATA_HOME": home + "/.local/share",
            "XDG_STATE_HOME": home + "/.local/state", "XDG_CACHE_HOME": home + "/.cache",
            "STUB_API_KEY": "stub", "OPENCODE_SERVER_PASSWORD": "opencode-test-password",
            "OPENCODE_DISABLE_AUTOUPDATE": "1",
            // Where the plugin's `glancectl` finds this test's engine.
            "GLANCE_CONTROL_CONFIG": dir.appendingPathComponent("control.json").path,
            "GLANCE_CONFIG": dir.appendingPathComponent("config.json").path,
            "GLANCE_HOOK_LOG": hookLog.path,
        ]
        for key in ["LANG", "TMPDIR"] { env[key] = own[key] }
        return env
    }

    // MARK: The test

    func testAPlainOpenCodeSessionOnTheBoard() async throws {
        let ready = await untilAsync(timeout: 90) { (try? await self.api.info()) != nil }
        XCTAssertTrue(ready, "opencode serve came up\n" + diagnostics())
        guard ready else { return }
        // A project per session: OpenCode runs one plugin instance per open
        // project, and an answer has to go through the right one.
        let project = dir.appendingPathComponent("shop")
        let site = dir.appendingPathComponent("site"), tools = dir.appendingPathComponent("tools"), notes = dir.appendingPathComponent("notes")
        for folder in [project, site, tools, notes] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        // 1. A tool call that needs permission: shown on the board, allowed
        //    there, and OpenCode runs it.
        let first = try await api.createSession(directory: project.path)
        let ref = SessionRef(host: "opencode", id: first.id)
        try await api.prompt(sessionID: first.id, text: "Please RUN the thing")
        XCTAssertTrue(eventually(timeout: 90) { self.pendingPermission() != nil }, "the permission request reached Glance\n" + diagnostics())
        let permission = try XCTUnwrap(pendingPermission())
        XCTAssertEqual(permission.session, ref)
        XCTAssertEqual(permission.detail, "echo glance-e2e")
        XCTAssertEqual(permission.options, [.once, .always, .reject])
        XCTAssertEqual(permission.savePatterns, ["echo *"])
        var session = try XCTUnwrap(store.state.session(ref))
        XCTAssertEqual(session.kind, .openCode)
        XCTAssertEqual(session.projectName, "shop")
        XCTAssertEqual(session.status, .needsYou)
        XCTAssertEqual(session.model?.id, "stub-1")
        XCTAssertNil(session.machine, "this computer")
        XCTAssertEqual(session.processID, server?.processIdentifier, "the OpenCode server")
        XCTAssertTrue(toolResults.current.isEmpty, "nothing ran before the answer")

        XCTAssertTrue(eventually { self.engine.board(self.board)?.attention == 1 })
        openRequest()
        for _ in 0..<10 where pendingPermission() != nil {
            engine.tap(board, at: Point(118, 212))  // ALLOW
            _ = eventually(timeout: 1) { self.pendingPermission() == nil }
        }
        XCTAssertNil(pendingPermission(), "answered on the board")
        XCTAssertTrue(eventually(timeout: 60) { self.store.state.session(ref)?.status == .done }, "the run finished\n" + diagnostics())
        XCTAssertTrue(toolResults.current.contains { $0.contains("glance-e2e") }, "OpenCode ran the command the board allowed: \(toolResults.current)")
        // Spend arrives just after the run ends.
        XCTAssertTrue(eventually(timeout: 20) { (self.store.state.session(ref)?.cost ?? 0) > 0 }, "dollars, from OpenCode's own count")
        session = try XCTUnwrap(store.state.session(ref))
        XCTAssertGreaterThan(session.tokens.input, 0)
        XCTAssertGreaterThan(session.tokens.output, 0)
        XCTAssertTrue(session.capabilities.contains(.reportsCost))
        XCTAssertTrue(session.textTail.contains("All done."), session.textTail)
        XCTAssertTrue(eventually(timeout: 20) { self.store.state.session(ref)?.title == "Stub title" }, "the name OpenCode gave it: \(store.state.session(ref)?.title ?? "")")

        // 2. A question: answered on the board, and OpenCode gets the answer.
        let second = try await api.createSession(directory: site.path)
        try await api.prompt(sessionID: second.id, text: "ASK me something")
        XCTAssertTrue(eventually(timeout: 60) { self.pendingQuestion() != nil }, "the question reached Glance\n" + diagnostics())
        let question = try XCTUnwrap(pendingQuestion())
        XCTAssertEqual(question.session.id, second.id)
        XCTAssertEqual(question.fields.first?.key, "Which test runner should the project use?")
        XCTAssertEqual(question.fields.first?.options?.map(\.value), ["vitest", "jest"])
        try await store.answer(question, choosing: ["jest"])
        XCTAssertTrue(eventually(timeout: 60) { self.store.state.session(SessionRef(host: "opencode", id: second.id))?.status == .done }, "the run went on\n" + diagnostics())
        XCTAssertTrue(toolResults.current.contains { $0.contains("jest") }, "OpenCode got the board's answer: \(toolResults.current)")

        // 3. The provider refuses: the session shows as failed, with the reason.
        let third = try await api.createSession(directory: tools.path)
        try await api.prompt(sessionID: third.id, text: "FAIL please")
        let failing = SessionRef(host: "opencode", id: third.id)
        XCTAssertTrue(eventually(timeout: 60) { self.store.state.session(failing)?.status == .failed }, "the failure reached Glance\n" + diagnostics())
        XCTAssertEqual(store.state.session(failing)?.lastError, "stub provider says no")

        // 4. Answered in OpenCode itself (as its terminal dialog does): the
        //    request leaves the board and the run goes on.
        let fourth = try await api.createSession(directory: notes.path)
        try await api.prompt(sessionID: fourth.id, text: "RUN it once more")
        XCTAssertTrue(eventually(timeout: 60) { self.pendingPermission()?.session.id == fourth.id }, "the second request reached Glance\n" + diagnostics())
        let asked = try await api.permissions(sessionID: fourth.id)
        try await api.replyPermission(sessionID: fourth.id, requestID: try XCTUnwrap(asked.first?.id), decision: .once)
        XCTAssertTrue(eventually(timeout: 20) { self.pendingPermission() == nil }, "taken off the board\n" + diagnostics())
        XCTAssertTrue(eventually(timeout: 60) { self.store.state.session(SessionRef(host: "opencode", id: fourth.id))?.status == .done })

        XCTAssertEqual(store.state.sessions.keys.filter { $0.host == "opencode" }.count, 4)
        XCTAssertEqual(Set(store.state.sessions.filter { $0.key.host == "opencode" }.map(\.value.projectName)), ["shop", "site", "tools", "notes"])

        // 5. Removed: OpenCode unloads the plugin by itself, and new sessions
        //    stop arriving (its file watcher may take a moment).
        try HookInstaller.apply(try installer.plan(remove: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.place))
        var quiet = false
        for _ in 0..<15 where !quiet {
            let probe = try await api.createSession(directory: project.path)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            quiet = store.state.session(SessionRef(host: "opencode", id: probe.id)) == nil
        }
        XCTAssertTrue(quiet, "OpenCode unloaded the plugin once its file was gone\n" + diagnostics())
    }

    // MARK: Helpers

    func pendingPermission() -> PendingPermission? {
        store.state.attention.compactMap { item -> PendingPermission? in
            if case .permission(let p) = item, p.session.host == "opencode" { return p }
            return nil
        }.first
    }

    func pendingQuestion() -> PendingQuestion? {
        store.state.attention.compactMap { item -> PendingQuestion? in
            if case .question(let q) = item, q.session.host == "opencode" { return q }
            return nil
        }.first
    }

    /// Taps the attention marker until the request is open on the board.
    func openRequest(file: StaticString = #filePath, line: UInt = #line) {
        var open = false
        for _ in 0..<5 where !open {
            engine.tap(board, at: Point(Display.width - 20, 12))
            open = eventually(timeout: 3) {
                self.engine.sync { (self.engine.controllers[self.board]?.screenCache["cockpit"] as? CockpitScreen)?.isAnswering ?? false }
            }
        }
        XCTAssertTrue(open, "the request opened on the board", file: file, line: line)
        Thread.sleep(forTimeInterval: 0.4)
    }

    func untilAsync(timeout: TimeInterval, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return await condition()
    }

    /// The ends of OpenCode's and the hooks' logs, for a failure message.
    func diagnostics() -> String {
        func tail(_ url: URL) -> String {
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            return text.split(separator: "\n").suffix(25).joined(separator: "\n")
        }
        return "--- opencode\n\(tail(serverLog))\n--- hooks\n\(tail(hookLog))"
    }

    /// A tool built into the same folder as the tests.
    static func builtTool(_ name: String) -> String? {
        let bundle = Bundle(for: OpenCodeEndToEndTests.self).bundleURL
        let folders = [bundle, bundle.deletingLastPathComponent(), URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()]
        #if os(Windows)
        let file = name + ".exe"
        #else
        let file = name
        #endif
        return folders.map { $0.appendingPathComponent(file).path }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// An `opencode` that answers `--version` inside the sandbox, and that version.
    static func findOpenCode(_ environment: [String: String]) -> (String, String)? {
        let own = ProcessInfo.processInfo.environment
        var candidates: [String] = []
        if let named = own["GLANCE_TEST_OPENCODE"], !named.isEmpty { candidates.append(named) }
        candidates += (own["PATH"] ?? "").split(separator: ":").map { $0 + "/opencode" }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let process = Process()
            let out = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["--version"]
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { continue }
            let deadline = Date().addingTimeInterval(30)
            while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning {
                process.terminate()
                continue
            }
            // "opencode v2.4.5"
            let text = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
            guard process.terminationStatus == 0, let word = text.split(whereSeparator: \.isWhitespace).last else { continue }
            let version = word.hasPrefix("v") ? String(word.dropFirst()) : String(word)
            if version.first?.isNumber == true { return (path, version) }
        }
        return nil
    }

    /// An OpenAI-compatible chat model with three tricks, chosen by a word in
    /// the prompt: RUN calls the shell tool, ASK the question tool, FAIL
    /// answers 400. After a tool result it says "All done."
    static func stubModel(_ request: HTTPRequest, _ results: ToolResults) -> HTTPResponse {
        guard request.method == "POST" else {
            return .json(["object": "list", "data": [["id": "stub-1", "object": "model"]]])
        }
        let body = (try? ControlJSON.parse(request.body)) ?? .object([:])
        let messages = body["messages"]?.array ?? []
        let tools = (body["tools"]?.array ?? []).compactMap { $0["function"]?["name"]?.string }
        func text(_ message: ControlJSON) -> String { message["content"]?.string ?? message["content"]?.serialized() ?? "" }
        let returned = messages.filter { $0["role"]?.string == "tool" }.map(text)
        results.add(returned)
        let prompt = messages.last { $0["role"]?.string == "user" }.map(text) ?? ""

        if prompt.contains("FAIL"), !tools.isEmpty {
            return .json(["error": ["message": "stub provider says no", "type": "invalid_request_error"]], status: 400)
        }
        let usage: ControlJSON = ["prompt_tokens": 1200, "completion_tokens": 45, "total_tokens": 1245]
        func chunk(_ delta: ControlJSON, finish: String? = nil) -> String {
            var o: [String: ControlJSON] = [
                "id": "chatcmpl-stub", "object": "chat.completion.chunk", "created": 1_796_688_000, "model": "stub-1",
                "choices": [["index": 0, "delta": delta, "finish_reason": finish.map { .string($0) } ?? .null]],
            ]
            if finish != nil { o["usage"] = usage }
            return "data: " + ControlJSON.object(o).serialized() + "\n\n"
        }
        func call(_ id: String, _ name: String, _ arguments: ControlJSON) -> String {
            let function: ControlJSON = ["name": .string(name), "arguments": .string(arguments.serialized())]
            return chunk(["role": "assistant", "content": .null, "tool_calls": [["index": 0, "id": .string(id), "type": "function", "function": function]]])
                + chunk([:], finish: "tool_calls")
        }
        var out: String
        if returned.isEmpty, prompt.contains("ASK"), tools.contains("question") {
            out = call("call_stub_q", "question", ["questions": [[
                "question": "Which test runner should the project use?", "header": "Runner",
                "options": [["label": "vitest", "description": "fast"], ["label": "jest", "description": "common"]],
            ]]])
        } else if returned.isEmpty, prompt.contains("RUN"), tools.contains("shell") {
            out = call("call_stub_1", "shell", ["command": "echo glance-e2e"])
        } else {
            let words = !returned.isEmpty ? "All done." : tools.isEmpty ? "Stub title" : "Hello from the stub."
            out = chunk(["role": "assistant", "content": ""])
            for word in words.split(separator: " ") { out += chunk(["content": .string(word + " ")]) }
            out += chunk([:], finish: "stop")
        }
        out += "data: [DONE]\n\n"
        return HTTPResponse(status: 200, headers: [("Content-Type", "text/event-stream")], body: Data(out.utf8))
    }
}

/// Tool results the stub model has been shown, across its request threads.
final class ToolResults: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    var current: [String] { lock.lock(); defer { lock.unlock() }; return seen }
    func add(_ results: [String]) {
        lock.lock()
        for result in results where !seen.contains(result) { seen.append(result) }
        lock.unlock()
    }
}
