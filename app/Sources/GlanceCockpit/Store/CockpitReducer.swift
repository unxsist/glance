import Foundation

/// What a REST resync of one host returned.
public struct HostSnapshot: Equatable, Sendable {
    public var sessions: [SessionInfo]
    /// Sessions executing right now.
    public var active: Set<String>
    public var permissions: [PermissionRequest]
    public var forms: [FormInfo]
    /// Latest messages (newest first) of the sessions that were fetched.
    public var messages: [String: [SessionMessage]]
    public var serverVersion: String?

    public init(
        sessions: [SessionInfo], active: Set<String> = [], permissions: [PermissionRequest] = [], forms: [FormInfo] = [],
        messages: [String: [SessionMessage]] = [:], serverVersion: String? = nil
    ) {
        self.sessions = sessions
        self.active = active
        self.permissions = permissions
        self.forms = forms
        self.messages = messages
        self.serverVersion = serverVersion
    }
}

/// The pure core of the cockpit: `state + event -> state`. No I/O, no
/// clocks (the caller passes `now`), so it is driven directly by tests and
/// by the sample simulator.
public enum CockpitReducer {
    /// Rough output tokens for streamed characters (no tokenizer on hand).
    static func estimateTokens(_ text: String) -> Double { Double(text.utf8.count) / 4 }

    // MARK: Events

    public static func reduce(_ state: CockpitState, _ envelope: EventEnvelope, host: String, now: Date) -> CockpitState {
        var copy = state
        apply(envelope, host: host, to: &copy, now: now)
        return copy
    }

    public static func apply(_ envelope: EventEnvelope, host: String, to state: inout CockpitState, now: Date) {
        state.now = max(state.now, now)
        state.revision += 1
        if let index = state.hosts.firstIndex(where: { $0.id == host }) {
            state.hosts[index].lastEventAt = now
        }
        let event = envelope.event
        guard let sessionID = event.sessionID else { return }
        let ref = SessionRef(host: host, id: sessionID)

        switch event {
        case .sessionDeleted, .sessionArchived:
            state.sessions[ref] = nil
            return
        case .permissionReplied(let p):
            removePermission(p.requestID, host: host, from: &state)
            touch(ref, in: &state, now: now)
            return
        case .formReplied(let p), .formCancelled(let p):
            removeQuestion(p.id, host: host, from: &state)
            touch(ref, in: &state, now: now)
            return
        default:
            break
        }

        var session = state.sessions[ref] ?? placeholder(ref, directory: envelope.directory, now: now)
        if session.directory == nil, let directory = envelope.directory { session.directory = directory }
        session.updatedAt = max(session.updatedAt, now)
        reduceSession(&session, event: event, state: &state, now: now)
        state.sessions[ref] = session
        if case .sessionCreated = event { prune(host: host, in: &state) }
    }

    static func placeholder(_ ref: SessionRef, directory: String?, now: Date) -> CockpitSession {
        var session = CockpitSession(ref: ref, createdAt: now)
        session.directory = directory
        session.isPlaceholder = true
        return session
    }

    private static func touch(_ ref: SessionRef, in state: inout CockpitState, now: Date) {
        if state.sessions[ref] != nil { state.sessions[ref]!.updatedAt = max(state.sessions[ref]!.updatedAt, now) }
    }

