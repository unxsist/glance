import Foundation

/// One machine's threads as T3 last reported them.
public struct T3MachineSnapshot: Equatable, Sendable {
    public var environmentID: String
    /// The name T3 shows for the machine.
    public var label: String
    /// Reached through a link of the server Glance talks to, not directly.
    public var isLinked: Bool
    public var reachable: Bool
    public var threads: [T3Thread]
    public var projects: [String: T3Project]
    /// What each thread does now, by thread id. Missing: not read yet.
    public var details: [String: T3ThreadDetail]
    /// Which agent each provider instance runs, by instance id.
    public var drivers: [String: String]

    public init(
        environmentID: String, label: String, isLinked: Bool = false, reachable: Bool = true, threads: [T3Thread] = [],
        projects: [String: T3Project] = [:], details: [String: T3ThreadDetail] = [:], drivers: [String: String] = [:]
    ) {
        self.environmentID = environmentID
        self.label = label
        self.isLinked = isLinked
        self.reachable = reachable
        self.threads = threads
        self.projects = projects
        self.details = details
        self.drivers = drivers
    }
}

/// The pure part of the T3 Code source: threads in, cockpit sessions out.
/// `T3Source` does the reading and the timing.
public enum T3Reducer {
    /// How the app is called on the board and in the API.
    public static let appName = "T3 Code"
    /// The store host of this computer's T3 server. A server Glance is
    /// pointed at by address gets `t3code-<address>`.
    public static let localHost = "t3code"

    /// True for a store host that belongs to the T3 source.
    public static func isOwnHost(_ id: String) -> Bool { id == localHost || id.hasPrefix(localHost + "-") }

    /// An agent's own hooks report `thread`: drop the copy this source made
    /// of it, so it does not show twice until the next poll.
    static func claim(thread: String, in state: inout CockpitState) {
        for ref in state.sessions.keys where ref.id == thread && isOwnHost(ref.host) { state.sessions[ref] = nil }
    }

    /// The agent behind a provider instance. T3 names the default instance
    /// of a driver after the driver (`claudeAgent`, `codex`, `opencode`,
    /// `cursor`, ...); for instances the user named, `drivers` knows.
    public static func kind(providerInstance: String?, drivers: [String: String]) -> AgentKind {
        let name = (providerInstance.flatMap { drivers[$0] } ?? providerInstance ?? "agent").lowercased()
        if name.contains("claude") { return .claude }
        if name.contains("codex") { return .codex }
        if name.contains("opencode") { return .openCode }
        return AgentKind(name)
    }

    /// What the board says a thread waits for, or nil when it does not.
    /// The board cannot answer T3's requests (see `docs/t3.md`), so the
    /// text says where to: `approve in T3 Code: npm publish`.
    public static func waitingText(_ thread: T3Thread, _ detail: T3ThreadDetail?) -> String? {
        guard let detail else {
            // Not read yet: `waiting` alone means it is blocked on the user.
            return thread.status == "waiting" ? "answer in \(appName)" : nil
        }
        guard detail.pendingRequests > 0 else { return nil }
        if let question = detail.questions.first {
            let text = question.header.flatMap { $0.isEmpty ? nil : $0 } ?? question.question
            return "answer in \(appName): " + ToolSummary.shorten(firstLine(text), max: 80)
        }
        let request = detail.items.last { $0.isOpen && ($0.type.contains("approval") || $0.type.contains("request")) }
        let what = [request?.title, request?.text].compactMap { $0 }.map { firstLine($0) }.first { !$0.isEmpty }
        let verb = request?.type.contains("approval") == false ? "answer" : "approve"
        return what.map { "\(verb) in \(appName): " + ToolSummary.shorten($0, max: 80) } ?? "\(verb) in \(appName)"
    }

    private static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    static let toolTypes: [String: String] = [
        "command_execution": "bash", "file_change": "edit", "file_search": "grep", "web_search": "websearch",
        "dynamic_tool": "tool", "subagent": "task", "todo_list": "todo",
    ]

    private static func summary(_ item: T3Item) -> String {
        let text = [item.title, item.text].compactMap { $0 }.map { firstLine($0) }.first { !$0.isEmpty } ?? ""
        return ToolSummary.shorten(text, max: 80)
    }

