import Foundation
import XCTest

@testable import GlanceCockpit

/// Replays the real OpenCode 2.4.5 recording through parser and reducer.
final class RecordedReplayTests: XCTestCase {
    static let host = "local"
    static let envelopes: [EventEnvelope] = {
        var parser = SSEParser()
        return parser.feed(RecordedEvents.sse).compactMap { EventDecoder.decode($0.data) }
    }()

    /// Applies events until `stop` returns true for one (inclusive).
    func replay(until stop: (EventEnvelope) -> Bool = { _ in false }) -> CockpitState {
        var state = CockpitState(now: Date(timeIntervalSince1970: 1_796_668_800))
        state.hosts = [HostState(id: Self.host, name: "Local", connection: .live)]
        for envelope in Self.envelopes {
            CockpitReducer.apply(envelope, host: Self.host, to: &state, now: envelope.createdDate ?? state.now)
            if stop(envelope) { break }
        }
        return state
    }

    func session(_ state: CockpitState, _ suffix: String) throws -> CockpitSession {
        try XCTUnwrap(state.sessions.values.first { $0.ref.id.hasSuffix(suffix) }, "no session \(suffix)")
    }

    func testFinalStatesOfEveryRun() throws {
        let state = replay()
        XCTAssertEqual(state.sessions.count, 11)
        XCTAssertEqual(state.attentionCount, 0)
        XCTAssertEqual(state.runningCount, 0)

        let probe = try session(state, "95576X")
        XCTAssertEqual(probe.title, "Glance probe")  // created untitled, then renamed
        XCTAssertEqual(probe.status, .failed)
        XCTAssertEqual(probe.lastError, "This model is not available in your country")
        XCTAssertEqual(probe.activityLine, "failed: This model is not available in your country")

        XCTAssertEqual(try session(state, "cw4RBz6mgD").status, .idle)  // created, never prompted
        XCTAssertEqual(try session(state, "QBIgBvcQd2").status, .done)
        XCTAssertEqual(try session(state, "rcaYOEjU2R").status, .idle)
        XCTAssertEqual(try session(state, "rcaYOEjU2R").outcome, .interrupted)

        let engine = try session(state, "d3I0V5u1Gn")
        XCTAssertEqual(engine.outcome, .interrupted)
        XCTAssertEqual(engine.model?.id, "deepseek-v4.1-flash-free")
        XCTAssertNil(engine.tool)
        XCTAssertEqual(engine.phase, .idle)
    }

    func testPermissionAppearsAndClears() throws {
        let asked = replay { $0.type == "permission.asked" }
        XCTAssertEqual(asked.attentionCount, 1)
        let permission = try XCTUnwrap(asked.pendingPermissions.first)
        XCTAssertEqual(permission.action, "shell")
        XCTAssertEqual(permission.title, "Run command")
        XCTAssertEqual(permission.detail, "git status")
        XCTAssertEqual(permission.savePatterns, ["git status *"])
        let session = try XCTUnwrap(asked.session(permission.session))
        XCTAssertEqual(session.status, .needsYou)
        XCTAssertEqual(session.tool?.line, "shell: git status")
        XCTAssertEqual(permission.toolCallID, session.tool?.callID)
        XCTAssertEqual(asked.orderedSessions.first?.ref, permission.session, "needs-you sorts first")

        let replied = replay { $0.type == "permission.replied" }
        XCTAssertEqual(replied.attentionCount, 0)
        XCTAssertEqual(replied.session(permission.session)?.status, .running)
    }

    func testQuestionFormAndAnswer() throws {
        let created = replay { $0.type == "form.created" }
        let question = try XCTUnwrap(created.pendingQuestions.first)
        XCTAssertTrue(question.isQuestion)
        XCTAssertEqual(question.fields.count, 1)
        XCTAssertEqual(question.fields[0].header, "Test runner")
        XCTAssertEqual(question.fields[0].options?.map(\.label), ["vitest", "jest"])
        XCTAssertTrue(question.fields[0].allowsCustom)
        XCTAssertFalse(question.fields[0].allowsMultiple)
        XCTAssertEqual(created.session(question.session)?.activityLine, "asks: Which test runner should I use for this project?")

        let replied = replay { $0.type == "form.replied" }
        XCTAssertEqual(replied.pendingQuestions, [])
    }

