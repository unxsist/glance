import Foundation
import GlanceCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum OpenCodeError: Error, Equatable, CustomStringConvertible {
    case badURL(String)
    case http(status: Int, path: String)
    /// The server answered with an error body: `_tag` names the error
    /// (`PermissionNotFoundError`, `FormAlreadySettledError`, ...).
    case server(status: Int, tag: String?, message: String, path: String)
    case notHTTP

    public var description: String {
        switch self {
        case .badURL(let url): return "invalid server URL: \(url)"
        case .http(let status, let path):
            return status == 401 ? "unauthorized (wrong password?) for \(path)" : "HTTP \(status) for \(path)"
        case .server(let status, _, let message, let path):
            return status == 401 ? "unauthorized: \(message)" : "\(message) (HTTP \(status) for \(path))"
        case .notHTTP: return "server did not answer with HTTP"
        }
    }

    public var status: Int? {
        switch self {
        case .http(let status, _), .server(let status, _, _, _): return status
        default: return nil
        }
    }

    public var isUnauthorized: Bool { status == 401 }
}

/// Client for one OpenCode 2 server. Stateless and cheap to copy.
public struct OpenCodeClient: Sendable {
    public let baseURL: URL
    private let authorization: String?
    private let session: URLSession

    public init(baseURL: URL, password: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
        self.authorization = password.map(Self.basicAuthorization)
    }

    public init(service: OpenCodeService, session: URLSession = .shared) throws {
        guard let url = URL(string: service.url), url.scheme != nil, url.host != nil else {
            throw OpenCodeError.badURL(service.url)
        }
        self.init(baseURL: url, password: service.password, session: session)
    }

    /// The `Authorization` header value. The username is fixed; only the
    /// password (or paired token) varies.
    public static func basicAuthorization(password: String) -> String {
        "Basic " + Data("opencode:\(password)".utf8).base64EncodedString()
    }

    // MARK: Reading

    public func info() async throws -> ServerInfo {
        try await get("/api/info", as: ServerInfo.self)
    }

