import Foundation

/// A session on one host. Session ids are only unique per server.
public struct SessionRef: Hashable, Codable, Sendable, CustomStringConvertible {
    public var host: String
    public var id: String

    public init(host: String, id: String) {
        self.host = host
        self.id = id
    }

    public var description: String { "\(host)/\(id)" }
}

/// The one status a session shows, most urgent first.
public enum SessionStatus: String, Codable, Sendable, CaseIterable, Comparable {
    /// A permission request or question is waiting on the user.
    case needsYou
    case running
    /// Running, but the provider failed and a retry is scheduled.
    case retrying
    /// The last run failed.
    case failed
    /// The last run finished successfully; the agent is waiting for more.
    case done
    /// Never ran, or was interrupted.
    case idle

    /// Short uppercase label for the HUD.
    public var label: String {
        switch self {
        case .needsYou: return "NEEDS YOU"
        case .running: return "RUNNING"
        case .retrying: return "RETRYING"
        case .failed: return "FAILED"
        case .done: return "DONE"
        case .idle: return "IDLE"
        }
    }

    public var isActive: Bool { self == .running || self == .retrying }

    var rank: Int {
        switch self {
        case .needsYou: return 0
        case .running, .retrying: return 1
        default: return 2
        }
    }

    public static func < (a: SessionStatus, b: SessionStatus) -> Bool {
        (SessionStatus.allCases.firstIndex(of: a) ?? 0) < (SessionStatus.allCases.firstIndex(of: b) ?? 0)
    }
}

/// How the last run ended.
public enum RunOutcome: String, Codable, Sendable {
    case succeeded, failed, interrupted
}

/// What a running session is doing at this moment.
public enum SessionPhase: String, Codable, Sendable {
    case idle
    /// Waiting for the model's first token.
    case starting
    case thinking
    case writing
    case tool
    case compacting
}

/// The tool a session is running (or preparing to run).
public struct ToolActivity: Equatable, Sendable {
    public var callID: String
    /// Server tool name: `shell`, `read`, `edit`, `subagent`, ...
    public var name: String
    /// Short human summary of the arguments, e.g. `npm test`. Empty while
    /// the model is still writing the arguments.
    public var summary: String
    public var startedAt: Date
    /// True once the tool actually runs (arguments complete).
    public var called: Bool

    public init(callID: String, name: String, summary: String = "", startedAt: Date, called: Bool = false) {
        self.callID = callID
        self.name = name
        self.summary = summary
        self.startedAt = startedAt
        self.called = called
    }

    /// `name: summary`, e.g. `shell: npm test`.
    public var line: String { summary.isEmpty ? name : "\(name): \(summary)" }
}

/// One line of the small terminal-style view of a session.
public struct TranscriptLine: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        /// What the user (or Glance) sent.
        case user
        /// Assistant text; grows while it streams.
        case text
        case reasoning
        /// A tool call that has not finished.
        case tool
        case toolDone
        case toolFailed
        case error
        /// Run boundaries and other notes.
        case note
    }

    /// Stable key, so a streaming line updates in place.
    public var id: String
    public var kind: Kind
    public var text: String
    public var at: Date

    public init(id: String, kind: Kind, text: String, at: Date) {
        self.id = id
        self.kind = kind
        self.text = text
        self.at = at
    }
}

public struct RetryInfo: Equatable, Sendable {
    public var attempt: Int
    public var message: String
    /// When the next attempt fires.
    public var at: Date?
}

/// A permission request, ready for a 320x240 card.
public struct PendingPermission: Equatable, Sendable, Identifiable {
    public var id: String
    public var session: SessionRef
    /// Raw action from the server: `shell`, `edit`, `webfetch`, ...
    public var action: String
    public var resources: [String]
    /// Short uppercase-friendly headline, e.g. "Run command".
    public var title: String
    /// The thing to approve, e.g. `git push origin main`.
    public var detail: String
    /// Patterns that "always" would save.
    public var savePatterns: [String]
    /// Extra explanation from the server, if any.
    public var message: String?
    public var toolCallID: String?
    public var askedAt: Date
    /// When the board stops offering it (the agent then asks in its own
    /// terminal). Nil: until answered.
    public var expiresAt: Date?

    /// The answers offered, in display order.
    public var options: [PermissionDecision] = [.once, .always, .reject]