    func testTwoQuestionFormWithMultiselect() throws {
        var seen = 0
        let state = replay { envelope in
            if envelope.type == "form.created" { seen += 1 }
            return seen == 2
        }
        let question = try XCTUnwrap(state.pendingQuestions.first)
        XCTAssertEqual(question.fields.map(\.type), ["string", "multiselect"])
        XCTAssertTrue(question.fields[1].allowsMultiple)
    }

    func testStreamingTextBuildsTailAndTranscript() throws {
        let state = replay()
        let perm2 = try session(state, "QBIgBvcQd2")
        XCTAssertEqual(perm2.textTail, "The repo is on branch `master` with no commits yet, and `README.md` is the only file present, currently untracked.")
        let kinds = perm2.transcript.map(\.kind)
        XCTAssertEqual(kinds, [.user, .toolDone, .text])
        XCTAssertEqual(perm2.transcript[1].text, "shell: git status")
        XCTAssertEqual(perm2.tokens.output, 70)
        XCTAssertGreaterThan(perm2.tokenRate.sum(at: state.now.addingTimeInterval(-1)) + perm2.tokenRate.sum(at: Date(timeIntervalSince1970: 1_796_668_960)), 0)
    }

    func testTextEndedWithoutDeltasStillFillsTail() throws {
        // "Perm run" got its final text in text.ended with no deltas.
        let state = replay()
        XCTAssertEqual(try session(state, "jGYcE6r2UH").textTail, "The project directory contains only a `README.md` file and a `.git` repository directory.")
    }

    func testSubagentIsAChild() throws {
        let state = replay()
        let parent = try session(state, "rXTcOkRW0G")
        let child = try session(state, "XhVDEyrghM")
        XCTAssertEqual(child.parentID, parent.ref.id)
        XCTAssertEqual(child.agent, "explore")
        XCTAssertEqual(state.children(of: parent.ref).map(\.ref), [child.ref])
        XCTAssertFalse(state.rootSessions.contains { $0.ref == child.ref })

        // While the child ran, the parent's activity showed the subagent call.
        let during = replay { $0.type == "session.tool.called" && $0.event.sessionID == parent.ref.id }
        XCTAssertEqual(during.session(parent.ref)?.tool?.line, "subagent: explore · Read README first line")
    }

    func testQueuedPromptCountsUntilDelivered() throws {
        let queued = replay { envelope in
            if case .inboxEnqueued(let p) = envelope.event, p.item?.delivery == "queue", p.sessionID.hasSuffix("d3I0V5u1Gn") { return true }
            return false
        }
        XCTAssertEqual(try session(queued, "d3I0V5u1Gn").queuedPrompts, 1)
        XCTAssertEqual(try session(queued, "d3I0V5u1Gn").activityLine, "shell: sleep 30")
    }

    func testReasoningSetsThinkingPhase() throws {
        let state = replay { $0.type == "session.reasoning.delta" }
        let thinking = try XCTUnwrap(state.sessions.values.first { $0.phase == .thinking })
        XCTAssertEqual(thinking.activityLine, "thinking")
    }
}

