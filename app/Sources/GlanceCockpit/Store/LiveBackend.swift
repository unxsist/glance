import Foundation

/// A real OpenCode server: event stream in, REST for resync and control.
///
/// On every (re)connect it resyncs over REST. Events that arrive while the
/// resync is in flight are held back and applied after the snapshot, so a
/// change is never overwritten by an older listing.
public final class LiveBackend: CockpitBackend, @unchecked Sendable {
    public let hostID: String
    private let resolve: @Sendable () -> ServerEndpoint?
    private let stream: EventStream
    private weak var store: CockpitStore?
    private let lock = NSLock()
    private var resyncing = false
    private var held: [EventEnvelope] = []
    private var generation = 0
    private var fetching: Set<String> = []

    /// How many recent sessions a resync lists.
    public var sessionLimit = 50
    /// Idle sessions whose last messages are fetched for the terminal view.
    public var recentTranscripts = 6

    public init(hostID: String, options: EventStream.Options = EventStream.Options(), resolve: @escaping @Sendable () -> ServerEndpoint?) {
        self.hostID = hostID
        self.resolve = resolve
        self.stream = EventStream(options: options, resolve: resolve)
    }

    static func localName() -> String {
        let name = ProcessInfo.processInfo.hostName
        let short = name.split(separator: ".").first.map(String.init) ?? name
        return short.isEmpty || short == "localhost" ? "This machine" : short
    }

    public func start(store: CockpitStore) {
        self.store = store
        let host = hostID
        store.setConnection(.connecting, host: host)
        stream.onState = { [weak self, weak store] state in
            guard let store else { return }
            switch state {
            case .connecting: store.setConnection(.connecting, host: host)
            case .live: break  // reported after the resync, when the data is there
            case .authFailed(let reason): store.setConnection(.authFailed(reason), host: host)
            case .unreachable(let reason): store.setConnection(.unreachable(reason), host: host)
            case .stopped: store.setConnection(.offline, host: host)
            }
            if case .live = state {} else { self?.cancelResync() }
        }
        stream.onOpen = { [weak self] in self?.beginResync() }
        stream.onEvent = { [weak self] envelope in self?.receive(envelope) }
        stream.onRaw = { [weak store] raw in store?.rawTap?(host, raw) }
        stream.start()
    }

    public func stop() {
        stream.onState = nil
        stream.stop()
        cancelResync()
        store?.setConnection(.offline, host: hostID)
    }

    // MARK: Events and resync

    private func receive(_ envelope: EventEnvelope) {
        if case .connected = envelope.event { return }
        lock.lock()
        if resyncing {
            held.append(envelope)
            lock.unlock()
            return
        }
        lock.unlock()
        store?.apply(envelope, host: hostID)
        fetchIfPlaceholder(envelope.event.sessionID)
    }

    private func cancelResync() {
        lock.lock()
        generation += 1
        resyncing = false
        held.removeAll()
        lock.unlock()
    }

    private func beginResync() {
        lock.lock()
        generation += 1
        let mine = generation
        resyncing = true
        held.removeAll()
        lock.unlock()
        Task { await self.resync(generation: mine) }
    }

