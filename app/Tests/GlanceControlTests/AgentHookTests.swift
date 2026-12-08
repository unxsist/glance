import Foundation
import XCTest

@testable import GlanceControl

/// Hook payloads captured from real Claude Code and Codex runs, turned into
/// reports, and the board's decisions turned back into what each agent reads.
final class AgentHookTests: XCTestCase {
    let attended = ["CLAUDE_CODE_SESSION_ATTENDED": "1", "CLAUDE_CODE_ENTRYPOINT": "cli"]

    func payload(_ text: String) throws -> JSONValue { try JSONValue.parse(text) }

    func plan(_ adapter: HookAdapter, _ text: String, env: [String: String] = [:]) throws -> HookPlan? {
        adapter.plan(try payload(text), environment: env)
    }

    // MARK: Claude Code

    func testClaudeLifecycleEventsBecomeReports() throws {
        let claude = ClaudeHook()
        let start = try XCTUnwrap(try plan(claude, AgentFixtures.claudeSessionStart, env: attended))
        XCTAssertEqual(start.report["agent"]?.string, "claude")
        XCTAssertEqual(start.report["event"]?.string, "start")
        XCTAssertEqual(start.report["session"]?.string, "3941efda-7d00-4aa4-b64e-a6273f62f479")
        XCTAssertEqual(start.report["directory"]?.string, "/home/dev/proj")
        XCTAssertEqual(start.wait, 0)

        let prompt = try XCTUnwrap(try plan(claude, AgentFixtures.claudePromptSubmit, env: attended))
        XCTAssertEqual(prompt.report["event"]?.string, "prompt")
        XCTAssertNotNil(prompt.report["prompt"]?.string)

        let tool = try XCTUnwrap(try plan(claude, AgentFixtures.claudePreToolUse, env: attended))
        XCTAssertEqual(tool.report["event"]?.string, "tool")
        XCTAssertNotNil(tool.report["tool"]?["name"]?.string)
        XCTAssertEqual(tool.wait, 0, "only permission requests wait")

        let note = try XCTUnwrap(try plan(claude, AgentFixtures.claudeNotification, env: attended))
        XCTAssertEqual(note.report["event"]?.string, "waiting")
        XCTAssertEqual(note.report["waitingFor"]?.string, "Claude needs your permission")

        let done = try XCTUnwrap(try plan(claude, AgentFixtures.claudePostToolUseQuestion, env: attended))
        XCTAssertEqual(done.report["event"]?.string, "toolDone")
        XCTAssertEqual(done.report["tool"]?["name"]?.string, "AskUserQuestion")

        let stop = try XCTUnwrap(try plan(claude, AgentFixtures.claudeStop, env: attended))
        XCTAssertEqual(stop.report["event"]?.string, "done")
        XCTAssertEqual(stop.report["message"]?.string, "You picked blue.")

        // The stray SubagentStop Claude Code sends after Stop must not end anything.
        let sub = try XCTUnwrap(try plan(claude, AgentFixtures.claudeSubagentStop, env: attended))
        XCTAssertEqual(sub.report["event"]?.string, "update")

        let end = try XCTUnwrap(try plan(claude, AgentFixtures.claudeSessionEnd, env: attended))
        XCTAssertEqual(end.report["event"]?.string, "end")
    }