    private static func reduceSession(_ s: inout CockpitSession, event: ServerEvent, state: inout CockpitState, now: Date) {
        switch event {
        case .sessionCreated(let p):
            s.isPlaceholder = false
            s.usageKnown = true
            if s.createdAt > now || s.transcript.isEmpty { s.createdAt = now }
            s.projectID = p.projectID ?? s.projectID
            s.directory = p.location?.directory ?? s.directory
            s.parentID = p.parentID ?? s.parentID
            s.title = p.title ?? s.title
            s.agent = p.agent ?? s.agent
            s.model = p.model ?? s.model
        case .sessionRenamed(let p):
            s.title = p.title ?? s.title
        case .sessionAgentSelected(let p):
            s.agent = p.agent ?? s.agent
        case .sessionModelSelected(let p):
            s.model = p.model ?? s.model
        case .sessionMoved(let p):
            s.directory = p.location?.directory ?? s.directory
            s.projectID = p.projectID ?? s.projectID
        case .sessionForked(let p):
            s.parentID = p.parentID ?? s.parentID
        case .sessionUnarchived:
            s.isPlaceholder = true  // details come from the next fetch

        case .usageUpdated(let p):
            if let cost = p.cost {
                if s.usageKnown, cost > s.cost { state.costHistory.add(cost - s.cost, at: now) }
                s.cost = cost
            }
            if let tokens = p.tokens { s.tokens = tokens }
            s.usageKnown = true

        case .executionStarted:
            startRun(&s, now: now)
        case .executionSucceeded:
            endRun(&s, outcome: .succeeded, now: now)
        case .executionFailed(let p):
            let message = p.error?.message ?? "run failed"
            endRun(&s, outcome: .failed, now: now)
            s.lastError = message
            appendLine(&s, TranscriptLine(id: "error:\(now.timeIntervalSince1970)", kind: .error, text: message, at: now))
        case .executionInterrupted(let p):
            endRun(&s, outcome: .interrupted, now: now)
            appendLine(&s, TranscriptLine(id: "note:\(now.timeIntervalSince1970)", kind: .note, text: "interrupted" + (p.reason.map { " (\($0))" } ?? ""), at: now))
        case .sessionIdle:
            if s.isRunning { endRun(&s, outcome: s.outcome ?? .succeeded, now: now) }
        case .sessionStatus(let p):
            switch p.status.type {
            case "busy":
                if !s.isRunning { startRun(&s, now: now) }
            case "idle":
                if s.isRunning { endRun(&s, outcome: s.outcome ?? .succeeded, now: now) }
            case "retry":
                if !s.isRunning { startRun(&s, now: now) }
                s.retry = RetryInfo(
                    attempt: p.status.attempt ?? 1, message: p.status.message ?? "retrying",
                    at: p.status.next.map { Date(timeIntervalSince1970: $0 / 1000) })
            default:
                break
            }

        case .retryScheduled(let p):
            ensureRunning(&s, now: now)
            let message = p.error?.message ?? "provider error"
            s.retry = RetryInfo(attempt: p.attempt ?? 1, message: message, at: p.at.map { Date(timeIntervalSince1970: $0 / 1000) })
            appendLine(&s, TranscriptLine(id: "retry:\(p.assistantMessageID ?? ""):\(p.attempt ?? 0)", kind: .error, text: "retry #\(p.attempt ?? 1): \(message)", at: now))
        case .stepStarted(let p):
            ensureRunning(&s, now: now)
            s.retry = nil
            s.phase = .starting
            s.stepEstimate = 0
            s.agent = p.agent ?? s.agent
            if let model = p.model { s.model = model }
        case .stepEnded(let p):
            if let tokens = p.tokens {
                let produced = tokens.output + tokens.reasoning
                let missing = max(0, produced - s.stepEstimate)
                s.tokenRate.add(missing, at: now)
                state.tokenHistory.add(missing, at: now)
            }
            s.stepEstimate = 0
        case .stepFailed(let p):
            s.stepEstimate = 0
            if let message = p.error?.message, p.error?.type != "aborted" {
                appendLine(&s, TranscriptLine(id: "steperror:\(p.assistantMessageID ?? ""):\(now.timeIntervalSince1970)", kind: .error, text: message, at: now))
            }

        case .textStarted(let p):
            ensureRunning(&s, now: now)
            s.phase = .writing
            s.textTail = ""
            upsertLine(&s, id: textID(p.assistantMessageID, p.ordinal), kind: .text, now: now) { _ in "" }
        case .textDelta(let p):
            ensureRunning(&s, now: now)
            s.phase = .writing
            s.textTail = tail(s.textTail + p.delta, CockpitLimits.textTail)
            countTokens(p.delta, &s, &state, now: now)
            upsertLine(&s, id: textID(p.assistantMessageID, p.ordinal), kind: .text, now: now) { tail($0 + p.delta, CockpitLimits.textTail) }
        case .textEnded(let p):
            if let text = p.text {
                // Some providers deliver the whole text here with no deltas.
                let id = textID(p.assistantMessageID, p.ordinal)
                let streamed = s.transcript.first(where: { $0.id == id })?.text ?? ""
                if text.count > streamed.count {
                    countTokens(String(text.dropFirst(streamed.count)), &s, &state, now: now)
                }
                s.textTail = tail(text, CockpitLimits.textTail)
                upsertLine(&s, id: id, kind: .text, now: now) { _ in tail(text, CockpitLimits.textTail) }
            }
        case .reasoningStarted(let p):
            ensureRunning(&s, now: now)
            s.phase = .thinking
            upsertLine(&s, id: "reasoning:" + textID(p.assistantMessageID, p.ordinal), kind: .reasoning, now: now) { _ in "" }
        case .reasoningDelta(let p):
            ensureRunning(&s, now: now)
            s.phase = .thinking
            countTokens(p.delta, &s, &state, now: now)
            upsertLine(&s, id: "reasoning:" + textID(p.assistantMessageID, p.ordinal), kind: .reasoning, now: now) { tail($0 + p.delta, 240) }
        case .reasoningEnded(let p):
            if let text = p.text {
                upsertLine(&s, id: "reasoning:" + textID(p.assistantMessageID, p.ordinal), kind: .reasoning, now: now) { _ in tail(text, 240) }
            }

        case .toolInputStarted(let p):
            ensureRunning(&s, now: now)
            let name = p.name ?? "tool"
            s.toolNames[p.id] = name
            s.phase = .tool
            s.tool = ToolActivity(callID: p.id, name: name, startedAt: now)
            upsertLine(&s, id: "tool:\(p.id)", kind: .tool, now: now) { _ in name }
        case .toolInputDelta(let p):
            if let delta = p.delta { countTokens(delta, &s, &state, now: now) }
        case .toolCalled(let p):
            ensureRunning(&s, now: now)
            let name = s.toolNames[p.id] ?? s.tool?.name ?? "tool"
            let summary = ToolSummary.summarize(tool: name, input: p.input, directory: s.directory)
            let started = s.tool?.callID == p.id ? s.tool!.startedAt : now
            s.tool = ToolActivity(callID: p.id, name: name, summary: summary, startedAt: started, called: true)
            s.phase = .tool
            let line = s.tool!.line
            upsertLine(&s, id: "tool:\(p.id)", kind: .tool, now: now) { _ in line }
        case .toolSucceeded(let p), .toolFailed(let p):
            let failed: Bool
            if case .toolFailed = event { failed = true } else { failed = false }
            let name = s.toolNames[p.id] ?? "tool"
            let existing = s.transcript.first(where: { $0.id == "tool:\(p.id)" })?.text ?? name
            var text = existing
            if failed, let message = p.error?.message {
                text += " — " + ToolSummary.shorten(ToolSummary.firstLine(message), max: 80)
            }
            upsertLine(&s, id: "tool:\(p.id)", kind: failed ? .toolFailed : .toolDone, now: now) { _ in text }
            s.toolNames[p.id] = nil
            if s.tool?.callID == p.id {
                s.tool = nil
                if s.isRunning { s.phase = .starting }
            }
        case .compactionStarted:
            ensureRunning(&s, now: now)
            s.phase = .compacting
        case .compactionEnded:
            if s.phase == .compacting { s.phase = .starting }

        case .inboxEnqueued(let p):
            if p.item?.delivery == "queue" { s.queuedPrompts += 1 }
            if let text = p.item?.payload?.text, p.item?.type == nil || p.item?.type == "user" {
                upsertLine(&s, id: "user:\(p.inboxID)", kind: .user, now: now) { _ in tail(text, 400) }
            }
            s.pendingInbox[p.inboxID] = p.item?.delivery ?? "steer"
        case .inboxDelivered(let p), .inboxCancelled(let p):
            if s.pendingInbox.removeValue(forKey: p.inboxID) == "queue" { s.queuedPrompts = max(0, s.queuedPrompts - 1) }

        case .permissionAsked(let request):
            ensureRunning(&s, now: now)
            if !s.permissions.contains(where: { $0.id == request.id }) {
                s.permissions.append(PendingPermission(request: request, host: s.host, askedAt: now))
            }
        case .formCreated(let p):
            ensureRunning(&s, now: now)
            if !s.questions.contains(where: { $0.id == p.form.id }) {
                s.questions.append(PendingQuestion(form: p.form, host: s.host, askedAt: now))
            }

        case .connected, .other, .sessionDeleted, .sessionArchived, .permissionReplied, .formReplied, .formCancelled:
            break
        }
    }