    private func resync(generation mine: Int) async {
        guard let client = client() else { return }
        do {
            let snapshot = try await Self.fetchSnapshot(client: client, sessionLimit: sessionLimit, recentTranscripts: recentTranscripts)
            let applied: Bool = locked {
                guard mine == generation, let store else { return false }
                // Apply snapshot and held events under our lock so no live
                // event slips in between them.
                store.resync(snapshot, host: hostID)
                for envelope in held { store.apply(envelope, host: hostID) }
                held.removeAll()
                resyncing = false
                return true
            }
            if applied { store?.setConnection(.live, host: hostID) }
        } catch {
            guard locked({ mine == generation }) else { return }
            let failure = CockpitError.from(error)
            if failure == .unauthorized {
                store?.setConnection(.authFailed("server rejected the password"), host: hostID)
            } else {
                store?.setConnection(.unreachable("resync failed: \(failure)"), host: hostID)
            }
            // Try again with a fresh connection.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            stream.reconnect()
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Everything a resync needs, fetched concurrently where possible.
    static func fetchSnapshot(client: OpenCodeClient, sessionLimit: Int, recentTranscripts: Int) async throws -> HostSnapshot {
        async let infoTask = client.info()
        async let sessionsTask = client.sessions(limit: sessionLimit)
        async let activeTask = client.activeSessionIDs()
        var sessions = try await sessionsTask
        let active = try await activeTask
        let version = try? await infoTask

        // Running sessions older than the listing still matter.
        let listed = Set(sessions.map(\.id))
        for id in active.subtracting(listed) {
            if let info = try? await client.session(id: id) { sessions.append(info) }
        }

        // Only running sessions can be blocked on a request.
        var permissions: [PermissionRequest] = []
        var forms: [FormInfo] = []
        var messages: [String: [SessionMessage]] = [:]
        let idle = sessions.filter { !active.contains($0.id) }
        // Recent sessions for the terminal view, and failed ones so their error shows.
        let transcriptIDs = Array(active) + idle.prefix(recentTranscripts).map(\.id)
            + idle.filter { $0.outcome == "failed" }.prefix(recentTranscripts).map(\.id)
        try await withThrowingTaskGroup(of: (String, [PermissionRequest], [FormInfo], [SessionMessage]?).self) { group in
            for id in Set(transcriptIDs) {
                let isActive = active.contains(id)
                group.addTask {
                    let p = isActive ? ((try? await client.permissions(sessionID: id)) ?? []) : []
                    let f = isActive ? ((try? await client.forms(sessionID: id)) ?? []) : []
                    let m = try? await client.messages(sessionID: id, limit: 8)
                    return (id, p, f, m)
                }
            }
            for try await (id, p, f, m) in group {
                permissions += p
                forms += f
                if let m { messages[id] = m }
            }
        }
        return HostSnapshot(
            sessions: sessions, active: active, permissions: permissions, forms: forms, messages: messages,
            serverVersion: version?.version)
    }

    /// Fetches details for a session first seen in an event.
    private func fetchIfPlaceholder(_ sessionID: String?) {
        guard let sessionID, let store else { return }
        let ref = SessionRef(host: hostID, id: sessionID)
        guard store.state.session(ref)?.isPlaceholder == true else { return }
        lock.lock()
        let start = fetching.insert(sessionID).inserted
        lock.unlock()
        guard start, let client = client() else { return }
        Task {
            defer { _ = self.locked { self.fetching.remove(sessionID) } }
            if let info = try? await client.session(id: sessionID) { self.store?.merge(info, host: self.hostID) }
        }
    }

    private func client() -> OpenCodeClient? {
        resolve().map { OpenCodeClient(baseURL: $0.url, password: $0.password) }
    }

    private func requireClient() throws -> OpenCodeClient {
        guard let client = client() else { throw CockpitError.hostOffline("no server registered") }
        return client
    }

    // MARK: Control

    public func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws {
        try await requireClient().replyPermission(sessionID: sessionID, requestID: requestID, decision: decision)
    }

    public func replyForm(sessionID: String, formID: String, answer: [String: JSONValue]) async throws {
        try await requireClient().replyForm(sessionID: sessionID, formID: formID, answer: answer)
    }

    public func cancelForm(sessionID: String, formID: String) async throws {
        try await requireClient().cancelForm(sessionID: sessionID, formID: formID)
    }

    public func prompt(sessionID: String, text: String, delivery: PromptDelivery) async throws {
        try await requireClient().prompt(sessionID: sessionID, text: text, delivery: delivery)
    }

    public func interrupt(sessionID: String) async throws {
        try await requireClient().interrupt(sessionID: sessionID)
    }

    public func createSession(directory: String, agent: String?, model: ModelRef?, title: String?) async throws -> String {
        try await requireClient().createSession(directory: directory, agent: agent, model: model, title: title).id
    }

    public func runCommand(sessionID: String, name: String, arguments: String) async throws {
        try await requireClient().runCommand(sessionID: sessionID, name: name, arguments: arguments)
    }

    public func commands(directory: String) async throws -> [CommandInfo] {
        try await requireClient().commands(directory: directory)
    }
}