    func testClaudePermissionWaitsOnlyWhenSomeoneIsThere() throws {
        let claude = ClaudeHook()
        let ask = try XCTUnwrap(try plan(claude, AgentFixtures.claudePermissionBash, env: attended))
        XCTAssertEqual(ask.report["event"]?.string, "permission")
        XCTAssertEqual(ask.report["permission"]?["action"]?.string, "Bash")
        XCTAssertEqual(ask.report["permission"]?["detail"]?.string, "echo hi > out.txt")
        XCTAssertNil(ask.report["permission"]?["always"], "addDirectories is not an allow rule")
        XCTAssertEqual(ask.wait, 600, "interactive: offer it as long as the terminal dialog stays")

        // `claude -p` (headless, unattended): nobody to ask, Claude decides itself.
        XCTAssertNil(try plan(claude, AgentFixtures.claudePermissionBash, env: ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli", "CLAUDE_CODE_SESSION_ATTENDED": "0"]))
        // Turned off: still reported, as waiting in the terminal.
        let off = try XCTUnwrap(try plan(claude, AgentFixtures.claudePermissionBash, env: attended.merging(["GLANCE_HOOK_WAIT": "0"]) { $1 }))
        XCTAssertEqual(off.wait, 0)
        XCTAssertEqual(off.report["wait"]?.bool, false)
    }

    func testClaudeQuestionBecomesABoardQuestion() throws {
        let ask = try XCTUnwrap(try plan(ClaudeHook(), AgentFixtures.claudePermissionQuestion, env: attended))
        XCTAssertEqual(ask.report["event"]?.string, "question")
        let q = try XCTUnwrap(ask.report["question"]?["questions"]?.array?.first)
        XCTAssertEqual(q["question"]?.string, "Which color do you like: red or blue?")
        XCTAssertEqual(q["header"]?.string, "Color")
        XCTAssertEqual(q["options"]?.array?.compactMap { $0["label"]?.string }, ["Red", "Blue"])
    }

    func testClaudeDecisionsRenderAsClaudeCodeExpects() throws {
        let claude = ClaudeHook()
        let bash = try payload(AgentFixtures.claudePermissionBash)
        let allow = try JSONValue.parse(XCTUnwrap(claude.render(.allow, payload: bash)))
        XCTAssertEqual(allow["hookSpecificOutput"]?["hookEventName"]?.string, "PermissionRequest")
        XCTAssertEqual(allow["hookSpecificOutput"]?["decision"]?["behavior"]?.string, "allow")
        XCTAssertNil(allow["hookSpecificOutput"]?["decision"]?["updatedPermissions"])

        let deny = try JSONValue.parse(XCTUnwrap(claude.render(.deny(nil), payload: bash)))
        XCTAssertEqual(deny["hookSpecificOutput"]?["decision"]?["behavior"]?.string, "deny")
        XCTAssertEqual(deny["hookSpecificOutput"]?["decision"]?["message"]?.string, "The user denied this on Glance.")

        // "Always" adds only the allow rules that were offered, never a
        // directory or a mode switch Claude Code also suggested.
        var withRules = try XCTUnwrap(bash.object)
        withRules["permission_suggestions"] = [
            ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "echo hi:*"]], "behavior": "allow", "destination": "localSettings"],
            ["type": "addDirectories", "directories": ["/home/dev/proj"], "destination": "session"],
            ["type": "setMode", "mode": "acceptEdits", "destination": "session"],
        ]
        let rulesPayload = JSONValue.object(withRules)
        let plan = try XCTUnwrap(claude.plan(rulesPayload, environment: attended))
        XCTAssertEqual(plan.report["permission"]?["always"]?.array?.compactMap(\.string), ["Bash(echo hi:*)"])
        let always = try JSONValue.parse(XCTUnwrap(claude.render(.always, payload: rulesPayload)))
        let added = try XCTUnwrap(always["hookSpecificOutput"]?["decision"]?["updatedPermissions"]?.array)
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(added.first?["type"]?.string, "addRules")

        // A question answered on the board: the original input plus answers.
        let question = try payload(AgentFixtures.claudePermissionQuestion)
        let answered = try JSONValue.parse(XCTUnwrap(claude.render(.answered(["Which color do you like: red or blue?": ["Blue"]]), payload: question)))
        let decision = try XCTUnwrap(answered["hookSpecificOutput"]?["decision"])
        XCTAssertEqual(decision["behavior"]?.string, "allow")
        XCTAssertEqual(decision["updatedInput"]?["answers"]?["Which color do you like: red or blue?"]?.string, "Blue")
        XCTAssertEqual(decision["updatedInput"]?["questions"]?.array?.count, 1, "the questions stay as they were")
        XCTAssertNil(claude.render(.answered(["x": ["y"]]), payload: bash), "answers only fit a question")