    private static func startRun(_ s: inout CockpitSession, now: Date) {
        s.isRunning = true
        s.outcome = nil
        s.lastError = nil
        s.retry = nil
        s.phase = .starting
        s.tool = nil
        s.runStartedAt = now
        s.runEndedAt = nil
    }

    /// Activity implies a run even if `execution.started` was missed.
    private static func ensureRunning(_ s: inout CockpitSession, now: Date) {
        if !s.isRunning { startRun(&s, now: now) }
    }

    private static func endRun(_ s: inout CockpitSession, outcome: RunOutcome, now: Date) {
        s.isRunning = false
        s.outcome = outcome
        s.retry = nil
        s.phase = .idle
        s.tool = nil
        s.runEndedAt = now
        s.toolNames.removeAll()
        // A finished run can no longer use an answer.
        s.permissions.removeAll()
        s.questions.removeAll()
        for index in s.transcript.indices where s.transcript[index].kind == .tool {
            s.transcript[index].kind = outcome == .succeeded ? .toolDone : .toolFailed
        }
    }

    private static func countTokens(_ text: String, _ s: inout CockpitSession, _ state: inout CockpitState, now: Date) {
        let tokens = estimateTokens(text)
        s.stepEstimate += tokens
        s.tokenRate.add(tokens, at: now)
        state.tokenHistory.add(tokens, at: now)
    }

