import Foundation
import XCTest

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import GlanceCockpit

/// A T3 Code server inside URLSession, answering the requests Glance makes
/// with made-up threads: the `/.well-known` document, the pairing-code
/// sign-in and the `/mcp` tools. The shapes follow what a real server sends
/// (`docs/t3.md`); the end-to-end test checks them against a real one.
final class FakeT3: @unchecked Sendable {
    struct Thread {
        var id: String
        var title = "Thread"
        var status = "running"
        var project: String? = "p1"
        var provider: String? = "claudeAgent"
        var model: String? = "claude-sonnet-5"
        var parent: String?
        var settled = false
        var updatedAt = "2026-06-01T10:00:00.000Z"
        var worktree: String?
        var pending = 0
        var items: [JSONValue] = []
        /// Question requests: request id to its questions.
        var questions: [(id: String, questions: [JSONValue])] = []
    }

    struct Machine {
        var id: String
        var label: String
        var threads: [Thread] = []
        var projects: [JSONValue] = [.object(["id": "p1", "title": "alpha", "workspaceRoot": "/work/alpha"])]
        /// The link to it: `reachable`, `unreachable` or `expired`.
        var link = "reachable"
        /// Says it is reachable, then fails every call.
        var broken = false
    }

    let origin: URL
    private let lock = NSLock()
    private var _own: Machine
    private var _linked: [Machine] = []
    private var _codes: Set<String> = []
    private var _tokens: Set<String> = []
    private var _calls: [String] = []
    private var challenges: [String: String] = [:]
    private var issued = 0
    /// False hides `t3_environment_links`, as a server does with "Linked
    /// environments" off.
    var linksEnabled = true
    var tokenLifetime = 2_592_000.0
    var down = false

    init(origin: String = "http://127.0.0.1:39001", own: Machine = Machine(id: "env-own", label: "studio")) {
        self.origin = URL(string: origin)!
        _own = own
        FakeT3Protocol.register(self)
    }

    func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var own: Machine {
        get { locked { _own } }
        set { locked { _own = newValue } }
    }
    var linked: [Machine] {
        get { locked { _linked } }
        set { locked { _linked = newValue } }
    }
    /// Tool calls so far, as `tool` or `tool@environment`.
    var calls: [String] { locked { _calls } }
    func resetCalls() { locked { _calls = [] } }
    func allow(code: String) { locked { _ = _codes.insert(code) } }
    func revokeTokens() { locked { _tokens = [] } }
    var tokens: Set<String> { locked { _tokens } }

