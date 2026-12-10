import Foundation
import XCTest

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import GlanceCockpit

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("glance-t3-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

final class T3CryptoTests: XCTestCase {
    func testSHA256MatchesTheStandardVectors() {
        XCTAssertEqual(hex(T3Crypto.sha256([])), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(hex(T3Crypto.sha256(Array("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(
            hex(T3Crypto.sha256(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        // Lengths around the padding boundary, and more than one block.
        XCTAssertEqual(hex(T3Crypto.sha256([UInt8](repeating: 0x61, count: 55))), "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318")
        XCTAssertEqual(hex(T3Crypto.sha256([UInt8](repeating: 0x61, count: 64))), "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb")
        XCTAssertEqual(hex(T3Crypto.sha256([UInt8](repeating: 0x61, count: 1000))), "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    func testPKCEChallengeIsTheHashOfTheVerifier() {
        // The example of RFC 7636, appendix B.
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(T3Crypto.base64URL(T3Crypto.sha256(Array(verifier.utf8))), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let made = T3Crypto.pkce()
        XCTAssertGreaterThanOrEqual(made.verifier.count, 43)
        XCTAssertEqual(made.challenge, T3Crypto.base64URL(T3Crypto.sha256(Array(made.verifier.utf8))))
        XCTAssertNotEqual(made.verifier, T3Crypto.pkce().verifier)
        XCTAssertFalse(made.challenge.contains { "+/=".contains($0) })
    }
}

final class T3DiscoveryTests: XCTestCase {
    func testHomesFollowTheEnvironmentOnEveryPlatform() {
        let home = URL(fileURLWithPath: "/Users/sam")
        XCTAssertEqual(T3Discovery.homes(environment: [:], home: home).map(\.path), ["/Users/sam/.t3"])
        XCTAssertEqual(T3Discovery.homes(environment: ["T3CODE_HOME": "/data/t3"], home: home).map(\.path), ["/data/t3", "/Users/sam/.t3"])
        // Windows: the profile folder; the same folder twice is listed once.
        let windows = T3Discovery.homes(environment: ["USERPROFILE": "/Users/sam"], home: home)
        XCTAssertEqual(windows.map(\.path), ["/Users/sam/.t3"])
        XCTAssertEqual(T3Discovery.runtimeFile(in: home.appendingPathComponent(".t3")).path, "/Users/sam/.t3/userdata/server-runtime.json")
    }

    func testAServerIsFoundByItsRuntimeFileWhileItsProcessLives() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let t3 = home.appendingPathComponent(".t3")
        XCTAssertNil(T3Discovery.discover(environment: [:], home: home, processAlive: { _ in true }))
        XCTAssertFalse(T3Discovery.isInstalled(environment: [:], home: home))

        try FileManager.default.createDirectory(at: t3.appendingPathComponent("userdata"), withIntermediateDirectories: true)
        XCTAssertTrue(T3Discovery.isInstalled(environment: [:], home: home))
        let file = T3Discovery.runtimeFile(in: t3)
        try Data(#"{"version":1,"pid":4242,"host":"127.0.0.1","port":3773,"origin":"http://127.0.0.1:3773","serverVersion":"1.2.3","ownerId":"x"}"#.utf8).write(to: file)
        let found = T3Discovery.discover(environment: [:], home: home, processAlive: { $0 == 4242 })
        XCTAssertEqual(found?.origin.absoluteString, "http://127.0.0.1:3773")
        XCTAssertEqual(found?.pid, 4242)
        XCTAssertEqual(found?.version, "1.2.3")
        XCTAssertEqual(found?.home.standardizedFileURL.path, t3.standardizedFileURL.path)
        // A crashed server leaves its file behind.
        XCTAssertNil(T3Discovery.discover(environment: [:], home: home, processAlive: { _ in false }))
        for broken in ["not json", #"{"pid":0,"origin":"http://127.0.0.1:1"}"#, #"{"pid":7,"origin":"nowhere"}"#, #"{"origin":"http://127.0.0.1:1"}"#] {
            try Data(broken.utf8).write(to: file)
            XCTAssertNil(T3Discovery.server(in: t3, processAlive: { _ in true }), broken)
        }
    }

    func testTheCommandIsLookedForWhereT3PutsIt() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let t3 = home.appendingPathComponent(".t3")
        for version in ["0.1.7", "0.1.8"] {
            try FileManager.default.createDirectory(at: t3.appendingPathComponent("runtime/versions/\(version)"), withIntermediateDirectories: true)
        }
        #if os(Windows)
        // Windows runs the .exe or the .cmd npm leaves; PATH uses ";" only.
        func path(_ folder: URL, _ name: String) -> String { folder.appendingPathComponent(name).path }
        let a = URL(fileURLWithPath: "C:\\a"), b = URL(fileURLWithPath: "C:\\b")
        let candidates = T3Discovery.commandCandidates(t3Home: t3, environment: ["GLANCE_T3_CLI": "C:\\opt\\t3.exe", "PATH": "C:\\a;C:\\b"], home: home).map(\.path)
        XCTAssertEqual(candidates.first, URL(fileURLWithPath: "C:\\opt\\t3.exe").path)
        XCTAssertEqual(Array(candidates[1...4]), [path(a, "t3.exe"), path(a, "t3.cmd"), path(b, "t3.exe"), path(b, "t3.cmd")])
        let local = try XCTUnwrap(candidates.firstIndex(of: path(home, ".local/bin/t3.cmd")))
        let newest = try XCTUnwrap(candidates.firstIndex(of: path(t3, "runtime/versions/0.1.8/t3.exe")))
        let older = try XCTUnwrap(candidates.firstIndex(of: path(t3, "runtime/versions/0.1.7/t3.exe")))
        let own = try XCTUnwrap(candidates.firstIndex(of: path(home, "bin/t3.exe")))
        // The desktop app's launcher in its T3 home.
        let launcher = try XCTUnwrap(candidates.firstIndex(of: path(t3, "bin/t3.cmd")))
        XCTAssertTrue(local < own && own < launcher && launcher < newest && newest < older)
        XCTAssertFalse(candidates.contains(path(a, "t3")), "the shell script npm leaves for Git Bash is not a program")

        XCTAssertNil(T3Discovery.command(t3Home: t3, environment: [:], home: home))
        try Data("#!/bin/sh\n".utf8).write(to: t3.appendingPathComponent("runtime/versions/0.1.8/t3"))
        XCTAssertNil(T3Discovery.command(t3Home: t3, environment: [:], home: home), "a shell script is no program here")
        let tool = t3.appendingPathComponent("runtime/versions/0.1.8/t3.exe")
        try Data([0x4D, 0x5A]).write(to: tool)
        XCTAssertEqual(T3Discovery.command(t3Home: t3, environment: [:], home: home)?.path, tool.path)
        #else
        let candidates = T3Discovery.commandCandidates(t3Home: t3, environment: ["GLANCE_T3_CLI": "/opt/t3", "PATH": "/usr/bin:/bin"], home: home).map(\.path)
        XCTAssertEqual(candidates.first, "/opt/t3")
        XCTAssertEqual(Array(candidates[1...3]), ["/usr/bin/t3", "/usr/bin/t3.exe", "/usr/bin/t3.cmd"])
        let local = try XCTUnwrap(candidates.firstIndex(of: home.path + "/.local/bin/t3"))
        let newest = try XCTUnwrap(candidates.firstIndex(of: t3.path + "/runtime/versions/0.1.8/t3"))
        let older = try XCTUnwrap(candidates.firstIndex(of: t3.path + "/runtime/versions/0.1.7/t3"))
        let own = try XCTUnwrap(candidates.firstIndex(of: home.path + "/bin/t3"))
        // The desktop app's launcher in its T3 home, then where older Mac
        // apps linked it, Homebrew's and npm's folders: a Mac app's PATH has none of them.
        let launcher = try XCTUnwrap(candidates.firstIndex(of: t3.path + "/bin/t3"))
        let brew = try XCTUnwrap(candidates.firstIndex(of: "/opt/homebrew/bin/t3"))
        let usrLocal = try XCTUnwrap(candidates.firstIndex(of: "/usr/local/bin/t3"))
        XCTAssertTrue(candidates.firstIndex(of: "/bin/t3")! < local && local < own && own < launcher && launcher < brew && brew < usrLocal && usrLocal < newest && newest < older)
        // Windows separates PATH with semicolons.
        let windows = T3Discovery.commandCandidates(t3Home: t3, environment: ["PATH": "/a;/b"], home: home).map(\.path)
        XCTAssertTrue(windows.contains("/a/t3.exe") && windows.contains("/b/t3.cmd"))

        // A t3 of this computer's own in those shared folders comes first.
        if ["/opt/homebrew/bin/t3", "/usr/local/bin/t3"].contains(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return }
        XCTAssertNil(T3Discovery.command(t3Home: t3, environment: [:], home: home))
        let tool = t3.appendingPathComponent("runtime/versions/0.1.8/t3")
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        XCTAssertNil(T3Discovery.command(t3Home: t3, environment: [:], home: home), "not executable yet")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        XCTAssertEqual(T3Discovery.command(t3Home: t3, environment: [:], home: home)?.path, tool.path)
        // The desktop app's launcher, never linked anywhere, is found before the versions.
        let launcherFile = t3.appendingPathComponent("bin/t3")
        try FileManager.default.createDirectory(at: launcherFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: launcherFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherFile.path)
        XCTAssertEqual(T3Discovery.command(t3Home: t3, environment: [:], home: home)?.path, launcherFile.path)
        #endif
    }

    func testSettingsFileHasDefaultsAndSaysWhenItIsBroken() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertEqual(T3Config.load(from: directory).config, T3Config())
        XCTAssertNil(T3Config.load(from: directory).problem)

        try Data(#"{"servers":[{"url":"http://devbox:3773","name":"devbox","pairingCode":"ABC"},{"url":"http://old:1","enabled":false}]}"#.utf8)
            .write(to: T3Config.file(in: directory))
        let loaded = T3Config.load(from: directory).config
        XCTAssertTrue(loaded.enabled)
        XCTAssertEqual(loaded.servers, [
            T3Config.Server(url: "http://devbox:3773", name: "devbox", pairingCode: "ABC"), T3Config.Server(url: "http://old:1", enabled: false),
        ])
        try Data(#"{"enabled":false,"home":"~/t3","command":"/opt/t3"}"#.utf8).write(to: T3Config.file(in: directory))
        XCTAssertEqual(T3Config.load(from: directory).config, T3Config(enabled: false, home: "~/t3", command: "/opt/t3"))

        try Data(#"{"enabled":"#.utf8).write(to: T3Config.file(in: directory))
        XCTAssertEqual(T3Config.load(from: directory).config, T3Config())
        XCTAssertNotNil(T3Config.load(from: directory).problem)

        XCTAssertEqual(T3Source.switchValue("off"), false)
        XCTAssertEqual(T3Source.switchValue(" ON "), true)
        XCTAssertEqual(T3Source.switchValue("0"), false)
        XCTAssertNil(T3Source.switchValue(nil))
        XCTAssertNil(T3Source.switchValue("maybe"))
    }

    func testNoTestRunStartsTheAutomaticSource() {
        // It would read the real T3 home of whoever runs the tests.
        XCTAssertTrue(T3Source.isTestRun, ProcessInfo.processInfo.arguments.first ?? "")
        XCTAssertNil(T3Source.automatic(store: CockpitStore()))
    }
}

final class T3ReducerTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func thread(_ id: String = "t1", _ status: String = "running", provider: String? = "claudeAgent") -> T3Thread {
        T3Thread(id: id, projectID: "p1", title: "Fix the build", status: status, providerInstanceID: provider, model: "claude-sonnet-5",
                 createdAt: now.addingTimeInterval(-600), updatedAt: now.addingTimeInterval(-5))
    }

    func machine(_ threads: [T3Thread], details: [String: T3ThreadDetail] = [:], linked: Bool = false) -> T3MachineSnapshot {
        T3MachineSnapshot(
            environmentID: linked ? "env-b" : "env-a", label: linked ? "devbox" : "studio", isLinked: linked, threads: threads,
            projects: ["p1": T3Project(id: "p1", title: "alpha", workspaceRoot: "/work/alpha")], details: details,
            drivers: ["claudeAgent": "claudeAgent", "codex": "codex", "work": "codex"])
    }

    func session(_ thread: T3Thread, _ detail: T3ThreadDetail? = nil, linked: Bool = false) -> CockpitSession {
        let m = machine([thread], details: detail.map { [thread.id: $0] } ?? [:], linked: linked)
        return T3Reducer.session(thread, machine: m, host: T3Reducer.localHost, isLocalServer: true, now: now)
    }

    func testTheAgentBehindAThreadIsNamed() {
        let drivers = ["work": "codex", "mine": "claudeAgent", "oc": "opencode", "c": "cursor"]
        XCTAssertEqual(T3Reducer.kind(providerInstance: "claudeAgent", drivers: [:]), .claude)
        XCTAssertEqual(T3Reducer.kind(providerInstance: "codex", drivers: [:]), .codex)
        XCTAssertEqual(T3Reducer.kind(providerInstance: "work", drivers: drivers), .codex)
        XCTAssertEqual(T3Reducer.kind(providerInstance: "mine", drivers: drivers), .claude)
        XCTAssertEqual(T3Reducer.kind(providerInstance: "oc", drivers: drivers), .openCode)
        XCTAssertEqual(T3Reducer.kind(providerInstance: "c", drivers: drivers), AgentKind("cursor"))
        XCTAssertEqual(T3Reducer.kind(providerInstance: nil, drivers: [:]), AgentKind("agent"))
    }

    func testEveryThreadStatusHasItsBoardStatus() {
        let expected: [(String, SessionStatus)] = [
            ("preparing", .running), ("queued", .running), ("starting", .running), ("running", .running),
            ("completed", .done), ("failed", .failed), ("idle", .idle),
            ("interrupted", .idle), ("cancelled", .idle), ("rolled_back", .idle),
        ]
        for (status, shown) in expected {
            let s = session(thread("t", status), T3ThreadDetail())
            XCTAssertEqual(s.status, shown, status)
            XCTAssertEqual(s.isRunning, T3Thread.activeStatuses.contains(status), status)
        }
        // `waiting`: needs you when a request is pending, else it still runs.
        XCTAssertEqual(session(thread("t", "waiting"), T3ThreadDetail(pendingRequests: 1)).status, .needsYou)
        XCTAssertEqual(session(thread("t", "waiting"), T3ThreadDetail()).status, .running)
        XCTAssertEqual(session(thread("t", "waiting")).status, .needsYou, "not read yet: say so rather than miss it")
        // A request can be pending while the thread is listed as running.
        XCTAssertEqual(session(thread("t", "running"), T3ThreadDetail(pendingRequests: 1)).status, .needsYou)
        XCTAssertEqual(session(thread("t", "interrupted"), T3ThreadDetail()).outcome, .interrupted)
    }

    func testARequestSaysWhatItIsAndWhereToAnswer() {
        let approval = T3ThreadDetail(pendingRequests: 1, items: [
            T3Item(type: "command_execution", status: "completed", title: "ls", id: "1"),
            T3Item(type: "approval_request", status: "waiting", title: "git push origin main", id: "2"),
        ])
        XCTAssertEqual(session(thread(), approval).waitingFor, "approve in T3 Code: git push origin main")
        let question = T3ThreadDetail(pendingRequests: 1, items: [T3Item(type: "user_input_request", status: "waiting", id: "2")],
                                      questions: [T3Question(requestID: "r", header: "Colour", question: "Which accent colour?", options: ["Teal"])])
        XCTAssertEqual(session(thread(), question).waitingFor, "answer in T3 Code: Colour")
        let bare = T3ThreadDetail(pendingRequests: 1, questions: [T3Question(requestID: "r", question: "Which accent colour?\nPick one.")])
        XCTAssertEqual(session(thread(), bare).waitingFor, "answer in T3 Code: Which accent colour?")
        // Something is pending and nothing says what: still needs you.
        XCTAssertEqual(session(thread(), T3ThreadDetail(pendingRequests: 2)).waitingFor, "approve in T3 Code")
        XCTAssertNil(session(thread(), T3ThreadDetail(items: [T3Item(type: "approval_request", status: "completed", title: "x", id: "1")])).waitingFor)
        // The board can only watch, so it offers nothing to press.
        let s = session(thread(), approval)
        XCTAssertEqual(s.capabilities, [])
        XCTAssertTrue(s.permissions.isEmpty && s.questions.isEmpty)
        XCTAssertEqual(s.via, "T3 Code")
    }

    func testWhatARunningThreadDoesComesFromItsLastOpenItem() {
        let tool = session(thread(), T3ThreadDetail(worktreePath: "/work/alpha-tree", items: [
            T3Item(type: "assistant_message", status: "completed", text: "Running the tests.", id: "1"),
            T3Item(type: "command_execution", status: "running", title: "swift test", id: "2"),
        ]))
        XCTAssertEqual(tool.phase, .tool)
        XCTAssertEqual(tool.tool?.name, "bash")
        XCTAssertEqual(tool.tool?.summary, "swift test")
        XCTAssertEqual(tool.textTail, "Running the tests.")
        XCTAssertEqual(tool.directory, "/work/alpha-tree")
        XCTAssertEqual(tool.transcript.map(\.kind), [.text, .tool])

        let thinking = session(thread(), T3ThreadDetail(items: [T3Item(type: "reasoning", status: "running", id: "1")]))
        XCTAssertEqual(thinking.phase, .thinking)
        let writing = session(thread(), T3ThreadDetail(items: [T3Item(type: "assistant_message", status: "running", text: "So", id: "1")]))
        XCTAssertEqual(writing.phase, .writing)
        XCTAssertEqual(session(thread(), T3ThreadDetail()).phase, .starting)
        // Without a worktree the project's folder is where it works.
        XCTAssertEqual(thinking.directory, "/work/alpha")
        XCTAssertEqual(thinking.projectName, "alpha")
    }

    func testAFailedThreadCarriesItsError() {
        let s = session(thread("t", "failed"), T3ThreadDetail(runEndedAt: now.addingTimeInterval(-9), items: [
            T3Item(type: "user_message", status: "completed", text: "Go", id: "1"),
            T3Item(type: "error", status: "failed", text: "The provider is not signed in\nmore", id: "2"),
        ]))
        XCTAssertEqual(s.status, .failed)
        XCTAssertEqual(s.lastError, "The provider is not signed in")
        XCTAssertEqual(s.transcript.map(\.kind), [.user, .error])
        XCTAssertEqual(s.runEndedAt, now.addingTimeInterval(-9))
    }

    func testOnlyOtherMachinesShowAMachineName() {
        XCTAssertNil(session(thread()).machine)
        XCTAssertEqual(session(thread(), linked: true).machine, "devbox")
        // A server Glance was pointed at is another machine, also for its own threads.
        let remote = T3Reducer.session(thread(), machine: machine([thread()]), host: "t3code-devbox-3773", isLocalServer: false, now: now)
        XCTAssertEqual(remote.machine, "studio")
        XCTAssertEqual(session(thread("t", provider: "work")).kind, .codex)
        var child = thread("child")
        child.parentID = "t1"
        XCTAssertEqual(session(child).parentID, "t1")
    }

    func testWindowsFoldersNameTheirProject() {
        var s = CockpitSession(ref: SessionRef(host: "h", id: "s"), createdAt: now)
        s.directory = #"C:\code\orbit"#
        XCTAssertEqual(s.projectName, "orbit")
        s.directory = "/home/sam/code/orbit"
        XCTAssertEqual(s.projectName, "orbit")
    }

    func testApplyReplacesTheHostsSessionsAndRemoveTakesItOut() {
        var state = CockpitState(now: now)
        T3Reducer.apply([machine([thread("a"), thread("b", "completed")]), machine([thread("c")], linked: true)], now: now, to: &state)
        XCTAssertEqual(state.host(T3Reducer.localHost)?.name, "T3 Code")
        XCTAssertEqual(state.host(T3Reducer.localHost)?.isLocal, true)
        XCTAssertEqual(Set(state.sessions.keys.map(\.id)), ["a", "b", "c"])
        XCTAssertEqual(state.sessions[SessionRef(host: T3Reducer.localHost, id: "c")]?.machine, "devbox")

        T3Reducer.apply([machine([thread("a")])], now: now, to: &state)
        XCTAssertEqual(Set(state.sessions.keys.map(\.id)), ["a"])
        // The same threads again change nothing, so no board repaints.
        let before = state
        T3Reducer.apply([machine([thread("a")])], now: now.addingTimeInterval(3), to: &state)
        XCTAssertEqual(state, before)

        T3Reducer.remove(host: T3Reducer.localHost, from: &state)
        XCTAssertTrue(state.hosts.isEmpty && state.sessions.isEmpty)
    }
}

/// One thread, reported by the agent's hooks and read from T3: one session.
final class T3DuplicateTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func hub() -> (CockpitStore, AgentHub) {
        let time = now
        let store = CockpitStore(clock: { time })
        var options = AgentHub.Options()
        options.sweepInterval = 1e6
        let hub = AgentHub(store: store, options: options, clock: { time })
        hub.localMachine = "studio"
        return (store, hub)
    }

    func machine(_ status: String = "running", pending: Int = 0) -> T3MachineSnapshot {
        let thread = T3Thread(id: "thread-1", projectID: nil, title: "Fix the build", status: status, providerInstanceID: "claudeAgent", updatedAt: now)
        let detail = T3ThreadDetail(pendingRequests: pending, items: pending > 0 ? [T3Item(type: "approval_request", status: "waiting", title: "rm -rf build", id: "i")] : [])
        return T3MachineSnapshot(environmentID: "env-a", label: "studio", threads: [thread], details: ["thread-1": detail])
    }

    func report(_ event: AgentReport.Event, thread: String? = "thread-1", _ fill: (inout AgentReport) -> Void = { _ in }) -> AgentReport {
        var r = AgentReport(agent: .claude, session: "claude-session", event: event)
        r.t3Thread = thread
        r.at = now.timeIntervalSince1970
        fill(&r)
        return r
    }

    let t3 = SessionRef(host: T3Reducer.localHost, id: "thread-1")
    let hooked = SessionRef(host: "claude", id: "claude-session")

    func testTheHookSessionStandsForTheThread() {
        let (store, hub) = hub()
        store.update { T3Reducer.apply([machine()], now: now, to: &$0) }
        XCTAssertNotNil(store.state.sessions[t3])

        // The hooks speak up: T3's copy goes at once, not at the next poll.
        hub.report(report(.start))
        XCTAssertNil(store.state.sessions[t3])
        XCTAssertEqual(store.state.sessions[hooked]?.via, "T3 Code")
        XCTAssertEqual(store.state.sessions[hooked]?.t3Thread, "thread-1")

        // And it stays away, while T3 fills in what only it knows.
        store.update { T3Reducer.apply([machine()], now: now, to: &$0) }
        XCTAssertNil(store.state.sessions[t3])
        XCTAssertEqual(store.state.sessions.count, 1)
        XCTAssertEqual(store.state.sessions[hooked]?.title, "Fix the build")
        XCTAssertEqual(hub.sessions.map(\.ref), [hooked])
    }

    func testARequestOnlyT3KnowsShowsOnTheHookSession() {
        let (store, hub) = hub()
        hub.report(report(.prompt) { $0.prompt = "Fix the build" })
        store.update { T3Reducer.apply([machine("waiting", pending: 1)], now: now, to: &$0) }
        XCTAssertEqual(store.state.sessions[hooked]?.waitingFor, "approve in T3 Code: rm -rf build")
        XCTAssertEqual(store.state.sessions[hooked]?.status, .needsYou)
        XCTAssertEqual(store.state.sessions[hooked]?.title, "Fix the build")

        // Answered in T3: the mark this source made is taken off again.
        store.update { T3Reducer.apply([machine()], now: now, to: &$0) }
        XCTAssertNil(store.state.sessions[hooked]?.waitingFor)

        // What the hooks say themselves is theirs to change.
        hub.report(report(.waiting) { $0.waitingFor = "approve in terminal" })
        store.update { T3Reducer.apply([machine()], now: now, to: &$0) }
        XCTAssertEqual(store.state.sessions[hooked]?.waitingFor, "approve in terminal")
    }

    func testARequestTheBoardCanAnswerIsLeftAlone() {
        let (store, hub) = hub()
        hub.audience = { true }
        hub.report(report(.permission) {
            $0.permission = .init(action: "Bash", detail: "rm -rf build")
            $0.wait = true
        })
        XCTAssertEqual(store.state.sessions[hooked]?.permissions.count, 1)
        store.update { T3Reducer.apply([machine("waiting", pending: 1)], now: now, to: &$0) }
        XCTAssertNil(store.state.sessions[hooked]?.waitingFor, "the board's own prompt is the way to answer")
        XCTAssertEqual(store.state.sessions[hooked]?.permissions.count, 1)
        hub.stop()
    }

    func testAnEndedHookSessionGivesTheThreadBack() {
        let (store, hub) = hub()
        hub.report(report(.start))
        hub.report(report(.end))
        store.update { T3Reducer.apply([machine("completed")], now: now, to: &$0) }
        XCTAssertNotNil(store.state.sessions[t3])
        // A session outside T3 is never touched.
        hub.report({
            var r = AgentReport(agent: .codex, session: "plain", event: .start)
            r.at = now.timeIntervalSince1970
            return r
        }())
        store.update { T3Reducer.apply([machine("completed")], now: now, to: &$0) }
        XCTAssertNil(store.state.sessions[SessionRef(host: "codex", id: "plain")]?.via)
    }
}

final class T3ClientTests: XCTestCase {
    func testSignInTradesAPairingCodeForAReadOnlyCredential() async throws {
        let fake = FakeT3(origin: "http://127.0.0.1:39011")
        fake.allow(code: "PAIR-1")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let credential = try await T3Client.signIn(origin: fake.origin, pairingCode: "PAIR-1", session: fake.session, now: now)
        XCTAssertTrue(fake.tokens.contains(credential.token))
        XCTAssertEqual(credential.expiresAt, now.addingTimeInterval(2_592_000))

        // A code works once.
        do {
            _ = try await T3Client.signIn(origin: fake.origin, pairingCode: "PAIR-1", session: fake.session)
            XCTFail("a spent code signed in")
        } catch let error as T3Error {
            XCTAssertEqual(error, .tool("Invalid pairing code"))
        }
        let environment = try await T3Client.environment(at: fake.origin, session: fake.session)
        XCTAssertEqual(environment, T3Environment(id: "env-own", label: "studio", version: "0.0.0-fake"))
    }

    func testToolsDecodeIntoThreadsProjectsAndDetails() async throws {
        let fake = FakeT3(origin: "http://127.0.0.1:39012")
        var own = fake.own
        own.threads = [
            .init(id: "a", title: "One", status: "running", provider: "work", worktree: "/work/tree", pending: 1,
                  items: (0..<12).map { FakeT3.item("command_execution", title: "step \($0)", id: "i\($0)") }
                    + [FakeT3.item("user_input_request", "waiting", title: "Colour", id: "q")],
                  questions: [("req-1", [.object(["id": "q1", "header": "Colour", "question": "Which colour?", "options": [["label": "Teal"], ["label": "Amber"]]])])]),
            .init(id: "b", title: "Two", status: "completed", settled: true),
            .init(id: "c", title: "Three", status: "waiting", parent: "a"),
        ]
        fake.own = own
        fake.allow(code: "C")
        let credential = try await T3Client.signIn(origin: fake.origin, pairingCode: "C", session: fake.session)
        let client = T3Client(origin: fake.origin, token: credential.token, session: fake.session)

        let all = try await client.threads()
        XCTAssertEqual(all.map(\.id), ["a", "b", "c"], "every page")
        XCTAssertEqual(all[0].providerInstanceID, "work")
        XCTAssertEqual(all[0].itemCount, 13)
        XCTAssertEqual(all[2].parentID, "a")
        XCTAssertNotNil(all[0].updatedAt)
        let active = try await client.threads(statuses: T3Thread.activeStatuses)
        XCTAssertEqual(active.map(\.id), ["a", "c"])
        let unsettled = try await client.threads(unsettled: true)
        XCTAssertEqual(unsettled.map(\.id), ["a", "c"])

        let detail = try await client.detail(thread: all[0], tail: 4)
        XCTAssertEqual(detail.pendingRequests, 1)
        XCTAssertEqual(detail.worktreePath, "/work/tree")
        XCTAssertEqual(detail.items.map(\.id), ["i9", "i10", "i11", "q"], "only the end of a long thread is read")
        XCTAssertEqual(detail.questions, [T3Question(requestID: "req-1", header: "Colour", question: "Which colour?", options: ["Teal", "Amber"])])
        XCTAssertNotNil(detail.runStartedAt)

        let projects = try await client.projects()
        XCTAssertEqual(projects, [T3Project(id: "p1", title: "alpha", workspaceRoot: "/work/alpha")])
        let drivers = try await client.providerDrivers()
        XCTAssertEqual(drivers["work"], "codex")
        let me = try await client.environment()
        XCTAssertEqual(me.id, "env-own")
    }

    func testLinksAreEmptyWhenTheServerHidesThemAndErrorsAreTold() async throws {
        let fake = FakeT3(origin: "http://127.0.0.1:39013")
        fake.linked = [.init(id: "env-b", label: "devbox"), .init(id: "env-c", label: "tower", link: "unreachable")]
        fake.allow(code: "C")
        let credential = try await T3Client.signIn(origin: fake.origin, pairingCode: "C", session: fake.session)
        let client = T3Client(origin: fake.origin, token: credential.token, session: fake.session)
        let links = try await client.links()
        XCTAssertEqual(links.map(\.label), ["devbox", "tower"])
        XCTAssertEqual(links.map(\.isReachable), [true, false])
        fake.linksEnabled = false
        let none = try await client.links()
        XCTAssertEqual(none, [])

        do {
            _ = try await client.threads(environment: "env-c")
            XCTFail("an unreachable machine answered")
        } catch let error as T3Error {
            XCTAssertEqual(error, .tool("The linked environment did not answer"))
        }
        fake.revokeTokens()
        do {
            _ = try await client.threads()
            XCTFail("a revoked sign-in was accepted")
        } catch let error as T3Error {
            XCTAssertEqual(error, .unauthorized)
        }
        fake.down = true
        do {
            _ = try await T3Client.environment(at: fake.origin, session: fake.session)
            XCTFail("a server that is down answered")
        } catch let error as T3Error {
            guard case .unreachable = error else { return XCTFail("\(error)") }
        }
    }

    func testAnAnswerMayComeAsAnEventStream() {
        let plain = Data(#"{"jsonrpc":"2.0","id":3,"result":{"ok":true}}"#.utf8)
        XCTAssertEqual(T3Client.message(in: plain, id: 3)?["result"]?["ok"]?.bool, true)
        let stream = Data("event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\nevent: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"ok\":true}}\n\n".utf8)
        XCTAssertEqual(T3Client.message(in: stream, id: 3)?["result"]?["ok"]?.bool, true)
        XCTAssertNil(T3Client.message(in: Data("nothing".utf8), id: 3))
        XCTAssertEqual(T3Client.url(URL(string: "http://h:1/")!, "/mcp").absoluteString, "http://h:1/mcp")
    }
}

/// The whole source against a fake server: found, signed in, read, shown.
final class T3SourceTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_780_308_000)  // 2026-06-01T10:00:00Z
        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func advance(_ seconds: TimeInterval) {
            lock.lock()
            value += seconds
            lock.unlock()
        }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
    }

    var root: URL!
    var clock: Clock!
    var codes: Counter!

    override func setUpWithError() throws {
        root = try temporaryDirectory()
        clock = Clock()
        codes = Counter()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    var config: URL { root.appendingPathComponent("config") }
    var t3Home: URL { root.appendingPathComponent("home/.t3") }

    /// Writes the runtime file a running server would and puts a `t3`
    /// command where T3 installs it.
    func install(_ fake: FakeT3) throws {
        try FileManager.default.createDirectory(at: t3Home.appendingPathComponent("userdata"), withIntermediateDirectories: true)
        try Data(#"{"version":1,"pid":4242,"origin":"\#(fake.origin.absoluteString)","serverVersion":"0.0.0-fake"}"#.utf8).write(to: T3Discovery.runtimeFile(in: t3Home))
        let bin = root.appendingPathComponent("home/.local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        #if os(Windows)
        try Data("@echo off\r\n".utf8).write(to: bin.appendingPathComponent("t3.cmd"))
        #else
        try Data("#!/bin/sh\n".utf8).write(to: bin.appendingPathComponent("t3"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("t3").path)
        #endif
    }

    func source(_ fake: FakeT3, store: CockpitStore, environment: [String: String] = [:], enabled: Bool? = nil) -> T3Source {
        var options = T3Source.Options(configDirectory: config, environment: environment, home: root.appendingPathComponent("home"))
        options.session = fake.session
        options.processAlive = { $0 == 4242 }
        options.enabled = enabled
        let codes = codes!
        // What `t3 auth pairing create` does: a fresh code the server accepts.
        options.pairingCode = { _, _ in
            let code = "LOCAL-\(codes.next())"
            fake.allow(code: code)
            return code
        }
        let clock = clock!
        return T3Source(store: store, options: options, clock: { clock.now })
    }

    func fleet(_ origin: String) -> FakeT3 {
        let fake = FakeT3(origin: origin)
        var own = fake.own
        own.threads = [
            .init(id: "run", title: "Fix the build", status: "running", worktree: "/work/alpha",
                  items: [FakeT3.item("assistant_message", text: "Building.", id: "1"), FakeT3.item("command_execution", "running", title: "make", id: "2")]),
            .init(id: "old", title: "Long ago", status: "completed", updatedAt: "2026-05-30T10:00:00.000Z"),
            .init(id: "done", title: "Just done", status: "completed", provider: "codex", updatedAt: "2026-06-01T09:58:00.000Z"),
            .init(id: "filed", title: "Filed away", status: "completed", settled: true, updatedAt: "2026-06-01T09:59:00.000Z"),
        ]
        fake.own = own
        fake.linked = [
            .init(id: "env-b", label: "devbox", threads: [
                .init(id: "ask", title: "Push it", status: "waiting", provider: "codex", pending: 1,
                      items: [FakeT3.item("approval_request", "waiting", title: "git push", id: "1")]),
            ]),
            .init(id: "env-c", label: "tower", link: "unreachable"),
        ]
        return fake
    }

    func ref(_ id: String, host: String = T3Reducer.localHost) -> SessionRef { SessionRef(host: host, id: id) }

    func testAServerOnThisComputerIsFoundSignedInToAndShown() async throws {
        let fake = fleet("http://127.0.0.1:39021")
        try install(fake)
        let store = CockpitStore()
        let t3 = source(fake, store: store)
        let delay = await t3.pollOnce()
        XCTAssertEqual(delay, 2, "something runs: look again soon")

        let state = store.state
        XCTAssertEqual(state.host(T3Reducer.localHost)?.connection, .live)
        XCTAssertEqual(state.host(T3Reducer.localHost)?.name, "T3 Code")
        XCTAssertEqual(Set(state.sessions.keys.map(\.id)), ["run", "done", "ask"], "old and filed threads stay off the board")
        let run = try XCTUnwrap(state.sessions[ref("run")])
        XCTAssertEqual(run.status, .running)
        XCTAssertEqual(run.kind, .claude)
        XCTAssertNil(run.machine)
        XCTAssertEqual(run.tool?.summary, "make")
        XCTAssertEqual(run.projectName, "alpha")
        XCTAssertEqual(state.sessions[ref("done")]?.status, .done)
        XCTAssertEqual(state.sessions[ref("done")]?.kind, .codex)
        let ask = try XCTUnwrap(state.sessions[ref("ask")])
        XCTAssertEqual(ask.machine, "devbox")
        XCTAssertEqual(ask.status, .needsYou)
        XCTAssertEqual(ask.waitingFor, "approve in T3 Code: git push")

        let status = t3.status
        XCTAssertEqual(status.state, "live")
        XCTAssertTrue(status.installed)
        XCTAssertEqual(status.servers.map(\.isLocal), [true])
        XCTAssertEqual(status.servers[0].machines.map(\.name), ["studio", "devbox", "tower"])
        XCTAssertEqual(status.servers[0].machines.map(\.status), ["reachable", "reachable", "unreachable"])
        XCTAssertEqual(status.servers[0].machines.map(\.threads), [2, 1, 0])
        XCTAssertEqual(status.servers[0].machines.map(\.needsYou), [0, 1, 0])
        XCTAssertEqual(status.servers[0].machines.map(\.running), [1, 1, 0])
        XCTAssertFalse(fake.calls.contains { $0.hasSuffix("@env-c") }, "an unreachable machine is not asked")

        // Nothing can be done to a thread from the board.
        do {
            try await store.interrupt(ref("run"))
            XCTFail("a T3 thread was stopped from the board")
        } catch {}
    }

    func testTheSignInIsKeptPrivatelyAndUsedAgain() async throws {
        let fake = fleet("http://127.0.0.1:39022")
        try install(fake)
        await source(fake, store: CockpitStore()).pollOnce()
        XCTAssertEqual(codes.count, 1)

        let file = config.appendingPathComponent("t3-state.json")
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)

        // The next start of Glance does not make another sign-in.
        let store = CockpitStore()
        let again = source(fake, store: store)
        await again.pollOnce()
        XCTAssertEqual(codes.count, 1)
        XCTAssertEqual(store.state.sessions.count, 3)

        // Revoked in T3 (or the server's data was reset): sign in afresh.
        fake.revokeTokens()
        clock.advance(20)
        await again.pollOnce()
        XCTAssertEqual(again.status.servers.first?.state, "starting")
        clock.advance(20)
        await again.pollOnce()
        XCTAssertEqual(codes.count, 2)
        XCTAssertEqual(again.status.state, "live")

        // With days left it is renewed; a listed server's is used to its end.
        clock.advance(29 * 86400)
        await again.pollOnce()
        XCTAssertEqual(codes.count, 3)
        XCTAssertEqual(again.status.state, "live")
    }

    func testOnlyWhatChangedIsReadAgain() async throws {
        let fake = fleet("http://127.0.0.1:39023")
        try install(fake)
        let store = CockpitStore()
        let t3 = source(fake, store: store)
        await t3.pollOnce()
        XCTAssertEqual(fake.calls.filter { $0.hasPrefix("t3_thread_read") }.count, 3)

        fake.resetCalls()
        clock.advance(2)
        await t3.pollOnce()
        XCTAssertEqual(fake.calls.sorted(), ["t3_thread_list", "t3_thread_list@env-b"], "a quiet round only lists what is active")

        // One thread moves: it alone is read.
        var own = fake.own
        own.threads[0].updatedAt = "2026-06-01T10:00:03.000Z"
        own.threads[0].items.append(FakeT3.item("file_change", "running", title: "Makefile", id: "3"))
        fake.own = own
        fake.resetCalls()
        clock.advance(2)
        await t3.pollOnce()
        XCTAssertEqual(fake.calls.filter { $0.hasPrefix("t3_thread_read") }.count, 1)
        XCTAssertEqual(store.state.sessions[ref("run")]?.tool?.name, "edit")

        // It finishes: seen in the same round, not at the next slow one.
        own.threads[0].status = "completed"
        own.threads[0].updatedAt = "2026-06-01T10:00:05.000Z"
        fake.own = own
        clock.advance(2)
        await t3.pollOnce()
        XCTAssertEqual(store.state.sessions[ref("run")]?.status, .done)

        // And the approval is given in T3: the board lets go of it.
        var linked = fake.linked
        linked[0].threads[0].status = "running"
        linked[0].threads[0].pending = 0
        linked[0].threads[0].updatedAt = "2026-06-01T10:00:07.000Z"
        fake.linked = linked
        clock.advance(2)
        await t3.pollOnce()
        XCTAssertEqual(store.state.sessions[ref("ask")]?.status, .running)
        XCTAssertNil(store.state.sessions[ref("ask")]?.waitingFor)
    }

    func testAMachineThatStopsAnsweringKeepsItsThreadsForAWhile() async throws {
        let fake = fleet("http://127.0.0.1:39024")
        try install(fake)
        let store = CockpitStore()
        let t3 = source(fake, store: store)
        await t3.pollOnce()
        XCTAssertNotNil(store.state.sessions[ref("ask")])

        var linked = fake.linked
        linked[0].broken = true
        fake.linked = linked
        clock.advance(5)
        await t3.pollOnce()
        XCTAssertNotNil(store.state.sessions[ref("ask")], "a hiccup does not clear the board")
        XCTAssertNotNil(store.state.sessions[ref("run")], "the other machines carry on")
        XCTAssertEqual(t3.status.state, "live")
        XCTAssertEqual(t3.status.servers[0].machines.first { $0.name == "devbox" }?.status, "unreachable")

        clock.advance(130)
        await t3.pollOnce()
        XCTAssertNil(store.state.sessions[ref("ask")])
        XCTAssertNotNil(store.state.sessions[ref("run")])

        // The server itself goes quiet, then away.
        fake.down = true
        clock.advance(5)
        await t3.pollOnce()
        XCTAssertNotNil(store.state.sessions[ref("run")])
        XCTAssertEqual(t3.status.state, "error")
        guard case .unreachable = store.state.host(T3Reducer.localHost)?.connection else { return XCTFail("the host still looks live") }
        try FileManager.default.removeItem(at: T3Discovery.runtimeFile(in: t3Home))
        await t3.pollOnce()
        XCTAssertNil(store.state.host(T3Reducer.localHost), "no server, no host")
        XCTAssertTrue(store.state.sessions.isEmpty)
        XCTAssertEqual(t3.status.state, "stopped")
    }

    func testNothingShowsWithoutT3OrWithTheSourceOff() async throws {
        let fake = fleet("http://127.0.0.1:39025")
        let store = CockpitStore()
        // No T3 Code on this computer.
        let absent = source(fake, store: store)
        let delay = await absent.pollOnce()
        XCTAssertEqual(delay, 10)
        XCTAssertEqual(absent.status, T3Status(state: "absent"))
        XCTAssertTrue(store.state.hosts.isEmpty && store.state.sessions.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path), "nothing is written either")

        try install(fake)
        for off in [source(fake, store: store, enabled: false), source(fake, store: store, environment: ["GLANCE_T3": "off"])] {
            await off.pollOnce()
            XCTAssertEqual(off.status.state, "off")
            XCTAssertTrue(store.state.hosts.isEmpty)
        }
        XCTAssertEqual(codes.count, 0, "an off source does not sign in")

        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Data(#"{"enabled":false}"#.utf8).write(to: T3Config.file(in: config))
        let byFile = source(fake, store: store)
        await byFile.pollOnce()
        XCTAssertEqual(byFile.status.state, "off")
        // The environment outranks the file; turning it off again clears the board.
        let on = source(fake, store: store, environment: ["GLANCE_T3": "on"])
        await on.pollOnce()
        XCTAssertEqual(store.state.sessions.count, 3)
        try Data(#"{"enabled":true}"#.utf8).write(to: T3Config.file(in: config))
        let switched = source(fake, store: store)
        await switched.pollOnce()
        try Data(#"{"enabled":false}"#.utf8).write(to: T3Config.file(in: config))
        await switched.pollOnce()
        XCTAssertTrue(store.state.hosts.isEmpty && store.state.sessions.isEmpty)
    }

    func testAChangedStatusIsToldOnce() async throws {
        let fake = fleet("http://127.0.0.1:39029")
        let store = CockpitStore()
        final class Count: @unchecked Sendable {
            let lock = NSLock()
            var value = 0
            func add() { lock.lock(); value += 1; lock.unlock() }
            var now: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let told = Count()
        let t3 = source(fake, store: store)
        t3.statusChanged = { told.add() }
        await t3.pollOnce()
        XCTAssertEqual(t3.status.state, "absent")
        XCTAssertEqual(told.now, 1, "the first status is news")
        await t3.pollOnce()
        XCTAssertEqual(told.now, 1, "the same status again is not")
        try install(fake)
        await t3.pollOnce()
        XCTAssertEqual(t3.status.state, "live")
        let live = told.now
        XCTAssertGreaterThan(live, 1)
        await t3.pollOnce()
        XCTAssertEqual(told.now, live)
    }

    func testAMissingCommandIsSaidPlainly() async throws {
        let fake = fleet("http://127.0.0.1:39026")
        try install(fake)
        #if os(Windows)
        try FileManager.default.removeItem(at: root.appendingPathComponent("home/.local/bin/t3.cmd"))
        #else
        try FileManager.default.removeItem(at: root.appendingPathComponent("home/.local/bin/t3"))
        #endif
        let store = CockpitStore()
        let t3 = source(fake, store: store)
        await t3.pollOnce()
        XCTAssertEqual(t3.status.state, "error")
        XCTAssertEqual(t3.status.servers.first?.detail, "T3 Code runs here, but its t3 command was not found. Install it in T3 Code (Settings, About, t3 command) or set GLANCE_T3_CLI to it.")
        XCTAssertTrue(store.state.sessions.isEmpty)
        XCTAssertEqual(codes.count, 0)
    }

    func testAServerListedInTheSettingsIsReadWithItsPairingCode() async throws {
        let fake = fleet("http://devbox.test:3773")
        fake.allow(code: "REMOTE-1")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        func write(_ code: String?) throws {
            let pairing = code.map { #","pairingCode":"\#($0)""# } ?? ""
            try Data(#"{"servers":[{"url":"http://devbox.test:3773"\#(pairing)}]}"#.utf8).write(to: T3Config.file(in: config))
        }
        try write(nil)
        let store = CockpitStore()
        let t3 = source(fake, store: store)
        await t3.pollOnce()
        let host = "t3code-devbox-test-3773"
        XCTAssertEqual(t3.status.servers.map(\.host), [host])
        XCTAssertEqual(t3.status.servers.first?.state, "signin")
        XCTAssertTrue(t3.status.servers.first?.detail?.contains("t3 auth pairing create --scope orchestration:read") == true)

        try write("REMOTE-1")
        clock.advance(40)
        await t3.pollOnce()
        XCTAssertEqual(t3.status.state, "live")
        XCTAssertEqual(codes.count, 0, "the local command is not for other machines")
        XCTAssertEqual(store.state.host(host)?.name, "T3 Code (studio)")
        XCTAssertEqual(store.state.host(host)?.isLocal, false)
        // Its own threads are on another machine too, and say which.
        XCTAssertEqual(store.state.sessions[ref("run", host: host)]?.machine, "studio")
        XCTAssertEqual(store.state.sessions[ref("ask", host: host)]?.machine, "devbox")

        // The sign-in ends and the code was spent: ask for a new one, once.
        fake.revokeTokens()
        clock.advance(20)
        await t3.pollOnce()
        clock.advance(120)
        await t3.pollOnce()
        XCTAssertEqual(t3.status.servers.first?.state, "signin")
        XCTAssertTrue(t3.status.servers.first?.detail?.contains("already used") == true, t3.status.servers.first?.detail ?? "")
        // The state file holds no code, only that one was used.
        let kept = try String(contentsOf: config.appendingPathComponent("t3-state.json"), encoding: .utf8)
        XCTAssertFalse(kept.contains("REMOTE-1"))

        fake.allow(code: "REMOTE-2")
        try write("REMOTE-2")
        clock.advance(700)
        await t3.pollOnce()
        XCTAssertEqual(t3.status.state, "live")

        // Taken out of the settings: gone from the board.
        try Data(#"{"servers":[]}"#.utf8).write(to: T3Config.file(in: config))
        await t3.pollOnce()
        XCTAssertNil(store.state.host(host))
        XCTAssertTrue(store.state.sessions.isEmpty)
    }

    func testTheHubListsT3ThreadsAndStopsTheSource() async throws {
        let fake = fleet("http://127.0.0.1:39027")
        try install(fake)
        let store = CockpitStore()
        let hub = AgentHub(store: store)
        XCTAssertTrue(hub.sessions.isEmpty)
        let t3 = source(fake, store: store)
        hub.t3 = t3
        await t3.pollOnce()
        XCTAssertEqual(Set(hub.sessions.map(\.ref.id)), ["run", "done", "ask"])
        XCTAssertEqual(hub.sessions.first?.status, .needsYou)

        // Started for real, it keeps the board up to date by itself.
        t3.start()
        var own = fake.own
        own.threads.append(.init(id: "new", title: "Another", status: "queued", updatedAt: "2026-06-01T10:00:01.000Z"))
        fake.own = own
        let deadline = Date().addingTimeInterval(20)
        while store.state.sessions[ref("new")] == nil, Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertNotNil(store.state.sessions[ref("new")])
        hub.stop()
    }

    func testTheReportNamesNoThread() async throws {
        let fake = fleet("http://127.0.0.1:39028")
        try install(fake)
        let home = root.appendingPathComponent("home")
        var options = T3Source.Options(configDirectory: home.appendingPathComponent(".config/glance"), environment: [:], home: home)
        options.session = fake.session
        options.processAlive = { $0 == 4242 }
        options.pairingCode = { _, _ in
            fake.allow(code: "R")
            return "R"
        }
        let lines = await T3Report.lines(options: options)
        let text = lines.joined(separator: "\n")
        XCTAssertTrue(text.contains("source:      on (default)"), text)
        XCTAssertTrue(text.contains("settings:    ~/.config/glance/t3.json"), text)
        XCTAssertTrue(text.contains("T3 home:     ~/.t3: server running (0.0.0-fake)"), text)
        XCTAssertTrue(text.contains("t3 command:  ~/.local/bin/t3"), text)
        XCTAssertTrue(text.contains("machine:   devbox (linked, reachable): 1 shown, 1 running, 1 need you"), text)
        XCTAssertTrue(text.contains("machine:   tower (linked, unreachable)"), text)
        XCTAssertTrue(text.hasSuffix("result:      live"), text)
        for secret in ["Fix the build", "Push it", "/work/alpha", "token-", root.path] { XCTAssertFalse(text.contains(secret), secret) }

        let detailed = await T3Report.lines(options: options, threads: true)
        XCTAssertTrue(detailed.contains { $0.contains("Codex @ devbox: Push it [approve in T3 Code: git push]") }, detailed.joined(separator: "\n"))

        options.environment = ["GLANCE_T3": "off"]
        let off = await T3Report.lines(options: options)
        XCTAssertEqual(off.first, "source:      off ($GLANCE_T3)")
        XCTAssertFalse(off.contains { $0.hasPrefix("result") })
    }
}