    static func textID(_ messageID: String?, _ ordinal: Int?) -> String {
        "text:\(messageID ?? "?"):\(ordinal ?? 0)"
    }

    static func tail(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.suffix(limit)) : text
    }

    private static func appendLine(_ s: inout CockpitSession, _ line: TranscriptLine) {
        s.transcript.append(line)
        if s.transcript.count > CockpitLimits.transcriptLines {
            s.transcript.removeFirst(s.transcript.count - CockpitLimits.transcriptLines)
        }
    }

    private static func upsertLine(_ s: inout CockpitSession, id: String, kind: TranscriptLine.Kind, now: Date, update: (String) -> String) {
        if let index = s.transcript.lastIndex(where: { $0.id == id }) {
            s.transcript[index].text = update(s.transcript[index].text)
            s.transcript[index].kind = kind
        } else {
            appendLine(&s, TranscriptLine(id: id, kind: kind, text: update(""), at: now))
        }
    }

    private static func removePermission(_ id: String, host: String, from state: inout CockpitState) {
        for (ref, session) in state.sessions where ref.host == host && session.permissions.contains(where: { $0.id == id }) {
            state.sessions[ref]!.permissions.removeAll { $0.id == id }
        }
    }

    private static func removeQuestion(_ id: String, host: String, from state: inout CockpitState) {
        for (ref, session) in state.sessions where ref.host == host && session.questions.contains(where: { $0.id == id }) {
            state.sessions[ref]!.questions.removeAll { $0.id == id }
        }
    }

    /// Keeps each host to `CockpitLimits.sessionsPerHost`, dropping the
    /// oldest quiet sessions first.
    static func prune(host: String, in state: inout CockpitState) {
        let mine = state.sessions.values.filter { $0.host == host }
        let excess = mine.count - CockpitLimits.sessionsPerHost
        guard excess > 0 else { return }
        let removable = mine.filter { !$0.isRunning && !$0.needsYou }.sorted { $0.updatedAt < $1.updatedAt }
        for session in removable.prefix(excess) { state.sessions[session.ref] = nil }
    }

    // MARK: Local changes (optimistic updates after a control call)

    /// Drops a permission request locally, e.g. right after answering it.
    public static func resolvePermission(_ id: String, host: String, in state: inout CockpitState) {
        state.revision += 1
        removePermission(id, host: host, from: &state)
    }

    public static func resolveQuestion(_ id: String, host: String, in state: inout CockpitState) {
        state.revision += 1
        removeQuestion(id, host: host, from: &state)
    }

    // MARK: Resync

    /// Replaces one host's sessions with a fresh REST snapshot, keeping the
    /// local history (transcripts, sparklines) of sessions that remain.
    public static func resync(_ snapshot: HostSnapshot, host: String, in state: inout CockpitState, now: Date) {
        state.now = max(state.now, now)
        state.revision += 1
        if let index = state.hosts.firstIndex(where: { $0.id == host }), let version = snapshot.serverVersion {
            state.hosts[index].serverVersion = version
        }
        var kept: [SessionRef: CockpitSession] = state.sessions.filter { $0.key.host != host }
        for info in snapshot.sessions {
            let ref = SessionRef(host: host, id: info.id)
            let created = info.time.map { Date(timeIntervalSince1970: $0.created / 1000) } ?? now
            var s = state.sessions[ref] ?? CockpitSession(ref: ref, createdAt: created)
            s.createdAt = created
            s.isPlaceholder = false
            s.directory = info.location?.directory ?? s.directory
            s.projectID = info.projectID ?? s.projectID
            s.parentID = info.parentID
            s.title = info.title ?? s.title
            s.agent = info.agent ?? s.agent
            s.model = info.model ?? s.model
            s.cost = info.cost ?? s.cost
            s.tokens = info.tokens ?? s.tokens
            s.usageKnown = true
            if let updated = info.time?.updated {
                s.updatedAt = max(s.updatedAt, Date(timeIntervalSince1970: updated / 1000))
            }
            let running = snapshot.active.contains(info.id)
            if running {
                if !s.isRunning {
                    s.isRunning = true
                    s.runStartedAt = info.time?.busy.map { Date(timeIntervalSince1970: $0 / 1000) } ?? now
                    s.phase = .starting
                }
            } else {
                s.isRunning = false
                s.phase = .idle
                s.tool = nil
                s.retry = nil
                s.queuedPrompts = 0
                s.pendingInbox.removeAll()
            }
            if let outcome = info.outcome.flatMap(RunOutcome.init(rawValue:)), !running { s.outcome = outcome }
            if running { s.outcome = nil }

            let oldPermissions = Dictionary(uniqueKeysWithValues: s.permissions.map { ($0.id, $0.askedAt) })
            s.permissions = snapshot.permissions.filter { $0.sessionID == info.id }.map {
                PendingPermission(request: $0, host: host, askedAt: oldPermissions[$0.id] ?? now)
            }
            let oldQuestions = Dictionary(uniqueKeysWithValues: s.questions.map { ($0.id, $0.askedAt) })
            s.questions = snapshot.forms.filter { $0.sessionID == info.id }.map {
                PendingQuestion(form: $0, host: host, askedAt: oldQuestions[$0.id] ?? now)
            }
            if let messages = snapshot.messages[info.id] {
                rebuild(&s, from: messages, now: now)
            }
            kept[ref] = s
        }
        state.sessions = kept
        prune(host: host, in: &state)
    }

    /// Rebuilds transcript, text tail and current tool from recent messages
    /// (newest first, as the API returns them).
    static func rebuild(_ s: inout CockpitSession, from messages: [SessionMessage], now: Date) {
        var lines: [TranscriptLine] = []
        var lastText: String?
        var openTool: ToolActivity?
        var lastFailure: String?
        for message in messages.reversed() {
            let at = message.time?.created.map { Date(timeIntervalSince1970: $0 / 1000) } ?? now
            switch message.type {
            case "user", "synthetic":
                if let text = message.text, !text.isEmpty {
                    lines.append(TranscriptLine(id: "user:\(message.id)", kind: .user, text: tail(text, 400), at: at))
                }
            case "assistant":
                var ordinal = 0
                for part in message.content ?? [] {
                    switch part.type {
                    case "text":
                        let text = part.text ?? ""
                        lines.append(TranscriptLine(id: textID(message.id, ordinal), kind: .text, text: tail(text, CockpitLimits.textTail), at: at))
                        ordinal += 1
                        if !text.isEmpty { lastText = text }
                    case "tool":
                        let name = part.name ?? "tool"
                        let callID = part.id ?? UUID().uuidString
                        let input = part.state?.input
                        let summary = input?.object != nil ? ToolSummary.summarize(tool: name, input: input, directory: s.directory) : ""
                        let activity = ToolActivity(callID: callID, name: name, summary: summary, startedAt: at, called: part.state?.status == "running")
                        let kind: TranscriptLine.Kind
                        switch part.state?.status {
                        case "completed": kind = .toolDone
                        case "error": kind = .toolFailed
                        default:
                            kind = .tool
                            openTool = activity
                        }
                        lines.append(TranscriptLine(id: "tool:\(callID)", kind: kind, text: activity.line, at: at))
                    default:
                        break
                    }
                }
                if let error = message.error?.message { lastFailure = error }
            case "shell":
                lines.append(TranscriptLine(id: "user:\(message.id)", kind: .user, text: "$ " + (message.text ?? ""), at: at))
            case "idle":
                if message.outcome == "failed", let error = message.error?.message {
                    lines.append(TranscriptLine(id: "error:\(message.id)", kind: .error, text: error, at: at))
                    lastFailure = error
                }
            default:
                break
            }
        }
        s.transcript = Array(lines.suffix(CockpitLimits.transcriptLines))
        if let lastText { s.textTail = tail(lastText, CockpitLimits.textTail) }
        if s.isRunning, let openTool {
            s.tool = openTool
            s.phase = .tool
        }
        if s.outcome == .failed, s.lastError == nil { s.lastError = lastFailure }
    }

    // MARK: Hosts

    public static func setConnection(_ connection: HostConnection, host: String, in state: inout CockpitState) {
        guard let index = state.hosts.firstIndex(where: { $0.id == host }) else { return }
        guard state.hosts[index].connection != connection else { return }
        state.hosts[index].connection = connection
        state.revision += 1
    }
}