    public init(request: PermissionRequest, host: String, askedAt: Date) {
        id = request.id
        session = SessionRef(host: host, id: request.sessionID)
        action = request.action
        resources = request.resources
        title = PermissionText.title(for: request.action)
        detail = PermissionText.detail(request)
        savePatterns = request.save ?? []
        message = request.message
        toolCallID = request.source?.id
        self.askedAt = askedAt
    }

    /// A request that did not come from an OpenCode server (hooks, the
    /// generic API). `action` is the tool name as the agent calls it.
    public init(
        id: String, session: SessionRef, action: String, title: String? = nil, detail: String, savePatterns: [String] = [],
        message: String? = nil, toolCallID: String? = nil, askedAt: Date, options: [PermissionDecision] = [.once, .reject]
    ) {
        self.id = id
        self.session = session
        self.action = action
        resources = detail.isEmpty ? [] : [detail]
        self.title = title ?? PermissionText.title(for: action)
        self.detail = detail.isEmpty ? (message ?? action) : detail
        self.savePatterns = savePatterns
        self.message = message
        self.toolCallID = toolCallID
        self.askedAt = askedAt
        self.options = options
    }
}

/// A question (or other form) waiting for an answer.
public struct PendingQuestion: Equatable, Sendable, Identifiable {
    public var id: String
    public var session: SessionRef
    /// Form title from the server ("Questions" for the question tool).
    public var title: String
    /// `question` for the question tool; other kinds are generic forms.
    public var kind: String?
    /// Visible fields, one per question.
    public var fields: [FormField]
    public var toolCallID: String?
    public var askedAt: Date
    /// When the board stops offering it. Nil: until answered.
    public var expiresAt: Date?

    public init(form: FormInfo, host: String, askedAt: Date) {
        id = form.id
        session = SessionRef(host: host, id: form.sessionID)
        title = form.title ?? "Question"
        kind = form.kind
        fields = form.fields.filter { $0.hidden != true }
        toolCallID = form.toolCallID
        self.askedAt = askedAt
    }

    /// A question that did not come from an OpenCode server.
    public init(id: String, session: SessionRef, title: String, fields: [FormField], askedAt: Date) {
        self.id = id
        self.session = session
        self.title = title
        kind = "question"
        self.fields = fields
        toolCallID = nil
        self.askedAt = askedAt
    }

    public var isQuestion: Bool { kind == "question" }
    /// The first question's text, for one-line previews.
    public var headline: String { fields.first.map { $0.prompt } ?? title }
}

extension FormField {
    /// Short header ("Test runner"), falling back to the key.
    public var header: String { title ?? key }
    /// The full question text.
    public var prompt: String { description ?? title ?? key }
    public var allowsMultiple: Bool { type == "multiselect" }
    public var allowsCustom: Bool { custom == true || (options?.isEmpty ?? true) }
}

/// Anything waiting on the user.
public enum AttentionItem: Equatable, Sendable, Identifiable {
    case permission(PendingPermission)
    case question(PendingQuestion)

    public var id: String {
        switch self {
        case .permission(let p): return p.id
        case .question(let q): return q.id
        }
    }

    public var session: SessionRef {
        switch self {
        case .permission(let p): return p.session
        case .question(let q): return q.session
        }
    }

    public var askedAt: Date {
        switch self {
        case .permission(let p): return p.askedAt
        case .question(let q): return q.askedAt
        }
    }
}

/// Everything the cockpit knows about one session.
public struct CockpitSession: Equatable, Sendable, Identifiable {
    public var ref: SessionRef
    public var id: SessionRef { ref }
    public var host: String { ref.host }
    public var directory: String?
    public var projectID: String?
    public var title: String?
    public var agent: String?
    public var model: ModelRef?
    public var parentID: String?

    /// Which coding agent this is. Everything that is not OpenCode reports
    /// itself through hooks or the generic API.
    public var kind: AgentKind = .openCode
    /// What the board may do with it; pages show only these actions.
    public var capabilities: SessionCapabilities = .openCode
    /// The computer it runs on, when that is not this one.
    public var machine: String?
    /// The agent's process, for noticing that it went away.
    public var processID: Int32?
    /// Waiting on the user somewhere the board cannot answer (the terminal),
    /// e.g. "permission in the terminal". Shows as NEEDS YOU without a prompt.
    public var waitingFor: String?
    /// The session's process exited or it reported its end.
    public var ended = false
    /// The app the agent runs inside, when that is not its own terminal:
    /// `T3 Code` for a thread there. The agent itself stays in `kind`.
    public var via: String?
    /// The T3 Code thread this is, so a session that arrives both through
    /// the agent's hooks and from T3 shows once.
    public var t3Thread: String?

