import Foundation
import XCTest

import GlanceCockpit
import GlanceControl
@testable import GlanceRuntime

/// What the control API says about T3 Code: the source for a client's agents
/// page, its switch, and its threads among the sessions.
final class T3RouteTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine!
    var client: ControlClient!

    override func setUpWithError() throws {
        dir = temporaryDirectory("glance-t3-routes")
        var options = testOptions(dir)
        options.controlServer = true
        options.controlPort = 0
        options.controlToken = "t3-test-token"
        options.controlConfigURL = dir.appendingPathComponent("control.json")
        engine = GlanceEngine(options: options)
        engine.start()
        let port = try XCTUnwrap(engine.controlServerStatus.url.flatMap { URL(string: $0)?.port })
        client = ControlClient(host: "127.0.0.1", port: UInt16(port), token: "t3-test-token", timeout: 20)
    }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// A source on empty folders: it finds no T3 Code and talks to nothing.
    func attachSource() -> T3Source {
        let options = T3Source.Options(configDirectory: dir.appendingPathComponent("config"), environment: [:], home: dir.appendingPathComponent("home"))
        let source = T3Source(store: engine.cockpit, options: options)
        engine.agents.t3 = source
        return source
    }

    func testACockpitHandedInGetsNoSourceByItself() throws {
        XCTAssertNil(engine.agents.t3)
        let source = try XCTUnwrap(try client.call("GET", "/v1/agents/sources")["sources"]?.array?.first)
        XCTAssertEqual(source["id"]?.string, "t3")
        XCTAssertEqual(source["name"]?.string, "T3 Code")
        XCTAssertEqual(source["found"]?.bool, false)
        XCTAssertEqual(source["enabled"]?.bool, false)
        XCTAssertEqual(source["reports"]?.string, "itself")
        XCTAssertEqual(source["state"]?.string, "off")
        XCTAssertThrowsError(try client.call("POST", "/v1/agents/sources/t3", ["enabled": true]))
    }

    func testTheSourceSaysWhatItFoundAndCanBeSwitched() async throws {
        let source = attachSource()
        await source.pollOnce()
        var row = try XCTUnwrap(try client.call("GET", "/v1/agents/sources")["sources"]?.array?.first)
        XCTAssertEqual(row["state"]?.string, "absent")
        XCTAssertEqual(row["found"]?.bool, false)
        XCTAssertEqual(row["installed"]?.bool, false)
        XCTAssertEqual(row["enabled"]?.bool, true)
        XCTAssertEqual(row["machines"]?.array?.count, 0)

        row = try XCTUnwrap(try client.call("POST", "/v1/agents/sources/t3", ["enabled": false])["sources"]?.array?.first)
        XCTAssertEqual(row["state"]?.string, "off")
        XCTAssertEqual(row["enabled"]?.bool, false)
        XCTAssertEqual(T3Config.load(from: source.options.configDirectory).config.enabled, false)
        row = try XCTUnwrap(try client.call("POST", "/v1/agents/sources/t3", ["enabled": true])["sources"]?.array?.first)
        XCTAssertEqual(row["state"]?.string, "absent")
        XCTAssertThrowsError(try client.call("POST", "/v1/agents/sources/t3", ["enabled": "maybe"]))
        XCTAssertThrowsError(try client.call("POST", "/v1/agents/sources/other", ["enabled": true]))
    }

    func testTheSwitchKeepsTheRestOfTheSettings() throws {
        let config = dir.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Data(#"{"servers":[{"url":"http://devbox.test:3773","pairingCode":"CODE","name":"devbox"}],"command":"/opt/t3"}"#.utf8).write(to: T3Config.file(in: config))
        try T3Config.setEnabled(false, in: config)
        let loaded = T3Config.load(from: config).config
        XCTAssertEqual(loaded, T3Config(enabled: false, command: "/opt/t3", servers: [.init(url: "http://devbox.test:3773", name: "devbox", pairingCode: "CODE")]))
        // It may hold pairing codes: only the user reads it.
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: T3Config.file(in: config).path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)
        try Data("not json".utf8).write(to: T3Config.file(in: config))
        XCTAssertThrowsError(try T3Config.setEnabled(true, in: config), "a file it cannot read is not overwritten")
    }

    func testALiveSourceListsItsServersAndMachines() throws {
        let status = T3Status(state: "live", installed: true, servers: [
            T3Status.Server(host: "t3code", name: "T3 Code", url: "http://127.0.0.1:3773", isLocal: true, version: "1.2.3", state: "live", machines: [
                T3Status.Machine(id: "env-a", name: "studio", linked: false, status: "reachable", threads: 3, running: 1, needsYou: 0),
                T3Status.Machine(id: "env-b", name: "devbox", linked: true, status: "unreachable", threads: 2, running: 1, needsYou: 1),
            ]),
        ])
        let json = AgentRoutes.t3JSON(status, attached: true)
        XCTAssertEqual(json["found"]?.bool, true)
        XCTAssertEqual(json["installed"]?.bool, true)
        XCTAssertEqual(json["enabled"]?.bool, true)
        XCTAssertEqual(json["state"]?.string, "live")
        XCTAssertEqual(json["servers"]?.array?.first?["local"]?.bool, true)
        XCTAssertEqual(json["servers"]?.array?.first?["version"]?.string, "1.2.3")
        let machines = try XCTUnwrap(json["machines"]?.array)
        XCTAssertEqual(machines.map { $0["name"]?.string }, ["studio", "devbox"])
        XCTAssertEqual(machines[1]["linked"]?.bool, true)
        XCTAssertEqual(machines[1]["status"]?.string, "unreachable")
        XCTAssertEqual(machines[1]["needsYou"]?.int, 1)
        XCTAssertEqual(machines[1]["server"]?.string, "t3code")
    }

    func testT3ThreadsAreAmongTheSessionsAndAHookedOneShowsOnce() throws {
        _ = attachSource()
        let now = Date()
        var devbox = T3MachineSnapshot(environmentID: "env-b", label: "devbox", isLinked: true)
        devbox.threads = [T3Thread(id: "thread-1", title: "Push the branch", status: "waiting", providerInstanceID: "codex", updatedAt: now)]
        devbox.details["thread-1"] = T3ThreadDetail(pendingRequests: 1, items: [T3Item(type: "approval_request", status: "waiting", title: "git push", id: "i")])
        var studio = T3MachineSnapshot(environmentID: "env-a", label: "studio")
        studio.threads = [T3Thread(id: "thread-2", title: "Tidy the footer", status: "running", providerInstanceID: "claudeAgent", updatedAt: now)]
        engine.cockpit.update { T3Reducer.apply([studio, devbox], now: now, to: &$0) }

        var rows = try XCTUnwrap(try client.call("GET", "/v1/agents/sessions")["sessions"]?.array)
        XCTAssertEqual(rows.count, 2)
        let waiting = try XCTUnwrap(rows.first { $0["session"]?.string == "thread-1" })
        XCTAssertEqual(waiting["agent"]?.string, "codex")
        XCTAssertEqual(waiting["via"]?.string, "T3 Code")
        XCTAssertEqual(waiting["machine"]?.string, "devbox")
        XCTAssertEqual(waiting["status"]?.string, "needsYou")
        XCTAssertEqual(waiting["waitingFor"]?.string, "approve in T3 Code: git push")
        XCTAssertEqual(waiting["capabilities"]?.array?.count, 0)

        // Claude Code's hooks report the other thread: still two sessions.
        let reply = try client.call("POST", "/v1/agents/report", ["agent": "claude", "session": "cc-9", "event": "prompt", "prompt": "Tidy the footer", "t3Thread": "thread-2"])
        XCTAssertEqual(reply["status"]?.string, "ok")
        rows = try XCTUnwrap(try client.call("GET", "/v1/agents/sessions")["sessions"]?.array)
        XCTAssertEqual(Set(rows.compactMap { $0["session"]?.string }), ["thread-1", "cc-9"])
        XCTAssertEqual(rows.first { $0["session"]?.string == "cc-9" }?["via"]?.string, "T3 Code")
    }
}
