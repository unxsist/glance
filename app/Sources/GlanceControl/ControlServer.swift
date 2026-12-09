import Foundation
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Where a control server listens and the token it accepts. Written by the
/// server to `~/.config/glance/control.json` (mode 0600) so local clients
/// find it without flags.
public struct ControlConfig: Equatable, Sendable {
    public var host: String
    public var port: UInt16
    public var token: String
    public var pid: Int32?

    public init(host: String, port: UInt16, token: String, pid: Int32? = nil) {
        self.host = host
        self.port = port
        self.token = token
        self.pid = pid
    }

    public static let defaultPort: UInt16 = 47474

    /// `$GLANCE_CONTROL_CONFIG`, else `~/.config/glance/control.json`.
    public static var defaultPath: URL {
        if let p = ProcessInfo.processInfo.environment["GLANCE_CONTROL_CONFIG"], !p.isEmpty {
            return URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
        }
        #if os(Windows)
        return WindowsFolders.config().appendingPathComponent("control.json")
        #else
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/glance/control.json")
        #endif
    }

    public static func load(from url: URL = defaultPath) -> ControlConfig? {
        guard let data = try? Data(contentsOf: url), let json = try? JSONValue.parse(data),
              let token = json["token"]?.string, let port = json["port"]?.int, port > 0, port < 65536 else { return nil }
        return ControlConfig(host: json["host"]?.string ?? "127.0.0.1", port: UInt16(port), token: token, pid: json["pid"]?.int.map(Int32.init))
    }

    /// Writes the file with mode 0600 (owner read/write only), atomically.
    public func write(to url: URL = defaultPath) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let json: JSONValue = .object([
            ("host", .string(host)), ("port", JSONValue(Int(port))), ("token", .string(token)),
            ("pid", pid.map { JSONValue(Int($0)) }), ("url", .string("http://\(host == "0.0.0.0" ? "127.0.0.1" : host):\(port)")),
        ])
        #if os(Windows)
        // The profile's AppData is the owner's alone; an atomic write
        // replaces the file in one step.
        do {
            try Data((json.serialized() + "\n").utf8).write(to: url, options: .atomic)
        } catch {
            throw ControlError(500, "cannot write \(url.path): \(error.localizedDescription)")
        }
        #else
        let temp = dir.appendingPathComponent(".control.json.\(getpid()).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { throw ControlError(500, "cannot write \(temp.path): \(String(cString: strerror(errno)))") }
        let data = Data((json.serialized() + "\n").utf8)
        let ok = data.withUnsafeBytes { Glibc_write(fd, $0.baseAddress, $0.count) == $0.count }
        fchmod(fd, 0o600)
        _ = Glibc_close(fd)
        guard ok, rename(temp.path, url.path) == 0 else {
            unlink(temp.path)
            throw ControlError(500, "cannot write \(url.path)")
        }
        #endif
    }

    /// 32 random bytes as hex.
    public static func newToken() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }
}

#if os(Windows)
#elseif canImport(Darwin)
private let Glibc_write = Darwin.write
private let Glibc_close = Darwin.close
#elseif canImport(Glibc)
private let Glibc_write = Glibc.write
private let Glibc_close = Glibc.close
#else
private let Glibc_write = Musl.write
private let Glibc_close = Musl.close
#endif

/// The control API over HTTP: `ControlCenter` behind bearer-token auth.
public final class ControlServer {
    public struct Options {
        /// "127.0.0.1" (default) keeps the API on this machine; "0.0.0.0"
        /// opens it to the LAN (the token still guards it).
        public var host = "127.0.0.1"
        public var port: UInt16 = ControlConfig.defaultPort
        /// Nil reuses the token in the config file, or makes a new one.
        public var token: String?
        /// Where to write host, port and token. Nil writes nothing.
        public var configPath: URL? = ControlConfig.defaultPath
        /// Called for every request (method, path, status), for logs.
        public var log: ((String) -> Void)?
        /// Extra routes, tried before the API. Called with whether the
        /// request carries the right bearer token (strictly: `/v1/health`
        /// is not exempt here). Return nil to fall through to the API and
        /// its own authorisation. Used by the engine for the web studio.
        public var routes: (@Sendable (HTTPRequest, Bool) -> HTTPResponse?)?

        public init() {}
    }

    public let center: ControlCenter
    public let options: Options
    public private(set) var token = ""
    private var http: HTTPServer?
    private var respond: (@Sendable (HTTPRequest) -> HTTPResponse)?

    /// Answers `request` exactly as a request over the network would be
    /// answered (routes, token, API), without a connection. The engine's
    /// studio socket uses it to carry API calls for a client that cannot
    /// open its own (the desktop app's web view). Nil before `start()`.
    public func response(to request: HTTPRequest) -> HTTPResponse? {
        respond?(request)
    }

    public init(center: ControlCenter, options: Options = Options()) {
        self.center = center
        self.options = options
    }

    public var port: UInt16 { http?.port ?? options.port }