/// Hand-written sequences for behaviour the recording does not cover.
final class ReducerTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var state = CockpitState(now: Date(timeIntervalSince1970: 1_800_000_000))

    override func setUp() {
        state = CockpitState(now: t0)
        state.hosts = [HostState(id: "a", name: "A", connection: .live), HostState(id: "b", name: "B", connection: .live)]
    }

    func send(_ type: String, _ data: [String: JSONValue], host: String = "a", at seconds: TimeInterval = 0) {
        let text = String(decoding: try! JSONEncoder().encode(JSONValue.object(["type": .string(type), "data": .object(data)])), as: UTF8.self)
        let envelope = EventDecoder.decode(text)!
        CockpitReducer.apply(envelope, host: host, to: &state, now: t0.addingTimeInterval(seconds))
    }

    func create(_ id: String, host: String = "a", parent: String? = nil, at seconds: TimeInterval = 0) {
        var data: [String: JSONValue] = ["sessionID": .string(id), "title": .string(id), "location": ["directory": "/w/proj"]]
        if let parent { data["parentID"] = .string(parent) }
        send("session.created", data, host: host, at: seconds)
    }

    func ref(_ id: String, _ host: String = "a") -> SessionRef { SessionRef(host: host, id: id) }

    func testStatusDerivation() {
        create("s")
        XCTAssertEqual(state.session(ref("s"))?.status, .idle)
        send("session.execution.started", ["sessionID": "s"])
        XCTAssertEqual(state.session(ref("s"))?.status, .running)
        send("session.retry.scheduled", ["sessionID": "s", "attempt": 2, "at": 1_800_000_030_000, "error": ["message": "overloaded"]])
        XCTAssertEqual(state.session(ref("s"))?.status, .retrying)
        XCTAssertEqual(state.session(ref("s"))?.activityLine, "retry #2: overloaded")
        XCTAssertEqual(state.session(ref("s"))?.retry?.at, Date(timeIntervalSince1970: 1_800_000_030))
        send("session.step.started", ["sessionID": "s"])
        XCTAssertEqual(state.session(ref("s"))?.status, .running)
        send("permission.asked", ["id": "p1", "sessionID": "s", "action": "edit", "resources": ["/w/proj/a.swift"]])
        XCTAssertEqual(state.session(ref("s"))?.status, .needsYou)
        send("permission.replied", ["sessionID": "s", "requestID": "p1", "reply": "once"])
        XCTAssertEqual(state.session(ref("s"))?.status, .running)
        send("session.execution.failed", ["sessionID": "s", "error": ["message": "boom"]])
        XCTAssertEqual(state.session(ref("s"))?.status, .failed)
        send("session.execution.started", ["sessionID": "s"])
        XCTAssertNil(state.session(ref("s"))?.lastError, "a new run clears the old failure")
        send("session.execution.succeeded", ["sessionID": "s"])
        XCTAssertEqual(state.session(ref("s"))?.status, .done)
    }

    func testEndOfRunDropsUnanswerableRequests() {
        create("s")
        send("permission.asked", ["id": "p1", "sessionID": "s", "action": "shell", "resources": ["ls"]])
        send("form.created", ["form": ["id": "f1", "sessionID": "s", "title": "Q", "fields": [["key": "q0", "type": "string"]]]])
        XCTAssertEqual(state.attentionCount, 2)
        send("session.execution.interrupted", ["sessionID": "s", "reason": "user"])
        XCTAssertEqual(state.attentionCount, 0)
    }

    func testActivityWithoutExecutionStartedStillCountsAsRunning() {
        create("s")
        send("session.text.delta", ["sessionID": "s", "assistantMessageID": "m", "ordinal": 0, "delta": "hi"])
        XCTAssertEqual(state.session(ref("s"))?.status, .running)
        XCTAssertEqual(state.session(ref("s"))?.textTail, "hi")
    }

    func testEventForUnknownSessionMakesPlaceholder() {
        send("session.execution.started", ["sessionID": "ghost"])
        let ghost = state.session(ref("ghost"))
        XCTAssertEqual(ghost?.isPlaceholder, true)
        XCTAssertEqual(ghost?.displayTitle, "…")
        XCTAssertEqual(ghost?.status, .running)
    }

    func testToolNameCarriesFromInputStartedToCalled() {
        create("s")
        send("session.tool.input.started", ["sessionID": "s", "id": "c1", "name": "read"])
        XCTAssertEqual(state.session(ref("s"))?.activityLine, "read")
        send("session.tool.called", ["sessionID": "s", "id": "c1", "input": ["path": "/w/proj/Sources/App.swift"]])
        XCTAssertEqual(state.session(ref("s"))?.activityLine, "read: Sources/App.swift")
        send("session.tool.failed", ["sessionID": "s", "id": "c1", "error": ["message": "no such file\ndetails"]])
        let session = state.session(ref("s"))!
        XCTAssertNil(session.tool)
        XCTAssertEqual(session.transcript.last?.kind, .toolFailed)
        XCTAssertEqual(session.transcript.last?.text, "read: Sources/App.swift — no such file …")
    }

    func testUsageFeedsCostHistoryOnlyForKnownTotals() {
        create("s")
        send("session.usage.updated", ["sessionID": "s", "cost": 0.5, "tokens": ["input": 10, "output": 5, "reasoning": 0, "cache": ["read": 0, "write": 0]]], at: 10)
        send("session.usage.updated", ["sessionID": "s", "cost": 0.75], at: 70)
        // A session first seen through usage has an unknown baseline.
        send("session.usage.updated", ["sessionID": "ghost", "cost": 9.0], at: 70)
        state.now = t0.addingTimeInterval(80)
        XCTAssertEqual(state.costHistory.sum(at: state.now), 0.75, accuracy: 1e-9)
        XCTAssertEqual(state.costLastHour, 0.75, accuracy: 1e-9)
        XCTAssertEqual(state.totalCost, 9.75, accuracy: 1e-9)
        XCTAssertGreaterThan(state.costPerHourNow, 0)
    }

    func testStepEndTopsUpTokensStreamingMissed() {
        create("s")
        send("session.step.started", ["sessionID": "s"], at: 1)
        send("session.text.delta", ["sessionID": "s", "delta": .string(String(repeating: "x", count: 40))], at: 1)  // ~10 tokens
        send("session.step.ended", ["sessionID": "s", "tokens": ["input": 100, "output": 30, "reasoning": 0, "cache": ["read": 0, "write": 0]]], at: 1)
        let now = t0.addingTimeInterval(1.5)
        XCTAssertEqual(state.session(ref("s"))!.tokenRate.sum(at: now), 30, accuracy: 1e-9)
        XCTAssertEqual(state.tokenHistory.sum(at: now), 30, accuracy: 1e-9)
    }

    func testOrderingNeedsYouThenRunningThenRecent() {
        create("old-done", at: 0)
        send("session.execution.started", ["sessionID": "old-done"], at: 1)
        send("session.execution.succeeded", ["sessionID": "old-done"], at: 2)
        create("recent-idle", at: 50)
        create("run-early", at: 3)
        send("session.execution.started", ["sessionID": "run-early"], at: 10)
        create("run-late", host: "b", at: 4)
        send("session.execution.started", ["sessionID": "run-late"], host: "b", at: 20)
        create("ask-late", at: 5)
        send("permission.asked", ["id": "p2", "sessionID": "ask-late", "action": "shell", "resources": ["x"]], at: 40)
        create("ask-early", host: "b", at: 6)
        send("form.created", ["form": ["id": "f1", "sessionID": "ask-early", "title": "Q", "fields": []]], host: "b", at: 30)

        XCTAssertEqual(state.orderedSessions.map(\.ref.id), ["ask-early", "ask-late", "run-late", "run-early", "recent-idle", "old-done"])
        XCTAssertEqual(state.attention.map(\.id), ["f1", "p2"], "longest waiting first")
        XCTAssertEqual(state.attentionCount, 2)
        XCTAssertEqual(state.count(.needsYou), 2)
        XCTAssertEqual(state.runningCount, 4)
    }

    func testChildNeedingYouLiftsItsParent() {
        create("parent", at: 0)
        create("other", at: 1)
        send("session.execution.started", ["sessionID": "other"], at: 2)
        create("child", parent: "parent", at: 3)
        send("permission.asked", ["id": "p", "sessionID": "child", "action": "webfetch", "resources": ["https://x.dev/a"]], at: 4)

        XCTAssertEqual(state.rootSessions.map(\.ref.id), ["parent", "other"])
        XCTAssertEqual(state.rollup(state.session(ref("parent"))!).status, .needsYou)
        XCTAssertEqual(state.session(ref("parent"))?.status, .idle, "the parent's own status is unchanged")
        XCTAssertEqual(state.attentionCount, 1)
    }

    func testSameSessionIDOnTwoHostsStaysSeparate() {
        create("s", host: "a")
        create("s", host: "b")
        send("session.renamed", ["sessionID": "s", "title": "On B"], host: "b")
        XCTAssertEqual(state.session(ref("s", "a"))?.title, "s")
        XCTAssertEqual(state.session(ref("s", "b"))?.title, "On B")
    }

    func testDeleteAndArchiveRemoveSessions() {
        create("s")
        create("t")
        send("session.deleted", ["sessionID": "s"])
        send("session.archived", ["sessionID": "t"])
        XCTAssertTrue(state.sessions.isEmpty)
    }

    func testTranscriptIsCapped() {
        create("s")
        for i in 0..<100 {
            send("session.tool.input.started", ["sessionID": "s", "id": .string("c\(i)"), "name": "grep"])
        }
        XCTAssertEqual(state.session(ref("s"))?.transcript.count, CockpitLimits.transcriptLines)
        XCTAssertEqual(state.session(ref("s"))?.transcript.last?.id, "tool:c99")
    }

    func testPruneKeepsBusySessions() {
        let limit = CockpitLimits.sessionsPerHost
        CockpitLimits.sessionsPerHost = 3
        defer { CockpitLimits.sessionsPerHost = limit }
        create("busy", at: 0)
        send("session.execution.started", ["sessionID": "busy"], at: 0)
        create("s1", at: 1)
        create("s2", at: 2)
        create("s3", at: 3)
        XCTAssertEqual(Set(state.sessions.keys.map(\.id)), ["busy", "s2", "s3"])
    }

    func testResyncReplacesHostButKeepsHistoryAndAskTime() throws {
        create("keep", at: 0)
        send("session.text.delta", ["sessionID": "keep", "delta": "streamed"], at: 1)
        send("permission.asked", ["id": "p1", "sessionID": "keep", "action": "shell", "resources": ["ls"]], at: 2)
        create("gone", at: 0)
        create("other-host", host: "b")

        let info = try JSONDecoder().decode(SessionInfo.self, from: Data("""
            {"id":"keep","projectID":"p","title":"Renamed meanwhile","cost":1.5,
             "tokens":{"input":1,"output":2,"reasoning":0,"cache":{"read":0,"write":0}},
             "time":{"created":1800000000000,"updated":1800000005000,"busy":1800000001000},
             "location":{"directory":"/w/proj"}}
            """.utf8))
        let fresh = try JSONDecoder().decode(SessionInfo.self, from: Data("""
            {"id":"new","projectID":"p","cost":0,"outcome":"failed","time":{"created":1800000000000,"updated":1800000000000},"location":{"directory":"/w/x"}}
            """.utf8))
        let snapshot = HostSnapshot(
            sessions: [info, fresh], active: ["keep"],
            permissions: [PermissionRequest(id: "p1", sessionID: "keep", action: "shell", resources: ["ls"])], serverVersion: "2.4.5")
        CockpitReducer.resync(snapshot, host: "a", in: &state, now: t0.addingTimeInterval(60))

        XCTAssertNil(state.session(ref("gone")))
        XCTAssertNotNil(state.session(ref("other-host", "b")), "other hosts untouched")
        let keep = try XCTUnwrap(state.session(ref("keep")))
        XCTAssertEqual(keep.title, "Renamed meanwhile")
        XCTAssertEqual(keep.cost, 1.5)
        XCTAssertEqual(keep.textTail, "streamed")
        XCTAssertEqual(keep.permissions.first?.askedAt, t0.addingTimeInterval(2), "the wait time survives a resync")
        XCTAssertEqual(state.session(ref("new"))?.status, .failed)
        XCTAssertEqual(state.host("a")?.serverVersion, "2.4.5")
    }

    func testRebuildFromMessages() throws {
        let messages = try JSONDecoder().decode([SessionMessage].self, from: Data("""
            [
             {"id":"m3","type":"assistant","time":{"created":1800000003000},"content":[
               {"type":"text","text":"Running the suite now."},
               {"type":"tool","id":"c2","name":"shell","state":{"status":"running","input":{"command":"npm test"}}}]},
             {"id":"m2","type":"assistant","time":{"created":1800000002000},"content":[
               {"type":"reasoning","text":"hmm"},
               {"type":"tool","id":"c1","name":"read","state":{"status":"completed","input":{"path":"/w/proj/a.ts"}}}]},
             {"id":"m1","type":"user","time":{"created":1800000001000},"text":"fix the tests"},
             {"id":"m0","type":"something-new","time":{"created":1800000000000}}
            ]
            """.utf8))
        var session = CockpitSession(ref: ref("s"), createdAt: t0)
        session.directory = "/w/proj"
        session.isRunning = true
        CockpitReducer.rebuild(&session, from: messages, now: t0)
        XCTAssertEqual(session.transcript.map(\.text), ["fix the tests", "read: a.ts", "Running the suite now.", "shell: npm test"])
        XCTAssertEqual(session.tool?.line, "shell: npm test")
        XCTAssertEqual(session.phase, .tool)
        XCTAssertEqual(session.textTail, "Running the suite now.")
    }

    func testSpecStatusEvents() {
        create("s")
        send("session.status", ["sessionID": "s", "status": ["type": "busy"]])
        XCTAssertEqual(state.session(ref("s"))?.status, .running)
        send("session.status", ["sessionID": "s", "status": ["type": "retry", "attempt": 1, "message": "429"]])
        XCTAssertEqual(state.session(ref("s"))?.status, .retrying)
        send("session.idle", ["sessionID": "s"])
        XCTAssertEqual(state.session(ref("s"))?.status, .done)
    }

    func testUnknownEventsChangeNothingButTheClock() {
        create("s")
        let before = state.sessions
        send("session.teleported", ["sessionID": "s"])
        send("filesystem.changed", ["file": "x", "event": "add"])
        XCTAssertEqual(state.sessions, before)
    }
}
