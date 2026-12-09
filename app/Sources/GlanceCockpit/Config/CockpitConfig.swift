import Foundation
import GlanceCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A remote OpenCode server, from `hosts.json`.
public struct HostConfig: Codable, Equatable, Sendable, Identifiable {
    /// Short stable id, used in session refs and preset `host` fields.
    public var id: String
    /// Display name; defaults to the id.
    public var name: String?
    /// Base URL, e.g. `http://192.168.1.20:49374`.
    public var url: String
    /// Server password or a paired token (both go in as the Basic password).
    public var password: String?
    /// When a paired token stops working.
    public var expiresAt: Date?
    /// Set to false to keep a host in the file without connecting to it.
    public var enabled: Bool?

    public init(id: String, name: String? = nil, url: String, password: String? = nil, expiresAt: Date? = nil, enabled: Bool? = nil) {
        self.id = id
        self.name = name
        self.url = url
        self.password = password
        self.expiresAt = expiresAt
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case id, name, url, password, token, expiresAt, enabled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        let fallback = URL(string: url)?.host ?? url
        id = (try? c.decode(String.self, forKey: .id)) ?? fallback
        name = try? c.decode(String.self, forKey: .name)
        password = (try? c.decode(String.self, forKey: .password)) ?? (try? c.decode(String.self, forKey: .token))
        if let seconds = try? c.decode(Double.self, forKey: .expiresAt) {
            expiresAt = Date(timeIntervalSince1970: seconds)
        } else if let text = try? c.decode(String.self, forKey: .expiresAt) {
            expiresAt = ISO8601DateFormatter().date(from: text)
        }
        enabled = try? c.decode(Bool.self, forKey: .enabled)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(url, forKey: .url)
        try c.encodeIfPresent(password, forKey: .password)
        if let expiresAt { try c.encode(ISO8601DateFormatter().string(from: expiresAt), forKey: .expiresAt) }
        try c.encodeIfPresent(enabled, forKey: .enabled)
    }

    public var displayName: String { name ?? id }
    public var isEnabled: Bool { enabled ?? true }
}

/// A one-touch way to start an agent, from `presets.json`.
public struct Preset: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    /// Host id; `local` (the default) is this machine's server.
    public var host: String
    /// Absolute project directory on that host.
    public var directory: String
    public var agent: String?
    /// `provider/model`, e.g. `anthropic/claude-sonnet-5.5`.
    public var model: String?
    /// First message; without one the session is created and left idle.
    public var prompt: String?
    /// Session title; defaults to the preset name.
    public var title: String?

    public var id: String { name }

    public init(name: String, host: String = "local", directory: String, agent: String? = nil, model: String? = nil, prompt: String? = nil, title: String? = nil) {
        self.name = name
        self.host = host
        self.directory = directory
        self.agent = agent
        self.model = model
        self.prompt = prompt
        self.title = title
    }

    enum CodingKeys: String, CodingKey { case name, host, directory, agent, model, prompt, title }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        host = (try? c.decode(String.self, forKey: .host)) ?? "local"
        directory = try c.decode(String.self, forKey: .directory)
        agent = try? c.decode(String.self, forKey: .agent)
        if let text = try? c.decode(String.self, forKey: .model) {
            model = text
        } else if let ref = try? c.decode(ModelRef.self, forKey: .model) {
            model = ref.qualified
        }
        prompt = try? c.decode(String.self, forKey: .prompt)
        title = try? c.decode(String.self, forKey: .title)
    }

    public var modelRef: ModelRef? { model.flatMap(ModelRef.init(qualified:)) }
}

/// A canned prompt for a quick-reply button, from `replies.json`.
public struct QuickReply: Codable, Equatable, Sendable, Identifiable {
    /// Button text; defaults to the prompt text.
    public var label: String
    public var text: String
    /// `steer` (default) interjects now; `queue` waits for the run to end.
    public var delivery: PromptDelivery

    public var id: String { label }

    public init(_ label: String, text: String? = nil, delivery: PromptDelivery = .steer) {
        self.label = label
        self.text = text ?? label
        self.delivery = delivery
    }

    enum CodingKeys: String, CodingKey { case label, text, delivery }

    public init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self.init(text)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let text = try c.decode(String.self, forKey: .text)
        self.init(
            (try? c.decode(String.self, forKey: .label)) ?? text, text: text,
            delivery: (try? c.decode(PromptDelivery.self, forKey: .delivery)) ?? .steer)
    }

    public static let defaults: [QuickReply] = [
        QuickReply("Continue", text: "continue"),
        QuickReply("Run the tests", text: "run the tests"),
        QuickReply("Commit it", text: "commit it"),
        QuickReply("Looks good", text: "looks good, carry on"),
        QuickReply("Explain", text: "explain what you just did in two sentences"),
        QuickReply("Undo that", text: "undo your last change"),
        QuickReply("Wrap up", text: "wrap up: summarise what changed and what is left", delivery: .queue),
    ]
}

