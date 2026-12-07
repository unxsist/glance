import Foundation
import GlanceCore
import XCTest

@testable import GlanceControl

/// End to end over real sockets: a control server on a random port with
/// in-memory boards, driven by the same client `glancectl` uses.
final class ServerTests: XCTestCase {
    var hub: InMemoryHub!
    var center: ControlCenter!
    var server: ControlServer!
    var client: ControlClient!
    var configURL: URL!

    override func setUpWithError() throws {
        hub = InMemoryHub(boards: [BoardInfo(id: "left", name: "Left board"), BoardInfo(id: "right", name: "Right board")])
        center = ControlCenter(hub: hub)
        configURL = FileManager.default.temporaryDirectory.appendingPathComponent("glance-test-\(UUID().uuidString)/control.json")
        var options = ControlServer.Options()
        options.port = 0
        options.configPath = configURL
        server = ControlServer(center: center, options: options)
        try server.start()
        client = ControlClient(host: "127.0.0.1", port: server.port, token: server.token, timeout: 20)
    }

    override func tearDown() {
        server.stop()
        center.stop()
        try? FileManager.default.removeItem(at: configURL.deletingLastPathComponent())
    }

    /// Taps the centre of option `index` of the question on top of `board`'s feed.
    func tapOption(_ index: Int, of count: Int, board: String = "left") throws {
        let rect = AgentFeedScreen.optionRects(count: count, in: AgentFeedScreen.contentRect)[index]
        _ = try client.call("POST", "/v1/boards/\(board)/touch", ["x": JSONValue(rect.midX), "y": JSONValue(rect.midY)])
    }

    /// Waits until a question shows up in the feed (the ask call is still blocked).
    func waitForQuestion(_ id: String, board: String = "left") {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let cards = (try? client.call("GET", "/v1/cards?board=\(board)"))?["cards"]?.array ?? []
            if cards.contains(where: { $0["id"]?.string == id }) { return }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTFail("question \(id) never appeared")
    }

    func testConfigFileIsPrivateAndUsable() throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: configURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let config = try XCTUnwrap(ControlConfig.load(from: configURL))
        XCTAssertEqual(config.port, server.port)
        XCTAssertEqual(config.token, server.token)
        XCTAssertEqual(config.token.count, 64)
        let resolved = try ControlClient.resolve(configPath: configURL)
        XCTAssertEqual(resolved.http.port, server.port)
        XCTAssertNotNil(try resolved.call("GET", "/v1/boards")["boards"])

