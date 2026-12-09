import Foundation
import GlanceCore

/// One window of a subscription plan's limit: Claude Code's 5-hour and
/// weekly windows, Codex's primary and secondary window.
///
/// The numbers come from the agents' own documented interfaces (Claude
/// Code's status line, Codex's app-server); Glance reads no sign-in token
/// and calls no usage endpoint itself. See `docs/agents.md`.
public struct LimitWindow: Codable, Equatable, Sendable {
    /// The agent's name for the window: `five_hour`, `seven_day`, `primary`,
    /// `secondary`. Windows are merged by it.
    public var name: String
    /// Percent of the window used, 0 to 100 (an agent may report more).
    public var usedPercent: Double
    /// Unix seconds when the window resets; nil when the agent does not say.
    public var resetsAt: Double?
    /// The window's length in minutes; nil when the agent does not say and
    /// the name does not tell.
    public var windowMinutes: Double?

    public init(name: String, usedPercent: Double, resetsAt: Double? = nil, windowMinutes: Double? = nil) {
        self.name = name
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
    }

    /// The length in minutes: what the agent said, else what the name means
    /// (Claude Code documents its windows as five hours and seven days).
    public var minutes: Double? {
        if let windowMinutes, windowMinutes > 0 { return windowMinutes }
        switch name {
        case "five_hour": return 300
        case "seven_day": return 7 * 1440
        default: return nil
        }
    }

    /// A caption that reads well in caps: `5 HOURS`, `WEEK`, `30 DAYS`.
    public var label: String {
        guard let minutes else { return name.replacingOccurrences(of: "_", with: " ").uppercased() }
        let m = Int(minutes.rounded())
        switch m {
        case 7 * 1440: return "WEEK"
        case 1440: return "DAY"
        case 60: return "HOUR"
        default: break
        }
        if m % 1440 == 0 { return "\(m / 1440) DAYS" }
        if m % 60 == 0 { return "\(m / 60) HOURS" }
        return "\(m) MIN"
    }

    /// True once the reset time has passed: the numbers are from a window
    /// that is over, so the new one starts empty.
    public func isReset(at now: Date) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now.timeIntervalSince1970
    }

    /// Percent used as it stands at `now`: 0 after the window's reset.
    public func used(at now: Date) -> Double {
        isReset(at: now) ? 0 : max(0, usedPercent)
    }

    /// Seconds until the reset; nil when unknown or passed.
    public func remaining(at now: Date) -> TimeInterval? {
        guard let resetsAt, resetsAt > now.timeIntervalSince1970 else { return nil }
        return resetsAt - now.timeIntervalSince1970
    }

    /// The share of the window that has passed, 0...1: where steady use
    /// would stand now. Nil without a reset time or a length.
    public func pace(at now: Date) -> Double? {
        guard let left = remaining(at: now), let minutes, minutes > 0 else { return nil }
        return max(0, min(1, 1 - left / (minutes * 60)))
    }
}

/// The limits of one agent's plan, as last reported.
public struct PlanLimits: Codable, Equatable, Sendable {
    /// Shortest window first.
    public var windows: [LimitWindow]
    /// When the newest numbers arrived.
    public var receivedAt: Date
    /// The plan's name when the agent gives one (Codex: `plus`, `pro`).
    public var plan: String?

    public init(windows: [LimitWindow], receivedAt: Date, plan: String? = nil) {
        self.windows = PlanLimits.ordered(windows)
        self.receivedAt = receivedAt
        self.plan = plan
    }

    /// Numbers older than this are shown with the time they are from: the
    /// Claude Code numbers only arrive while a session is open.
    public static let staleAfter: TimeInterval = 10 * 60

    public func isStale(at now: Date) -> Bool { now.timeIntervalSince(receivedAt) > PlanLimits.staleAfter }

    /// Two reset times this close are the same window.
    static let sameWindow: Double = 90