    /// The server reports it executing.
    public var isRunning = false
    public var outcome: RunOutcome?
    /// Message of the last failure, kept until the next run starts.
    public var lastError: String?
    public var retry: RetryInfo?
    public var phase: SessionPhase = .idle
    public var tool: ToolActivity?
    /// Tail of the latest assistant text (at most `CockpitLimits.textTail` characters).
    public var textTail = ""
    /// Recent lines for a terminal-style view, oldest first.
    public var transcript: [TranscriptLine] = []

    public var cost: Double = 0
    public var tokens = TokenUsage()
    /// Percent of the context window in use, when the agent reports it.
    public var contextPercent: Double?
    /// Estimated output tokens per bucket, for a throughput sparkline.
    public var tokenRate = RateSeries.tokenRate()

    public var permissions: [PendingPermission] = []
    public var questions: [PendingQuestion] = []
    /// Prompts waiting in the session inbox.
    public var queuedPrompts = 0

    public var createdAt: Date
    /// Last time anything happened; drives "recent" ordering.
    public var updatedAt: Date
    public var runStartedAt: Date?
    public var runEndedAt: Date?
    /// Known only from an event so far; details still to be fetched.
    public var isPlaceholder = false

    /// Output tokens estimated from streamed text in the current step, so
    /// `step.ended` can add only what streaming did not already count.
    var stepEstimate: Double = 0
    /// Tool names by call id: `tool.called` does not repeat the name.
    var toolNames: [String: String] = [:]
    /// Whether `cost` is the server's real total (so increases are spend).
    var usageKnown = false
    /// Inbox ids not yet delivered, with their delivery mode.
    var pendingInbox: [String: String] = [:]
    /// Hook sessions: recently finished tool calls, so a late "tool started"
    /// report does not bring a finished one back.
    var finishedTools: [String] = []
    /// Hook sessions: model message ids already counted, oldest first.
    var usageSeen: Set<String> = []
    var usageOrder: [String] = []

    public init(ref: SessionRef, createdAt: Date, updatedAt: Date? = nil) {
        self.ref = ref
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    public var status: SessionStatus {
        if !permissions.isEmpty || !questions.isEmpty || waitingFor != nil { return .needsYou }
        if isRunning { return retry == nil ? .running : .retrying }
        switch outcome {
        case .failed: return .failed
        case .succeeded: return .done
        case .interrupted, nil: return .idle
        }
    }

    public var needsYou: Bool { status == .needsYou }

    /// Last path component of the working directory.
    public var projectName: String {
        guard let directory, !directory.isEmpty else { return "?" }
        // A session on a Windows machine reports `C:\code\orbit`.
        if !directory.contains("/"), directory.contains("\\"), let last = directory.split(separator: "\\").last { return String(last) }
        let name = URL(fileURLWithPath: directory).lastPathComponent
        return name.isEmpty ? directory : name
    }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return isPlaceholder ? "…" : "Untitled"
    }

    /// One line saying what it is doing right now, e.g. `shell: npm test`.
    public var activityLine: String {
        if let permission = permissions.first { return "wants to \(permission.title.lowercased()): \(permission.detail)" }
        if let question = questions.first { return "asks: \(question.headline)" }
        if let waitingFor { return "waiting: \(waitingFor)" }
        if ended { return "ended" }
        if isRunning {
            if let retry {
                return "retry #\(retry.attempt): \(retry.message)"
            }
            switch phase {
            case .tool: return tool?.line ?? "running a tool"
            case .thinking: return "thinking"
            case .writing: return "writing"
            case .compacting: return "compacting context"
            case .starting, .idle: return tool?.line ?? "working"
            }
        }
        switch status {
        case .failed: return lastError.map { "failed: \($0)" } ?? "failed"
        case .done: return "done"
        default: return outcome == .interrupted ? "interrupted" : "idle"
        }
    }

