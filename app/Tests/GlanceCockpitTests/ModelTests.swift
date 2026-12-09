import Foundation
import XCTest

@testable import GlanceCockpit

final class RateSeriesTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)  // a multiple of 60

    func testBucketsShiftWithTime() {
        var series = RateSeries(bucket: 10, capacity: 4)
        series.add(5, at: t0)
        series.add(1, at: t0.addingTimeInterval(9))
        series.add(2, at: t0.addingTimeInterval(25))
        XCTAssertEqual(series.totals(at: t0.addingTimeInterval(25)), [0, 6, 0, 2])
        // Reading later shifts in empty buckets without writing.
        XCTAssertEqual(series.totals(at: t0.addingTimeInterval(35)), [6, 0, 2, 0])
        XCTAssertEqual(series.totals(at: t0.addingTimeInterval(45)), [0, 2, 0, 0])
        XCTAssertEqual(series.totals(at: t0.addingTimeInterval(500)), [0, 0, 0, 0])
        XCTAssertEqual(series.perSecond(at: t0.addingTimeInterval(25)), [0, 0.6, 0, 0.2])
    }

    func testLateAndOutOfWindowSamples() {
        var series = RateSeries(bucket: 10, capacity: 3)
        series.add(1, at: t0.addingTimeInterval(100))
        series.add(2, at: t0.addingTimeInterval(85))  // two buckets back
        series.add(4, at: t0.addingTimeInterval(10))  // older than the window: dropped
        XCTAssertEqual(series.totals(at: t0.addingTimeInterval(100)), [2, 0, 1])
        XCTAssertEqual(series.sum(at: t0.addingTimeInterval(100)), 3)
    }

    func testRecentRateCountsOnlyElapsedTime() {
        var series = RateSeries.costBurn()
        series.add(0.5, at: t0.addingTimeInterval(-30))
        series.add(0.5, at: t0.addingTimeInterval(30))
        // 1 dollar over 90 s of window (one full minute plus 30 s).
        let perHour = series.recentRate(at: t0.addingTimeInterval(30), over: 120) * 3600
        XCTAssertEqual(perHour, 40, accuracy: 1e-9)
        XCTAssertEqual(series.perHour(at: t0.addingTimeInterval(30)).suffix(2), [30, 30])
    }
}

final class ToolSummaryTests: XCTestCase {
    func check(_ tool: String, _ input: JSONValue, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ToolSummary.line(tool: tool, input: input, directory: "/w/app"), expected, file: file, line: line)
    }

    func testCommonTools() {
        check("shell", ["command": "npm test", "description": "Run tests"], "shell: npm test")
        check("shell", ["command": "cat <<EOF\nlong\nEOF"], "shell: cat <<EOF …")
        check("read", ["path": "/w/app/src/index.ts"], "read: src/index.ts")
        check("edit", ["filePath": "/elsewhere/x.ts"], "edit: /elsewhere/x.ts")
        check("grep", ["pattern": "TODO", "path": "/w/app/src"], "grep: TODO in src")
        check("glob", ["pattern": "**/*.swift"], "glob: **/*.swift")
        check("webfetch", ["url": "https://example.com/docs/api?x=1"], "webfetch: example.com/docs/api")
        check("subagent", ["agent": "explore", "description": "Find the reset code", "prompt": "..."], "subagent: explore · Find the reset code")
        check("question", ["questions": [["header": "Runner", "question": "Which?"]]], "question: Runner")
        check("patch", ["patch": "*** Begin Patch\n*** Update File: a.swift\n*** Add File: b.swift\n"], "patch: a.swift +1")
        check("todowrite", ["todos": [["content": "a"], ["content": "b"]]], "todowrite: 2 items")
    }

    func testUnknownToolsFallBackToATellingArgument() {
        check("mcp_github_create_issue", ["title": "Bug", "body": "..."], "mcp_github_create_issue: ...")
        check("mystery", ["query": "glance cockpit", "limit": 5], "mystery: glance cockpit")
        check("mystery", [:], "mystery")
        XCTAssertEqual(ToolSummary.line(tool: "shell", input: nil), "shell")
    }

    func testLongArgumentsAreShortened() {
        let summary = ToolSummary.summarize(tool: "shell", input: ["command": .string(String(repeating: "a", count: 200))])
        XCTAssertEqual(summary.count, 80)
        XCTAssertTrue(summary.hasSuffix("…"))
    }
}

