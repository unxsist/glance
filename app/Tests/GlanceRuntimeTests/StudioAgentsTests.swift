import Foundation
import GlanceCockpit
import GlanceControl
import XCTest

@testable import GlanceRuntime

/// The part of the studio API the desktop app's "needs you" list uses: the
/// `waiting` entries in the state, and the `permission` command.
final class StudioAgentsTests: XCTestCase {
    static let token = "5747a2c0ffee0000000000000000000000000000000000000000000000000002"

    var dir: URL!
    var engine: GlanceEngine!
    var port: UInt16 = 0
    var board = ""

    override func setUp() {
        dir = temporaryDirectory("glance-studio-agents")
        var o = testOptions(dir)
        o.controlServer = true
        o.controlPort = 0
        o.controlToken = StudioAgentsTests.token
        engine = GlanceEngine(options: o)
        engine.start()
        board = engine.addVirtualBoard(name: "Desk")
        XCTAssertTrue(eventually { self.engine.board(self.board)?.status == .live })
        // A request is only offered while a live board has the cockpit page.
        engine.setPages(board, ["cockpit", "agent-feed"])
        XCTAssertTrue(eventually { self.engine.board(self.board)?.pages.first?.id == "cockpit" })
        let url = engine.controlServerStatus.url ?? ""
        port = UInt16(url.split(separator: ":").last.flatMap { Int($0) } ?? 0)
        XCTAssertGreaterThan(port, 0)
    }