        // A restart keeps the token so remote agents stay configured.
        server.stop()
        var options = ControlServer.Options()
        options.port = 0
        options.configPath = configURL
        let again = ControlServer(center: center, options: options)
        try again.start()
        XCTAssertEqual(again.token, server.token)
        again.stop()
    }

    func testAuth() throws {
        let http = HTTPClient(host: "127.0.0.1", port: server.port)
        XCTAssertEqual(try http.send("GET", "/v1/health").status, 200)
        let none = try http.send("GET", "/v1/boards")
        XCTAssertEqual(none.status, 401)
        XCTAssertEqual(none.headers["www-authenticate"], "Bearer realm=\"glance\"")
        XCTAssertEqual(try http.send("GET", "/v1/boards", headers: ["Authorization": "Bearer nope"]).status, 401)
        XCTAssertEqual(try http.send("GET", "/v1/boards", headers: ["Authorization": "Bearer \(server.token)"]).status, 200)
        XCTAssertEqual(try http.send("POST", "/v1/notify", headers: ["Authorization": "Bearer \(server.token)"], body: Data("{bad".utf8)).status, 400)
        XCTAssertEqual(try http.send("GET", "/v2/zzz", headers: ["Authorization": "Bearer \(server.token)"]).status, 404)
    }

    func testBoards() throws {
        let boards = try client.call("GET", "/v1/boards")["boards"]?.array ?? []
        XCTAssertEqual(boards.map { $0["id"]?.string }, ["left", "right"])
        XCTAssertEqual(boards.first?["width"], 320)
        XCTAssertThrowsError(try client.call("POST", "/v1/notify", ["title": "x", "board": "nowhere"])) { error in
            XCTAssertEqual((error as? ControlError)?.status, 404)
        }
        // By name and by number too.
        XCTAssertEqual(try client.call("POST", "/v1/notify", ["title": "x", "board": "Right board"])["board"], "right")
        XCTAssertEqual(try client.call("POST", "/v1/notify", ["title": "x", "board": "2"])["board"], "right")
    }

    func testCardsLifecycle() throws {
        let n = try client.call("POST", "/v1/notify", ["title": "Build done", "body": "All good", "tone": "success", "source": "test"])
        XCTAssertEqual(n["board"], "left")
        XCTAssertEqual(n["card"]?["tone"], "ok")
        XCTAssertNil(n["card"]?["value"], "only progress cards carry a value")
        let id = try XCTUnwrap(n["card"]?["id"]?.string)

        _ = try client.call("POST", "/v1/progress", ["id": "build", "title": "Building", "value": 0.25])
        let updated = try client.call("PATCH", "/v1/cards/build", ["value": 80, "detail": "linking"])
        XCTAssertEqual(updated["card"]?["value"]?.double, 0.8)
        XCTAssertEqual(updated["card"]?["title"], "Building")
        XCTAssertEqual(updated["card"]?["detail"], "linking")
        let indeterminate = try client.call("POST", "/v1/progress", ["id": "build", "value": .null])
        XCTAssertNil(indeterminate["card"]?["value"]?.double)

        _ = try client.call("POST", "/v1/metric", ["id": "lat", "title": "Latency", "values": [3, 4, 5], "unit": "ms"])
        let appended = try client.call("POST", "/v1/metric", ["id": "lat", "append": [6]])
        XCTAssertEqual(appended["card"]?["values"]?.array?.count, 4)

        let png = PNG.encode(Bitmap(width: 800, height: 600, fill: Color(0x00FF00))).base64EncodedString()
        let image = try client.call("POST", "/v1/image", ["png": .string(png), "caption": "green"])
        XCTAssertEqual(image["card"]?["kind"], "image")
        XCTAssertEqual(image["card"]?["image"]?["width"], 320, "scaled to fit the screen")

        let warn = try client.call("POST", "/v1/notify", ["title": "x", "tone": "purple"])
        XCTAssertEqual(warn["issues"]?.array?.count, 1)

        var cards = try client.call("GET", "/v1/cards")["cards"]?.array ?? []
        XCTAssertEqual(cards.map { $0["kind"]?.string }, ["notification", "image", "metric", "progress", "notification"])

        _ = try client.call("DELETE", "/v1/cards/\(id)")
        XCTAssertThrowsError(try client.call("DELETE", "/v1/cards/\(id)"))
        cards = try client.call("GET", "/v1/cards")["cards"]?.array ?? []
        XCTAssertEqual(cards.count, 4)
        _ = try client.call("DELETE", "/v1/cards")
        XCTAssertEqual(try client.call("GET", "/v1/cards")["cards"]?.array?.count, 0)

        XCTAssertThrowsError(try client.call("POST", "/v1/cards", ["kind": "question", "title": "?"]))
        XCTAssertThrowsError(try client.call("POST", "/v1/notify", ["tone": "ok"]))
        XCTAssertThrowsError(try client.call("POST", "/v1/image", ["png": "AAAA"])) { error in
            XCTAssertTrue((error as? ControlError)?.message.contains("not a PNG") == true)
        }
    }

    func testDrawAndScreenshot() throws {
        let r = try client.call("POST", "/v1/draw", [
            "commands": [["op": "clear", "color": "#ff0000"], ["op": "rect", "x": 0, "y": 0, "w": 10, "h": 10, "color": "#0000ff"], ["op": "nope"]],
        ])
        XCTAssertEqual(r["drawn"], 2)
        XCTAssertEqual(r["ok"], false)
        XCTAssertEqual(r["issues"]?.array?.first?["index"], 2)
        let boards = try client.call("GET", "/v1/boards")["boards"]?.array ?? []
        XCTAssertEqual(boards.first?["page"], "agent-canvas")

        let png = try client.screenshot(board: "left")
        let shot = try Bitmap(png: png)
        XCTAssertEqual(shot.width, 320)
        XCTAssertEqual(shot.height, 240)
        XCTAssertEqual(shot[100, 100], Color(0xFF0000))
        XCTAssertEqual(shot[5, 5], Color(0x0000FF))
        let big = try Bitmap(png: try client.screenshot(board: "left", scale: 2))
        XCTAssertEqual(big.width, 640)

        XCTAssertThrowsError(try client.call("POST", "/v1/draw", ["commands": [["op": "nope"]]])) { error in
            XCTAssertEqual((error as? ControlError)?.status, 400)
            XCTAssertNotNil((error as? ControlError)?.extra["issues"])
        }
        // Image to the canvas.
        let img = PNG.encode(Bitmap(width: 64, height: 48, fill: Color(0x00FF00))).base64EncodedString()
        _ = try client.call("POST", "/v1/image", ["png": .string(img), "target": "canvas", "fit": "stretch"])
        XCTAssertEqual(try Bitmap(png: try client.screenshot(board: "left"))[160, 120], Color(0x00FF00))
    }

    func testRawPNGUpload() throws {
        let png = PNG.encode(Bitmap(width: 30, height: 20, fill: Color(0xFFFFFF)))
        let reply = try client.http.send("POST", "/v1/image?title=raw&board=right",
                                         headers: ["Authorization": "Bearer \(server.token)", "Content-Type": "image/png"], body: png)
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.json?["board"], "right")
        XCTAssertEqual(reply.json?["card"]?["title"], "raw")
    }

    func testPages() throws {
        _ = try client.call("POST", "/v1/notify", ["title": "hi"])
        XCTAssertEqual(try client.call("POST", "/v1/boards/left/page", ["page": "canvas"])["page"], "agent-canvas")
        XCTAssertEqual(try client.call("GET", "/v1/boards")["boards"]?.array?.first?["page"], "agent-canvas")
        XCTAssertEqual(try client.call("POST", "/v1/boards/left/page", ["page": "feed"])["page"], "agent-feed")
        XCTAssertThrowsError(try client.call("POST", "/v1/boards/left/page", ["page": "moon"])) { error in
            XCTAssertEqual((error as? ControlError)?.extra["pages"]?.array?.count, 2)
        }
        // A horizontal swipe is the deck's page change.
        let swiped = try client.call("POST", "/v1/boards/left/touch", ["gesture": "swipe", "direction": "left", "x": 200, "y": 120])
        XCTAssertEqual(swiped["page"], "agent-canvas")
    }

    func testAskAnsweredByTap() throws {
        let done = expectation(description: "answer")
        var result: JSONValue?
        DispatchQueue.global().async {
            result = try? self.client.call("POST", "/v1/ask", ["id": "q1", "prompt": "Ship it?", "options": ["Yes", "No", "Later"], "timeout": 20, "focus": true],
                                           timeout: 30)
            done.fulfill()
        }
        waitForQuestion("q1")
        XCTAssertEqual(try client.call("GET", "/v1/boards")["boards"]?.array?.first?["pendingQuestions"], 1)
        // Wait for the slide to the feed to finish before tapping.
        Thread.sleep(forTimeInterval: 0.3)
        try tapOption(2, of: 3)
        wait(for: [done], timeout: 10)
        XCTAssertEqual(result?["status"], "answered")
        XCTAssertEqual(result?["answer"], "Later")
        XCTAssertEqual(result?["index"], 2)
        // The card is gone and the status can be fetched again.
        XCTAssertEqual(try client.call("GET", "/v1/cards")["cards"]?.array?.count, 0)
        XCTAssertEqual(try client.call("GET", "/v1/ask/q1")["answer"], "Later")
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(hub.withDeck("left") { $0.attention }, 0)
    }

    func testAskTimesOut() throws {
        let start = Date()
        let r = try client.call("POST", "/v1/ask", ["prompt": "Anyone?", "timeout": 1])
        XCTAssertEqual(r["status"], "timeout")
        XCTAssertNil(r["answer"]?.string)
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        XCTAssertEqual(try client.call("GET", "/v1/cards")["cards"]?.array?.count, 0, "expired question is taken down")
    }

    func testAskWithoutWaitingThenPoll() throws {
        let r = try client.call("POST", "/v1/ask", ["id": "q2", "prompt": "Pick", "options": ["A", "B"], "wait": false, "board": "right"])
        XCTAssertEqual(r["status"], "pending")
        XCTAssertEqual(hub.withDeck("right") { $0.attention }, 1, "the needs-you marker shows on every page")
        XCTAssertEqual(try client.call("GET", "/v1/ask/q2?wait=0.2")["status"], "pending")
        _ = try client.call("POST", "/v1/boards/right/page", ["page": "feed"])
        Thread.sleep(forTimeInterval: 0.3)
        try tapOption(0, of: 2, board: "right")
        let polled = try client.call("GET", "/v1/ask/q2?wait=5")
        XCTAssertEqual(polled["answer"], "A")
        XCTAssertThrowsError(try client.call("GET", "/v1/ask/nope"))
    }

    func testAskDismissedByLongPress() throws {
        let done = expectation(description: "dismissed")
        var result: JSONValue?
        DispatchQueue.global().async {
            result = try? self.client.call("POST", "/v1/ask", ["id": "q3", "prompt": "Hm?", "focus": true, "timeout": 20], timeout: 30)
            done.fulfill()
        }
        waitForQuestion("q3")
        Thread.sleep(forTimeInterval: 0.3)
        _ = try client.call("POST", "/v1/boards/left/touch", ["gesture": "long", "x": 160, "y": 80])
        wait(for: [done], timeout: 10)
        XCTAssertEqual(result?["status"], "dismissed")
    }

    func testAnswerEndpoint() throws {
        _ = try client.call("POST", "/v1/ask", ["id": "q4", "prompt": "Go?", "wait": false])
        let r = try client.call("POST", "/v1/ask/q4/answer", ["index": 1])
        XCTAssertEqual(r["answer"], "No")
    }

    func testConcurrentRequests() throws {
        let group = DispatchGroup()
        var failures = 0
        let lock = NSLock()
        for i in 0..<40 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                do {
                    _ = try self.client.call("POST", "/v1/notify", ["title": .string("n\(i)"), "board": i % 2 == 0 ? "left" : "right"])
                    _ = try self.client.screenshot(board: i % 2 == 0 ? "left" : "right")
                } catch {
                    lock.lock(); failures += 1; lock.unlock()
                }
            }
        }
        group.wait()
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(try client.call("GET", "/v1/cards?board=left")["cards"]?.array?.count, 20)
    }
}