    /// Tokens per second over the last few seconds (estimated while streaming).
    public func currentTokenRate(at now: Date) -> Double { tokenRate.recentRate(at: now, over: 6) }

    /// How long the current run has lasted.
    public func runDuration(at now: Date) -> TimeInterval? {
        guard isRunning, let runStartedAt else { return nil }
        return max(0, now.timeIntervalSince(runStartedAt))
    }
}

/// Connection state of a host, as shown in the UI.
public enum HostConnection: Equatable, Sendable {
    case connecting
    case live
    case authFailed(String)
    case unreachable(String)
    /// Not started, or turned off.
    case offline

    public var label: String {
        switch self {
        case .connecting: return "CONNECTING"
        case .live: return "LIVE"
        case .authFailed: return "AUTH FAILED"
        case .unreachable: return "UNREACHABLE"
        case .offline: return "OFFLINE"
        }
    }

    public var isLive: Bool { self == .live }

    public var detail: String? {
        switch self {
        case .authFailed(let reason), .unreachable(let reason): return reason
        default: return nil
        }
    }
}

public struct HostState: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var url: String?
    public var isLocal: Bool
    public var connection: HostConnection = .offline
    public var serverVersion: String?
    public var lastEventAt: Date?

    public init(id: String, name: String, url: String? = nil, isLocal: Bool = false, connection: HostConnection = .offline) {
        self.id = id
        self.name = name
        self.url = url
        self.isLocal = isLocal
        self.connection = connection
    }
}

public enum CockpitLimits {
    public static var textTail = 1200
    public static var transcriptLines = 40
    public static var sessionsPerHost = 60
}

/// The whole cockpit at one moment. A plain value: copy it, diff it, render it.
public struct CockpitState: Equatable, Sendable {
    public var hosts: [HostState] = []
    public var sessions: [SessionRef: CockpitSession] = [:]
    /// Dollars spent per bucket across all sessions and hosts.
    public var costHistory = RateSeries.costBurn()
    /// Estimated output tokens per bucket across all sessions.
    public var tokenHistory = RateSeries.tokenRate()
    /// Subscription plan limits per agent, as last reported (`PlanLimits`).
    public var limits: [AgentKind: PlanLimits] = [:]
    /// Clock of the last update; sparklines read the series at this time.
    public var now: Date
    /// Increases on every change.
    public var revision = 0

    public init(now: Date = Date()) {
        self.now = now
    }

    public func host(_ id: String) -> HostState? { hosts.first { $0.id == id } }

    public func session(_ ref: SessionRef) -> CockpitSession? { sessions[ref] }

    /// All sessions: needs-you first (longest waiting first), then running
    /// (newest run first), then everything else by recent activity.
    public var orderedSessions: [CockpitSession] {
        sessions.values.sorted(by: CockpitState.displayOrder)
    }

    /// Top-level sessions only, in display order. A parent that has a child
    /// needing attention sorts as if it needed attention itself.
    public var rootSessions: [CockpitSession] {
        let roots = sessions.values.filter { s in
            guard let parent = s.parentID else { return true }
            return sessions[SessionRef(host: s.host, id: parent)] == nil
        }
        return roots.sorted { a, b in
            CockpitState.displayOrder(rollup(a), rollup(b))
        }
    }

    /// The session as its row should look with its children folded in.
    public func rollup(_ session: CockpitSession) -> CockpitSession {
        var result = session
        for child in children(of: session.ref) {
            let folded = rollup(child)
            result.permissions += folded.permissions
            result.questions += folded.questions
            result.waitingFor = result.waitingFor ?? folded.waitingFor
            if folded.isRunning && !result.isRunning {
                result.isRunning = true
                result.runStartedAt = result.runStartedAt ?? folded.runStartedAt
            }
            result.updatedAt = max(result.updatedAt, folded.updatedAt)
        }
        return result
    }

    public func children(of ref: SessionRef) -> [CockpitSession] {
        sessions.values.filter { $0.host == ref.host && $0.parentID == ref.id }.sorted { $0.createdAt < $1.createdAt }
    }

