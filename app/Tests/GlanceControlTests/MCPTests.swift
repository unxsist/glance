import Foundation
import GlanceCore
import XCTest

@testable import GlanceControl

/// A scripted MCP session: JSON-RPC lines in, lines out, against a real
/// control server on a random port.
final class MCPTests: XCTestCase {
    var center: ControlCenter!
    var server: ControlServer!
    var mcp: MCPServer!
    var lines: [String] = []
    let lock = NSLock()

    override func setUpWithError() throws {
        center = ControlCenter(hub: InMemoryHub(simulated: 1))
        var options = ControlServer.Options()
        options.port = 0
        options.configPath = nil
        server = ControlServer(center: center, options: options)
        try server.start()
        let client = ControlClient(host: "127.0.0.1", port: server.port, token: server.token)
        mcp = MCPServer(client: client) { [unowned self] line in
            lock.lock()
            lines.append(line)
            lock.unlock()
        }
    }

    override func tearDown() {
        server.stop()
        center.stop()
    }

    /// Sends one message and returns the reply with the same id (waiting for tool calls).
    @discardableResult
    func send(_ message: JSONValue, file: StaticString = #filePath, line: UInt = #line) -> JSONValue? {
        let text = message.serialized()
        mcp.handle(line: text)
        mcp.waitForIdle()
        guard let id = message["id"] else { return nil }
        lock.lock()
        defer { lock.unlock() }
        for l in lines {
            XCTAssertFalse(l.contains("\n"), "messages must be one line", file: file, line: line)
            if let reply = try? JSONValue.parse(l), reply["id"] == id { return reply }
        }
        XCTFail("no reply to \(text)", file: file, line: line)
        return nil
    }

    func call(_ id: Int, _ tool: String, _ arguments: JSONValue = [:]) -> JSONValue? {
        send(["jsonrpc": "2.0", "id": JSONValue(id), "method": "tools/call", "params": ["name": .string(tool), "arguments": arguments]])?["result"]
    }

