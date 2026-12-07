import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum OpenCodeError: Error, Equatable, CustomStringConvertible {
    case badURL(String)
    case http(status: Int, path: String)
    case notHTTP

    public var description: String {
        switch self {
        case .badURL(let url): return "invalid server URL: \(url)"
        case .http(let status, let path):
            return status == 401 ? "unauthorized (wrong password?) for \(path)" : "HTTP \(status) for \(path)"
        case .notHTTP: return "server did not answer with HTTP"
        }
    }
}

/// Minimal client for one OpenCode 2 server.
public struct OpenCodeClient: Sendable {
    public let baseURL: URL
    private let authorization: String?
    private let session: URLSession

    public init(baseURL: URL, password: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
        if let password {
            // The username is fixed; only the password varies.
            let token = Data("opencode:\(password)".utf8).base64EncodedString()
            self.authorization = "Basic \(token)"
        } else {
            self.authorization = nil
        }
    }

    public init(service: OpenCodeService, session: URLSession = .shared) throws {
        guard let url = URL(string: service.url), url.scheme != nil, url.host != nil else {
            throw OpenCodeError.badURL(service.url)
        }
        self.init(baseURL: url, password: service.password, session: session)
    }

    public func info() async throws -> ServerInfo {
        try await get("/api/info", as: ServerInfo.self)
    }

    /// Root sessions across every project, most recently updated first.
    public func sessions(limit: Int = 50) async throws -> [SessionInfo] {
        let items = [URLQueryItem(name: "limit", value: String(limit))]
        let list = try await get("/api/session", query: items, as: DataEnvelope<[SessionInfo]>.self).data
        return list.sorted { ($0.time?.updated ?? 0) > ($1.time?.updated ?? 0) }
    }

    /// IDs of sessions that are executing right now. Anything absent is idle.
    public func activeSessionIDs() async throws -> Set<String> {
        let active = try await get("/api/session/active", as: DataEnvelope<[String: ActiveState]>.self).data
        return Set(active.keys)
    }

    func request(_ path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw OpenCodeError.badURL(baseURL.absoluteString)
        }
        let prefix = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = prefix + path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw OpenCodeError.badURL(baseURL.absoluteString + path) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        return request
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as type: T.Type) async throws -> T {
        let (data, response) = try await session.data(for: try request(path, query: query))
        guard let http = response as? HTTPURLResponse else { throw OpenCodeError.notHTTP }
        guard (200..<300).contains(http.statusCode) else {
            throw OpenCodeError.http(status: http.statusCode, path: path)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
