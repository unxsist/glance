import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import XCTest

@testable import GlanceRuntime

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// The web studio's server side: auth, frames, touches and commands, as a
/// browser would use them.
final class StudioTests: XCTestCase {
    static let token = "5747a2c0ffee0000000000000000000000000000000000000000000000000001"

    var dir: URL!
    var engine: GlanceEngine!
    var port: UInt16 = 0
    var board = ""

    override func setUp() {
        dir = temporaryDirectory("glance-studio")
        var o = testOptions(dir)
        o.controlServer = true
        o.controlPort = 0
        o.controlToken = StudioTests.token
        engine = GlanceEngine(options: o)
        engine.start()
        board = engine.addVirtualBoard(name: "Desk")
        XCTAssertTrue(eventually { self.engine.board(self.board)?.status == .live })
        // Static pages, so frames change only when the test changes something.
        engine.setPages(board, ["agent-canvas", "agent-feed", "launch"])
        XCTAssertTrue(eventually { self.engine.board(self.board)?.pages.count == 3 })
        engine.showPage(board, page: "agent-canvas")
        let url = engine.controlServerStatus.url ?? ""
        port = UInt16(url.split(separator: ":").last.flatMap { Int($0) } ?? 0)
        XCTAssertGreaterThan(port, 0)
    }

