import Foundation

/// The registration file OpenCode 2 writes for its shared background server.
/// It is the whole discovery contract: where the server listens and the
/// password for HTTP Basic auth (the username is always `opencode`).
public struct OpenCodeService: Codable, Equatable, Sendable {
    public var url: String
    public var password: String?
    public var version: String?
    public var pid: Int?
    public var id: String?

    public init(url: String, password: String? = nil, version: String? = nil, pid: Int? = nil, id: String? = nil) {
        self.url = url
        self.password = password
        self.version = version
        self.pid = pid
        self.id = id
    }
}

public enum OpenCodeDiscovery {
    /// Places the registration file can live, most specific first. OpenCode
    /// uses XDG paths on macOS too, so there is no `~/Library` variant.
    public static func registrationFiles(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        var files: [URL] = []
        if let state = environment["XDG_STATE_HOME"], !state.isEmpty {
            files.append(URL(fileURLWithPath: state).appendingPathComponent("opencode/service.json"))
        }
        files.append(home.appendingPathComponent(".local/state/opencode/service.json"))
        return files
    }

    /// Reads the first registration file that exists and parses.
    public static func discover(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> OpenCodeService? {
        for file in registrationFiles(environment: environment, home: home) {
            guard let data = try? Data(contentsOf: file) else { continue }
            if let service = try? JSONDecoder().decode(OpenCodeService.self, from: data) {
                return service
            }
        }
        return nil
    }
}
