import Foundation

/// Why a control action did not happen, phrased for a small screen.
public enum CockpitError: Error, Equatable, CustomStringConvertible {
    case unknownHost(String)
    case unknownSession(SessionRef)
    /// The host is not connected (or did not answer).
    case hostOffline(String)
    /// Someone (or something) answered first.
    case alreadyAnswered
    case notFound(String)
    case unauthorized
    /// The server refused the request as invalid.
    case rejected(String)
    case failed(String)

    /// Uppercase-friendly one-liner for the HUD.
    public var label: String {
        switch self {
        case .unknownHost: return "Unknown host"
        case .unknownSession: return "Session gone"
        case .hostOffline: return "Host offline"
        case .alreadyAnswered: return "Already answered"
        case .notFound: return "Not found"
        case .unauthorized: return "Not authorized"
        case .rejected: return "Rejected"
        case .failed: return "Failed"
        }
    }

    public var description: String {
        switch self {
        case .unknownHost(let id): return "unknown host \(id)"
        case .unknownSession(let ref): return "unknown session \(ref)"
        case .hostOffline(let reason): return "host offline: \(reason)"
        case .alreadyAnswered: return "already answered"
        case .notFound(let message): return "not found: \(message)"
        case .unauthorized: return "the server rejected the password or token"
        case .rejected(let message): return "rejected: \(message)"
        case .failed(let message): return message
        }
    }

    /// The request no longer exists on the server (answered elsewhere, or
    /// its run ended), so it should leave the screen.
    public var meansSettled: Bool {
        switch self {
        case .alreadyAnswered, .notFound: return true
        default: return false
        }
    }

