import Foundation

/// Which coding agent a session belongs to. OpenCode sessions come from its
/// server; the others report themselves through hooks or the generic API.
public struct AgentKind: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) { self.rawValue = AgentKind.normalize(rawValue) }
    public init(_ rawValue: String) { self.init(rawValue: rawValue) }

    public static let openCode = AgentKind(rawValue: "opencode")
    public static let claude = AgentKind(rawValue: "claude")
    public static let codex = AgentKind(rawValue: "codex")

    /// Lowercase letters, digits and dashes, at most 24 characters, so a kind
    /// is safe as a host id and in URLs.
    static func normalize(_ raw: String) -> String {
        let lowered = raw.lowercased()
        switch lowered {
        case "claude-code", "claudecode", "claude code": return "claude"
        case "codex-cli", "openai-codex": return "codex"
        case "open-code": return "opencode"
        default: break
        }
        var out = ""
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII {
                out.unicodeScalars.append(scalar)
            } else if !out.isEmpty && !out.hasSuffix("-") {
                out += "-"
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "agent" : String(out.prefix(24))
    }

    /// How people call it: `Claude Code`, `Codex`, `OpenCode`.
    public var displayName: String {
        switch rawValue {
        case "opencode": return "OpenCode"
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    /// The short name painted on portraits and chips (uppercase in the HUD).
    public var tag: String {
        switch rawValue {
        case "opencode": return "OPENCODE"
        case "claude": return "CLAUDE"
        case "codex": return "CODEX"
        default: return String(rawValue.uppercased().prefix(8))
        }
    }

    public var description: String { rawValue }

    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// What the board can do with a session. OpenCode sessions can do all of it;
/// a session that only reports through hooks can do what its hooks allow.
public struct SessionCapabilities: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Permission requests can be answered from the board.
    public static let approve = SessionCapabilities(rawValue: 1 << 0)
    /// Questions can be answered from the board.
    public static let answer = SessionCapabilities(rawValue: 1 << 1)
    /// Messages (quick replies) can be sent to it.
    public static let reply = SessionCapabilities(rawValue: 1 << 2)
    /// A run can be interrupted.
    public static let stop = SessionCapabilities(rawValue: 1 << 3)
    /// It can be brought to the front on the computer (deep link).
    public static let openOnHost = SessionCapabilities(rawValue: 1 << 4)
    /// The agent reports its spend in dollars (otherwise only tokens).
    public static let reportsCost = SessionCapabilities(rawValue: 1 << 5)

    public static let openCode: SessionCapabilities = [.approve, .answer, .reply, .stop, .openOnHost, .reportsCost]
    public static let none: SessionCapabilities = []

    /// Names for the API and logs.
    public var names: [String] {
        var out: [String] = []
        if contains(.approve) { out.append("approve") }
        if contains(.answer) { out.append("answer") }
        if contains(.reply) { out.append("reply") }
        if contains(.stop) { out.append("stop") }
        if contains(.openOnHost) { out.append("open") }
        if contains(.reportsCost) { out.append("cost") }
        return out
    }

    public init(names: [String]) {
        var set: SessionCapabilities = []
        for name in names {
            switch name.lowercased() {
            case "approve", "permission", "permissions": set.insert(.approve)
            case "answer", "question", "questions": set.insert(.answer)
            case "reply": set.insert(.reply)
            case "stop": set.insert(.stop)
            case "open": set.insert(.openOnHost)
            case "cost": set.insert(.reportsCost)
            default: break
            }
        }
        self = set
    }
}
