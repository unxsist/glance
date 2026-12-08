import Foundation

/// The pure part of hook-driven sessions: `state + report -> state`. No
/// clocks or I/O; `AgentHub` adds the requests and the aging.
public enum AgentReducer {
    /// What a session of `kind` can do when the reporter does not say.
    public static func defaultCapabilities(_ kind: AgentKind) -> SessionCapabilities {
        switch kind {
        case .claude: return [.approve, .answer]
        case .codex: return [.approve]
        default: return [.approve, .answer]
        }
    }

    /// The tool name the cockpit's icons and summaries understand:
    /// `Bash` becomes `bash`, `AskUserQuestion` becomes `question`.
    public static func canonicalTool(_ name: String) -> String {
        let lower = name.lowercased()
        switch lower {
        case "askuserquestion", "request_user_input": return "question"
        case "exec_command", "shell", "local_shell", "unified_exec": return "bash"
        case "agent": return "task"
        case "notebookedit": return "edit"
        default:
            if lower.hasPrefix("mcp__") {
                let parts = lower.split(separator: "_", omittingEmptySubsequences: true)
                return parts.count >= 3 ? "mcp" : lower
            }
            return lower
        }
    }

    /// Pairs a request with the tool call that later finishes: the tool
    /// and its arguments, key-sorted.
    public static func toolKey(_ name: String, _ input: JSONValue?) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let body = input.flatMap { try? encoder.encode($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return canonicalTool(name) + "|" + body
    }

    static func modelRef(_ text: String, kind: AgentKind) -> ModelRef {
        if let ref = ModelRef(qualified: text) { return ref }
        let provider: String
        switch kind {
        case .claude: provider = "anthropic"
        case .codex: provider = "openai"
        default: provider = kind.rawValue
        }
        return ModelRef(id: text, providerID: provider)
    }

    /// Applies one report to `state` (creating the host's session when it is
    /// new). `at` is when it happened; `local` is this computer's name, so a
    /// report from here does not show a machine.
    public static func apply(_ r: AgentReport, host: String, at: Date, local: String?, to state: inout CockpitState) {
        state.now = max(state.now, at)
        state.revision += 1
        let ref = SessionRef(host: host, id: r.session)
        if let windows = r.limits {
            state.mergeLimits(windows, for: r.agent, at: at)
            // Limits are the account's, and the status line that sends them
            // (an empty list when it has none) runs in sessions whose hooks
            // may not be installed: such an update neither makes a row nor
            // brings an ended one back.
            if (r.event ?? .update) == .update, state.sessions[ref].map(\.ended) ?? true { return }
        }
        var s = state.sessions[ref] ?? {
            var fresh = CockpitSession(ref: ref, createdAt: at)
            fresh.kind = r.agent
            fresh.capabilities = defaultCapabilities(r.agent)
            fresh.usageKnown = true
            return fresh
        }()
        if let names = r.capabilities { s.capabilities = SessionCapabilities(names: names) }
        s.kind = r.agent
        s.isPlaceholder = false
        s.updatedAt = max(s.updatedAt, at)
        if let directory = r.directory, !directory.isEmpty { s.directory = directory }
        if let title = r.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { s.title = title }
        if let model = r.model, !model.isEmpty { s.model = modelRef(model, kind: r.agent) }
        if let mode = r.mode, !mode.isEmpty { s.agent = mode }
        if let parent = r.parent, !parent.isEmpty, parent != r.session { s.parentID = parent }
        if let machine = r.machine, !machine.isEmpty {
            s.machine = sameMachine(machine, local) ? nil : machine
        }
        if let pid = r.pid, pid > 0 { s.processID = pid }
        if let thread = r.t3Thread, !thread.isEmpty {
            s.t3Thread = thread
            s.via = T3Reducer.appName
            T3Reducer.claim(thread: thread, in: &state)
        }
        if let error = r.error, !error.isEmpty { s.lastError = error }
        if let percent = r.contextPercent, percent.isFinite { s.contextPercent = max(0, min(100, percent)) }
        if r.event != .end { s.ended = false }

        // Is this report older than the run boundary it would cross? Hooks
        // run concurrently and can arrive out of order.
        let afterEnd = s.runEndedAt.map { at >= $0 } ?? true
        let afterStart = s.runStartedAt.map { at >= $0 } ?? true

        switch r.event ?? .update {
        case .start, .update:
            break
        case .prompt:
            s.waitingFor = nil
            if afterEnd, !s.isRunning { CockpitReducer.startRun(&s, now: at) }
            if let text = r.prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                // Until the agent names the session, its first message does.
                if s.title == nil { s.title = ToolSummary.shorten(ToolSummary.firstLine(text).replacingOccurrences(of: " …", with: ""), max: 60) }
                CockpitReducer.appendLine(&s, TranscriptLine(id: "user:\(at.timeIntervalSince1970)", kind: .user, text: CockpitReducer.tail(text, 400), at: at))
            }
        case .tool:
            s.waitingFor = nil
            if let tool = r.tool {
                let id = tool.id ?? "tool-\(at.timeIntervalSince1970)"
                let done = s.finishedTools.contains(id)
                let name = canonicalTool(tool.name)
                let summary = tool.summary ?? ToolSummary.summarize(tool: name, input: tool.input, directory: s.directory)
                let activity = ToolActivity(callID: id, name: name, summary: summary, startedAt: at, called: true)
                if !done {
                    CockpitReducer.upsertLine(&s, id: "tool:\(id)", kind: .tool, now: at) { _ in activity.line }
                    if afterEnd {
                        if !s.isRunning { CockpitReducer.startRun(&s, now: at) }
                        s.tool = activity
                        s.phase = .tool
                    }
                }
            } else if afterEnd, !s.isRunning {
                CockpitReducer.startRun(&s, now: at)
            }
        case .toolDone, .toolFailed:
            s.waitingFor = nil
            let failed = r.event == .toolFailed
            if let tool = r.tool {
                let id = tool.id ?? s.tool?.callID ?? "tool-\(at.timeIntervalSince1970)"
                let name = canonicalTool(tool.name)
                let existing = s.transcript.last(where: { $0.id == "tool:\(id)" })?.text
                var text = existing ?? ToolActivity(callID: id, name: name, summary: tool.summary ?? ToolSummary.summarize(tool: name, input: tool.input, directory: s.directory), startedAt: at).line
                if failed, let message = tool.error ?? r.error, !message.isEmpty {
                    text += " — " + ToolSummary.shorten(ToolSummary.firstLine(message), max: 80)
                }
                CockpitReducer.upsertLine(&s, id: "tool:\(id)", kind: failed ? .toolFailed : .toolDone, now: at) { _ in text }
                s.finishedTools.append(id)
                if s.finishedTools.count > 32 { s.finishedTools.removeFirst(s.finishedTools.count - 32) }
                if s.tool?.callID == id {
                    s.tool = nil
                    if s.isRunning { s.phase = .starting }
                }
            }
        case .waiting, .permission, .question:
            // Waiting in the terminal (no board request): say what for.
            if r.wait != true || r.event == .waiting {
                s.waitingFor = r.waitingFor ?? waitingText(r) ?? "you"
            }
            if afterEnd, !s.isRunning, r.event != .waiting { CockpitReducer.startRun(&s, now: at) }
        case .thinking, .writing, .compacting:
            if afterEnd {
                if !s.isRunning { CockpitReducer.startRun(&s, now: at) }
                s.phase = r.event == .thinking ? .thinking : (r.event == .writing ? .writing : .compacting)
                s.tool = nil
            }
        case .done:
            s.waitingFor = nil
            if afterStart { CockpitReducer.endRun(&s, outcome: .succeeded, now: at) }
        case .failed:
            s.waitingFor = nil
            if afterStart { CockpitReducer.endRun(&s, outcome: .failed, now: at) }
            let message = r.error ?? "run failed"
            s.lastError = message
            CockpitReducer.appendLine(&s, TranscriptLine(id: "error:\(at.timeIntervalSince1970)", kind: .error, text: message, at: at))
        case .interrupted:
            s.waitingFor = nil
            if afterStart { CockpitReducer.endRun(&s, outcome: .interrupted, now: at) }
            CockpitReducer.appendLine(&s, TranscriptLine(id: "note:\(at.timeIntervalSince1970)", kind: .note, text: "interrupted", at: at))
        case .end:
            s.waitingFor = nil
            if s.isRunning { CockpitReducer.endRun(&s, outcome: s.outcome ?? .interrupted, now: at) }
            s.permissions.removeAll()
            s.questions.removeAll()
            s.ended = true
        }

        if let activity = r.activity?.trimmingCharacters(in: .whitespacesAndNewlines), !activity.isEmpty, s.isRunning, r.tool == nil {
            s.tool = ToolActivity(callID: "activity", name: ToolSummary.shorten(activity, max: 80), startedAt: at)
            s.phase = .tool
        }
        if let message = r.message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
            s.textTail = CockpitReducer.tail(message, CockpitLimits.textTail)
            CockpitReducer.upsertLine(&s, id: "text:\(r.event == .done ? "final" : "m"):\(Int(at.timeIntervalSince1970 * 1000))", kind: .text, now: at) { _ in
                CockpitReducer.tail(message, CockpitLimits.textTail)
            }
        }