    var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeT3Protocol.self]
        return URLSession(configuration: configuration)
    }

    struct Reply {
        var status = 200
        var body = Data()
    }

    private func json(_ value: JSONValue, status: Int = 200) -> Reply {
        Reply(status: status, body: (try? JSONEncoder().encode(value)) ?? Data())
    }

    func handle(_ request: URLRequest, body: Data) -> Reply? {
        if down { return nil }
        let parsed = try? JSONDecoder().decode(JSONValue.self, from: body)
        switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
        case ("GET", "/.well-known/t3/environment"):
            return json(.object(["environmentId": .string(own.id), "label": .string(own.label), "serverVersion": "0.0.0-fake"]))
        case ("POST", "/oauth/mcp/register"):
            return json(.object(["client_id": "client-1"]), status: 201)
        case ("POST", "/oauth/mcp/decision"):
            let authorization = parsed?["authorization"], decision = parsed?["decision"]
            let redirect = authorization?["redirect_uri"]?.string ?? ""
            let code = decision?["code"]?.string ?? ""
            let ok: Bool = locked {
                guard _codes.remove(code) != nil else { return false }
                return true
            }
            guard ok, decision?["_tag"]?.string == "pairing-code", decision?["access"]?.string == "read-only",
                  authorization?["code_challenge_method"]?.string == "S256", let challenge = authorization?["code_challenge"]?.string
            else { return json(.object(["message": "Invalid pairing code"]), status: 400) }
            let grant: String = locked {
                issued += 1
                challenges["grant-\(issued)"] = challenge
                return "grant-\(issued)"
            }
            return json(.object(["redirectTo": .string("\(redirect)?code=\(grant)&state=glance")]))
        case ("POST", "/oauth/mcp/token"):
            var form: [String: String] = [:]
            for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
                if parts.count == 2 { form[parts[0]] = parts[1] }
            }
            let expected = locked { challenges.removeValue(forKey: form["code"] ?? "") }
            let proof = T3Crypto.base64URL(T3Crypto.sha256(Array((form["code_verifier"] ?? "").utf8)))
            guard let expected, expected == proof else { return json(.object(["error": "invalid_grant", "error_description": "bad grant"]), status: 400) }
            let token: String = locked {
                issued += 1
                _tokens.insert("token-\(issued)")
                return "token-\(issued)"
            }
            return json(.object(["access_token": .string(token), "token_type": "Bearer", "expires_in": .number(tokenLifetime), "scope": "orchestration:read"]))
        case ("POST", "/mcp"):
            let bearer = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "") ?? ""
            guard tokens.contains(bearer) else { return json(.object(["error": "invalid_mcp_credential"]), status: 401) }
            guard let id = parsed?["id"] else { return Reply(status: 202) }
            func result(_ value: JSONValue) -> Reply { json(.object(["jsonrpc": "2.0", "id": id, "result": value])) }
            switch parsed?["method"]?.string {
            case "initialize":
                return result(.object(["protocolVersion": "2025-06-18", "capabilities": .object([:]), "serverInfo": .object(["name": "t3"])]))
            case "tools/call":
                let name = parsed?["params"]?["name"]?.string ?? ""
                let arguments = parsed?["params"]?["arguments"] ?? .object([:])
                let environment = arguments["environmentId"]?.string
                locked { _calls.append(environment.map { "\(name)@\($0)" } ?? name) }
                do {
                    let value = try tool(name, arguments, environment: environment)
                    let text = String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self)
                    return result(.object(["content": .array([.object(["type": "text", "text": .string(text)])]), "structuredContent": value, "isError": false]))
                } catch let failure as Failure {
                    if failure.missing {
                        return json(.object(["jsonrpc": "2.0", "id": id, "error": .object(["code": -32602, "message": .string("Tool '\(name)' not found")])]))
                    }
                    let text = #"{"_tag":"OrchestratorMcpFailure","code":"failed","message":"\#(failure.message)"}"#
                    return result(.object(["content": .array([.object(["type": "text", "text": .string(text)])]), "isError": true]))
                } catch {
                    return Reply(status: 500)
                }
            default:
                return json(.object(["jsonrpc": "2.0", "id": id, "error": .object(["code": -32601, "message": "Method not found"])]))
            }
        default:
            return Reply(status: 404)
        }
    }

    struct Failure: Error {
        var message: String
        var missing = false
    }

    private func machine(_ environment: String?) throws -> Machine {
        guard let environment, environment != own.id else { return own }
        guard let machine = linked.first(where: { $0.id == environment }) else { throw Failure(message: "No linked environment \(environment)") }
        if machine.link != "reachable" || machine.broken { throw Failure(message: "The linked environment did not answer") }
        return machine
    }

    private func row(_ t: Thread) -> JSONValue {
        .object([
            "threadId": .string(t.id), "projectId": t.project.map { .string($0) } ?? .null, "title": .string(t.title), "status": .string(t.status),
            "providerInstanceId": t.provider.map { .string($0) } ?? .null, "model": t.model.map { .string($0) } ?? .null,
            "parentThreadId": t.parent.map { .string($0) } ?? .null, "settled": .bool(t.settled), "itemCount": .number(Double(t.items.count)),
            "createdAt": "2026-06-01T09:00:00.000Z", "updatedAt": .string(t.updatedAt),
        ])
    }

    private func tool(_ name: String, _ arguments: JSONValue, environment: String?) throws -> JSONValue {
        switch name {
        case "t3_environment_read":
            let m = try machine(environment)
            return .object(["environmentId": .string(m.id), "label": .string(m.label), "serverVersion": "0.0.0-fake", "platform": "linux"])
        case "t3_environment_links":
            guard linksEnabled else { throw Failure(message: "", missing: true) }
            return .object(["environmentId": .string(own.id), "links": .array(linked.map {
                .object(["environmentId": .string($0.id), "label": .string($0.label), "status": .string($0.link), "access": "read-only"])
            })])
        case "t3_project_list":
            return .object(["projects": .array(try machine(environment).projects), "nextCursor": .null])
        case "orchestrator_capabilities":
            _ = try machine(environment)
            return .object(["providers": .array([
                .object(["providerInstanceId": "claudeAgent", "driverKind": "claudeAgent"]), .object(["providerInstanceId": "codex", "driverKind": "codex"]),
                .object(["providerInstanceId": "work", "driverKind": "codex"]),
            ])])
        case "t3_thread_list":
            var threads = try machine(environment).threads
            if let statuses = arguments["statuses"]?.array?.compactMap(\.string) { threads = threads.filter { statuses.contains($0.status) } }
            if let settled = arguments["settled"]?.bool { threads = threads.filter { $0.settled == settled } }
            // Two to a page, so paging is exercised.
            let start = Int(arguments["cursor"]?.number ?? 0)
            let page = Array(threads.dropFirst(start).prefix(2))
            let next = start + page.count
            return .object([
                "threads": .array(page.map(row)), "nextCursor": next < threads.count ? .number(Double(next)) : .null, "total": .number(Double(threads.count)),
            ])
        case "t3_thread_read":
            guard let t = try machine(environment).threads.first(where: { $0.id == arguments["threadId"]?.string }) else { throw Failure(message: "No such thread") }
            let after = Int(arguments["afterPosition"]?.number ?? -1)
            let items = t.items.enumerated().filter { $0.offset > after }.map { index, item -> JSONValue in
                var fields = item.object ?? [:]
                fields["position"] = .number(Double(index))
                return .object(fields)
            }
            return .object([
                "thread": .object(["threadId": .string(t.id), "pendingRequestCount": .number(Double(t.pending)), "worktreePath": t.worktree.map { .string($0) } ?? .null]),
                "recentRuns": .array([.object(["runId": "run-1", "status": .string(t.status), "startedAt": "2026-06-01T09:30:00.000Z"])]),
                "items": .array(Array(items.prefix(Int(arguments["limit"]?.number ?? 50)))), "hasMore": false,
            ])
        case "t3_pending_request":
            guard let t = try machine(environment).threads.first(where: { $0.id == arguments["threadId"]?.string }) else { throw Failure(message: "No such thread") }
            switch arguments["action"]?.string {
            case "list": return .object(["requestIds": .array(t.questions.map { .string($0.id) })])
            case "read":
                guard let request = t.questions.first(where: { $0.id == arguments["requestId"]?.string }) else { throw Failure(message: "No such request") }
                return .object(["requestId": .string(request.id), "questions": .array(request.questions)])
            default: throw Failure(message: "This sign-in can only read")
            }
        default:
            throw Failure(message: "", missing: true)
        }
    }

    static func item(_ type: String, _ status: String = "completed", title: String? = nil, text: String? = nil, id: String) -> JSONValue {
        .object([
            "type": .string(type), "status": .string(status), "title": title.map { .string($0) } ?? .null, "text": text.map { .string($0) } ?? .null,
            "itemId": .string(id), "updatedAt": "2026-06-01T10:00:00.000Z",
        ])
    }
}

/// Routes URLSession requests to the `FakeT3` registered for their origin.
final class FakeT3Protocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: FakeT3] = [:]

    static func register(_ server: FakeT3) {
        lock.lock()
        servers[key(server.origin)] = server
        lock.unlock()
    }

    private static func key(_ url: URL) -> String { "\(url.host ?? ""):\(url.port ?? 80)" }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        Self.lock.lock()
        let server = request.url.flatMap { Self.servers[Self.key($0)] }
        Self.lock.unlock()
        guard let reply = server?.handle(request, body: body) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
