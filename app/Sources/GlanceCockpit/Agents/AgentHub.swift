import Foundation
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Sessions of agents that report themselves (Claude Code and Codex hooks,
/// the generic API), kept in the same `CockpitStore` as OpenCode sessions.
///
/// Each agent kind becomes a host in the store (`claude`, `codex`, ...), so
/// every page that lists sessions shows them. Permission requests and
/// questions a hook is waiting on become ordinary pending requests: the
/// board's answer resolves the waiting hook through `poll`.
///
/// Everything is thread-safe. `poll` blocks the calling thread (an HTTP
/// connection thread) for at most the time it is given.
public final class AgentHub: @unchecked Sendable {
    /// How one request ended.
    public enum Outcome: Equatable, Sendable {
        /// Allowed; `always` when the user picked ALWAYS.
        case allowed(always: Bool)
        case denied(message: String?)
        /// Question answers by question text, each a list of option labels.
        case answered([String: [String]])
        /// Answered elsewhere, its tool finished, the run ended, or the
        /// reporter gave up waiting.
        case withdrawn
        /// Nobody answered in time.
        case expired

        /// `allow`, `always`, `deny`, `answered`, `withdrawn`, `expired`.
        public var name: String {
            switch self {
            case .allowed(let always): return always ? "always" : "allow"
            case .denied: return "deny"
            case .answered: return "answered"
            case .withdrawn: return "withdrawn"
            case .expired: return "expired"
            }
        }
    }

    /// The state of a request, as `poll` reports it.
    public enum Status: Equatable, Sendable {
        case pending
        case done(Outcome)
        case unknown
    }

    /// What a report did.
    public struct ReportResult: Equatable, Sendable {
        public var session: SessionRef
        /// The request the board now shows (a permission or question with `wait`).
        public var request: String?
        /// `limits` when only plan limits were kept and `unlisted` when
        /// nothing was (an `update` with `limits` for a session that is not
        /// listed makes no row);
        /// `pending` with a request; `unseen` when a request was asked for but
        /// no board can show it (the reporter should not wait); `elsewhere`
        /// when the cockpit already follows this session through its OpenCode
        /// server, so the report was not needed; else `ok`.
        public var status: String
        public var expires: Date?
    }

    public struct Options: Sendable {
        /// How long a request may wait when the reporter gives no timeout.
        public var defaultTimeout: TimeInterval = 600
        public var maxTimeout: TimeInterval = 3600
        /// A waiting reporter polls at least this often; silence for longer
        /// means it is gone (killed by its agent's hook timeout, say).
        public var pollGrace: TimeInterval = 45
        /// Ended sessions stay listed this long.
        public var endedTTL: TimeInterval = 15 * 60
        /// Sessions with no reports at all for this long are dropped.
        public var idleTTL: TimeInterval = 2 * 3600
        /// A "running" session without a process to check and without
        /// reports for this long is shown as idle.
        public var silentRunTTL: TimeInterval = 30 * 60
        /// A local session whose process is gone is ended after this long
        /// without reports (hooks still in flight may arrive late).
        public var processGrace: TimeInterval = 5
        public var sweepInterval: TimeInterval = 1
        public init() {}
    }

    public let store: CockpitStore
    public var options: Options
    /// True when a board could show a request now (one is connected and has
    /// the cockpit). Without it a reporter is told not to wait. Nil: assume yes.
    public var audience: (@Sendable () -> Bool)?
    /// This computer's host name; reports from elsewhere show theirs.
    public var localMachine: String? = AgentHub.hostName()

    /// `gethostname`, which does not wait for DNS as `ProcessInfo.hostName` can on macOS.
    static func hostName() -> String? {
        #if os(Windows)
        return Win32.hostName()
        #else
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return nil }
        return String(cString: buffer)
        #endif
    }
    /// Whether a local process still exists.
    public var processAlive: @Sendable (Int32) -> Bool = { AgentHub.isAlive($0) }
    /// Log lines for the engine's log.
    public var log: (@Sendable (String) -> Void)?
    /// The T3 Code source, when this hub's cockpit has one: its threads are
    /// agent sessions too, read from T3 instead of reported by hooks. It is
    /// stopped with the hub.
    public var t3: T3Source?

    private let clock: @Sendable () -> Date
    private let cond = NSCondition()
    private var requests: [String: Request] = [:]
    private var hosts: [String: String] = [:]  // kind -> host id
    private var backends: [String: AgentHostBackend] = [:]
    private var ttls: [SessionRef: TimeInterval] = [:]
    private var timer: DispatchSourceTimer?
    private var stopped = false

    struct Request {
        var id: String
        var ref: SessionRef
        var isQuestion: Bool
        var key: String?
        var created: Date
        var expires: Date
        var lastPoll: Date
        var outcome: Outcome?
        var finishedAt: Date?
        /// Question keys in order (the question texts).
        var questionKeys: [String] = []
    }

    public init(store: CockpitStore, options: Options = Options(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.options = options
        self.clock = clock
    }

    deinit { timer?.cancel() }

    // MARK: Lifetime

    /// Starts the sweep timer (aging out, expiring requests). Reports start
    /// it too, so calling this is optional.
    public func start() {
        cond.lock()
        defer { cond.unlock() }
        stopped = false
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + options.sweepInterval, repeating: options.sweepInterval)
        t.setEventHandler { [weak self] in self?.sweep() }
        t.resume()
        timer = t
    }

    /// Stops the timer and lets every waiting reporter go (no decision).
    public func stop() {
        cond.lock()
        stopped = true
        timer?.cancel()
        timer = nil
        let now = clock()
        for id in requests.keys where requests[id]?.outcome == nil {
            requests[id]?.outcome = .withdrawn
            requests[id]?.finishedAt = now
        }
        cond.broadcast()
        cond.unlock()
        t3?.stop()
    }

    // MARK: Reports

    // The Windows toolchain (an assertions build) stops in SimplifyCFG when
    // it optimizes `report` (Swift 6.4.3: "Erasing block argument that has
    // uses!"); there it is compiled without optimization.

    /// Applies a report. With `wait` and a permission or question, the board
    /// gets a request and the result carries its id.
    #if os(Windows)
    @_optimize(none)
    #endif
    @discardableResult
    public func report(_ r: AgentReport) -> ReportResult {
        // An OpenCode session the cockpit already has from its server: that
        // copy can do more (reply, stop), so this one stays out of its way.
        if r.agent == .openCode, let followed = serverSession(r.session) {
            dropDuplicate(of: followed)
            return ReportResult(session: followed, request: nil, status: "elsewhere", expires: nil)
        }
        let wantsRequest = r.wait == true && ((r.event == .permission && r.permission != nil) || (r.event == .question && r.question?.questions.isEmpty == false))
        // Ask outside the lock: it may hop onto the engine's queue.
        let seen = wantsRequest ? (audience?() ?? true) : false
        let now = clock()
        let at = r.at.map { Date(timeIntervalSince1970: $0) }.map { min($0, now.addingTimeInterval(5)) } ?? now
        // Plan limits from a session nobody reported (a status line without
        // hooks) or one that is over: keep the numbers, make no row and no host.
        if let windows = r.limits, (r.event ?? .update) == .update, !isListed(r) {
            if !windows.isEmpty {
                store.update { state in
                    state.revision += 1
                    state.mergeLimits(windows, for: r.agent, at: at)
                }
            }
            return ReportResult(session: SessionRef(host: r.agent.rawValue, id: r.session), request: nil, status: windows.isEmpty ? "unlisted" : "limits", expires: nil)
        }
        start()
        let host = hostID(for: r.agent)
        let ref = SessionRef(host: host, id: r.session)

        cond.lock()
        defer { cond.unlock() }
        if let ttl = r.ttl, ttl > 0 { ttls[ref] = min(ttl, 7 * 86400) }

        // Events that settle whatever this session was waiting for.
        var settle: [String] = []
        switch r.event ?? .update {
        case .prompt, .done, .failed, .interrupted, .end:
            settle = requests.values.filter { $0.ref == ref && $0.outcome == nil }.map(\.id)
        case .toolDone, .toolFailed:
            if let tool = r.tool {
                let key = AgentReducer.toolKey(tool.name, tool.input)
                let isQuestion = AgentReducer.canonicalTool(tool.name) == "question"
                settle = requests.values.filter { req in
                    req.ref == ref && req.outcome == nil && (req.key == key || (isQuestion && req.isQuestion) || (tool.id != nil && req.key == tool.id))
                }.map(\.id)
            }
        default:
            break
        }
        for id in settle { finishLocked(id, .withdrawn, now: now) }

        var report = r
        var request: String?
        var expires: Date?
        if wantsRequest && !seen {
            report.wait = false  // shows as waiting in the terminal
        }
        store.update { AgentReducer.apply(report, host: host, at: at, local: localMachine, to: &$0) }

        if wantsRequest && seen {
            let timeout = min(max(1, r.timeout ?? options.defaultTimeout), options.maxTimeout)
            let id = "ag_" + AgentHub.randomID()
            var req = Request(id: id, ref: ref, isQuestion: r.event == .question, key: nil, created: now, expires: now.addingTimeInterval(timeout), lastPoll: now)
            if let p = r.permission, r.event == .permission {
                req.key = p.key ?? AgentReducer.toolKey(p.action, p.input)
                let action = AgentReducer.canonicalTool(p.action)
                let detail = p.detail ?? ToolSummary.summarize(tool: action, input: p.input, directory: store.state.session(ref)?.directory, max: 400)
                var permission = PendingPermission(
                    id: id, session: ref, action: action, title: p.title, detail: detail, savePatterns: p.always ?? [], message: p.message,
                    askedAt: now, options: (p.always ?? []).isEmpty ? [.once, .reject] : [.once, .always, .reject])
                permission.expiresAt = req.expires
                store.update { state in
                    state.sessions[ref]?.permissions.append(permission)
                    state.sessions[ref]?.waitingFor = nil
                    state.revision += 1
                }
            } else if let q = r.question {
                req.key = q.key
                req.questionKeys = q.questions.map(\.question)
                let fields = q.questions.map { item in
                    FormField(
                        key: item.question, type: item.multiSelect == true ? "multiselect" : "string", title: item.header,
                        description: item.question, options: item.options.map { FormOption(value: $0.label, label: $0.label, description: $0.description) },
                        custom: false)
                }
                var question = PendingQuestion(id: id, session: ref, title: q.title ?? "Question", fields: fields, askedAt: now)
                question.expiresAt = req.expires
                store.update { state in
                    state.sessions[ref]?.questions.append(question)
                    state.sessions[ref]?.waitingFor = nil
                    state.revision += 1
                }
            }
            requests[id] = req
            request = id
            expires = req.expires
        }
        let status = request != nil ? "pending" : (wantsRequest ? "unseen" : "ok")
        return ReportResult(session: ref, request: request, status: status, expires: expires)
    }

    /// Whether the report's session is one of ours and still open.
    private func isListed(_ r: AgentReport) -> Bool {
        cond.lock()
        let host = hosts[r.agent.rawValue]
        cond.unlock()
        guard let host, let session = store.state.sessions[SessionRef(host: host, id: r.session)] else { return false }
        return !session.ended
    }

    // MARK: OpenCode sessions followed twice

    /// The same OpenCode session on a host that is not ours and is connected:
    /// OpenCode's own server, which the cockpit follows over its API.
    func serverSession(_ id: String) -> SessionRef? {
        cond.lock()
        let ours = Set(hosts.values)
        cond.unlock()
        let state = store.state
        for host in state.hosts where !ours.contains(host.id) && host.connection.isLive {
            let ref = SessionRef(host: host.id, id: id)
            if state.sessions[ref] != nil { return ref }
        }
        return nil
    }

    /// Removes our copy of a session the server reports too (the plugin's
    /// report can arrive before the server's event stream names it).
    private func dropDuplicate(of followed: SessionRef) {
        cond.lock()
        let host = hosts[AgentKind.openCode.rawValue]
        cond.unlock()
        guard let host else { return }
        let ref = SessionRef(host: host, id: followed.id)
        guard store.state.sessions[ref] != nil else { return }
        cond.lock()
        for (id, req) in requests where req.ref == ref && req.outcome == nil { finishLocked(id, .withdrawn, now: clock()) }
        ttls[ref] = nil
        cond.unlock()
        store.update { $0.sessions[ref] = nil }
    }

    // MARK: Waiting reporters

    /// Waits up to `wait` seconds for the request to be answered.
    public func poll(_ id: String, wait: TimeInterval) -> Status {
        let deadline = Date().addingTimeInterval(max(0, min(wait, 60)))
        cond.lock()
        defer { cond.unlock() }
        while true {
            guard let req = requests[id] else { return .unknown }
            if let outcome = req.outcome { return .done(outcome) }
            requests[id]?.lastPoll = clock()
            if stopped || !cond.wait(until: deadline) {
                if let outcome = requests[id]?.outcome { return .done(outcome) }
                return requests[id] == nil ? .unknown : .pending
            }
        }
    }

    /// The reporter stopped waiting (it timed out, or the agent got its
    /// answer elsewhere). With `inTerminal`, the session shows that it still
    /// waits for an answer in the terminal.
    public func withdraw(_ id: String, inTerminal: Bool = false) {
        cond.lock()
        defer { cond.unlock() }
        guard let req = requests[id], req.outcome == nil else { return }
        finishLocked(id, .withdrawn, now: clock())
        if inTerminal { noteTerminal(req) }
    }

    /// The agent now asks in its own terminal: say so on the session.
    private func noteTerminal(_ req: Request) {
        let note = req.isQuestion ? "answer in terminal" : "approve in terminal"
        store.update { state in
            guard state.sessions[req.ref]?.isRunning == true, state.sessions[req.ref]?.ended == false else { return }
            state.sessions[req.ref]?.waitingFor = note
            state.revision += 1
        }
    }

    /// Pending requests (for tests and the API).
    public var pendingRequests: [String] {
        cond.lock()
        defer { cond.unlock() }
        return requests.values.filter { $0.outcome == nil }.map(\.id).sorted()
    }

    // MARK: Answers from the board

    func answerPermission(_ id: String, _ decision: PermissionDecision) throws {
        try answer(id) { req in
            guard !req.isQuestion else { throw CockpitError.rejected("not a permission request") }
            switch decision {
            case .once: return .allowed(always: false)
            case .always: return .allowed(always: true)
            case .reject: return .denied(message: nil)
            }
        }
    }

    func answerQuestion(_ id: String, _ answer: [String: JSONValue]) throws {
        try self.answer(id) { req in
            guard req.isQuestion else { throw CockpitError.rejected("not a question") }
            var answers: [String: [String]] = [:]
            for (key, value) in answer {
                switch value {
                case .string(let text): answers[key] = [text]
                case .array(let items): answers[key] = items.compactMap(\.string)
                default: answers[key] = [value.compactText]
                }
            }
            return .answered(answers)
        }
    }

    func dismissQuestion(_ id: String) throws {
        try answer(id) { _ in .denied(message: "The user dismissed the question on Glance.") }
    }

    private func answer(_ id: String, _ make: (Request) throws -> Outcome) throws {
        cond.lock()
        defer { cond.unlock() }
        guard let req = requests[id] else { throw CockpitError.notFound("request \(id)") }
        guard req.outcome == nil else { throw CockpitError.alreadyAnswered }
        finishLocked(id, try make(req), now: clock())
    }

    /// Records the outcome, takes the request off the board and wakes the
    /// reporter. Call with `cond` held.
    private func finishLocked(_ id: String, _ outcome: Outcome, now: Date) {
        guard let req = requests[id], req.outcome == nil else { return }
        requests[id]?.outcome = outcome
        requests[id]?.finishedAt = now
        store.update { state in
            if req.isQuestion {
                CockpitReducer.resolveQuestion(id, host: req.ref.host, in: &state)
            } else {
                CockpitReducer.resolvePermission(id, host: req.ref.host, in: &state)
            }
        }
        cond.broadcast()
    }

    // MARK: Aging

    /// Expires requests, notices gone processes and drops old sessions.
    public func sweep() {
        let now = clock()
        cond.lock()
        for (id, req) in requests {
            if let finished = req.finishedAt {
                if now.timeIntervalSince(finished) > 120 { requests[id] = nil }
            } else if now >= req.expires {
                finishLocked(id, .expired, now: now)
                noteTerminal(req)
            } else if now.timeIntervalSince(req.lastPoll) > options.pollGrace {
                finishLocked(id, .withdrawn, now: now)
            }
        }
        let ours = Set(hosts.values)
        let ttls = self.ttls
        let open = requests.values.contains { $0.outcome == nil }
        cond.unlock()
        guard !ours.isEmpty else { return }

        // Keep the store's clock moving (countdowns, run timers) even when
        // nothing else ticks it, as with `glanced --cockpit none`.
        if open || store.state.sessions.contains(where: { ours.contains($0.key.host) && $0.value.isRunning }) {
            store.tick()
        }
        let state = store.state
        for (ref, s) in state.sessions where ours.contains(ref.host) && s.kind == .openCode {
            if let followed = serverSession(ref.id) { dropDuplicate(of: followed) }
        }
        var gone: [SessionRef] = []
        var dead: [SessionRef] = []
        var silent: [SessionRef] = []
        for (ref, s) in state.sessions where ours.contains(ref.host) {
            let quiet = now.timeIntervalSince(s.updatedAt)
            if s.ended {
                if quiet > options.endedTTL { gone.append(ref) }
                continue
            }
            if quiet > (ttls[ref] ?? options.idleTTL) {
                gone.append(ref)
            } else if s.machine == nil, let pid = s.processID, quiet > options.processGrace, !processAlive(pid) {
                dead.append(ref)
            } else if s.isRunning, s.processID == nil || s.machine != nil, quiet > options.silentRunTTL {
                silent.append(ref)
            }
        }
        guard !gone.isEmpty || !dead.isEmpty || !silent.isEmpty else { return }
        cond.lock()
        for ref in gone + dead {
            for (id, req) in requests where req.ref == ref && req.outcome == nil { finishLocked(id, .withdrawn, now: now) }
        }
        if !gone.isEmpty { self.ttls = self.ttls.filter { !gone.contains($0.key) } }
        cond.unlock()
        store.update { state in
            for ref in gone { state.sessions[ref] = nil }
            for ref in dead {
                guard var s = state.sessions[ref] else { continue }
                if s.isRunning { CockpitReducer.endRun(&s, outcome: .interrupted, now: now) }
                s.ended = true
                s.waitingFor = nil
                // Ending is news: it starts the ended clock.
                s.updatedAt = now
                state.sessions[ref] = s
            }
            for ref in silent {
                guard var s = state.sessions[ref] else { continue }
                CockpitReducer.endRun(&s, outcome: .interrupted, now: s.updatedAt)
                state.sessions[ref] = s
            }
            state.revision += 1
        }
        if !gone.isEmpty || !dead.isEmpty {
            log?("agents: \(dead.count) ended (process gone), \(gone.count) dropped")
        }
    }

    // MARK: Hosts

    /// The store host for `kind`, registered on first use.
    public func hostID(for kind: AgentKind) -> String {
        cond.lock()
        if let id = hosts[kind.rawValue] {
            cond.unlock()
            return id
        }
        var id = kind.rawValue
        // Never take over an OpenCode host that happens to share the name.
        if store.state.host(id) != nil { id = "agent-" + id }
        hosts[kind.rawValue] = id
        let backend = AgentHostBackend(hostID: id, hub: self)
        backends[id] = backend
        cond.unlock()
        store.addBackend(backend)
        store.update { state in
            if state.host(id) == nil {
                state.hosts.append(HostState(id: id, name: kind.displayName, isLocal: true, connection: .live))
            }
        }
        return id
    }

    /// Removes one session (e.g. `DELETE /v1/agents/sessions/...`).
    @discardableResult
    public func remove(kind: AgentKind, session: String) -> Bool {
        cond.lock()
        let host = hosts[kind.rawValue]
        cond.unlock()
        guard let host else { return false }
        let ref = SessionRef(host: host, id: session)
        guard store.state.session(ref) != nil else { return false }
        cond.lock()
        for (id, req) in requests where req.ref == ref && req.outcome == nil { finishLocked(id, .withdrawn, now: clock()) }
        cond.unlock()
        store.update { $0.sessions[ref] = nil }
        return true
    }

    /// Sessions this hub manages, in display order, with T3 Code's threads.
    public var sessions: [CockpitSession] {
        cond.lock()
        let ours = Set(hosts.values)
        cond.unlock()
        let withT3 = t3 != nil
        return store.state.orderedSessions.filter { ours.contains($0.host) || (withT3 && T3Reducer.isOwnHost($0.host)) }
    }

    // MARK: Helpers

    static func randomID() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    /// `kill(pid, 0)`: true unless the process does not exist.
    public static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        #if os(Windows)
        return Win32.processExists(pid)
        #else
        if kill(pid, 0) == 0 { return true }
        return errno != ESRCH
        #endif
    }
}