    /// Sessions across every project (children included), most recently
    /// updated first. Archived sessions are left out.
    public func sessions(limit: Int = 50) async throws -> [SessionInfo] {
        let items = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "archived", value: "false")]
        let list = try await get("/api/session", query: items, as: DataEnvelope<[SessionInfo]>.self).data
        return list.sorted { ($0.time?.updated ?? 0) > ($1.time?.updated ?? 0) }
    }

    public func session(id: String) async throws -> SessionInfo {
        try await get("/api/session/\(escape(id))", as: DataEnvelope<SessionInfo>.self).data
    }

    /// IDs of sessions that are executing right now. Anything absent is idle.
    public func activeSessionIDs() async throws -> Set<String> {
        let active = try await get("/api/session/active", as: DataEnvelope<[String: ActiveState]>.self).data
        return Set(active.keys)
    }

    /// Latest messages of a session, newest first.
    public func messages(sessionID: String, limit: Int = 5) async throws -> [SessionMessage] {
        let items = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "order", value: "desc")]
        return try await get("/api/session/\(escape(sessionID))/message", query: items, as: DataEnvelope<[SessionMessage]>.self).data
    }

    public func permissions(sessionID: String) async throws -> [PermissionRequest] {
        try await get("/api/session/\(escape(sessionID))/permission", as: DataEnvelope<[PermissionRequest]>.self).data
    }

    public func forms(sessionID: String) async throws -> [FormInfo] {
        try await get("/api/session/\(escape(sessionID))/form", as: DataEnvelope<[FormInfo]>.self).data
    }

    /// Slash commands available in a project directory.
    public func commands(directory: String) async throws -> [CommandInfo] {
        try await get("/api/command", query: Self.location(directory), as: DataEnvelope<[CommandInfo]>.self).data
    }

    // MARK: Control

    public func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision, message: String? = nil) async throws {
        var body: [String: JSONValue] = ["decision": .string(decision.rawValue)]
        if let message { body["message"] = .string(message) }
        _ = try await send("POST", "/api/session/\(escape(sessionID))/permission/\(escape(requestID))/reply", body: .object(body))
    }

    /// Answers a form. Keys are field keys; values are strings, numbers,
    /// booleans or arrays of strings (multiselect).
    public func replyForm(sessionID: String, formID: String, answer: [String: JSONValue]) async throws {
        _ = try await send("POST", "/api/session/\(escape(sessionID))/form/\(escape(formID))/reply", body: ["answer": .object(answer)])
    }

    /// Dismisses a form without answering; the waiting tool fails.
    public func cancelForm(sessionID: String, formID: String, message: String? = nil) async throws {
        let query = message.map { [URLQueryItem(name: "message", value: $0)] } ?? []
        _ = try await send("DELETE", "/api/session/\(escape(sessionID))/form/\(escape(formID))", query: query)
    }

    /// Sends a user message. Returns the inbox id. The run happens in the
    /// background; follow it on the event stream.
    @discardableResult
    public func prompt(sessionID: String, text: String, delivery: PromptDelivery? = nil) async throws -> String? {
        var body: [String: JSONValue] = ["text": .string(text)]
        if let delivery { body["delivery"] = .string(delivery.rawValue) }
        let data = try await send("POST", "/api/session/\(escape(sessionID))/prompt", body: .object(body))
        return (try? JSONDecoder().decode(DataEnvelope<JSONValue>.self, from: data))?.data["id"]?.string
    }

    /// Stops the current run. Returns false when nothing was running.
    @discardableResult
    public func interrupt(sessionID: String) async throws -> Bool {
        let data = try await send("POST", "/api/session/\(escape(sessionID))/interrupt")
        return (try? JSONDecoder().decode(JSONValue.self, from: data))?["interrupted"]?.bool ?? true
    }

    /// Creates a session in a project directory. `title` is not in the
    /// published spec but 2.4.5 accepts it; it is set again by rename so
    /// the title sticks either way.
    public func createSession(directory: String, agent: String? = nil, model: ModelRef? = nil, title: String? = nil) async throws -> SessionInfo {
        var body: [String: JSONValue] = ["location": ["directory": .string(directory)]]
        if let agent { body["agent"] = .string(agent) }
        if let model {
            var ref: [String: JSONValue] = ["id": .string(model.id), "providerID": .string(model.providerID)]
            if let variant = model.variant { ref["variant"] = .string(variant) }
            body["model"] = .object(ref)
        }
        if let title { body["title"] = .string(title) }
        let data = try await send("POST", "/api/session", body: .object(body))
        var info = try JSONDecoder().decode(DataEnvelope<SessionInfo>.self, from: data).data
        if let title, info.title != title {
            try await rename(sessionID: info.id, title: title)
            info.title = title
        }
        return info
    }

    public func rename(sessionID: String, title: String) async throws {
        _ = try await send("PATCH", "/api/session/\(escape(sessionID))", body: ["title": .string(title)])
    }

    /// Runs a slash command (without the slash) in a session.
    public func runCommand(sessionID: String, name: String, arguments: String = "", delivery: PromptDelivery? = nil) async throws {
        var body: [String: JSONValue] = ["name": .string(name), "text": .string(arguments)]
        if let delivery { body["delivery"] = .string(delivery.rawValue) }
        _ = try await send("POST", "/api/session/\(escape(sessionID))/command", body: .object(body))
    }

    // MARK: Pairing

    /// Asks this server for a pairing code (needs the password).
    public func requestPairingCode() async throws -> PairingCode {
        let data = try await send("POST", "/api/pair")
        return try JSONDecoder().decode(PairingCode.self, from: data)
    }

    /// Trades a pairing code for a token that works as the Basic password
    /// for 30 days. Needs no password.
    public static func redeemPairingCode(_ code: String, at baseURL: URL, session: URLSession = .shared) async throws -> String {
        let client = OpenCodeClient(baseURL: baseURL, password: nil, session: session)
        let data = try await client.send("GET", "/auth/connect/\(client.escape(code))")
        struct Token: Decodable { var token: String }
        return try JSONDecoder().decode(Token.self, from: data).token
    }

    // MARK: Plumbing

    static func location(_ directory: String) -> [URLQueryItem] {
        [URLQueryItem(name: "location[directory]", value: directory)]
    }

    func escape(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? component
    }

    func request(_ path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw OpenCodeError.badURL(baseURL.absoluteString)
        }
        // `path` arrives already percent-encoded (ids go through `escape`).
        var prefix = components.percentEncodedPath
        if prefix.hasSuffix("/") { prefix.removeLast() }
        components.percentEncodedPath = prefix + path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw OpenCodeError.badURL(baseURL.absoluteString + path) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        return request
    }

    @discardableResult
    func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: JSONValue? = nil) async throws -> Data {
        var request = try request(path, query: query)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await TimedRequests.data(for: request, on: session)
        guard let http = response as? HTTPURLResponse else { throw OpenCodeError.notHTTP }
        guard (200..<300).contains(http.statusCode) else {
            if let error = try? JSONDecoder().decode(ServerErrorBody.self, from: data), let message = error.message {
                throw OpenCodeError.server(status: http.statusCode, tag: error.tag, message: message, path: path)
            }
            throw OpenCodeError.http(status: http.statusCode, path: path)
        }
        return data
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as type: T.Type) async throws -> T {
        let data = try await send("GET", path, query: query)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