/// The files under `~/.config/glance/` (or `$XDG_CONFIG_HOME/glance/`).
/// Every loader is forgiving: a missing file gives defaults, a broken file
/// throws a readable error from the `load*` variants and is ignored by the
/// plain accessors.
public struct CockpitConfig: Sendable {
    public var directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static func standard(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> CockpitConfig {
        #if os(Windows)
        // `%LOCALAPPDATA%\Glance`; in `home` when the environment has none.
        if let local = environment["LOCALAPPDATA"], !local.isEmpty { return CockpitConfig(directory: WindowsFolders.config(environment)) }
        return CockpitConfig(directory: home.appendingPathComponent("AppData/Local/Glance", isDirectory: true))
        #else
        if let config = environment["XDG_CONFIG_HOME"], !config.isEmpty {
            return CockpitConfig(directory: URL(fileURLWithPath: config).appendingPathComponent("glance"))
        }
        return CockpitConfig(directory: home.appendingPathComponent(".config/glance"))
        #endif
    }

    public var hostsFile: URL { directory.appendingPathComponent("hosts.json") }
    public var presetsFile: URL { directory.appendingPathComponent("presets.json") }
    public var repliesFile: URL { directory.appendingPathComponent("replies.json") }

    private struct HostsDocument: Codable { var hosts: [HostConfig] }
    private struct PresetsDocument: Codable { var presets: [Preset] }
    private struct RepliesDocument: Codable { var replies: [QuickReply] }

    public func loadHosts() throws -> [HostConfig] {
        try load(hostsFile, wrap: HostsDocument.init(hosts:))?.hosts ?? []
    }

    public func loadPresets() throws -> [Preset] {
        try load(presetsFile, wrap: PresetsDocument.init(presets:))?.presets ?? []
    }

    /// Replies from the file, or the defaults when there is no file.
    public func loadReplies() throws -> [QuickReply] {
        try load(repliesFile, wrap: RepliesDocument.init(replies:))?.replies ?? QuickReply.defaults
    }

    public var hosts: [HostConfig] { (try? loadHosts()) ?? [] }
    public var presets: [Preset] { (try? loadPresets()) ?? [] }
    public var replies: [QuickReply] { (try? loadReplies()) ?? QuickReply.defaults }

    /// Adds or replaces a host (matched by id) and writes the file with
    /// owner-only permissions, since it holds passwords.
    public func saveHost(_ host: HostConfig) throws {
        var hosts = (try? loadHosts()) ?? []
        if let index = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[index] = host
        } else {
            hosts.append(host)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try CockpitConfig.writePrivately(try encoder.encode(HostsDocument(hosts: hosts)), to: hostsFile)
    }

    /// Writes `data` atomically through a temporary file that is created
    /// 0600, so the passwords are never readable by others, not even for
    /// the moment between writing and a later chmod.
    static func writePrivately(_ data: Data, to file: URL) throws {
        #if os(Windows)
        // The folder is in the user's profile, which only the user can read;
        // an atomic write replaces the file in one step.
        try data.write(to: file, options: .atomic)
        #else
        let temp = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).\(getpid()).\(UInt32.random(in: 0...UInt32.max)).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: temp.path]) }
        let ok = data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        let synced = fsync(fd) == 0
        close(fd)
        guard ok, synced, rename(temp.path, file.path) == 0 else {
            unlink(temp.path)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
        }
        #endif
    }

    /// Accepts `{"<key>": [...]}` or a bare array.
    private func load<D: Decodable, L: Decodable>(_ file: URL, wrap: (L) -> D) throws -> D? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        do {
            return try JSONDecoder().decode(D.self, from: data)
        } catch {
            if let items = try? JSONDecoder().decode(L.self, from: data) { return wrap(items) }
            throw CockpitConfigError.invalid(file: file.path, reason: Self.reason(error))
        }
    }

    static func reason(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, let context):
            return "missing \"\(key.stringValue)\" at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            return "wrong type at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
        case DecodingError.dataCorrupted(let context):
            return context.debugDescription
        default:
            return String(describing: error)
        }
    }
}

public enum CockpitConfigError: Error, CustomStringConvertible, Equatable {
    case invalid(file: String, reason: String)

    public var description: String {
        switch self {
        case .invalid(let file, let reason): return "cannot read \(file): \(reason)"
        }
    }
}

/// Turns a pairing code from another machine into a stored host.
public enum HostPairing {
    /// Redeems `code` at `url`, then saves the host with the token as its
    /// password. Tokens look like `<unix expiry>.<secret>`; the expiry is
    /// read from the prefix when present.
    @discardableResult
    public static func pair(
        url: String, code: String, id: String? = nil, name: String? = nil, config: CockpitConfig = .standard(),
        session: URLSession = .shared
    ) async throws -> HostConfig {
        guard let base = URL(string: url), base.scheme != nil, base.host != nil else { throw OpenCodeError.badURL(url) }
        let token = try await OpenCodeClient.redeemPairingCode(code, at: base, session: session)
        let host = HostConfig(
            id: id ?? base.host ?? url, name: name, url: url, password: token, expiresAt: tokenExpiry(token))
        try config.saveHost(host)
        return host
    }

    /// `1799261011.secret` -> 2027-01-06.
    public static func tokenExpiry(_ token: String) -> Date? {
        guard let dot = token.firstIndex(of: "."), let seconds = Double(token[..<dot]), seconds > 1_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