    static func displayOrder(_ a: CockpitSession, _ b: CockpitSession) -> Bool {
        let sa = a.status, sb = b.status
        if sa.rank != sb.rank { return sa.rank < sb.rank }
        switch sa.rank {
        case 0:
            // What the board can answer comes before a wait in a terminal.
            let ra = !a.permissions.isEmpty || !a.questions.isEmpty, rb = !b.permissions.isEmpty || !b.questions.isEmpty
            if ra != rb { return ra }
            let ta = a.attentionSince ?? a.updatedAt, tb = b.attentionSince ?? b.updatedAt
            if ta != tb { return ta < tb }
        case 1:
            let ta = a.runStartedAt ?? a.updatedAt, tb = b.runStartedAt ?? b.updatedAt
            if ta != tb { return ta > tb }
        default:
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
        }
        return a.ref.description < b.ref.description
    }

    /// Every pending permission and question, longest waiting first.
    public var attention: [AttentionItem] {
        var items: [AttentionItem] = []
        for session in sessions.values {
            items += session.permissions.map(AttentionItem.permission)
            items += session.questions.map(AttentionItem.question)
        }
        return items.sorted { $0.askedAt != $1.askedAt ? $0.askedAt < $1.askedAt : $0.id < $1.id }
    }

    /// Number of things waiting on the user (permissions plus questions).
    /// Every pending request, plus each hook session waiting for an answer
    /// in its own terminal (the board cannot answer that one, but it needs you).
    public var attentionCount: Int {
        sessions.values.reduce(0) { total, s in
            let asks = s.permissions.count + s.questions.count
            return total + (asks == 0 && s.waitingFor != nil ? 1 : asks)
        }
    }

    public var pendingPermissions: [PendingPermission] {
        attention.compactMap { if case .permission(let p) = $0 { return p } else { return nil } }
    }

    public var pendingQuestions: [PendingQuestion] {
        attention.compactMap { if case .question(let q) = $0 { return q } else { return nil } }
    }

    public var runningCount: Int { sessions.values.filter(\.isRunning).count }

    /// The agent kinds present. Pages label sessions with their agent only
    /// when there is something to tell apart.
    public var agentKinds: Set<AgentKind> { Set(sessions.values.map(\.kind)) }

    /// True when rows should say which agent each session is.
    public var showsAgentKinds: Bool { agentKinds.contains { $0 != .openCode } }

    public func count(_ status: SessionStatus) -> Int { sessions.values.filter { $0.status == status }.count }

    public var totalCost: Double { sessions.values.reduce(0) { $0 + $1.cost } }

    /// Dollars per hour, one value per minute over the last hour, oldest first.
    public var costBurnPerHour: [Double] { costHistory.perHour(at: now) }

    /// Current spending rate in dollars per hour, averaged over about five
    /// minutes. Use this for a headline number; the last sparkline bucket is
    /// still filling.
    public var costPerHourNow: Double { costHistory.recentRate(at: now, over: 300) * 3600 }

    /// Spend over the last hour.
    public var costLastHour: Double { costHistory.sum(at: now) }

    /// Estimated output tokens per second across all sessions right now.
    public var tokensPerSecondNow: Double { tokenHistory.recentRate(at: now, over: 6) }

    /// Estimated output tokens per second across all sessions, 2 s buckets.
    public var tokensPerSecond: [Double] { tokenHistory.perSecond(at: now) }
}

extension CockpitSession {
    var attentionSince: Date? {
        (permissions.map(\.askedAt) + questions.map(\.askedAt)).min()
    }
}

enum PermissionText {
    static func title(for action: String) -> String {
        switch action {
        case "shell", "bash", "exec_command", "write_stdin": return "Run command"
        case "edit", "write", "patch", "multiedit", "apply_patch", "notebookedit": return "Edit file"
        case "read": return "Read file"
        case "webfetch", "fetch": return "Fetch URL"
        case "websearch": return "Search web"
        case "external_directory": return "Leave project"
        case "subagent", "task", "agent", "spawn_agent": return "Start subagent"
        case "doom_loop": return "Keep looping"
        case "glob", "grep", "list": return "Search files"
        case "skill": return "Use skill"
        default:
            let words = action.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    static func detail(_ request: PermissionRequest) -> String {
        if !request.resources.isEmpty {
            return request.resources.map { ToolSummary.shorten($0, max: 160) }.joined(separator: ", ")
        }
        return request.message ?? request.action
    }
}
