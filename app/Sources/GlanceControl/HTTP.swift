import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// A parsed HTTP/1.1 request.
public struct HTTPRequest: Sendable {
    public var method: String
    /// Path without the query string, percent-decoded.
    public var path: String
    public var query: [String: String]
    /// Header names are lowercased.
    public var headers: [String: String]
    public var body: Data
    /// Address of the peer, for logs.
    public var remote: String

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data(), remote: String = "") {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
        self.remote = remote
    }

    /// Path segments, e.g. `/v1/cards/x` gives `["v1", "cards", "x"]`.
    public var segments: [String] { path.split(separator: "/").map(String.init) }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [(String, String)]
    public var body: Data
    /// Takes the connection over after the head is sent (WebSocket
    /// upgrades, streams). The head then carries only `headers`, no
    /// Content-Length or `Connection: close`, and the body is ignored. The
    /// connection closes when the handler returns.
    public var upgrade: (@Sendable (HTTPConnection) -> Void)?

    public init(status: Int, headers: [(String, String)] = [], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json(_ value: JSONValue, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "application/json")], body: Data((value.serialized() + "\n").utf8))
    }

    public static func error(_ status: Int, _ message: String, extra: [String: JSONValue] = [:]) -> HTTPResponse {
        var o = extra
        o["error"] = .string(message)
        return .json(.object(o), status: status)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 101: return "Switching Protocols"
        case 204: return "No Content"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 413: return "Payload Too Large"
        case 422: return "Unprocessable Entity"
        case 500: return "Internal Server Error"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }

    func serializedHead() -> Data {
        var head = "HTTP/1.1 \(status) \(HTTPResponse.reason(status))\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        return Data((head + "\r\n").utf8)
    }

    func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(HTTPResponse.reason(status))\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// A small HTTP/1.1 server on POSIX sockets: one thread per connection, one
/// request per connection (`Connection: close`). Enough for a local control
/// API with long-polls, and nothing to install.
public final class HTTPServer {
    public let host: String
    public private(set) var port: UInt16
    /// Bodies above this are refused with 413.
    public var maxBody = 16 << 20
    /// Seconds a client gets to send its request.
    public var readTimeout = 15.0

    private let handler: @Sendable (HTTPRequest) -> HTTPResponse
    private var fd: Int32 = -1
    private let lock = NSLock()
    private var running = false
    private var thread: Thread?

    public init(host: String = "127.0.0.1", port: UInt16 = 0, handler: @escaping @Sendable (HTTPRequest) -> HTTPResponse) {
        self.host = host
        self.port = port
        self.handler = handler
    }

    /// Binds and starts accepting. `port` holds the real port afterwards.
    public func start() throws {
        let (fd, port) = try Sock.listen(host: host, port: port)
        self.fd = fd
        self.port = port
        lock.lock()
        running = true
        lock.unlock()
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "glance-http-accept"
        thread.start()
        self.thread = thread
    }

    public func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        guard wasRunning else { return }
        // The accept loop polls with a timeout and closes the socket itself.
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func acceptLoop(_ fd: Int32) {
        while isRunning {
            guard let (client, remote) = Sock.accept(fd, timeoutMs: 150) else { continue }
            let handler = self.handler
            let maxBody = self.maxBody, readTimeout = self.readTimeout
            let t = Thread {
                HTTPServer.serve(client, remote: remote, handler: handler, maxBody: maxBody, readTimeout: readTimeout)
            }
            t.stackSize = 1 << 20
            t.start()
        }
        Sock.close(fd)
    }

    static func serve(_ fd: Int32, remote: String, handler: (HTTPRequest) -> HTTPResponse, maxBody: Int, readTimeout: Double) {
        defer { Sock.close(fd) }
        Sock.setTimeout(fd, seconds: readTimeout)
        let response: HTTPResponse
        switch readRequest(fd, maxBody: maxBody) {
        case .success(var request):
            request.remote = remote
            // Long-polls can take minutes; allow the reply to be written whenever it is ready.
            response = handler(request)
        case .failure(let failure):
            guard let status = failure.status else { return }
            response = .error(status, failure.message)
        }
        Sock.setTimeout(fd, seconds: 30)
        if let upgrade = response.upgrade {
            guard Sock.sendAll(fd, response.serializedHead()) else { return }
            upgrade(HTTPConnection(fd: fd, remote: remote))
            Sock.shutdownBoth(fd)
            return
        }
        Sock.sendAll(fd, response.serialized())
        Sock.shutdownBoth(fd)
    }

    struct ReadFailure: Error {
        /// Nil when the peer vanished and no reply is possible.
        var status: Int?
        var message: String
    }

