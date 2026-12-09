import Foundation
import XCTest
#if os(Windows)
import GlanceCore
#endif

@testable import GlanceControl

/// Hook payloads captured from real Claude Code, Codex and OpenCode runs,
/// turned into reports, and the board's decisions turned back into what each
/// agent reads.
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

    func testAnAgentStartedByT3CodeSaysWhichThreadItIs() throws {
        // T3 Code puts the thread id in the environment of the agents it runs.
        var env = attended
        env["T3CODE_THREAD_ID"] = "mcp:6d1f0a52-0000-4000-8000-000000000001"
        let start = try XCTUnwrap(try plan(ClaudeHook(), AgentFixtures.claudeSessionStart, env: env))
        XCTAssertEqual(start.report["t3Thread"]?.string, "mcp:6d1f0a52-0000-4000-8000-000000000001")
        let tool = try XCTUnwrap(try plan(ClaudeHook(), AgentFixtures.claudePreToolUse, env: env))
        XCTAssertEqual(tool.report["t3Thread"]?.string, "mcp:6d1f0a52-0000-4000-8000-000000000001")
        let codex = try XCTUnwrap(try plan(CodexHook(), AgentFixtures.codexSessionStart, env: env))
        XCTAssertEqual(codex.report["t3Thread"]?.string, "mcp:6d1f0a52-0000-4000-8000-000000000001")

        // In a plain terminal there is nothing to say.
        XCTAssertNil(try plan(ClaudeHook(), AgentFixtures.claudeSessionStart, env: attended)?.report["t3Thread"])
        XCTAssertNil(try plan(CodexHook(), AgentFixtures.codexSessionStart)?.report["t3Thread"])
        XCTAssertNil(HookSupport.t3Thread(["T3CODE_THREAD_ID": ""]))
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

    // MARK: OpenCode

    func testOpenCodeEventsBecomeReports() throws {
        let opencode = OpenCodeHook()
        let session = "ses_da8c672ccffeaioXCt7du1v6p4"
        let start = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeSessionCreated))
        XCTAssertEqual(start.report["agent"]?.string, "opencode")
        XCTAssertEqual(start.report["event"]?.string, "start")
        XCTAssertEqual(start.report["session"]?.string, session)
        XCTAssertEqual(start.report["directory"]?.string, "/home/dev/proj")
        XCTAssertEqual(start.report["pid"]?.double, 4242, "the OpenCode server: its end ends the session")
        XCTAssertEqual(start.report["at"]?.double, 1796759719.222, "OpenCode's own clock, in seconds")
        XCTAssertNil(start.report["title"], "'New session' is no title")
        XCTAssertEqual(start.wait, 0)

        let prompt = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeInboxEnqueued))
        XCTAssertEqual(prompt.report["event"]?.string, "prompt")
        XCTAssertEqual(prompt.report["prompt"]?.string, "Please RUN the fifth thing")
        XCTAssertEqual(try plan(opencode, AgentFixtures.openCodeExecutionStarted)?.report["event"]?.string, "prompt")

        let step = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeStepStarted))
        XCTAssertEqual(step.report["event"]?.string, "thinking")
        XCTAssertEqual(step.report["model"]?.string, "stub/stub-1")
        XCTAssertEqual(step.report["mode"]?.string, "build")

        let tool = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeToolCalled))
        XCTAssertEqual(tool.report["event"]?.string, "tool")
        XCTAssertEqual(tool.report["tool"]?["name"]?.string, "shell", "the plugin adds the name: OpenCode gives it only once")
        XCTAssertEqual(tool.report["tool"]?["id"]?.string, "call_stub_1")
        XCTAssertEqual(tool.report["tool"]?["input"]?["command"]?.string, "echo glance-e2e")
        XCTAssertEqual(tool.wait, 0, "only permission requests and questions wait")

        let done = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeToolSuccess))
        XCTAssertEqual(done.report["event"]?.string, "toolDone")
        XCTAssertEqual(done.report["tool"]?["id"]?.string, "call_stub_1")

        let text = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeTextEnded))
        XCTAssertEqual(text.report["event"]?.string, "writing")
        XCTAssertEqual(text.report["message"]?.string, "All done. ")

        // Dollars and tokens are OpenCode's running totals for the session.
        let usage = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeUsageUpdated))
        XCTAssertEqual(usage.report["event"]?.string, "update")
        XCTAssertEqual(usage.report["cost"]?.double, 0.00855)
        XCTAssertEqual(usage.report["tokens"]?["input"]?.double, 2400)
        XCTAssertEqual(usage.report["tokens"]?["output"]?.double, 90)
        XCTAssertEqual(usage.report["tokens"]?["cumulative"]?.bool, true)

        XCTAssertEqual(try plan(opencode, AgentFixtures.openCodeExecutionSucceeded)?.report["event"]?.string, "done")
        let failed = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeExecutionFailed))
        XCTAssertEqual(failed.report["event"]?.string, "failed")
        XCTAssertEqual(failed.report["error"]?.string, "stub provider says no")

        // A session that was running before the plugin loaded.
        let seen = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeSessionSeen))
        XCTAssertEqual(seen.report["event"]?.string, "start")
        XCTAssertEqual(seen.report["session"]?.string, "ses_da8cf6c7affeBOkklowgad9EQx")
        XCTAssertEqual(seen.report["title"]?.string, "Run it")
        XCTAssertEqual(seen.report["directory"]?.string, "/home/dev/proj")
        XCTAssertEqual(seen.report["cost"]?.double, 0.00855)
        XCTAssertEqual(seen.report["tokens"]?["cumulative"]?.bool, true)
    }

    func testOpenCodeEventsWithoutAFixture() throws {
        let opencode = OpenCodeHook()
        func event(_ type: String, _ data: JSONValue) -> JSONValue {
            ["hook_event_name": .string(type), "event": ["id": "evt_1", "created": 1796759719222, "type": .string(type), "data": data]]
        }
        func report(_ type: String, _ data: JSONValue) -> JSONValue? { opencode.plan(event(type, data), environment: [:])?.report }

        XCTAssertEqual(report("session.renamed", ["sessionID": "s", "title": "Fix the build"])?["title"]?.string, "Fix the build")
        XCTAssertEqual(report("session.created", ["sessionID": "s", "parentID": "p", "title": "Sub"])?["parent"]?.string, "p")
        XCTAssertEqual(report("session.execution.interrupted", ["sessionID": "s"])?["event"]?.string, "interrupted")
        XCTAssertEqual(report("session.compaction.started", ["sessionID": "s"])?["event"]?.string, "compacting")
        XCTAssertEqual(report("session.deleted", ["sessionID": "s"])?["event"]?.string, "end")
        XCTAssertEqual(report("session.archived", ["sessionID": "s"])?["event"]?.string, "end")
        XCTAssertEqual(report("session.retry.scheduled", ["sessionID": "s", "attempt": 2, "error": ["message": "overloaded"]])?["activity"]?.string, "retry #2: overloaded")
        let failed = report("session.tool.failed", ["sessionID": "s", "id": "c1", "error": ["message": "exit 1"]])
        XCTAssertEqual(failed?["event"]?.string, "toolFailed")
        XCTAssertEqual(failed?["tool"]?["error"]?.string, "exit 1")
        XCTAssertEqual(failed?["tool"]?["name"]?.string, "tool", "a call whose start the plugin never saw")

        // Nothing to say: another kind of inbox item, empty text.
        XCTAssertNil(report("session.inbox.enqueued", ["sessionID": "s", "item": ["type": "synthetic"]]))
        XCTAssertNil(report("session.text.ended", ["sessionID": "s", "text": " \n"]))
        // Long text keeps its end, long prompts their start.
        XCTAssertEqual(report("session.text.ended", ["sessionID": "s", "text": .string(String(repeating: "a", count: 3000) + "END")])?["message"]?.string?.count, 1200)
        XCTAssertEqual(report("session.inbox.enqueued", ["sessionID": "s", "item": ["type": "user", "payload": ["text": .string(String(repeating: "b", count: 900))]]])?["prompt"]?.string?.count, 400)
    }

    func testOpenCodePermissionWaitsAndRendersAReply() throws {
        let opencode = OpenCodeHook()
        let ask = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodePermissionAsked))
        XCTAssertEqual(ask.report["event"]?.string, "permission")
        XCTAssertEqual(ask.report["permission"]?["action"]?.string, "shell")
        XCTAssertEqual(ask.report["permission"]?["detail"]?.string, "echo glance-e2e")
        XCTAssertEqual(ask.report["permission"]?["always"]?.array?.compactMap(\.string), ["echo *"])
        XCTAssertEqual(ask.report["permission"]?["key"]?.string, "call_stub_1", "the tool call: its end takes the request off the board")
        XCTAssertEqual(ask.wait, 600, "OpenCode's own dialog stays up meanwhile")
        XCTAssertNil(ask.report["wait"])

        let off = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodePermissionAsked, env: ["GLANCE_HOOK_WAIT": "0"]))
        XCTAssertEqual(off.wait, 0)
        XCTAssertEqual(off.report["wait"]?.bool, false)
        XCTAssertEqual(try plan(opencode, AgentFixtures.openCodePermissionAsked, env: ["GLANCE_HOOK_WAIT": "45"])?.wait, 45)

        let payload = try payload(AgentFixtures.openCodePermissionAsked)
        func reply(_ decision: HookDecision) throws -> JSONValue? { try opencode.render(decision, payload: payload).map { try JSONValue.parse($0) } }
        let once = try XCTUnwrap(try reply(.allow))
        XCTAssertEqual(once["op"]?.string, "permission.reply")
        XCTAssertEqual(once["sessionID"]?.string, "ses_da8c672ccffeaioXCt7du1v6p4")
        XCTAssertEqual(once["requestID"]?.string, "per_257398d6d001gnCjwk1oh0nMyb")
        XCTAssertEqual(once["decision"]?.string, "once")
        XCTAssertEqual(try reply(.always)?["decision"]?.string, "always")
        XCTAssertEqual(try reply(.deny("Not now"))?["decision"]?.string, "reject")
        XCTAssertNil(try reply(.answered(["q": ["a"]])))
    }

    func testOpenCodePermissionWithoutPatternsOrTooLongForABoard() throws {
        let opencode = OpenCodeHook()
        func asked(_ data: [String: JSONValue]) -> JSONValue {
            ["hook_event_name": "permission.asked", "event": ["id": "evt_1", "type": "permission.asked", "data": .object(data.merging(["id": "per_1", "sessionID": "s"]) { a, _ in a })]]
        }
        // Nothing to save: no "Always" on the board, and none taken either.
        let plain = asked(["action": "edit", "resources": ["src/a.swift", "src/b.swift"]])
        let ask = try XCTUnwrap(opencode.plan(plain, environment: [:]))
        XCTAssertEqual(ask.report["permission"]?["detail"]?.string, "src/a.swift\nsrc/b.swift")
        XCTAssertNil(ask.report["permission"]?["always"])
        XCTAssertEqual(ask.report["permission"]?["key"]?.string, "per_1")
        XCTAssertNil(opencode.render(.always, payload: plain))
        XCTAssertNotNil(opencode.render(.allow, payload: plain))

        let bare = try XCTUnwrap(opencode.plan(asked(["action": "webfetch"]), environment: [:]))
        XCTAssertEqual(bare.report["permission"]?["detail"]?.string, "webfetch")

        // More than a board can show: reported, answered in the terminal.
        let long = try XCTUnwrap(opencode.plan(asked(["action": "shell", "resources": [.string(String(repeating: "x", count: 2500))]]), environment: [:]))
        XCTAssertEqual(long.wait, 0)
        XCTAssertEqual(long.report["wait"]?.bool, false)
        XCTAssertEqual(long.report["permission"]?["detail"]?.string?.count, 2000)

        XCTAssertNil(opencode.plan(asked(["id": ""]), environment: [:]), "no request to answer")
    }

    func testOpenCodeQuestionBecomesABoardQuestionAndItsAnswerAFormReply() throws {
        let opencode = OpenCodeHook()
        let ask = try XCTUnwrap(try plan(opencode, AgentFixtures.openCodeFormCreated))
        XCTAssertEqual(ask.report["event"]?.string, "question")
        XCTAssertEqual(ask.report["session"]?.string, "ses_da8c95aa1ffezl5WKU4iCXveM2")
        XCTAssertEqual(ask.report["question"]?["key"]?.string, "call_stub_q")
        let q = try XCTUnwrap(ask.report["question"]?["questions"]?.array?.first)
        XCTAssertEqual(q["question"]?.string, "Which test runner should the project use?")
        XCTAssertEqual(q["header"]?.string, "Runner")
        XCTAssertEqual(q["options"]?.array?.compactMap { $0["label"]?.string }, ["vitest", "jest"])
        XCTAssertEqual(ask.wait, 600)

        let payload = try payload(AgentFixtures.openCodeFormCreated)
        let reply = try JSONValue.parse(XCTUnwrap(opencode.render(.answered(["Which test runner should the project use?": ["jest"]]), payload: payload)))
        XCTAssertEqual(reply["op"]?.string, "form.reply")
        XCTAssertEqual(reply["sessionID"]?.string, "ses_da8c95aa1ffezl5WKU4iCXveM2")
        XCTAssertEqual(reply["formID"]?.string, "frm_25736a587001Xj6zdMuiDPNHE7")
        XCTAssertEqual(reply["answer"]?["q0"]?.string, "jest")

        let skip = try JSONValue.parse(XCTUnwrap(opencode.render(.deny("skipped"), payload: payload)))
        XCTAssertEqual(skip["op"]?.string, "form.cancel")
        XCTAssertEqual(skip["formID"]?.string, "frm_25736a587001Xj6zdMuiDPNHE7")
        XCTAssertNil(opencode.render(.allow, payload: payload))
        XCTAssertNil(opencode.render(.answered(["Some other question": ["x"]]), payload: payload), "never an empty answer")
    }

    func testOpenCodeFormsWithValuesSeveralChoicesOrTyping() throws {
        let opencode = OpenCodeHook()
        func created(_ fields: JSONValue) -> JSONValue {
            ["hook_event_name": "form.created", "event": ["id": "evt_1", "type": "form.created", "data": ["form": ["id": "frm_1", "sessionID": "s", "title": "Setup", "fields": fields]]]]
        }
        // Labels on the board, values back to OpenCode; several for a multiselect.
        let form = created([
            ["key": "db", "title": "Database", "type": "string", "options": [["value": "pg", "label": "PostgreSQL"], ["value": "lite", "label": "SQLite"]]],
            ["key": "extras", "title": "Extras", "type": "multiselect", "options": [["value": "ci", "label": "CI"], ["value": "docs", "label": "Docs"]]],
            ["key": "db2", "title": "Database", "type": "string", "options": [["value": "a", "label": "A"]]],
        ])
        let ask = try XCTUnwrap(opencode.plan(form, environment: [:]))
        let questions = try XCTUnwrap(ask.report["question"]?["questions"]?.array)
        XCTAssertEqual(questions.compactMap { $0["question"]?.string }, ["Database", "Extras", "Database (db2)"], "same text twice would share an answer")
        XCTAssertEqual(questions[1]["multiSelect"]?.bool, true)
        XCTAssertNil(questions[0]["multiSelect"])
        XCTAssertEqual(ask.report["question"]?["key"]?.string, "frm_1")
        let reply = try JSONValue.parse(XCTUnwrap(opencode.render(.answered(["Database": ["PostgreSQL"], "Extras": ["CI", "Docs"], "Database (db2)": ["A"]]), payload: form)))
        XCTAssertEqual(reply["answer"]?["db"]?.string, "pg")
        XCTAssertEqual(reply["answer"]?["extras"]?.array?.compactMap(\.string), ["ci", "docs"])
        XCTAssertEqual(reply["answer"]?["db2"]?.string, "a")

        // A field to type into: shown as waiting, answered in the terminal.
        let typed = try XCTUnwrap(opencode.plan(created([["key": "name", "title": "Project name", "type": "string"]]), environment: [:]))
        XCTAssertEqual(typed.report["event"]?.string, "question")
        XCTAssertEqual(typed.wait, 0)
        XCTAssertEqual(typed.report["wait"]?.bool, false)

        XCTAssertNil(opencode.plan(created([]), environment: [:]), "nothing to ask")
    }

    func testJunkPayloadsPlanNothing() throws {
        for adapter in [ClaudeHook() as HookAdapter, CodexHook()] {
            XCTAssertNil(adapter.plan(.object([:]), environment: attended))
            XCTAssertNil(adapter.plan(["session_id": "x"], environment: attended), "no event name")
            XCTAssertNil(adapter.plan(["session_id": "", "hook_event_name": "Stop"], environment: attended))
            XCTAssertNil(adapter.plan(["session_id": "x", "hook_event_name": "SomethingNew"], environment: attended))
            XCTAssertNil(adapter.plan(.array([]), environment: attended))
        }
        let opencode = OpenCodeHook()
        XCTAssertNil(opencode.plan(.object([:]), environment: [:]))
        XCTAssertNil(opencode.plan(.array([]), environment: [:]))
        XCTAssertNil(opencode.plan(["hook_event_name": "session.created"], environment: [:]), "no session")
        XCTAssertNil(opencode.plan(["event": ["data": ["sessionID": "s"]]], environment: [:]), "no event name")
        XCTAssertNil(opencode.plan(["hook_event_name": "session.created", "event": ["data": ["sessionID": ""]]], environment: [:]))
        XCTAssertNil(opencode.plan(["hook_event_name": "session.something.new", "event": ["data": ["sessionID": "s"]]], environment: [:]))
        XCTAssertNil(opencode.plan(["hook_event_name": "session.created", "event": "text", "session": 3], environment: [:]))
        XCTAssertNil(opencode.render(.allow, payload: ["hook_event_name": "session.created"]))
        XCTAssertNil(opencode.render(.allow, payload: ["hook_event_name": "permission.asked", "event": ["data": ["id": 4]]]))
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
        #if os(Windows)
        return WinSock.freeLoopbackPort()
        #else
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
        #endif
    }
}

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

#if !os(Windows)
/// The C `bind`, which XCTestCase's own `bind` would otherwise shadow.
private func socketBind(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    #if canImport(Glibc)
    return Glibc.bind(fd, addr, len)
    #else
    return Darwin.bind(fd, addr, len)
    #endif
}
#endif