        // Esc in Claude Code kills the waiting hook: the run is over.
        let killed = try XCTUnwrap(claude.killedWhileWaiting(bash))
        XCTAssertEqual(killed["event"]?.string, "interrupted")
    }

    func testClaudeTranscriptGivesTitleModelCostAndDedupedUsage() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("glance-transcript-\(UUID().uuidString).jsonl")
        try AgentFixtures.claudeTranscript.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let scan = ClaudeTranscript.scan(url.path, bytes: 1 << 20)
        XCTAssertEqual(scan.title, "Notes.txt and out.txt write")
        XCTAssertEqual(scan.model, "claude-haiku-5-5")
        XCTAssertEqual(try XCTUnwrap(scan.cost), 0.00425955, accuracy: 1e-9)
        // Two assistant messages, each repeated per content block: two usages.
        XCTAssertEqual(scan.usage.map(\.id), ["msg_011ChoF4HAJ9wQF7R79wseuh", "msg_011ChoF4PvqcaBZDsAvGYUcX"])
        XCTAssertEqual(scan.usage.first?.output, 169)
        XCTAssertEqual(scan.usage.first?.cacheRead, 24215)
        // A missing transcript is not an error.
        XCTAssertEqual(ClaudeTranscript.scan("/nonexistent/x.jsonl", bytes: 1024), ClaudeTranscript())
    }

    // MARK: Codex

    func testCodexEventsBecomeReports() throws {
        let codex = CodexHook()
        let start = try XCTUnwrap(try plan(codex, AgentFixtures.codexSessionStart))
        XCTAssertEqual(start.report["agent"]?.string, "codex")
        XCTAssertEqual(start.report["event"]?.string, "start")
        XCTAssertEqual(start.report["model"]?.string, "gpt-6-luna")
        XCTAssertEqual(start.report["directory"]?.string, "/home/dev/cproj")

        XCTAssertEqual(try plan(codex, AgentFixtures.codexPromptSubmit)?.report["event"]?.string, "prompt")
        XCTAssertEqual(try plan(codex, AgentFixtures.codexPreToolUse)?.report["tool"]?["name"]?.string, "Bash")
        XCTAssertEqual(try plan(codex, AgentFixtures.codexPostToolUse)?.report["event"]?.string, "toolDone")
        XCTAssertEqual(try plan(codex, AgentFixtures.codexStop)?.report["event"]?.string, "done")
        XCTAssertEqual(try plan(codex, AgentFixtures.codexSessionEnd)?.report["event"]?.string, "end")

        // Per-request usage: fresh input, output and cache reads, keyed by response.
        let model = try XCTUnwrap(try plan(codex, AgentFixtures.codexPostModelRequest))
        let tokens = try XCTUnwrap(model.report["tokens"])
        XCTAssertEqual(tokens["input"]?.double, 15005 - 11392)
        XCTAssertEqual(tokens["output"]?.double, 33)
        XCTAssertEqual(tokens["cacheRead"]?.double, 11392)
        XCTAssertNil(tokens["cumulative"])
        XCTAssertEqual(tokens["messages"]?.array?.count, 1)

        let ask = try XCTUnwrap(try plan(codex, AgentFixtures.codexPermission))
        XCTAssertEqual(ask.report["event"]?.string, "permission")
        XCTAssertEqual(ask.report["permission"]?["detail"]?.string, "touch made.txt")
        XCTAssertEqual(ask.wait, 20, "a short window: Codex shows its own prompt only after the hook")
        XCTAssertEqual(try plan(codex, AgentFixtures.codexPermission, env: ["GLANCE_HOOK_WAIT": "5"])?.wait, 5)
    }

    func testCodexDecisionsAreAllowOrDenyOnly() throws {
        let codex = CodexHook()
        let ask = try payload(AgentFixtures.codexPermission)
        XCTAssertEqual(codex.render(.allow, payload: ask), #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
        let deny = try JSONValue.parse(XCTUnwrap(codex.render(.deny("Not now"), payload: ask)))
        XCTAssertEqual(deny["hookSpecificOutput"]?["decision"]?["behavior"]?.string, "deny")
        XCTAssertEqual(deny["hookSpecificOutput"]?["decision"]?["message"]?.string, "Not now")
        XCTAssertNil(codex.render(.always, payload: ask), "Codex fails a hook that answers 'always'")
        XCTAssertNil(codex.render(.answered(["q": ["a"]]), payload: ask))
    }

    func testJunkPayloadsPlanNothing() throws {
        for adapter in [ClaudeHook() as HookAdapter, CodexHook()] {
            XCTAssertNil(adapter.plan(.object([:]), environment: attended))
            XCTAssertNil(adapter.plan(["session_id": "x"], environment: attended), "no event name")
            XCTAssertNil(adapter.plan(["session_id": "", "hook_event_name": "Stop"], environment: attended))
            XCTAssertNil(adapter.plan(["session_id": "x", "hook_event_name": "SomethingNew"], environment: attended))
            XCTAssertNil(adapter.plan(.array([]), environment: attended))
        }
    }

    func testDecisionsParseFromTheEngineReply() {
        XCTAssertEqual(HookDecision.from(["status": "allow"]), .allow)
        XCTAssertEqual(HookDecision.from(["status": "always"]), .always)
        XCTAssertEqual(HookDecision.from(["status": "deny", "message": "no"]), .deny("no"))
        XCTAssertEqual(HookDecision.from(["status": "answered", "answers": ["q": ["a", "b"]]]), .answered(["q": ["a", "b"]]))
        for status in ["pending", "withdrawn", "expired", "unknown", "answered", "nonsense"] {
            XCTAssertNil(HookDecision.from(["status": .string(status)]), status)
        }
        XCTAssertNil(HookDecision.from(.null))
    }

    // MARK: Runner failure paths without an engine

    func testRunnerGetsOutOfTheWayWhenGlanceIsMissingOrDown() throws {
        let input = Data(AgentFixtures.claudePermissionBash.utf8)
        struct NotSetUp: Error {}
        let missing = HookRunner(adapter: ClaudeHook(), environment: attended, connect: { throw NotSetUp() })
        let a = missing.run(input: input)
        XCTAssertEqual(a.stdout, "")

        // Nothing listens on this port.
        let port = try XCTUnwrap(unusedPort())
        let down = HookRunner(adapter: ClaudeHook(), environment: attended, connect: { ControlClient(host: "127.0.0.1", port: port, token: "x", timeout: 2) })
        let started = Date()
        let b = down.run(input: input)
        XCTAssertEqual(b.stdout, "")
        XCTAssertTrue(b.outcome.hasPrefix("engine unreachable"), b.outcome)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)

        for junk in ["", "not json", "[]", "{\"session_id\": 3}"] {
            let r = down.run(input: Data(junk.utf8))
            XCTAssertEqual(r.stdout, "", junk)
        }
    }

    func unusedPort() -> UInt16? {
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketBind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        return bound ? UInt16(bigEndian: addr.sin_port) : nil
    }
}

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The C `bind`, which XCTestCase's own `bind` would otherwise shadow.
private func socketBind(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    #if canImport(Glibc)
    return Glibc.bind(fd, addr, len)
    #else
    return Darwin.bind(fd, addr, len)
    #endif
}