    override func tearDown() {
        engine.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// A Claude Code session asks to run `command` and waits for the answer.
    func ask(_ command: String, session: String = "s1", always: [String] = []) throws -> String {
        var prompt = AgentReport(agent: .claude, session: session, event: .prompt)
        prompt.prompt = "Ship it"
        _ = engine.agents.report(prompt)
        var r = AgentReport(agent: .claude, session: session, event: .permission)
        r.permission = .init(action: "Bash", input: .object(["command": .string(command)]), always: always)
        r.wait = true
        r.timeout = 600
        let result = engine.agents.report(r)
        XCTAssertEqual(result.status, "pending")
        return try XCTUnwrap(result.request)
    }

    func command(_ json: GlanceControl.JSONValue) throws -> (status: Int, json: GlanceControl.JSONValue) {
        let headers = ["Authorization": "Bearer \(StudioAgentsTests.token)", "Content-Type": "application/json"]
        let reply = try HTTPClient(host: "127.0.0.1", port: port, timeout: 20).send("POST", "/v1/studio/command", headers: headers, body: json.data)
        return (reply.status, try GlanceControl.JSONValue.parse(reply.body))
    }

    /// The `waiting` entries of every session in the state.
    func waiting() throws -> [GlanceControl.JSONValue] {
        let headers = ["Authorization": "Bearer \(StudioAgentsTests.token)"]
        let reply = try HTTPClient(host: "127.0.0.1", port: port, timeout: 10).send("GET", "/v1/studio/state", headers: headers, body: nil)
        let state = try GlanceControl.JSONValue.parse(reply.body)
        return (state["cockpit"]?["list"]?.array ?? []).flatMap { $0["waiting"]?.array ?? [] }
    }

    func testStateSaysWhichAgentAsksAndHowToAnswer() throws {
        let id = try ask("git push origin main", always: ["Bash(git push:*)"])
        let headers = ["Authorization": "Bearer \(StudioAgentsTests.token)"]
        let reply = try HTTPClient(host: "127.0.0.1", port: port, timeout: 10).send("GET", "/v1/studio/state", headers: headers, body: nil)
        let state = try GlanceControl.JSONValue.parse(reply.body)
        XCTAssertEqual(state["boards"]?.array?.first?["transport"]?.string, "virtual")
        XCTAssertEqual(state["boards"]?.array?.first?["kind"]?.string, "virtual")
        let session = try XCTUnwrap(state["cockpit"]?["list"]?.array?.first)
        XCTAssertEqual(session["machine"], .null, "this computer")
        XCTAssertEqual(session["kind"]?.string, "claude")
        XCTAssertEqual(session["kindName"]?.string, "Claude Code")
        let item = try XCTUnwrap(session["waiting"]?.array?.first)
        XCTAssertEqual(item["kind"]?.string, "permission")
        XCTAssertEqual(item["id"]?.string, id)
        XCTAssertEqual(item["host"]?.string, "claude")
        XCTAssertEqual(item["session"]?.string, "s1")
        XCTAssertEqual(item["shown"]?.string, "git push origin main")
        XCTAssertEqual(item["detail"]?.string, "git push origin main", "the field older clients read is unchanged")
        XCTAssertEqual(item["whole"]?.bool, true)
        XCTAssertEqual(item["answers"]?.array?.compactMap(\.string), ["once", "always", "reject"])
    }

    func testAllowAndDenyReachTheAgent() throws {
        let first = try ask("swift test")
        let allowed = try command(["op": "permission", "host": "claude", "request": .string(first), "decision": "once"])
        XCTAssertEqual(allowed.status, 200, "\(allowed.json)")
        XCTAssertEqual(engine.agents.poll(first, wait: 0), .done(.allowed(always: false)))
        XCTAssertTrue(try waiting().isEmpty, "an answered request leaves the list at once")

        let second = try ask("rm -rf build")
        let denied = try command(["op": "permission", "host": "claude", "request": .string(second), "decision": "reject"])
        XCTAssertEqual(denied.status, 200, "\(denied.json)")
        guard case .done(.denied) = engine.agents.poll(second, wait: 0) else { return XCTFail("not denied") }
    }

    func testARequestThatHidesCharactersCanOnlyBeDenied() throws {
        // A right-to-left override: the terminal would run something else than what a plain label shows.
        let id = try ask("echo ok \u{202E}dne ; rm -rf ~")
        let item = try XCTUnwrap(try waiting().first)
        XCTAssertEqual(item["whole"]?.bool, false)
        XCTAssertEqual(item["shown"]?.string, "echo ok ?dne ; rm -rf ~")
        XCTAssertEqual(item["answers"]?.array?.compactMap(\.string), ["reject"])

        let allowed = try command(["op": "permission", "host": "claude", "request": .string(id), "decision": "once"])
        XCTAssertEqual(allowed.status, 400)
        XCTAssertTrue(allowed.json["error"]?.string?.contains("hides characters") == true, "\(allowed.json)")
        XCTAssertEqual(engine.agents.poll(id, wait: 0), .pending, "nothing was answered")

        XCTAssertEqual(try command(["op": "permission", "host": "claude", "request": .string(id), "decision": "reject"]).status, 200)
        guard case .done(.denied) = engine.agents.poll(id, wait: 0) else { return XCTFail("not denied") }
    }

    func testBadPermissionCommandsAreRefused() throws {
        let id = try ask("ls")
        XCTAssertEqual(try command(["op": "permission", "host": "claude", "request": "nope", "decision": "once"]).status, 400)
        XCTAssertEqual(try command(["op": "permission", "host": "codex", "request": .string(id), "decision": "once"]).status, 400)
        XCTAssertEqual(try command(["op": "permission", "host": "claude", "request": .string(id), "decision": "maybe"]).status, 400)
        XCTAssertEqual(try command(["op": "permission", "host": "claude", "request": .string(id)]).status, 400)
        // No rule was offered to save, so "always" is not an answer to this request.
        XCTAssertEqual(try command(["op": "permission", "host": "claude", "request": .string(id), "decision": "always"]).status, 400)
        XCTAssertEqual(engine.agents.poll(id, wait: 0), .pending)
    }

    func testAnsweringOverTheSocketWhereACommandCarriesItsOwnID() throws {
        // On the socket every command has an `id` that names its reply, so the request is named apart from it.
        let request = try ask("make deploy")
        let client = try StudioSocket(port: port)
        try client.authenticate(StudioAgentsTests.token)
        let reply = client.call(["op": "permission", "host": "claude", "request": .string(request), "decision": "once"])
        XCTAssertEqual(reply["ok"]?.bool, true, "\(reply)")
        XCTAssertEqual(engine.agents.poll(request, wait: 0), .done(.allowed(always: false)))
    }

    func testVisibleMarksWhatCouldHide() {
        XCTAssertEqual(Studio.visible("a\u{200B}b\u{202E}c\u{0007}d\ne"), "a?b?c?d\ne")
        XCTAssertEqual(Studio.visible("git push — façade 日本"), "git push — façade 日本")
    }
}
