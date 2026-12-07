import Foundation
import XCTest

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import GlanceCockpit

/// A scripted HTTP server inside URLSession.
final class StubProtocol: URLProtocol {
    struct Reply {
        var status = 200
        var chunks: [Data] = []
        /// Close the response after the chunks (false keeps it open, like SSE).
        var finish = true
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (URLRequest) -> Reply = { _ in Reply() }
    nonisolated(unsafe) private static var recorded: [(request: URLRequest, body: Data?)] = []

    static func serve(_ handler: @escaping (URLRequest) -> Reply) {
        lock.lock()
        self.handler = handler
        recorded = []
        lock.unlock()
    }

    static var requests: [(request: URLRequest, body: Data?)] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            body = data
        }
        Self.lock.lock()
        Self.recorded.append((request, body))
        let reply = Self.handler(request)
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in reply.chunks { client?.urlProtocol(self, didLoad: chunk) }
        if reply.finish { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

final class ClientRequestTests: XCTestCase {
    let base = URL(string: "http://stub.test:49374")!

    func client() -> OpenCodeClient { OpenCodeClient(baseURL: base, password: "pw", session: StubProtocol.session()) }

    func json(_ data: Data?) -> JSONValue? { data.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) } }

    func testControlRequestsMatchTheAPI() async throws {
        StubProtocol.serve { request in
            switch request.url!.path {
            case let path where path.hasSuffix("/prompt"):
                return .init(chunks: [Data(#"{"data":{"id":"msg_1","type":"user"}}"#.utf8)])
            case let path where path.hasSuffix("/interrupt"):
                return .init(chunks: [Data(#"{"interrupted":false}"#.utf8)])
            case "/api/session":
                return .init(chunks: [Data(#"{"data":{"id":"ses_new","title":"T","cost":0,"time":{"created":1,"updated":1},"location":{"directory":"/w"}}}"#.utf8)])
            default:
                return .init(status: 204)
            }
        }
        let c = client()
        try await c.replyPermission(sessionID: "ses_1", requestID: "per_1", decision: .always)
        try await c.replyForm(sessionID: "ses_1", formID: "frm_1", answer: ["q0": "vitest", "q1": ["MIT", "GPL"]])
        try await c.cancelForm(sessionID: "ses_1", formID: "frm_1", message: "not now")
        let inbox = try await c.prompt(sessionID: "ses_1", text: "run the tests", delivery: .queue)
        let interrupted = try await c.interrupt(sessionID: "ses_1")
        let created = try await c.createSession(directory: "/w", agent: "build", model: ModelRef(id: "m", providerID: "p"), title: "T")
        try await c.runCommand(sessionID: "ses_1", name: "review", arguments: "branch")

        XCTAssertEqual(inbox, "msg_1")
        XCTAssertFalse(interrupted)
        XCTAssertEqual(created.id, "ses_new")
        let requests = StubProtocol.requests
        XCTAssertEqual(requests.map { "\($0.request.httpMethod ?? "?") \($0.request.url!.path)" }, [
            "POST /api/session/ses_1/permission/per_1/reply",
            "POST /api/session/ses_1/form/frm_1/reply",
            "DELETE /api/session/ses_1/form/frm_1",
            "POST /api/session/ses_1/prompt",
            "POST /api/session/ses_1/interrupt",
            "POST /api/session",
            "POST /api/session/ses_1/command",
        ])
        XCTAssertEqual(json(requests[0].body), ["decision": "always"])
        XCTAssertEqual(json(requests[1].body), ["answer": ["q0": "vitest", "q1": ["MIT", "GPL"]]])
        XCTAssertEqual(requests[2].request.url?.query, "message=not%20now")
        XCTAssertEqual(json(requests[3].body), ["text": "run the tests", "delivery": "queue"])
        XCTAssertEqual(json(requests[5].body), ["location": ["directory": "/w"], "agent": "build", "model": ["id": "m", "providerID": "p"], "title": "T"])
        XCTAssertEqual(json(requests[6].body), ["name": "review", "text": "branch"])
        XCTAssertTrue(requests.allSatisfy { $0.request.value(forHTTPHeaderField: "Authorization") == "Basic b3BlbmNvZGU6cHc=" })
    }

    func testServerErrorBodiesBecomeTypedErrors() async {
        StubProtocol.serve { _ in
            .init(status: 409, chunks: [Data(#"{"_tag":"FormAlreadySettledError","id":"frm_1","message":"Form already settled: frm_1"}"#.utf8)])
        }
        do {
            try await client().replyForm(sessionID: "s", formID: "frm_1", answer: [:])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? OpenCodeError, .server(status: 409, tag: "FormAlreadySettledError", message: "Form already settled: frm_1", path: "/api/session/s/form/frm_1/reply"))
            XCTAssertEqual(CockpitError.from(error), .alreadyAnswered)
        }
    }

    func testIDsAndLocationAreEncoded() throws {
        let request = try client().request("/api/session/\(client().escape("a/b c"))/message", query: OpenCodeClient.location("/Users/me/my app"))
        XCTAssertEqual(request.url?.absoluteString, "http://stub.test:49374/api/session/a%2Fb%20c/message?location%5Bdirectory%5D=/Users/me/my%20app")
    }

    func testPairingRedeemsWithoutPassword() async throws {
        StubProtocol.serve { _ in .init(chunks: [Data(#"{"token":"1799261011.secret"}"#.utf8)]) }
        let token = try await OpenCodeClient.redeemPairingCode("abc", at: base, session: StubProtocol.session())
        XCTAssertEqual(token, "1799261011.secret")
        XCTAssertEqual(StubProtocol.requests.first?.request.url?.path, "/auth/connect/abc")
        XCTAssertNil(StubProtocol.requests.first?.request.value(forHTTPHeaderField: "Authorization"))
    }
}

final class EventStreamTests: XCTestCase {
    let endpoint = ServerEndpoint(url: URL(string: "http://stub.test:1")!, password: "pw")

    func options(stall: TimeInterval = 40) -> EventStream.Options {
        var options = EventStream.Options()
        options.protocolClasses = [StubProtocol.self]
        options.backoff = [0.05]
        options.authRetryDelay = 60
        options.stallTimeout = stall
        return options
    }

    func testChunkedStreamDeliversEventsInOrder() {
        let body = Data(("data: {\"type\":\"server.connected\",\"data\":{}}\n\n: heartbeat\n\n"
            + "data: {\"type\":\"session.renamed\",\"data\":{\"sessionID\":\"s\",\"title\":\"héllo\"}}\r\n\r\n"
            + "data: {\"type\":\"made.up\",\"data\":{}}\n\n").utf8)
        // Split into awkward chunks, including inside the UTF-8 "é".
        let cuts = [3, 17, 40, 41, 77, 110, 111, body.count]
        var chunks: [Data] = []
        var start = 0
        for cut in cuts where cut > start {
            chunks.append(body[start..<min(cut, body.count)])
            start = cut
        }
        StubProtocol.serve { _ in .init(chunks: chunks, finish: false) }

        let stream = EventStream(endpoint: endpoint, options: options())
        let received = Recorder<EventEnvelope>()
        let opened = expectation(description: "open")
        let done = expectation(description: "events")
        stream.onOpen = { opened.fulfill() }
        stream.onEvent = { envelope in
            if received.append(envelope) == 3 { done.fulfill() }
        }
        stream.start()
        wait(for: [opened, done], timeout: 5)
        stream.stop()

        let events = received.items
        XCTAssertEqual(events.map(\.type), ["server.connected", "session.renamed", "made.up"])
        XCTAssertEqual(events[1].event, .sessionRenamed(.init(sessionID: "s", title: "héllo")))
        XCTAssertEqual(StubProtocol.requests.first?.request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(StubProtocol.requests.first?.request.url?.path, "/api/event")
    }

    func testUnauthorizedReportsAuthFailed() {
        StubProtocol.serve { _ in .init(status: 401, chunks: [Data(#"{"_tag":"UnauthorizedError","message":"Authentication required"}"#.utf8)]) }
        let stream = EventStream(endpoint: endpoint, options: options())
        let failed = expectation(description: "auth failed")
        stream.onState = { state in
            if case .authFailed = state { failed.fulfill() }
        }
        stream.start()
        wait(for: [failed], timeout: 5)
        stream.stop()
    }

    func testStallAndServerCloseReconnectAndReopen() {
        // First connection goes silent after server.connected; the watchdog
        // must drop it. The second closes cleanly; that must reconnect too.
        let connected = Data("data: {\"type\":\"server.connected\",\"data\":{}}\n\n".utf8)
        let attempts = Recorder<Int>()
        StubProtocol.serve { _ in
            let n = attempts.append(1)
            return .init(chunks: [connected], finish: n == 2)
        }
        let stream = EventStream(endpoint: endpoint, options: options(stall: 1))
        let opens = Recorder<Int>()
        let thirdOpen = expectation(description: "three opens")
        stream.onOpen = {
            if opens.append(1) == 3 { thirdOpen.fulfill() }
        }
        let states = Recorder<StreamState>()
        stream.onState = { _ = states.append($0) }
        stream.start()
        wait(for: [thirdOpen], timeout: 10)
        stream.stop()
        XCTAssertTrue(states.items.contains { if case .unreachable(let reason) = $0 { return reason.hasPrefix("no data") } else { return false } }, "\(states.items)")
        XCTAssertTrue(states.items.contains(.unreachable("server closed the stream")), "\(states.items)")
    }

    func testMissingEndpointRetries() {
        let resolved = Recorder<Int>()
        let twice = expectation(description: "resolved twice")
        let stream = EventStream(options: options()) {
            if resolved.append(1) == 2 { twice.fulfill() }
            return nil
        }
        stream.start()
        wait(for: [twice], timeout: 5)
        stream.stop()
    }
}

final class Recorder<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [T] = []

    /// Appends and returns the new count.
    @discardableResult
    func append(_ item: T) -> Int {
        lock.lock()
        defer { lock.unlock() }
        storage.append(item)
        return storage.count
    }

    var items: [T] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