        // Spend and tokens.
        if let cost = r.cost, cost >= 0 {
            if cost > s.cost, s.cost > 0 || s.capabilities.contains(.reportsCost) { state.costHistory.add(cost - s.cost, at: at) }
            s.cost = cost
            s.capabilities.insert(.reportsCost)
        }
        if let tokens = r.tokens {
            let fresh = (tokens.messages ?? []).filter { !s.usageSeen.contains($0) }
            if tokens.messages == nil || !fresh.isEmpty {
                if tokens.cumulative == true {
                    let before = s.tokens.output + s.tokens.reasoning
                    s.tokens = TokenUsage(
                        input: tokens.input ?? s.tokens.input, output: tokens.output ?? s.tokens.output,
                        reasoning: tokens.reasoning ?? s.tokens.reasoning,
                        cache: TokenUsage.Cache(read: tokens.cacheRead ?? s.tokens.cache?.read ?? 0, write: tokens.cacheWrite ?? s.tokens.cache?.write ?? 0))
                    let produced = max(0, s.tokens.output + s.tokens.reasoning - before)
                    addOutput(produced, &s, &state, at: at)
                } else {
                    add(input: tokens.input, output: tokens.output, reasoning: tokens.reasoning, cacheRead: tokens.cacheRead, cacheWrite: tokens.cacheWrite, &s, &state, at: at)
                }
                remember(fresh, in: &s)
            }
        }
        for usage in r.usage ?? [] where !s.usageSeen.contains(usage.id) {
            add(input: usage.input, output: usage.output, reasoning: nil, cacheRead: usage.cacheRead, cacheWrite: usage.cacheWrite, &s, &state, at: at)
            remember([usage.id], in: &s)
        }
        state.sessions[ref] = s
        CockpitReducer.prune(host: host, in: &state)
    }

    static func waitingText(_ r: AgentReport) -> String? {
        if let p = r.permission {
            let title = (p.title ?? PermissionText.title(for: canonicalTool(p.action))).lowercased()
            let detail = p.detail ?? ToolSummary.summarize(tool: canonicalTool(p.action), input: p.input)
            return detail.isEmpty ? "\(title) in terminal" : "\(title) in terminal: \(detail)"
        }
        if let q = r.question?.questions.first { return "answer in terminal: \(q.header ?? q.question)" }
        return nil
    }

    static func sameMachine(_ a: String, _ b: String?) -> Bool {
        guard let b else { return false }
        func short(_ s: String) -> String { (s.split(separator: ".").first.map(String.init) ?? s).lowercased() }
        return short(a) == short(b)
    }

    private static func add(
        input: Double?, output: Double?, reasoning: Double?, cacheRead: Double?, cacheWrite: Double?,
        _ s: inout CockpitSession, _ state: inout CockpitState, at: Date
    ) {
        s.tokens.input += max(0, input ?? 0)
        s.tokens.output += max(0, output ?? 0)
        s.tokens.reasoning += max(0, reasoning ?? 0)
        if (cacheRead ?? 0) > 0 || (cacheWrite ?? 0) > 0 {
            var cache = s.tokens.cache ?? TokenUsage.Cache()
            cache.read += max(0, cacheRead ?? 0)
            cache.write += max(0, cacheWrite ?? 0)
            s.tokens.cache = cache
        }
        addOutput(max(0, output ?? 0) + max(0, reasoning ?? 0), &s, &state, at: at)
    }

    private static func addOutput(_ produced: Double, _ s: inout CockpitSession, _ state: inout CockpitState, at: Date) {
        guard produced > 0 else { return }
        s.tokenRate.add(produced, at: at)
        state.tokenHistory.add(produced, at: at)
    }

    private static func remember(_ ids: [String], in s: inout CockpitSession) {
        guard !ids.isEmpty else { return }
        s.usageSeen.formUnion(ids)
        s.usageOrder += ids
        if s.usageOrder.count > 600 {
            let drop = s.usageOrder.prefix(s.usageOrder.count - 400)
            s.usageSeen.subtract(drop)
            s.usageOrder.removeFirst(drop.count)
        }
    }
}