    /// These limits with a report's windows folded in.
    ///
    /// Several sessions of one agent report the same account, each with the
    /// numbers of its own last answer from the service, so an idle session
    /// can send older numbers after a busy one sent newer. Within one window
    /// (the same reset time) use only grows, so the higher number is the
    /// newer one. A later reset time is a new window and replaces the old; a
    /// window that was already over when it was reported never replaces a
    /// current one. Windows the report does not carry are kept.
    public func merging(_ incoming: [LimitWindow], at: Date, plan: String? = nil) -> PlanLimits {
        var byName: [String: LimitWindow] = [:]
        for w in windows { byName[w.name] = w }
        // A report that only repeats numbers lower than the ones held does
        // not make those fresh.
        var fresh = false
        for var w in incoming where !w.name.isEmpty && w.usedPercent.isFinite {
            w.usedPercent = max(0, w.usedPercent)
            if let old = byName[w.name] {
                if w.windowMinutes == nil { w.windowMinutes = old.windowMinutes }
                if let a = old.resetsAt, let b = w.resetsAt {
                    if abs(a - b) <= PlanLimits.sameWindow {
                        guard w.usedPercent >= old.usedPercent else { continue }
                    } else if b < a, b <= at.timeIntervalSince1970 {
                        continue  // a window that is over, reported late
                    }
                }
            }
            byName[w.name] = w
            fresh = true
        }
        return PlanLimits(windows: Array(byName.values), receivedAt: fresh ? max(receivedAt, at) : receivedAt, plan: plan ?? self.plan)
    }

    static func ordered(_ windows: [LimitWindow]) -> [LimitWindow] {
        windows.sorted { a, b in
            let x = a.minutes ?? .infinity, y = b.minutes ?? .infinity
            return x != y ? x < y : a.name < b.name
        }
    }
}

extension CockpitState {
    /// Folds a report's limit windows into what is known for `kind`. Reports
    /// from before the stored numbers were received are ignored.
    public mutating func mergeLimits(_ windows: [LimitWindow], for kind: AgentKind, at: Date, plan: String? = nil) {
        guard !windows.isEmpty else { return }
        if let old = limits[kind] {
            guard at >= old.receivedAt else { return }
            limits[kind] = old.merging(windows, at: at, plan: plan)
        } else {
            limits[kind] = PlanLimits(windows: [], receivedAt: at, plan: plan).merging(windows, at: at, plan: plan)
        }
    }

    /// The agents with limits to show, Claude Code first, then Codex, then
    /// the rest by name.
    public var limitKinds: [AgentKind] {
        limits.keys.filter { !(limits[$0]?.windows.isEmpty ?? true) }.sorted { a, b in
            func rank(_ k: AgentKind) -> Int { k == .claude ? 0 : (k == .codex ? 1 : 2) }
            return rank(a) != rank(b) ? rank(a) < rank(b) : a.rawValue < b.rawValue
        }
    }
}

/// The last limits on disk, so a restarted engine shows them as stale
/// instead of empty. One small JSON file in Glance's state folder; it holds
/// percentages and reset times, nothing that identifies an account.
public enum PlanLimitsFile {
    /// `$XDG_STATE_HOME/glance/limits.json` (`~/.local/state/glance/`).
    public static var defaultURL: URL {
        let env = ProcessInfo.processInfo.environment
        #if os(Windows)
        return WindowsFolders.state(env).appendingPathComponent("limits.json")
        #else
        let base = env["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state")
        return base.appendingPathComponent("glance/limits.json")
        #endif
    }

    struct Stored: Codable {
        var version = 1
        var agents: [String: PlanLimits]
    }

    /// What the file holds; empty when it is missing or unreadable.
    public static func load(_ url: URL) -> [AgentKind: PlanLimits] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let stored = try? decoder.decode(Stored.self, from: data) else { return [:] }
        var out: [AgentKind: PlanLimits] = [:]
        for (key, value) in stored.agents where !value.windows.isEmpty {
            out[AgentKind(key)] = PlanLimits(windows: value.windows, receivedAt: value.receivedAt, plan: value.plan)
        }
        return out
    }

    /// Writes the file atomically, creating its folder.
    public static func save(_ limits: [AgentKind: PlanLimits], to url: URL) throws {
        var agents: [String: PlanLimits] = [:]
        for (kind, value) in limits { agents[kind.rawValue] = value }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(Stored(agents: agents)).write(to: url, options: .atomic)
    }
}