    /// Maps transport and server errors onto the cases above.
    public static func from(_ error: Error) -> CockpitError {
        if let error = error as? CockpitError { return error }
        if let error = error as? OpenCodeError {
            switch error {
            case .server(_, let tag, _, _) where tag == "FormAlreadySettledError": return .alreadyAnswered
            case .server(409, _, _, _), .http(409, _): return .alreadyAnswered
            case .server(401, _, _, _), .http(401, _), .server(403, _, _, _), .http(403, _): return .unauthorized
            case .server(404, _, let message, _): return .notFound(message)
            case .http(404, let path): return .notFound(path)
            case .server(400, _, let message, _): return .rejected(message)
            case .badURL(let url): return .hostOffline("bad URL \(url)")
            default: return .failed(error.description)
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain { return .hostOffline(nsError.localizedDescription) }
        if error is DecodingError { return .failed("unexpected reply from server") }
        return .failed(String(describing: error))
    }
}

/// One server behind the store: the live OpenCode connection or the sample
/// simulator. Control calls use raw server ids; the store resolves refs.
public protocol CockpitBackend: AnyObject, Sendable {
    var hostID: String { get }
    func start(store: CockpitStore)
    func stop()
    func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws
    func replyForm(sessionID: String, formID: String, answer: [String: JSONValue]) async throws
    func cancelForm(sessionID: String, formID: String) async throws
    func prompt(sessionID: String, text: String, delivery: PromptDelivery) async throws
    func interrupt(sessionID: String) async throws
    /// Returns the new session's id.
    func createSession(directory: String, agent: String?, model: ModelRef?, title: String?) async throws -> String
    func runCommand(sessionID: String, name: String, arguments: String) async throws
    func commands(directory: String) async throws -> [CommandInfo]
}

/// A subscription to store changes; cancels itself when released.
public final class CockpitObservation: @unchecked Sendable {
    private let onCancel: () -> Void
    private var cancelled = false
    private let lock = NSLock()

    init(_ onCancel: @escaping () -> Void) { self.onCancel = onCancel }

    public func cancel() {
        lock.lock()
        let run = !cancelled
        cancelled = true
        lock.unlock()
        if run { onCancel() }
    }

    deinit { cancel() }
}

/// The live, thread-safe cockpit model for one or more hosts.
///
/// Read `state` at any time (a value copy). Subscribe with `observe` or
/// `updates()`; notifications are coalesced (`coalesceInterval`) and
/// delivered on a background queue, so UI code hops to its own thread.
/// Changes come from the backends (event stream, resync) and from the
/// clock, which ticks once a second so sparklines and timers move.
public final class CockpitStore: @unchecked Sendable {
    private let lock = NSLock()
    private var current: CockpitState
    private var backends: [String: CockpitBackend] = [:]
    private var observers: [UUID: @Sendable (CockpitState) -> Void] = [:]
    private var notifyPending = false
    private var timers: [DispatchSourceTimer] = []
    /// Set on stores made by `CockpitStore.sample()`.
    var sampleSimulator: SampleCockpit?
    private let notifyQueue = DispatchQueue(label: "glance.cockpit.notify")
    private let clock: @Sendable () -> Date

    /// Delay used to merge bursts of changes into one notification.
    public var coalesceInterval: TimeInterval = 0.05
    /// Sees every decoded event before it is applied (for logging tools).
    public var eventTap: (@Sendable (String, EventEnvelope) -> Void)?
    /// Every raw event payload, per host (for recording fixtures).
    public var rawTap: (@Sendable (String, String) -> Void)?

    public init(hosts: [HostState] = [], backends: [CockpitBackend] = [], clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
        var state = CockpitState(now: clock())
        state.hosts = hosts
        current = state
        for backend in backends { self.backends[backend.hostID] = backend }
    }

    /// The local server (from its registration file) plus every enabled host
    /// in `hosts.json`.
    public static func live(
        config: CockpitConfig = .standard(), includeLocal: Bool = true, includeRemote: Bool = true,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> CockpitStore {
        var hosts: [HostState] = []
        var backends: [CockpitBackend] = []
        if includeLocal {
            let service = OpenCodeDiscovery.discover(environment: environment, home: home)
            hosts.append(HostState(id: "local", name: LiveBackend.localName(), url: service?.url, isLocal: true))
            backends.append(LiveBackend(hostID: "local") {
                guard let service = OpenCodeDiscovery.discover(environment: environment, home: home),
                    let url = URL(string: service.url)
                else { return nil }
                return ServerEndpoint(url: url, password: service.password)
            })
        }
        for host in includeRemote ? config.hosts : [] where host.isEnabled && host.id != "local" {
            hosts.append(HostState(id: host.id, name: host.displayName, url: host.url))
            let endpoint = URL(string: host.url).map { ServerEndpoint(url: $0, password: host.password) }
            backends.append(LiveBackend(hostID: host.id) { endpoint })
        }
        return CockpitStore(hosts: hosts, backends: backends)
    }

    /// One server at a known URL (e.g. `glance-watch --url`).
    public static func single(id: String = "local", name: String? = nil, endpoint: ServerEndpoint) -> CockpitStore {
        let host = HostState(id: id, name: name ?? endpoint.url.host ?? id, url: endpoint.url.absoluteString, isLocal: id == "local")
        return CockpitStore(hosts: [host], backends: [LiveBackend(hostID: id) { endpoint }])
    }

    /// Adds (or replaces) the backend for its host, e.g. agents that report
    /// through hooks and appear after the store started. Not started here.
    public func addBackend(_ backend: CockpitBackend) {
        withLock { backends[backend.hostID] = backend }
    }

    // MARK: Lifecycle

    public func start() {
        let all = withLock { Array(backends.values) }
        for backend in all { backend.start(store: self) }
        startTimer(interval: 1) { [weak self] in self?.tick() }
    }

    public func stop() {
        let all = withLock { Array(backends.values) }
        for backend in all { backend.stop() }
        let stopped: [DispatchSourceTimer] = withLock {
            defer { timers.removeAll() }
            return timers
        }
        for timer in stopped { timer.cancel() }
    }

    /// Runs `handler` every `interval` seconds until `stop()`.
    func startTimer(interval: TimeInterval, _ handler: @escaping @Sendable () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler(handler: handler)
        withLock { timers.append(timer) }
        timer.resume()
    }

    /// Moves the clock forward so time-based views (sparklines, run timers)
    /// update even when no events arrive.
    public func tick() {
        let now = clock()
        update { state in
            state.now = max(state.now, now)
        }
    }

    // MARK: State and subscriptions

    public var state: CockpitState { withLock { current } }

    public var now: Date { clock() }

    /// Calls `handler` with the new state after changes (coalesced). It runs
    /// on a background queue. Keep the returned object alive.
    public func observe(_ handler: @escaping @Sendable (CockpitState) -> Void) -> CockpitObservation {
        let id = UUID()
        withLock { observers[id] = handler }
        return CockpitObservation { [weak self] in
            self?.withLock { _ = self?.observers.removeValue(forKey: id) }
        }
    }

    /// The current state, then every coalesced change. Slow consumers only
    /// ever see the newest state.
    public func updates() -> AsyncStream<CockpitState> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuation.yield(self.state)
            let observation = self.observe { continuation.yield($0) }
            continuation.onTermination = { _ in observation.cancel() }
        }
    }

    /// Mutates the state under the lock and schedules a notification.
    public func update(_ body: (inout CockpitState) -> Void) {
        let changed: Bool = withLock {
            let before = current
            body(&current)
            // The reducer bumps `revision` on every change it makes; only
            // other edits (clock ticks, replacements) need a full compare.
            if current.revision != before.revision { return true }
            guard current != before else { return false }
            current.revision += 1
            return true
        }
        if changed { scheduleNotify() }
    }

    private func scheduleNotify() {
        let schedule: Bool = withLock {
            if notifyPending { return false }
            notifyPending = true
            return true
        }
        guard schedule else { return }
        notifyQueue.asyncAfter(deadline: .now() + coalesceInterval) { [weak self] in
            guard let self else { return }
            let (state, handlers): (CockpitState, [@Sendable (CockpitState) -> Void]) = self.withLock {
                self.notifyPending = false
                return (self.current, Array(self.observers.values))
            }
            for handler in handlers { handler(state) }
        }
    }

    // MARK: Input from backends

    public func apply(_ envelope: EventEnvelope, host: String) {
        eventTap?(host, envelope)
        let now = clock()
        update { CockpitReducer.apply(envelope, host: host, to: &$0, now: now) }
    }

    public func resync(_ snapshot: HostSnapshot, host: String) {
        let now = clock()
        update { CockpitReducer.resync(snapshot, host: host, in: &$0, now: now) }
    }

    public func setConnection(_ connection: HostConnection, host: String) {
        update { CockpitReducer.setConnection(connection, host: host, in: &$0) }
    }

    /// Fills in a session that so far was only known from an event.
    public func merge(_ info: SessionInfo, host: String) {
        update { CockpitReducer.merge(info, host: host, in: &$0) }
    }

    // MARK: Control

    private func backend(_ host: String) throws -> CockpitBackend {
        guard let backend = withLock({ backends[host] }) else { throw CockpitError.unknownHost(host) }
        return backend
    }

    private func perform<T>(_ host: String, _ body: (CockpitBackend) async throws -> T) async throws -> T {
        let backend = try backend(host)
        do {
            return try await body(backend)
        } catch {
            throw CockpitError.from(error)
        }
    }

    /// Answers a permission request. The request leaves the state at once.
    public func reply(to permission: PendingPermission, _ decision: PermissionDecision) async throws {
        do {
            try await perform(permission.session.host) {
                try await $0.replyPermission(sessionID: permission.session.id, requestID: permission.id, decision: decision)
            }
        } catch let error as CockpitError {
            // Gone on the server: drop it here too, then report.
            if error.meansSettled {
                update { CockpitReducer.resolvePermission(permission.id, host: permission.session.host, in: &$0) }
            }
            throw error
        }
        update { CockpitReducer.resolvePermission(permission.id, host: permission.session.host, in: &$0) }
    }

    /// Answers a question form. Keys are field keys; use a string for a
    /// single choice or free text and an array of strings for multiselect.
    public func answer(_ question: PendingQuestion, _ answer: [String: JSONValue]) async throws {
        do {
            try await perform(question.session.host) {
                try await $0.replyForm(sessionID: question.session.id, formID: question.id, answer: answer)
            }
        } catch let error as CockpitError {
            if error.meansSettled {
                update { CockpitReducer.resolveQuestion(question.id, host: question.session.host, in: &$0) }
            }
            throw error
        }
        update { CockpitReducer.resolveQuestion(question.id, host: question.session.host, in: &$0) }
    }

    /// Picks one option for every question: `choices[i]` answers field `i`.
    /// A multiselect field gets a one-element array.
    public func answer(_ question: PendingQuestion, choosing choices: [String]) async throws {
        var answer: [String: JSONValue] = [:]
        for (field, choice) in zip(question.fields, choices) {
            answer[field.key] = field.allowsMultiple ? .array([.string(choice)]) : .string(choice)
        }
        try await self.answer(question, answer)
    }

    /// Dismisses a question without answering; the agent sees it declined.
    public func cancel(_ question: PendingQuestion) async throws {
        try await perform(question.session.host) { try await $0.cancelForm(sessionID: question.session.id, formID: question.id) }
        update { CockpitReducer.resolveQuestion(question.id, host: question.session.host, in: &$0) }
    }

    /// Sends a message. `steer` interjects in a running session; `queue`
    /// waits for the current run to finish. Idle sessions start a run.
    public func send(_ text: String, to session: SessionRef, delivery: PromptDelivery = .steer) async throws {
        try await perform(session.host) { try await $0.prompt(sessionID: session.id, text: text, delivery: delivery) }
    }

    public func send(_ reply: QuickReply, to session: SessionRef) async throws {
        try await send(reply.text, to: session, delivery: reply.delivery)
    }

    public func interrupt(_ session: SessionRef) async throws {
        try await perform(session.host) { try await $0.interrupt(sessionID: session.id) }
    }

    /// Creates a session from a preset and sends its prompt, if any.
    @discardableResult
    public func launch(_ preset: Preset) async throws -> SessionRef {
        if preset.model != nil && preset.modelRef == nil {
            throw CockpitError.rejected("model must be provider/model, got \(preset.model!)")
        }
        let id = try await perform(preset.host) {
            try await $0.createSession(directory: preset.directory, agent: preset.agent, model: preset.modelRef, title: preset.title ?? preset.name)
        }
        let ref = SessionRef(host: preset.host, id: id)
        if let prompt = preset.prompt, !prompt.isEmpty {
            try await send(prompt, to: ref)
        }
        return ref
    }

    /// Runs a slash command (name without the slash) in a session.
    public func runCommand(_ name: String, arguments: String = "", in session: SessionRef) async throws {
        let command = name.hasPrefix("/") ? String(name.dropFirst()) : name
        try await perform(session.host) { try await $0.runCommand(sessionID: session.id, name: command, arguments: arguments) }
    }

    /// Slash commands available in a session's project.
    public func commands(for session: SessionRef) async throws -> [CommandInfo] {
        guard let directory = state.session(session)?.directory else { throw CockpitError.unknownSession(session) }
        return try await perform(session.host) { try await $0.commands(directory: directory) }
    }

    // MARK: Helpers

    @discardableResult
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

extension CockpitReducer {
    /// Updates the descriptive fields of one session from REST.
    public static func merge(_ info: SessionInfo, host: String, in state: inout CockpitState) {
        let ref = SessionRef(host: host, id: info.id)
        let created = info.time.map { Date(timeIntervalSince1970: $0.created / 1000) } ?? state.now
        var s = state.sessions[ref] ?? CockpitSession(ref: ref, createdAt: created)
        s.createdAt = created
        s.isPlaceholder = false
        s.directory = info.location?.directory ?? s.directory
        s.projectID = info.projectID ?? s.projectID
        s.parentID = info.parentID ?? s.parentID
        s.title = info.title ?? s.title
        s.agent = info.agent ?? s.agent
        s.model = info.model ?? s.model
        if !s.usageKnown {
            s.cost = info.cost ?? s.cost
            s.tokens = info.tokens ?? s.tokens
            s.usageKnown = true
        }
        if !s.isRunning, s.outcome == nil, let outcome = info.outcome.flatMap(RunOutcome.init(rawValue:)) { s.outcome = outcome }
        state.sessions[ref] = s
        state.revision += 1
    }
}