    static func readRequest(_ fd: Int32, maxBody: Int) -> Result<HTTPRequest, ReadFailure> {
        var buffer = [UInt8]()
        let separator: [UInt8] = [13, 10, 13, 10]
        var headerEnd: Int?
        while headerEnd == nil {
            guard let chunk = Sock.receive(fd) else { return .failure(ReadFailure(status: 408, message: "timed out reading request")) }
            if chunk.isEmpty { return .failure(ReadFailure(status: nil, message: "closed")) }
            let searchFrom = max(0, buffer.count - 3)
            buffer += chunk
            if buffer.count >= 4 {
                for i in searchFrom...(buffer.count - 4) where buffer[i] == 13 && Array(buffer[i..<i + 4]) == separator {
                    headerEnd = i
                    break
                }
            }
            if headerEnd == nil, buffer.count > 64 * 1024 { return .failure(ReadFailure(status: 413, message: "headers too large")) }
        }
        let head = String(decoding: buffer[0..<headerEnd!], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .failure(ReadFailure(status: 400, message: "bad request line")) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return .failure(ReadFailure(status: 400, message: "chunked request bodies are not supported; send Content-Length"))
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .failure(ReadFailure(status: 400, message: "bad Content-Length")) }
        guard length <= maxBody else { return .failure(ReadFailure(status: 413, message: "body over \(maxBody) bytes")) }
        if headers["expect"]?.lowercased() == "100-continue" {
            Sock.sendAll(fd, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }
        var body = Array(buffer[(headerEnd! + 4)...])
        while body.count < length {
            guard let chunk = Sock.receive(fd, max: min(1 << 20, length - body.count)) else {
                return .failure(ReadFailure(status: 408, message: "timed out reading body"))
            }
            if chunk.isEmpty { return .failure(ReadFailure(status: nil, message: "closed")) }
            body += chunk
        }
        if body.count > length { body = Array(body[0..<length]) }

        let target = String(requestLine[1])
        let (path, query) = parseTarget(target)
        return .success(HTTPRequest(method: String(requestLine[0]).uppercased(), path: path, query: query, headers: headers, body: Data(body)))
    }

    static func parseTarget(_ target: String) -> (String, [String: String]) {
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts[0]).removingPercentEncoding ?? String(parts[0])
        var query: [String: String] = [:]
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = String(kv[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[0])
                let value = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1])) : ""
                query[key] = value
            }
        }
        return (path, query)
    }
}

/// A connection taken over by `HTTPResponse.upgrade`. Reads belong to the
/// handler's thread; `write` may be called from any thread (writes are
/// serialised, each one goes out whole).
public final class HTTPConnection: @unchecked Sendable {
    public enum ReadResult: Equatable, Sendable {
        case data([UInt8])
        case timeout
        case closed
    }

    let fd: Int32
    /// Address of the peer, for logs.
    public let remote: String
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var isClosed = false

    init(fd: Int32, remote: String) {
        self.fd = fd
        self.remote = remote
    }

    /// Waits up to `timeout` seconds for bytes.
    public func read(limit: Int = 65536, timeout: Double) -> ReadResult {
        if closed { return .closed }
        #if os(Windows)
        let ready = Sock.waitReadable(fd, timeoutMs: Int32(max(0, min(timeout, 3600)) * 1000))
        if ready == 0 { return .timeout }
        if ready < 0 { return .closed }
        #else
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&p, 1, Int32(max(0, min(timeout, 3600)) * 1000))
        if ready == 0 { return .timeout }
        if ready < 0 { return errno == EINTR ? .timeout : .closed }
        #endif
        guard let bytes = Sock.receive(fd, max: limit) else { return closed ? .closed : .timeout }
        return bytes.isEmpty ? .closed : .data(bytes)
    }

    /// Sends all of `data`; false once the peer is gone or a send stalls
    /// past the send timeout (30 s).
    @discardableResult
    public func write(_ data: Data) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        if closed { return false }
        let ok = Sock.sendAll(fd, data)
        if !ok { close() }
        return ok
    }

    /// Shuts the socket down; a blocked `read` returns `.closed`. The
    /// server closes the descriptor when the upgrade handler returns.
    public func close() {
        stateLock.lock()
        let was = isClosed
        isClosed = true
        stateLock.unlock()
        if !was { Sock.shutdownBoth(fd) }
    }

    public var closed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isClosed
    }
}

/// Minimal blocking HTTP/1.1 client for talking to a control server.
public struct HTTPClient {
    public var host: String
    public var port: UInt16
    /// Seconds to wait for the whole reply (long-polls pass a longer one).
    public var timeout: Double

    public init(host: String, port: UInt16, timeout: Double = 30) {
        self.host = host
        self.port = port
        self.timeout = timeout
    }

    public struct Reply {
        public var status: Int
        public var headers: [String: String]
        public var body: Data

        public var json: JSONValue? { try? JSONValue.parse(body) }
    }

    public func send(_ method: String, _ path: String, headers: [String: String] = [:], body: Data? = nil, timeout: Double? = nil) throws -> Reply {
        let fd = try Sock.connect(host: host, port: port, timeout: timeout ?? self.timeout)
        defer { Sock.close(fd) }
        var head = "\(method) \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nConnection: close\r\nUser-Agent: glancectl\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(body?.count ?? 0)\r\n\r\n"
        guard Sock.sendAll(fd, Data(head.utf8) + (body ?? Data())) else { throw Sock.Failure(call: "send", code: Sock.peerGoneCode) }
        var buffer = [UInt8]()
        while true {
            guard let chunk = Sock.receive(fd) else { throw Sock.Failure(call: "receive (timed out after \(Int(timeout ?? self.timeout)) s)", code: Sock.timedOutCode) }
            if chunk.isEmpty { break }
            buffer += chunk
        }
        guard let end = (0..<max(0, buffer.count - 3)).first(where: { buffer[$0] == 13 && buffer[$0 + 1] == 10 && buffer[$0 + 2] == 13 && buffer[$0 + 3] == 10 }) else {
            throw Sock.Failure(call: "parse reply", code: EPROTO)
        }
        let lines = String(decoding: buffer[0..<end], as: UTF8.self).components(separatedBy: "\r\n")
        let status = lines.first.flatMap { Int($0.split(separator: " ").dropFirst().first ?? "") } ?? 0
        var hs: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            hs[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var bodyBytes = Array(buffer[(end + 4)...])
        if let n = Int(hs["content-length"] ?? ""), n < bodyBytes.count { bodyBytes = Array(bodyBytes[0..<n]) }
        return Reply(status: status, headers: hs, body: Data(bodyBytes))
    }
}