/// The `CockpitBackend` for one agent kind: answers go to the hub; what a
/// hook cannot do (send a message, stop, launch) fails with a clear reason.
final class AgentHostBackend: CockpitBackend, @unchecked Sendable {
    let hostID: String
    private weak var hub: AgentHub?

    init(hostID: String, hub: AgentHub) {
        self.hostID = hostID
        self.hub = hub
    }

    func start(store: CockpitStore) {}
    func stop() {}

    private func requireHub() throws -> AgentHub {
        guard let hub else { throw CockpitError.hostOffline("agent hooks are not running") }
        return hub
    }

    func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws {
        try requireHub().answerPermission(requestID, decision)
    }

    func replyForm(sessionID: String, formID: String, answer: [String: JSONValue]) async throws {
        try requireHub().answerQuestion(formID, answer)
    }

    func cancelForm(sessionID: String, formID: String) async throws {
        try requireHub().dismissQuestion(formID)
    }

    private func unsupported(_ what: String) -> CockpitError {
        .rejected("\(what) is not possible for this agent from the board")
    }

    func prompt(sessionID: String, text: String, delivery: PromptDelivery) async throws { throw unsupported("Sending a message") }
    func interrupt(sessionID: String) async throws { throw unsupported("Stopping") }
    func createSession(directory: String, agent: String?, model: ModelRef?, title: String?) async throws -> String { throw unsupported("Launching") }
    func runCommand(sessionID: String, name: String, arguments: String) async throws { throw unsupported("Running a command") }
    func commands(directory: String) async throws -> [CommandInfo] { [] }
}