    public func start() throws {
        token = options.token
            ?? options.configPath.flatMap { ControlConfig.load(from: $0)?.token }
            ?? ControlConfig.newToken()
        let token = self.token
        let center = self.center
        let log = options.log
        let routes = options.routes
        let handler: @Sendable (HTTPRequest) -> HTTPResponse = { request in
            if let routes, let response = routes(request, ControlServer.hasToken(request, token: token)) {
                log?("\(request.remote) \(request.method) \(request.path) -> \(response.status)")
                return response
            }
            let response = ControlServer.authorize(request, token: token) ?? center.handleMedia(request) ?? center.handle(request)
            log?("\(request.remote) \(request.method) \(request.path) -> \(response.status)")
            return response
        }
        respond = handler
        let server = HTTPServer(host: options.host, port: options.port, handler: handler)
        try server.start()
        http = server
        if let path = options.configPath {
            try ControlConfig(host: options.host, port: server.port, token: token, pid: getpid()).write(to: path)
        }
    }

    public func stop() {
        http?.stop()
        http = nil
    }

    /// Nil when the request may proceed; otherwise the 401 to send.
    static func authorize(_ request: HTTPRequest, token: String) -> HTTPResponse? {
        if request.method == "GET", request.path == "/v1/health" { return nil }
        let header = request.headers["authorization"] ?? ""
        let given = header.lowercased().hasPrefix("bearer ") ? String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces) : ""
        if !given.isEmpty, constantTimeEqual(given, token) { return nil }
        var response = HTTPResponse.error(401, given.isEmpty ? "missing bearer token" : "wrong token")
        response.headers.append(("WWW-Authenticate", "Bearer realm=\"glance\""))
        return response
    }

    /// True when the request's `Authorization: Bearer` header carries `token`.
    public static func hasToken(_ request: HTTPRequest, token: String) -> Bool {
        let header = request.headers["authorization"] ?? ""
        guard header.lowercased().hasPrefix("bearer ") else { return false }
        let given = String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        return !given.isEmpty && constantTimeEqual(given, token)
    }

    /// Compares without an early exit, so timing does not leak how much of
    /// a guessed token was right.
    public static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}

/// Typed client for the control API, used by `glancectl` and the MCP server.
public struct ControlClient {
    public var http: HTTPClient
    public var token: String

    public init(host: String, port: UInt16, token: String, timeout: Double = 30) {
        http = HTTPClient(host: host, port: port, timeout: timeout)
        self.token = token
    }

    /// From explicit values, then `$GLANCE_HOST` / `$GLANCE_TOKEN`, then the
    /// config file the server wrote. `host` may be "name", "name:port" or a URL.
    public static func resolve(host: String? = nil, token: String? = nil, configPath: URL? = nil) throws -> ControlClient {
        let env = ProcessInfo.processInfo.environment
        let config = ControlConfig.load(from: configPath ?? ControlConfig.defaultPath)
        let hostText = host ?? env["GLANCE_HOST"] ?? env["GLANCE_URL"]
        var name = config.map { $0.host == "0.0.0.0" ? "127.0.0.1" : $0.host } ?? "127.0.0.1"
        var port = config?.port ?? ControlConfig.defaultPort
        if var h = hostText, !h.isEmpty {
            for prefix in ["http://", "https://"] where h.hasPrefix(prefix) { h.removeFirst(prefix.count) }
            if let slash = h.firstIndex(of: "/") { h = String(h[..<slash]) }
            let colons = h.filter { $0 == ":" }.count
            if let colon = h.lastIndex(of: ":"), colons == 1 || h.contains("]:"), let p = UInt16(h[h.index(after: colon)...]) {
                port = p
                h = String(h[..<colon])
            } else {
                port = ControlConfig.defaultPort
            }
            name = h.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        }
        guard let tok = token ?? env["GLANCE_TOKEN"] ?? config?.token, !tok.isEmpty else {
            throw ControlError(401, "no token: pass --token, set GLANCE_TOKEN, or run on the machine with the Glance app (it writes \(ControlConfig.defaultPath.path))")
        }
        return ControlClient(host: name, port: port, token: tok)
    }

    /// Sends a request and returns the JSON reply, throwing `ControlError`
    /// for non-2xx statuses.
    public func call(_ method: String, _ path: String, _ body: JSONValue? = nil, timeout: Double? = nil) throws -> JSONValue {
        let reply = try raw(method, path, body, timeout: timeout)
        let json = reply.json ?? [:]
        guard (200..<300).contains(reply.status) else {
            var extra = json.object ?? [:]
            extra["error"] = nil
            throw ControlError(reply.status, json["error"]?.string ?? "HTTP \(reply.status)", extra: extra)
        }
        return json
    }

    public func raw(_ method: String, _ path: String, _ body: JSONValue? = nil, timeout: Double? = nil) throws -> HTTPClient.Reply {
        var headers = ["Authorization": "Bearer \(token)"]
        if body != nil { headers["Content-Type"] = "application/json" }
        do {
            return try http.send(method, path, headers: headers, body: body?.data, timeout: timeout)
        } catch let error as Sock.Failure {
            throw ControlError(503, "cannot reach Glance at \(http.host):\(http.port): \(error)")
        }
    }

    /// PNG bytes of a board's current frame.
    public func screenshot(board: String?, scale: Int = 1) throws -> Data {
        let reply = try raw("GET", "/v1/boards/\(ControlClient.escape(board ?? "default"))/screenshot?scale=\(scale)")
        guard reply.status == 200 else {
            throw ControlError(reply.status, reply.json?["error"]?.string ?? "HTTP \(reply.status)")
        }
        return reply.body
    }

    public static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }
}
