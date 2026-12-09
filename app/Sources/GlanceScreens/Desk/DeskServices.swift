import Foundation
import GlanceCockpit
import GlanceCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the deck and now-playing pages need from the host machine, shared
/// by every board: the platform (how to open things, press keys, change the
/// volume), the command runner, HTTP, the now-playing monitor, the deck file
/// and its approvals. The engine uses `shared`; the gallery and tests build
/// their own with fakes.
public final class DeskServices: @unchecked Sendable {
    public let platform: DeskPlatform
    public let runner: HostRunner
    public let http: DeckHTTPClient
    public let nowPlaying: NowPlayingMonitor
    /// The deck file; nil uses only the built-in deck.
    public let deckFile: URL?
    public let approvals: DeckApprovals

    public init(
        platform: DeskPlatform, runner: HostRunner, http: DeckHTTPClient = URLSessionHTTPClient(),
        nowPlaying: NowPlayingMonitor, deckFile: URL?, approvals: DeckApprovals
    ) {
        self.platform = platform
        self.runner = runner
        self.http = http
        self.nowPlaying = nowPlaying
        self.deckFile = deckFile
        self.approvals = approvals
    }

    /// This machine: `~/.config/glance/deck.json` (or `$XDG_CONFIG_HOME`),
    /// approvals under `~/.local/state/glance/`.
    public static func standard() -> DeskServices {
        let runner = HostProcess()
        return DeskServices(
            platform: currentDeskPlatform(), runner: runner, nowPlaying: NowPlayingMonitor.platform(runner: runner),
            deckFile: CockpitConfig.standard().directory.appendingPathComponent("deck.json"),
            approvals: DeckApprovals(file: DeckApprovals.defaultFile))
    }

    /// The services every engine-built page uses. Replace it before the
    /// engine builds pages to point at other files (glanced does for tests).
    public nonisolated(unsafe) static var shared: DeskServices = .standard()
}

/// Sends a key's HTTP request.
public protocol DeckHTTPClient: Sendable {
    /// The status code and body, or an error text.
    func send(_ request: DeckHTTP, timeout: TimeInterval) async -> (status: Int?, body: String, error: String?)
}

public struct URLSessionHTTPClient: DeckHTTPClient {
    public init() {}

    public func send(_ spec: DeckHTTP, timeout: TimeInterval) async -> (status: Int?, body: String, error: String?) {
        guard let url = URL(string: DeckSecrets.expand(spec.url)) else { return (nil, "", "bad URL") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = spec.method
        for (k, v) in spec.headers { request.setValue(DeckSecrets.expand(v), forHTTPHeaderField: k) }
        if let body = spec.body {
            request.httpBody = Data(DeckSecrets.expand(body).utf8)
            if spec.json, spec.headers.keys.allSatisfy({ $0.lowercased() != "content-type" }) {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        #if os(Windows)
        // There a request is timed by its session's limit (60 s by default),
        // and a refused connection is only noticed when that runs out: a
        // session like the shared one, with this key's limit.
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        #else
        let session = URLSession.shared
        #endif
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            return (status, String(decoding: data.prefix(64 * 1024), as: UTF8.self), nil)
        } catch {
            let ns = error as NSError
            if ns.code == NSURLErrorTimedOut { return (nil, "", "timed out") }
            if ns.code == NSURLErrorCannotConnectToHost || ns.code == NSURLErrorCannotFindHost { return (nil, "", "cannot reach \(url.host ?? "host")") }
            return (nil, "", ns.localizedDescription)
        }
    }
}

/// `${NAME}` and `${env:NAME}` take an environment variable, `${file:path}`
/// a file's trimmed contents: tokens for home-automation hubs stay out of
/// the deck file (and out of the approval text).
public enum DeckSecrets {
    public static func expand(_ text: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        guard text.contains("${") else { return text }
        var out = ""
        var rest = Substring(text)
        while let open = rest.range(of: "${") {
            out += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].firstIndex(of: "}") else {
                out += rest[open.lowerBound...]
                return out
            }
            let name = String(rest[open.upperBound..<close])
            if name.hasPrefix("file:") {
                let path = (String(name.dropFirst(5)) as NSString).expandingTildeInPath
                out += (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            } else {
                out += environment[name.hasPrefix("env:") ? String(name.dropFirst(4)) : name] ?? ""
            }
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }
}