    /// The cockpit session for one thread.
    public static func session(
        _ thread: T3Thread, machine: T3MachineSnapshot, host: String, isLocalServer: Bool, previous: CockpitSession? = nil, now: Date
    ) -> CockpitSession {
        let detail = machine.details[thread.id]
        let updated = thread.updatedAt ?? previous?.updatedAt ?? now
        var s = CockpitSession(ref: SessionRef(host: host, id: thread.id), createdAt: thread.createdAt ?? previous?.createdAt ?? updated, updatedAt: updated)
        s.kind = kind(providerInstance: thread.providerInstanceID, drivers: machine.drivers)
        // Nothing can be done from the board: T3's API lets an outside
        // client read, and answer neither approvals nor (read-only) questions.
        s.capabilities = []
        s.usageKnown = true
        s.via = appName
        s.t3Thread = thread.id
        s.machine = machine.isLinked || !isLocalServer ? machine.label : nil
        s.title = thread.title.isEmpty ? nil : thread.title
        s.projectID = thread.projectID
        s.directory = detail?.worktreePath ?? thread.projectID.flatMap { machine.projects[$0]?.workspaceRoot } ?? previous?.directory
        s.parentID = thread.parentID
        if let model = thread.model, !model.isEmpty { s.model = AgentReducer.modelRef(model, kind: s.kind) }

        let items = detail?.items ?? []
        if thread.isActive {
            s.isRunning = true
            s.runStartedAt = detail?.runStartedAt ?? previous?.runStartedAt ?? updated
            s.phase = .starting
            if let open = items.last(where: { $0.isOpen && $0.type != "user_message" }) ?? items.last {
                switch open.type {
                case "reasoning": s.phase = .thinking
                case "assistant_message": s.phase = .writing
                case "compaction": s.phase = .compacting
                default:
                    if let name = toolTypes[open.type], open.isOpen {
                        s.phase = .tool
                        s.tool = ToolActivity(callID: open.id ?? open.type, name: name, summary: summary(open), startedAt: open.updatedAt ?? updated, called: true)
                    }
                }
            }
        } else {
            s.runStartedAt = detail?.runStartedAt ?? previous?.runStartedAt
            s.runEndedAt = detail?.runEndedAt ?? previous?.runEndedAt ?? updated
            switch thread.status {
            case "completed": s.outcome = .succeeded
            case "failed":
                s.outcome = .failed
                s.lastError = items.last { $0.type == "error" }.map(summary).flatMap { $0.isEmpty ? nil : $0 } ?? previous?.lastError
            case "interrupted", "cancelled", "rolled_back": s.outcome = .interrupted
            default: break
            }
        }
        s.waitingFor = waitingText(thread, detail)

        if let said = items.last(where: { $0.type == "assistant_message" })?.text, !said.isEmpty {
            s.textTail = CockpitReducer.tail(said, CockpitLimits.textTail)
        } else if let previous {
            s.textTail = previous.textTail
        }
        s.transcript = items.isEmpty ? (previous?.transcript ?? []) : items.enumerated().compactMap { index, item in
            let kind: TranscriptLine.Kind
            var text = CockpitReducer.tail(item.text ?? item.title ?? "", 400)
            switch item.type {
            case "user_message": kind = .user
            case "assistant_message": kind = .text
            case "reasoning": kind = .reasoning
            case "error": kind = .error
            default:
                if let name = toolTypes[item.type] {
                    kind = item.isOpen ? .tool : (item.status == "failed" ? .toolFailed : .toolDone)
                    let what = summary(item)
                    text = what.isEmpty ? name : "\(name): \(what)"
                } else if item.type.contains("request") {
                    kind = .note
                    text = (item.type.contains("approval") ? "approval: " : "question: ") + summary(item)
                } else {
                    return nil
                }
            }
            guard !text.isEmpty else { return nil }
            return TranscriptLine(id: item.id ?? "t3:\(index)", kind: kind, text: text, at: item.updatedAt ?? updated)
        }
        return s
    }

    /// True for a `waitingFor` this source wrote onto another source's session.
    static func isOverlay(_ waitingFor: String?) -> Bool { waitingFor?.contains("in \(appName)") == true }

    /// Replaces `host`'s sessions with what `machines` hold now.
    ///
    /// A thread that an agent's own hooks already report (they pass T3's
    /// thread id along) is not added a second time: the hook session stays,
    /// because it knows more of the moment (the tool, the tokens) and can be
    /// answered from the board, and takes from T3 what only T3 knows: that
    /// it runs there, its title, and a request T3 shows that the hook did not.
    public static func apply(
        _ machines: [T3MachineSnapshot], host: String = localHost, name: String = appName, isLocalServer: Bool = true, now: Date,
        to state: inout CockpitState
    ) {
        if state.host(host) == nil {
            state.hosts.append(HostState(id: host, name: name, isLocal: isLocalServer, connection: .live))
        }
        var reported: [String: SessionRef] = [:]
        for (ref, s) in state.sessions where !isOwnHost(ref.host) && !s.ended {
            if let thread = s.t3Thread { reported[thread] = ref }
        }
        var fresh: [SessionRef: CockpitSession] = [:]
        for machine in machines {
            for thread in machine.threads {
                let ref = SessionRef(host: host, id: thread.id)
                let built = session(thread, machine: machine, host: host, isLocalServer: isLocalServer, previous: state.sessions[ref], now: now)
                guard let twin = reported[thread.id], var theirs = state.sessions[twin] else {
                    fresh[ref] = built
                    continue
                }
                theirs.via = appName
                if theirs.title == nil { theirs.title = built.title }
                if theirs.permissions.isEmpty, theirs.questions.isEmpty, theirs.waitingFor == nil || isOverlay(theirs.waitingFor) {
                    theirs.waitingFor = built.waitingFor
                }
                state.sessions[twin] = theirs
            }
        }
        for ref in state.sessions.keys where ref.host == host && fresh[ref] == nil { state.sessions[ref] = nil }
        for (ref, s) in fresh { state.sessions[ref] = s }
        CockpitReducer.prune(host: host, in: &state)
    }

    /// Takes a host of this source, and its sessions, out of the state.
    public static func remove(host: String, from state: inout CockpitState) {
        state.hosts.removeAll { $0.id == host }
        for ref in state.sessions.keys where ref.host == host { state.sessions[ref] = nil }
    }
}