    override func tearDown() {
        engine.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func http(_ method: String, _ path: String, token: String? = nil, body: GlanceControl.JSONValue? = nil, headers: [String: String] = [:]) throws -> HTTPClient.Reply {
        var h = headers
        if let token { h["Authorization"] = "Bearer \(token)" }
        if body != nil { h["Content-Type"] = "application/json" }
        return try HTTPClient(host: "127.0.0.1", port: port, timeout: 10).send(method, path, headers: h, body: body?.data)
    }

    // MARK: Auth

    func testPageIsPublicButEverythingElseNeedsTheToken() throws {
        let page = try http("GET", "/studio/")
        XCTAssertEqual(page.status, 200)
        XCTAssertTrue(String(decoding: page.body, as: UTF8.self).contains("app.js"))
        XCTAssertTrue(page.headers["content-security-policy"]?.contains("frame-ancestors 'none'") == true)
        XCTAssertEqual(page.headers["x-frame-options"], "DENY")
        XCTAssertEqual(page.headers["referrer-policy"], "no-referrer")
        XCTAssertEqual(try http("GET", "/").status, 302)
        XCTAssertEqual(try http("GET", "/studio/app.js").status, 200)
        XCTAssertEqual(try http("GET", "/studio/img/bezel.png").headers["content-type"], "image/png")
        let art = try http("GET", "/studio/art/panel.png?theme=amber&tone=warn")
        XCTAssertEqual(art.status, 200)
        XCTAssertNotNil(try? Bitmap(png: art.body))
        XCTAssertEqual(try http("GET", "/studio/asset/icon-lock-24.png?tone=accent&ramp=glyph").status, 200)
        XCTAssertEqual(try http("GET", "/studio/asset/..%2F..%2Fetc%2Fpasswd.png").status, 404)

        XCTAssertEqual(try http("GET", "/v1/studio/state").status, 401)
        XCTAssertEqual(try http("GET", "/v1/studio/state", token: "wrong").status, 401)
        XCTAssertEqual(try http("POST", "/v1/studio/command", body: ["op": "addBoard"]).status, 401)
        XCTAssertEqual(engine.boards.count, 1, "an unauthorised command must not run")
        let state = try http("GET", "/v1/studio/state", token: StudioTests.token)
        XCTAssertEqual(state.status, 200)
        XCTAssertEqual(state.json?["boards"]?.array?.first?["id"]?.string, board)
        // The existing API keeps its own rules.
        XCTAssertEqual(try http("GET", "/v1/boards").status, 401)
        XCTAssertEqual(try http("GET", "/v1/health").status, 200)
    }

    /// Art needs no token, so any web page can request it through an <img>.
    /// Each made-up tone or ramp used to be rendered and cached for good:
    /// a page looping over them grew the engine until it was killed.
    func testArtWithUnknownTonesOrRampsIsNotRenderedOrCached() throws {
        XCTAssertEqual(try http("GET", "/studio/art/panel.png?tone=warn&ramp=glyph").status, 200)
        XCTAssertEqual(try http("GET", "/studio/art/panel.png?tone=none").status, 200)
        XCTAssertEqual(try http("GET", "/studio/art/panel.png?tone=made-up-1").status, 404)
        XCTAssertEqual(try http("GET", "/studio/art/panel.png?tone=warn&ramp=made-up-2").status, 404)
        XCTAssertEqual(try http("GET", "/studio/asset/icon-lock-24.png?ramp=x").status, 404)
    }

    func testSocketNeedsTheTokenFirst() throws {
        let wrong = try StudioSocket(port: port)
        wrong.ws.send(text: #"{"op":"auth","token":"nope"}"#)
        XCTAssertEqual(wrong.nextJSON()?["ok"]?.bool, false)
        XCTAssertEqual(wrong.ws.receive(timeout: 5), .closed)

        let silent = try StudioSocket(port: port)
        silent.ws.send(text: #"{"op":"addBoard"}"#)
        XCTAssertEqual(silent.nextJSON()?["ok"]?.bool, false)
        XCTAssertEqual(engine.boards.count, 1)
    }

    func testSocketFromAnotherSiteIsRefused() throws {
        XCTAssertThrowsError(try StudioSocket(port: port, origin: "http://evil.example"))
        XCTAssertNoThrow(try StudioSocket(port: port, origin: "http://127.0.0.1:\(port)"))
    }

    // MARK: Frames

    func testFramesArriveWholeThenAsChangesAndOnlyWhenTheyChange() throws {
        // Each draw replaces the canvas, and an empty one shows a placeholder:
        // start from a plain background so the next draw changes only a rectangle.
        _ = try engine.control.draw(["board": .string(board), "commands": [["op": "clear", "color": "background"]]])
        let client = try StudioSocket(port: port)
        try client.authenticate(StudioTests.token)
        XCTAssertEqual(client.state?["boards"]?.array?.count, 1)

        var screen = try XCTUnwrap(client.nextFrame(board))
        XCTAssertEqual(screen.base, 0, "the first frame is whole")
        let picture = try XCTUnwrap(Bitmap(png: Data(screen.png)))
        XCTAssertEqual(picture.width, 320)
        client.ack()
        // The page may still be settling after setUp; apply whatever follows until it is quiet.
        func apply(_ frame: StudioSocket.Frame) throws {
            let crop = try Bitmap(png: Data(frame.png))
            for row in 0..<crop.height {
                for col in 0..<crop.width { picture.pixels[(frame.y + row) * 320 + frame.x + col] = crop.pixels[row * crop.width + col] }
            }
        }
        var last = screen.version
        while let more = client.nextFrame(board, timeout: 0.6) {
            XCTAssertTrue(more.base == 0 || more.base == last, "a crop always builds on the previous version")
            try apply(more)
            last = more.version
            client.ack()
        }
        // Nothing changes on a static page: nothing more was sent, and the client has what the board shows.
        XCTAssertTrue(engine.frame(of: board)?.pixels == picture.pixels, "the streamed picture matches the board")

        // A small change arrives as a crop on top of the previous version.
        _ = try engine.control.draw(["board": .string(board), "commands": [["op": "clear", "color": "background"], ["op": "rect", "x": 10, "y": 30, "w": 40, "h": 20, "color": "danger"]]])
        screen = try XCTUnwrap(client.nextFrame(board))
        client.ack()
        XCTAssertEqual(screen.base, last)
        XCTAssertEqual(screen.version, last + 1)
        XCTAssertLessThan(screen.w * screen.h, 320 * 240 / 2)
        try apply(screen)
        XCTAssertTrue(eventually(timeout: 2) { self.engine.frame(of: self.board)?.pixels == picture.pixels },
                      "whole frame plus crop is what the board shows")
    }

    func testSlowClientGetsTheNewestFrameNotABacklog() throws {
        let client = try StudioSocket(port: port)
        try client.authenticate(StudioTests.token)
        var lastVersion = client.nextFrame(board)?.version ?? 0
        // No acks: after two unacknowledged frames the server holds back.
        for i in 0..<8 {
            _ = try engine.control.draw(["board": .string(board), "commands": [["op": "rect", "x": .number(Double(i * 30)), "y": 60, "w": 20, "h": 20, "color": "ok"]]])
            Thread.sleep(forTimeInterval: 0.08)
        }
        var received = 0
        while let f = client.nextFrame(board, timeout: 0.5) {
            received += 1
            lastVersion = f.version
        }
        XCTAssertLessThanOrEqual(received, StudioClient.maxInflight)
        client.ack()
        client.ack()
        let latest = try XCTUnwrap(client.nextFrame(board))
        client.ack()
        // A slow machine may not have drawn past the versions the client
        // already holds; then a crop on the newest of those is right too.
        XCTAssertTrue(latest.base == 0 || latest.base == lastVersion, "after skipped versions the frame is whole again (base \(latest.base), last \(lastVersion))")
        if latest.base == 0 { XCTAssertEqual(try Bitmap(png: Data(latest.png)).pixels, engine.frame(of: board)?.pixels) }
    }

    // MARK: Input

    func testDragOnTheScreenSwipesToTheNextPage() throws {
        let client = try StudioSocket(port: port)
        try client.authenticate(StudioTests.token)
        XCTAssertEqual(engine.board(board)?.page, "agent-canvas")
        for (phase, x) in [("down", 250), ("move", 200), ("move", 140), ("up", 120)] {
            client.post(["op": "touch", "board": .string(board), "phase": .string(phase), "x": .number(Double(x)), "y": 120])
            Thread.sleep(forTimeInterval: 0.03)
        }
        XCTAssertTrue(eventually(timeout: 3) { self.engine.board(self.board)?.page == "agent-feed" })
        // And the state the page shows follows.
        XCTAssertTrue(eventually(timeout: 3) {
            client.drainState()
            return client.state?["boards"]?.array?.first?["page"]?.string == "agent-feed"
        })
    }

    func testTapOverHTTPAndPageJump() throws {
        let reply = try http("POST", "/v1/studio/command", token: StudioTests.token, body: ["op": "page", "board": .string(board), "page": "launch"])
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(engine.board(board)?.page, "launch")
        XCTAssertEqual(try http("POST", "/v1/studio/command", token: StudioTests.token, body: ["op": "page", "board": .string(board), "page": "nope"]).status, 400)
        XCTAssertEqual(try http("POST", "/v1/studio/command", token: StudioTests.token, body: ["op": "tap", "board": .string(board), "x": 160, "y": 120]).status, 200)
        XCTAssertEqual(try http("POST", "/v1/studio/command", token: StudioTests.token, body: ["op": "tap", "board": "missing", "x": 1, "y": 1]).status, 400)
    }

    func testAnsweringAPermissionThroughTheVirtualScreen() throws {
        // A sample cockpit with a pending permission; "attention" opens it, a tap on ALLOW answers it.
        engine.stop()
        var o = testOptions(dir, cockpit: CockpitStore.sample())
        o.controlServer = true
        o.controlPort = 0
        o.controlToken = StudioTests.token
        engine = GlanceEngine(options: o)
        engine.start()
        XCTAssertTrue(eventually { self.engine.board(self.board)?.status == .live })
        engine.setPages(board, ["cockpit", "agent-feed"])
        XCTAssertTrue(eventually { self.engine.board(self.board)?.pages.first?.id == "cockpit" })
        let before = engine.cockpit.state.attentionCount
        XCTAssertGreaterThan(before, 0)
        XCTAssertEqual(engine.studioPerform(["op": "attention", "board": .string(board)])["ok"]?.bool, true)
        XCTAssertEqual(engine.board(board)?.page, "cockpit")
        // Wait for the prompt to be drawn, then press ALLOW (bottom row, second key) like a finger would.
        Thread.sleep(forTimeInterval: 0.3)
        let first = engine.cockpit.state.attention.first
        guard case .permission = first else { return XCTFail("expected a permission first, got \(String(describing: first))") }
        for phase in ["down", "up"] {
            _ = engine.studioPerform(["op": "touch", "board": .string(board), "phase": .string(phase), "x": 96, "y": 213])
            Thread.sleep(forTimeInterval: 0.08)
        }
        XCTAssertTrue(eventually(timeout: 5) { self.engine.cockpit.state.attentionCount == before - 1 })
    }

    // MARK: Settings

    func testSettingsCommandsChangeTheEngine() throws {
        let client = try StudioSocket(port: port)
        try client.authenticate(StudioTests.token)
        XCTAssertEqual(client.call(["op": "rename", "board": .string(board), "name": "Left"])["ok"]?.bool, true)
        XCTAssertEqual(client.call(["op": "theme", "board": .string(board), "theme": "amber"])["ok"]?.bool, true)
        XCTAssertEqual(client.call(["op": "brightness", "board": .string(board), "value": 0.4])["ok"]?.bool, true)
        XCTAssertEqual(client.call(["op": "pages", "board": .string(board), "pages": ["launch", "agent-canvas", "clock"]])["ok"]?.bool, true)
        XCTAssertEqual(client.call(["op": "globalTheme", "theme": "matrix"])["ok"]?.bool, true)
        XCTAssertEqual(client.call(["op": "theme", "board": .string(board), "theme": "pink"])["ok"]?.bool, false)
        XCTAssertEqual(client.call(["op": "pages", "board": .string(board), "pages": ["no-such-page"]])["ok"]?.bool, false)
        XCTAssertTrue(eventually {
            guard let b = self.engine.board(self.board) else { return false }
            return b.name == "Left" && b.settings.theme == "amber" && abs(b.settings.brightness - 0.4) < 0.001
                && Array(b.pages.map(\.id).prefix(3)) == ["launch", "agent-canvas", "clock"]
        })
        XCTAssertEqual(engine.configuration.theme, "matrix")

        let added = client.call(["op": "addBoard", "name": "Shelf"])
        let id = try XCTUnwrap(added["board"]?.string)
        XCTAssertTrue(eventually { self.engine.board(id)?.name == "Shelf" })
        XCTAssertEqual(client.call(["op": "removeBoard", "board": .string(id)])["ok"]?.bool, true)
        XCTAssertTrue(eventually { self.engine.board(id) == nil })

        engine.saveNow()
        let saved = try GlanceConfig.load(from: dir.appendingPathComponent("config.json"))
        XCTAssertEqual(saved.boards[board]?.name, "Left")
        XCTAssertEqual(saved.theme, "matrix")
    }

    func testStudioURLsCarryTheTokenInTheFragment() {
        let url = engine.studioURL
        XCTAssertEqual(url?.absoluteString, "http://127.0.0.1:\(port)/studio/#token=\(StudioTests.token)")
        XCTAssertEqual(url?.fragment, "token=\(StudioTests.token)")
        XCTAssertNil(url?.query, "the token must not be sent to the server or logged")
        XCTAssertEqual(engine.studioURLs(token: false).first?.fragment, nil)
    }

    // MARK: Pieces

    func testWebSocketAcceptKeyMatchesTheRFCExample() {
        XCTAssertEqual(WebSocket.acceptValue(for: "dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        XCTAssertEqual(SHA1.hash(Array("abc".utf8)).map { String(format: "%02x", $0) }.joined(), "a9993e364706816aba3e25717850c26c9cd0d89d")
    }

    func testChangedRect() {
        let a = Bitmap(width: 20, height: 10, fill: Color(0x000000))
        let b = a.copy()
        XCTAssertNil(StudioFrame.changedRect(a, b))
        b[3, 4] = Color(0xFFFFFF)
        b[7, 6] = Color(0xFFFFFF)
        XCTAssertEqual(StudioFrame.changedRect(a, b), Rect(3, 4, 5, 3))
    }

    func testSameOrigin() {
        XCTAssertTrue(Studio.sameOrigin("http://127.0.0.1:47474", host: "127.0.0.1:47474"))
        XCTAssertTrue(Studio.sameOrigin("http://Mac.local:47474", host: "mac.local:47474"))
        XCTAssertFalse(Studio.sameOrigin("http://127.0.0.1:47474.evil.com", host: "127.0.0.1:47474"))
        XCTAssertFalse(Studio.sameOrigin("null", host: "127.0.0.1:47474"))
        XCTAssertFalse(Studio.sameOrigin("http://127.0.0.1:47474", host: nil))
    }
}

extension GlanceEngine {
    /// Runs a studio command directly (tests).
    func studioPerform(_ json: GlanceControl.JSONValue) -> GlanceControl.JSONValue {
        Studio(engine: self).perform(json)
    }
}

/// Why the test client gave up.
enum StudioSocketError: Error {
    case io, refused, badReply, refusedUpgrade, timedOut
}

/// A browser's side of the studio socket, on a plain socket.
final class StudioSocket {
    struct Frame {
        var board: String
        var version: Int
        var base: Int
        var x: Int, y: Int, w: Int, h: Int
        var png: [UInt8]
    }

    let ws: WebSocket
    private(set) var state: GlanceControl.JSONValue?
    private var frames: [Frame] = []
    private var texts: [GlanceControl.JSONValue] = []
    private var seq = 0

    #if os(Windows)
    init(port: UInt16, origin: String? = nil) throws {
        WinSock.start()
        let s = socket(AF_INET, Int32(SOCK_STREAM), 0)
        guard s != INVALID_SOCKET else { throw StudioSocketError.io }
        var addr = sockaddr_in()
        addr.sin_family = ADDRESS_FAMILY(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { closesocket(s); throw StudioSocketError.refused }
        func sendAll(_ bytes: UnsafeRawBufferPointer) -> Bool {
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: CChar.self) else { return true }
            return WinSDK.send(s, base, Int32(bytes.count), 0) == Int32(bytes.count)
        }
        var request = "GET /studio/socket HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
        request += "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n"
        if let origin { request += "Origin: \(origin)\r\n" }
        request += "\r\n"
        _ = Array(request.utf8).withUnsafeBytes { sendAll($0) }
        // Read the reply head byte by byte so no frame bytes are swallowed.
        var head = [UInt8]()
        var byte: CChar = 0
        var timeout: DWORD = 5000
        _ = withUnsafePointer(to: &timeout) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4) { setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, $0, 4) }
        }
        while !head.suffix(4).elementsEqual([13, 10, 13, 10]) {
            guard recv(s, &byte, 1, 0) == 1 else { closesocket(s); throw StudioSocketError.badReply }
            head.append(UInt8(bitPattern: byte))
        }
        let text = String(decoding: head, as: UTF8.self)
        guard text.hasPrefix("HTTP/1.1 101"), text.contains("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") else {
            closesocket(s)
            throw StudioSocketError.refusedUpgrade
        }
        let closed = Locked(false)
        ws = WebSocket(transport: WebSocket.Transport(
            read: { timeout in
                var p = [WSAPOLLFD(fd: s, events: Int16(POLLRDNORM), revents: 0)]
                if WSAPoll(&p, 1, Int32(timeout * 1000)) <= 0 { return closed.current ? .closed : .timeout }
                var buffer = [CChar](repeating: 0, count: 65536)
                let n = Int(recv(s, &buffer, Int32(buffer.count), 0))
                return n > 0 ? .data(buffer[0..<n].map { UInt8(bitPattern: $0) }) : .closed
            },
            write: { data in data.withUnsafeBytes { sendAll($0) } },
            close: {
                if !closed.current { closed.mutate { $0 = true }; shutdown(s, SD_BOTH); closesocket(s) }
            }), isServer: false)
    }
    #else
    init(port: UInt16, origin: String? = nil) throws {
        let fd = socket(AF_INET, Self.streamType, 0)
        guard fd >= 0 else { throw StudioSocketError.io }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { close(fd); throw StudioSocketError.refused }
        var request = "GET /studio/socket HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
        request += "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n"
        if let origin { request += "Origin: \(origin)\r\n" }
        request += "\r\n"
        _ = request.withCString { send(fd, $0, strlen($0), 0) }
        // Read the reply head byte by byte so no frame bytes are swallowed.
        var head = [UInt8]()
        var byte: UInt8 = 0
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        while !head.suffix(4).elementsEqual([13, 10, 13, 10]) {
            guard recv(fd, &byte, 1, 0) == 1 else { close(fd); throw StudioSocketError.badReply }
            head.append(byte)
        }
        let text = String(decoding: head, as: UTF8.self)
        guard text.hasPrefix("HTTP/1.1 101"), text.contains("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") else {
            close(fd)
            throw StudioSocketError.refusedUpgrade
        }
        let closed = Locked(false)
        ws = WebSocket(transport: WebSocket.Transport(
            read: { timeout in
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&p, 1, Int32(timeout * 1000)) <= 0 { return closed.current ? .closed : .timeout }
                var buffer = [UInt8](repeating: 0, count: 65536)
                let n = recv(fd, &buffer, buffer.count, 0)
                return n > 0 ? .data(Array(buffer[0..<n])) : .closed
            },
            write: { data in data.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) == $0.count } },
            close: {
                if !closed.current { closed.mutate { $0 = true }; shutdown(fd, Int32(SHUT_RDWR)); close(fd) }
            }), isServer: false)
    }
    #endif

    deinit { ws.close() }

    #if canImport(Darwin)
    static let streamType = SOCK_STREAM
    #elseif !os(Windows)
    static let streamType = Int32(SOCK_STREAM.rawValue)
    #endif

    func post(_ json: GlanceControl.JSONValue) { ws.send(text: json.serialized()) }

    func ack() { ws.send(text: #"{"op":"ack"}"#) }

    func authenticate(_ token: String) throws {
        post(["op": "auth", "token": .string(token)])
        guard let reply = nextJSON(), reply["ok"]?.bool == true else { throw StudioSocketError.refusedUpgrade }
        let deadline = Date().addingTimeInterval(5)
        while state == nil, Date() < deadline { pump(0.1) }
        guard state != nil else { throw StudioSocketError.timedOut }
    }

    /// Sends a command and waits for its reply.
    func call(_ json: GlanceControl.JSONValue) -> GlanceControl.JSONValue {
        seq += 1
        var o = json.object ?? [:]
        o["id"] = .number(Double(seq))
        post(.object(o))
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let i = texts.firstIndex(where: { $0["type"]?.string == "reply" && $0["id"]?.int == seq }) { return texts.remove(at: i) }
            pump(0.2)
        }
        return .null
    }

    func nextJSON(type: String? = nil, timeout: Double = 5) -> GlanceControl.JSONValue? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let i = texts.firstIndex(where: { type == nil || $0["type"]?.string == type }) { return texts.remove(at: i) }
            if !pump(0.1) { return texts.isEmpty ? nil : texts.removeFirst() }
        } while Date() < deadline
        return nil
    }

    func nextFrame(_ board: String, timeout: Double = 5) -> Frame? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let i = frames.firstIndex(where: { $0.board == board }) { return frames.remove(at: i) }
            if !pump(0.05) { return nil }
        } while Date() < deadline
        return nil
    }

    /// Reads whatever has arrived without waiting long.
    func drainState() { pump(0.05) }

    /// Reads one message if any arrives in `timeout`. False once closed.
    @discardableResult
    private func pump(_ timeout: Double) -> Bool {
        switch ws.receive(timeout: timeout) {
        case .message(.text(let t)):
            guard let json = try? GlanceControl.JSONValue.parse(t) else { return true }
            if json["type"]?.string == "state" { state = json["state"] } else { texts.append(json) }
        case .message(.binary(let b)):
            let n = Int(b[1])
            let id = String(decoding: b[2..<2 + n], as: UTF8.self)
            var o = 2 + n
            func u32() -> Int { defer { o += 4 }; return Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) }
            func u16() -> Int { defer { o += 2 }; return Int(b[o]) << 8 | Int(b[o + 1]) }
            let version = u32(), base = u32(), x = u16(), y = u16(), w = u16(), h = u16()
            frames.append(Frame(board: id, version: version, base: base, x: x, y: y, w: w, h: h, png: Array(b[o...])))
        case .timeout:
            break
        case .closed:
            return false
        }
        return true
    }
}
