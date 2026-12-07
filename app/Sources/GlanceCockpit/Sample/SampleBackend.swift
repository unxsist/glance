import Foundation

/// Serves one host of a `SampleCockpit` to a store, so control actions on
/// the sample store visibly do something (approve, answer, prompt, ...).
final class SampleBackend: CockpitBackend, @unchecked Sendable {
    let hostID: String
    let simulator: SampleCockpit
    weak var store: CockpitStore?

    init(hostID: String, simulator: SampleCockpit) {
        self.hostID = hostID
        self.simulator = simulator
    }

    func start(store: CockpitStore) { self.store = store }
    func stop() {}

    private func run<T>(_ body: () throws -> T) throws -> T {
        guard simulator.state.host(hostID)?.connection == .live else { throw CockpitError.hostOffline(hostID) }
        let result = try body()
        store?.replace(with: simulator.state)
        return result
    }

    func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws {
        try run { try simulator.replyPermission(host: hostID, sessionID: sessionID, requestID: requestID, decision: decision) }
    }

    func replyForm(sessionID: String, formID: String, answer: [String: JSONValue]) async throws {
        try run { try simulator.replyForm(host: hostID, sessionID: sessionID, formID: formID, answer: answer, cancelled: false) }
    }

    func cancelForm(sessionID: String, formID: String) async throws {
        try run { try simulator.replyForm(host: hostID, sessionID: sessionID, formID: formID, answer: [:], cancelled: true) }
    }

    func prompt(sessionID: String, text: String, delivery: PromptDelivery) async throws {
        try run { try simulator.prompt(host: hostID, sessionID: sessionID, text: text, delivery: delivery) }
    }

    func interrupt(sessionID: String) async throws {
        try run { try simulator.interrupt(host: hostID, sessionID: sessionID) }
    }

    func createSession(directory: String, agent: String?, model: ModelRef?, title: String?) async throws -> String {
        try run { try simulator.createSession(host: hostID, directory: directory, agent: agent, model: model, title: title) }
    }

    func runCommand(sessionID: String, name: String, arguments: String) async throws {
        try await prompt(sessionID: sessionID, text: "/\(name) \(arguments)".trimmingCharacters(in: .whitespaces), delivery: .steer)
    }

    func commands(directory: String) async throws -> [CommandInfo] {
        try run {
            [
                CommandInfo(name: "review", description: "review changes [commit|branch|pr], defaults to uncommitted"),
                CommandInfo(name: "init", description: "guided AGENTS.md setup"),
                CommandInfo(name: "goal", description: "keep working until an objective is met"),
            ]
        }
    }
}

extension CockpitStore {
    /// A store backed by `SampleCockpit`: rich fake state, and control
    /// actions that act on it. Nothing touches the network. Time stands still
    /// until you call `advanceSample(by:)` or `startSampleAnimation()`.
    public static func sample(seed: UInt64 = 2026) -> CockpitStore {
        let simulator = SampleCockpit(seed: seed)
        let backends = simulator.state.hosts.map { SampleBackend(hostID: $0.id, simulator: simulator) }
        let store = CockpitStore(hosts: simulator.state.hosts, backends: backends, clock: { simulator.now })
        store.sampleSimulator = simulator
        simulator.sink = { [weak store] host, envelope in store?.eventTap?(host, envelope) }
        store.replace(with: simulator.state)
        for backend in backends { backend.start(store: store) }
        return store
    }

    /// Runs the sample simulation forward. No effect on a live store.
    public func advanceSample(by seconds: TimeInterval) {
        guard let simulator = sampleSimulator else { return }
        simulator.advance(by: seconds)
        replace(with: simulator.state)
    }

    /// Advances the sample in real time (times `speed`) on a timer until
    /// `stop()`. No effect on a live store.
    public func startSampleAnimation(speed: Double = 1, interval: TimeInterval = 0.1) {
        guard sampleSimulator != nil else { return }
        startTimer(interval: interval) { [weak self] in self?.advanceSample(by: interval * speed) }
    }

    /// Replaces the whole state (used by the sample backend).
    func replace(with state: CockpitState) {
        update { $0 = state }
    }
}