final class ConfigTests: XCTestCase {
    var directory: URL!
    var config: CockpitConfig { CockpitConfig(directory: directory) }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("glance-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func write(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: directory.appendingPathComponent(name))
    }

    func testMissingFilesGiveDefaults() throws {
        XCTAssertEqual(try config.loadHosts(), [])
        XCTAssertEqual(try config.loadPresets(), [])
        XCTAssertEqual(try config.loadReplies(), QuickReply.defaults)
        XCTAssertTrue(QuickReply.defaults.contains { $0.text == "run the tests" })
    }

    func testPresetsWithWindowsLineEndsAndAByteOrderMark() throws {
        let text = "{\"presets\": [\r\n  {\"name\": \"Review\", \"directory\": \"C:\\\\code\\\\app\", \"prompt\": \"review the diff\"}\r\n]}\r\n"
        try (Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)).write(to: directory.appendingPathComponent("presets.json"))
        XCTAssertEqual(try config.loadPresets().map(\.directory), ["C:\\code\\app"])
    }

    func testHostsFile() throws {
        try write("hosts.json", """
            {"hosts":[
              {"id":"beast","name":"Beast","url":"http://192.168.1.20:49374","token":"1799261011.abc","extra":1},
              {"url":"http://studio.local:49374","password":"pw","enabled":false,"expiresAt":"2027-01-06T19:03:45Z"}
            ]}
            """)
        let hosts = try config.loadHosts()
        XCTAssertEqual(hosts.map(\.id), ["beast", "studio.local"])
        XCTAssertEqual(hosts[0].password, "1799261011.abc", "token is an alias for password")
        XCTAssertEqual(hosts[1].displayName, "studio.local")
        XCTAssertFalse(hosts[1].isEnabled)
        XCTAssertEqual(hosts[1].expiresAt, ISO8601DateFormatter().date(from: "2027-01-06T19:03:45Z"))
    }

    func testPresetsAcceptModelStringOrObjectAndBareArrays() throws {
        try write("presets.json", """
            [{"name":"Fix CI","host":"beast","directory":"/srv/app","agent":"build","model":"anthropic/claude-sonnet-5.5","prompt":"fix CI"},
             {"name":"Plan","directory":"/Users/me/x","model":{"id":"gpt-6","providerID":"openai"}}]
            """)
        let presets = try config.loadPresets()
        XCTAssertEqual(presets[0].modelRef, ModelRef(id: "claude-sonnet-5.5", providerID: "anthropic"))
        XCTAssertEqual(presets[1].host, "local")
        XCTAssertEqual(presets[1].model, "openai/gpt-6")
        XCTAssertNil(presets[1].prompt)
    }

    func testRepliesAcceptStringsAndObjects() throws {
        try write("replies.json", #"{"replies":["continue",{"label":"Ship","text":"commit and push","delivery":"queue"}]}"#)
        XCTAssertEqual(try config.loadReplies(), [QuickReply("continue"), QuickReply("Ship", text: "commit and push", delivery: .queue)])
    }

    func testBrokenFileThrowsReadableError() throws {
        try write("presets.json", #"{"presets":[{"name":"x"}]}"#)
        XCTAssertThrowsError(try config.loadPresets()) { error in
            XCTAssertTrue(String(describing: error).contains("directory"), "\(error)")
        }
        XCTAssertEqual(config.presets, [], "the forgiving accessor ignores it")
    }

    func testSaveHostUpsertsWithPrivatePermissions() throws {
        try config.saveHost(HostConfig(id: "a", url: "http://a:1", password: "one"))
        try config.saveHost(HostConfig(id: "b", url: "http://b:1"))
        try config.saveHost(HostConfig(id: "a", url: "http://a:2", password: "two"))
        XCTAssertEqual(try config.loadHosts().map(\.url), ["http://a:2", "http://b:1"])
        let attributes = try FileManager.default.attributesOfItem(atPath: config.hostsFile.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    /// Foundation's atomic write creates its temporary file with the
    /// umask's mode and only then is it chmodded: another local user
    /// watching the folder could read the passwords in that moment.
    func testHostPasswordsAreNeverOnDiskReadableByOthers() throws {
        let dir = config.hostsFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let done = NSLock()
        var finished = false
        var exposed = 0
        let watcher = Thread {
            while true {
                done.lock(); let stop = finished; done.unlock()
                if stop { break }
                for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                    let path = dir.appendingPathComponent(name).path
                    if let mode = (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber,
                       mode.intValue & 0o077 != 0, name.contains("hosts") || name.hasSuffix(".tmp") || name.hasPrefix(".") {
                        exposed += 1
                    }
                }
            }
        }
        watcher.start()
        for i in 0..<300 { try config.saveHost(HostConfig(id: "a", url: "http://a:\(i)", password: "secret")) }
        done.lock(); finished = true; done.unlock()
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(exposed, 0, "a file holding the passwords was readable by others")
    }

    func testTokenExpiry() {
        XCTAssertEqual(HostPairing.tokenExpiry("1799261011.N6Mm"), Date(timeIntervalSince1970: 1_799_261_011))
        XCTAssertNil(HostPairing.tokenExpiry("plain-password"))
        XCTAssertNil(HostPairing.tokenExpiry("12.x"))
    }

    func testStandardLocationHonoursXDG() {
        #if os(Windows)
        // Windows: `%LOCALAPPDATA%\Glance`, in the given home without it.
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "/") }
        XCTAssertEqual(plain(CockpitConfig.standard(environment: ["LOCALAPPDATA": "C:\\x"], home: URL(fileURLWithPath: "C:\\h")).directory.path), "C:/x/Glance")
        XCTAssertEqual(plain(CockpitConfig.standard(environment: ["XDG_CONFIG_HOME": "C:\\y"], home: URL(fileURLWithPath: "C:\\h")).directory.path), "C:/h/AppData/Local/Glance")
        return
        #endif
        XCTAssertEqual(CockpitConfig.standard(environment: ["XDG_CONFIG_HOME": "/x"], home: URL(fileURLWithPath: "/h")).directory.path, "/x/glance")
        XCTAssertEqual(CockpitConfig.standard(environment: [:], home: URL(fileURLWithPath: "/h")).directory.path, "/h/.config/glance")
    }
}

final class SampleTests: XCTestCase {
    func testCanonicalFrameCoversEveryStatus() {
        let state = SampleCockpit.state(at: 0)
        let statuses = Set(state.sessions.values.map(\.status))
        XCTAssertEqual(statuses, Set(SessionStatus.allCases))
        XCTAssertEqual(state.attentionCount, 2)
        XCTAssertEqual(state.pendingPermissions.count, 1)
        XCTAssertEqual(state.pendingQuestions.count, 1)
        XCTAssertEqual(Set(state.hosts.map(\.connection.label)), ["LIVE", "UNREACHABLE", "AUTH FAILED"])
        XCTAssertTrue(state.sessions.values.contains { $0.parentID != nil })
        XCTAssertEqual(state.orderedSessions.first?.status, .needsYou)
        XCTAssertGreaterThan(state.costBurnPerHour.filter { $0 > 0 }.count, 50, "an hour of history")
        XCTAssertGreaterThan(state.tokensPerSecond.filter { $0 > 0 }.count, 20, "lively throughput")
        XCTAssertTrue(state.sessions.values.filter(\.isRunning).allSatisfy { !$0.transcript.isEmpty })
        XCTAssertTrue(state.sessions.values.contains { $0.tool != nil && !$0.tool!.summary.isEmpty })
    }

    func testDeterministicAndRewindable() {
        let a = SampleCockpit(seed: 9)
        let b = SampleCockpit(seed: 9)
        XCTAssertEqual(a.state(at: 12.5), b.state(at: 12.5))
        let later = a.state(at: 30)
        XCTAssertEqual(a.state(at: 12.5), b.state(at: 12.5), "going back replays from the start")
        XCTAssertNotEqual(later.revision, b.state(at: 12.5).revision)
    }

    func testActivityOverTime() {
        let sample = SampleCockpit()
        let start = sample.state(at: 0)
        let later = sample.state(at: 25)
        XCTAssertGreaterThan(later.revision, start.revision)
        XCTAssertEqual(later.attentionCount, 3, "a new permission arrives about 17 s in")
        XCTAssertGreaterThan(later.totalCost, start.totalCost)
        XCTAssertEqual(later.now, SampleCockpit.epoch.addingTimeInterval(25))
    }

    func testSampleStoreControlActions() async throws {
        let store = CockpitStore.sample()
        let permission = try XCTUnwrap(store.state.pendingPermissions.first)
        try await store.reply(to: permission, .once)
        XCTAssertNil(store.state.pendingPermissions.first { $0.id == permission.id })
        store.advanceSample(by: 3)
        XCTAssertEqual(store.state.session(permission.session)?.status, .running)

        let question = try XCTUnwrap(store.state.pendingQuestions.first)
        try await store.answer(question, choosing: ["uPlot"])
        XCTAssertEqual(store.state.pendingQuestions.count, 0)
        do {
            try await store.answer(question, choosing: ["uPlot"])
            XCTFail("answering twice should fail")
        } catch let error as CockpitError {
            XCTAssertEqual(error, .alreadyAnswered)
        }

        let done = try XCTUnwrap(store.state.orderedSessions.first { $0.status == .done })
        try await store.send(QuickReply("Run the tests", text: "run the tests"), to: done.ref)
        store.advanceSample(by: 1)
        XCTAssertEqual(store.state.session(done.ref)?.status, .running)
        try await store.interrupt(done.ref)
        XCTAssertEqual(store.state.session(done.ref)?.status, .idle)

        let ref = try await store.launch(Preset(name: "Try it", host: "buildbox", directory: "/srv/new", prompt: "say hi"))
        store.advanceSample(by: 2)
        XCTAssertEqual(store.state.session(ref)?.title, "Try it")
        XCTAssertEqual(store.state.session(ref)?.status, .running)

        do {
            _ = try await store.launch(Preset(name: "x", host: "laptop", directory: "/x"))
            XCTFail("an unreachable host should refuse")
        } catch let error as CockpitError {
            XCTAssertEqual(error, .hostOffline("laptop"))
        }
        do {
            _ = try await store.launch(Preset(name: "x", host: "nowhere", directory: "/x"))
            XCTFail()
        } catch let error as CockpitError {
            XCTAssertEqual(error, .unknownHost("nowhere"))
        }
        let commands = try await store.commands(for: done.ref)
        XCTAssertEqual(commands.first?.name, "review")
    }
}

final class StoreTests: XCTestCase {
    func testObserversGetCoalescedUpdates() async throws {
        let store = CockpitStore(hosts: [HostState(id: "a", name: "A")])
        store.coalesceInterval = 0.1
        let count = Counter()
        let observation = store.observe { _ in count.increment() }
        for i in 0..<200 {
            store.update { $0.revision = i + 1 }
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(count.value, 1)
        XCTAssertEqual(store.state.revision, 200)
        observation.cancel()
        store.update { $0.revision = 999 }
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(count.value, 1, "cancelled observers hear nothing")
    }

    func testUnchangedStateDoesNotNotify() async throws {
        let store = CockpitStore()
        store.coalesceInterval = 0.01
        let count = Counter()
        let observation = store.observe { _ in count.increment() }
        store.update { _ in }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(count.value, 0)
        _ = observation
    }

    func testUpdatesStreamStartsWithCurrentState() async {
        let store = CockpitStore.sample()
        var iterator = store.updates().makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first?.attentionCount, 2)
        store.advanceSample(by: 20)
        let next = await iterator.next()
        XCTAssertEqual(next?.attentionCount, 3)
    }

    func testErrorMapping() {
        XCTAssertEqual(CockpitError.from(OpenCodeError.server(status: 409, tag: "FormAlreadySettledError", message: "settled", path: "/x")), .alreadyAnswered)
        XCTAssertEqual(CockpitError.from(OpenCodeError.server(status: 404, tag: "PermissionNotFoundError", message: "gone", path: "/x")), .notFound("gone"))
        XCTAssertEqual(CockpitError.from(OpenCodeError.http(status: 401, path: "/x")), .unauthorized)
        XCTAssertEqual(CockpitError.from(OpenCodeError.server(status: 400, tag: nil, message: "Expected Permission.Reply", path: "/x")), .rejected("Expected Permission.Reply"))
        XCTAssertEqual(CockpitError.from(URLError(.cannotConnectToHost)).label, "Host offline")
        XCTAssertTrue(CockpitError.notFound("x").meansSettled)
        XCTAssertFalse(CockpitError.unauthorized.meansSettled)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