    func testLegacySession() throws {
        let initialize = send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [
            "protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"],
        ]])
        XCTAssertEqual(initialize?["result"]?["protocolVersion"], "2025-06-18")
        XCTAssertEqual(initialize?["result"]?["serverInfo"]?["name"], "glance")
        XCTAssertNotNil(initialize?["result"]?["capabilities"]?["tools"])
        XCTAssertTrue(initialize?["result"]?["instructions"]?.string?.contains("320x240") == true)
        XCTAssertNil(initialize?["result"]?["resultType"], "legacy results carry no 2026 fields")

        // A version we do not know: answer with our latest legacy version.
        XCTAssertEqual(send(["jsonrpc": "2.0", "id": 2, "method": "initialize", "params": ["protocolVersion": "1999-01-01"]])?["result"]?["protocolVersion"], "2025-11-25")

        let before = lines.count
        send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        XCTAssertEqual(lines.count, before, "notifications get no reply")

        XCTAssertEqual(send(["jsonrpc": "2.0", "id": "p", "method": "ping"])?["result"], [:])

        let tools = send(["jsonrpc": "2.0", "id": 3, "method": "tools/list"])?["result"]?["tools"]?.array ?? []
        let names = tools.compactMap { $0["name"]?.string }
        for expected in ["glance_notify", "glance_progress", "glance_ask", "glance_draw", "glance_image", "glance_screenshot", "glance_boards"] {
            XCTAssertTrue(names.contains(expected), expected)
        }
        for tool in tools {
            XCTAssertEqual(tool["inputSchema"]?["type"], "object")
            XCTAssertGreaterThan(tool["description"]?.string?.count ?? 0, 40)
        }

        let notify = call(4, "glance_notify", ["title": "Hello", "body": "from MCP", "tone": "ok", "source": "test"])
        XCTAssertEqual(notify?["isError"], false)
        XCTAssertTrue(notify?["content"]?.array?.first?["text"]?.string?.contains("Shown on sim-1") == true)

        let progress = call(5, "glance_progress", ["id": "b", "title": "Build", "value": 0.5])
        XCTAssertTrue(progress?["content"]?.array?.first?["text"]?.string?.contains("50%") == true)
        let progress2 = call(6, "glance_progress", ["id": "b", "value": 1])
        XCTAssertTrue(progress2?["content"]?.array?.first?["text"]?.string?.contains("100%") == true)
        XCTAssertEqual(progress2?["structuredContent"]?["card"]?["title"], "Build", "update keeps the title")

        let boards = call(7, "glance_boards")
        XCTAssertTrue(boards?["content"]?.array?.first?["text"]?.string?.contains("sim-1") == true)

        let draw = call(8, "glance_draw", ["commands": [["op": "clear", "color": "ok"], ["op": "circle", "center": [10, 10]]]])
        let drawText = draw?["content"]?.array?.first?["text"]?.string ?? ""
        XCTAssertTrue(drawText.contains("Drew 1 commands"), drawText)
        XCTAssertTrue(drawText.contains("#1 circle: missing r"), drawText)

        let shot = call(9, "glance_screenshot", ["scale": 1])
        let image = shot?["content"]?.array?.first
        XCTAssertEqual(image?["type"], "image")
        XCTAssertEqual(image?["mimeType"], "image/png")
        let png = try XCTUnwrap(Data(base64Encoded: image?["data"]?.string ?? ""))
        let bitmap = try Bitmap(png: png)
        XCTAssertEqual(bitmap.width, 320)
        XCTAssertEqual(bitmap[160, 120], Theme.neon.ok)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(getpid()).png")
        try PNG.encode(Bitmap(width: 40, height: 30, fill: Color(0xFF00FF))).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let img = call(10, "glance_image", ["path": .string(file.path), "caption": "magenta"])
        XCTAssertEqual(img?["isError"], false)
        let missing = call(11, "glance_image", ["path": "/nonexistent.png"])
        XCTAssertEqual(missing?["isError"], true)

        let bad = call(12, "glance_page", ["page": "moon"])
        XCTAssertEqual(bad?["isError"], true)
        XCTAssertTrue(bad?["content"]?.array?.first?["text"]?.string?.contains("pages:") == true)
    }

    func testAskOverMCPAnsweredByTap() throws {
        send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]])
        mcp.handle(line: (["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
            "name": "glance_ask", "arguments": ["prompt": "Merge?", "options": ["Merge", "Hold"], "timeout": 20],
        ]] as JSONValue).serialized())
        // Find the question card, then tap its second option like the user would.
        let deadline = Date().addingTimeInterval(5)
        var found = false
        while Date() < deadline, !found {
            found = (try? center.listCards(board: nil))?["cards"]?.array?.contains { $0["kind"] == "question" } == true
            if !found { Thread.sleep(forTimeInterval: 0.02) }
        }
        XCTAssertTrue(found)
        Thread.sleep(forTimeInterval: 0.3)
        let rect = AgentFeedScreen.optionRects(count: 2, in: AgentFeedScreen.contentRect)[1]
        _ = try center.touch(board: nil, ["x": JSONValue(rect.midX), "y": JSONValue(rect.midY)])
        mcp.waitForIdle()
        let reply = lines.compactMap { try? JSONValue.parse($0) }.first { $0["id"] == 2 }
        XCTAssertEqual(reply?["result"]?["content"]?.array?.first?["text"], "The user answered: Hold")
        XCTAssertEqual(reply?["result"]?["structuredContent"]?["index"], 1)
    }

    func testCancelledAskTakesTheCardDown() throws {
        mcp.handle(line: (["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": [
            "name": "glance_ask", "arguments": ["prompt": "Still there?", "timeout": 30],
        ]] as JSONValue).serialized())
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, (try? center.listCards(board: nil))?["cards"]?.array?.isEmpty != false { Thread.sleep(forTimeInterval: 0.02) }
        mcp.handle(line: #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7,"reason":"user stopped"}}"#)
        mcp.waitForIdle()
        XCTAssertNil(lines.compactMap { try? JSONValue.parse($0) }.first { $0["id"] == 7 }, "no reply to a cancelled request")
        XCTAssertEqual(try center.listCards(board: nil)["cards"]?.array?.count, 0)
    }

    func testModernRequests() {
        let meta: JSONValue = [
            "io.modelcontextprotocol/protocolVersion": "2026-07-28",
            "io.modelcontextprotocol/clientCapabilities": [:],
        ]
        let discover = send(["jsonrpc": "2.0", "id": 1, "method": "server/discover", "params": ["_meta": meta]])?["result"]
        XCTAssertEqual(discover?["resultType"], "complete")
        XCTAssertEqual(discover?["supportedVersions"]?.array?.first, "2026-07-28")
        XCTAssertEqual(discover?["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"], "glance")
        XCTAssertNotNil(discover?["ttlMs"]?.int)

        let list = send(["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": ["_meta": meta]])?["result"]
        XCTAssertEqual(list?["cacheScope"], "public")
        XCTAssertEqual(list?["resultType"], "complete")

        let notify = send(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["_meta": meta, "name": "glance_notify", "arguments": ["title": "modern"]]])
        XCTAssertEqual(notify?["result"]?["resultType"], "complete")
        XCTAssertEqual(notify?["result"]?["isError"], false)

        let old = send(["jsonrpc": "2.0", "id": 4, "method": "tools/list", "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01"]]])
        XCTAssertEqual(old?["error"]?["code"], -32022)
        XCTAssertEqual(old?["error"]?["data"]?["requested"], "1900-01-01")

        let noCaps = send(["jsonrpc": "2.0", "id": 5, "method": "tools/list", "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]]])
        XCTAssertEqual(noCaps?["error"]?["code"], -32602)
    }

    func testErrors() {
        XCTAssertEqual(send(["jsonrpc": "2.0", "id": 1, "method": "resources/list"])?["error"]?["code"], -32601)
        XCTAssertEqual(send(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "rm_rf"]])?["error"]?["code"], -32602)
        mcp.handle(line: "{not json")
        mcp.handle(line: #"[{"jsonrpc":"2.0","id":9,"method":"ping"}]"#)
        let replies = lines.compactMap { try? JSONValue.parse($0) }
        XCTAssertTrue(replies.contains { $0["error"]?["code"] == -32700 && $0["id"] == .null })
        XCTAssertTrue(replies.contains { $0["error"]?["code"] == -32600 })
    }

    /// The real binary over real stdio, when it has been built next to the tests.
    func testGlancectlBinaryOverStdio() throws {
        #if os(Windows)
        let name = "glancectl.exe"
        #else
        let name = "glancectl"
        #endif
        let candidates = [
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent(name),
        ].compactMap { $0 }
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw XCTSkip("glancectl binary not found next to the test runner")
        }
        let p = Process()
        p.executableURL = binary
        p.arguments = ["--host", "127.0.0.1:\(server.port)", "--token", server.token, "mcp"]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        try p.run()
        let script = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"glance_notify","arguments":{"title":"From stdio"}}}"#,
        ]
        input.fileHandleForWriting.write(Data((script.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let replies = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { try? JSONValue.parse(String($0)) }
        XCTAssertEqual(replies.count, 2)
        XCTAssertEqual(replies.first { $0["id"] == 2 }?["result"]?["isError"], false)
        XCTAssertEqual(try center.listCards(board: nil)["cards"]?.array?.first?["title"], "From stdio")
    }
}
