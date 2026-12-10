import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `t3.json` in Glance's config folder. Nothing in it is needed for the T3
/// Code on this computer; it turns the source off, or points Glance at T3
/// servers this computer's own T3 is not linked to. See `docs/t3.md`.
public struct T3Config: Equatable, Sendable, Decodable {
    public var enabled = true
    /// The T3 home to read instead of `$T3CODE_HOME` / `~/.t3`.
    public var home: String?
    /// The `t3` command, when it is not where Glance looks.
    public var command: String?
    public var servers: [Server] = []

    /// A T3 server on another machine that Glance reads directly.
    public struct Server: Equatable, Sendable, Decodable {
        /// Where the server answers, e.g. `http://devbox:3773`.
        public var url: String
        /// The machine's name on the board. Default: the name T3 gives it.
        public var name: String?
        /// A one-time code from `t3 auth pairing create --scope
        /// orchestration:read` on that machine. Used once; Glance keeps the
        /// sign-in it gets for it.
        public var pairingCode: String?
        public var enabled: Bool?

        public init(url: String, name: String? = nil, pairingCode: String? = nil, enabled: Bool? = nil) {
            self.url = url
            self.name = name
            self.pairingCode = pairingCode
            self.enabled = enabled
        }
    }

    public init(enabled: Bool = true, home: String? = nil, command: String? = nil, servers: [Server] = []) {
        self.enabled = enabled
        self.home = home
        self.command = command
        self.servers = servers
    }

    enum CodingKeys: String, CodingKey { case enabled, home, command, servers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        home = try c.decodeIfPresent(String.self, forKey: .home)
        command = try c.decodeIfPresent(String.self, forKey: .command)
        servers = try c.decodeIfPresent([Server].self, forKey: .servers) ?? []
    }

    public static func file(in directory: URL) -> URL { directory.appendingPathComponent("t3.json") }

    /// Turns the source on or off in the file, keeping everything else in
    /// it. Written privately: the file may hold pairing codes.
    public static func setEnabled(_ enabled: Bool, in directory: URL) throws {
        var fields: [String: JSONValue] = [:]
        if let data = try? Data(contentsOf: file(in: directory)) {
            guard let object = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file(in: directory).path])
            }
            fields = object
        }
        fields["enabled"] = .bool(enabled)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try CockpitConfig.writePrivately(try encoder.encode(JSONValue.object(fields)), to: file(in: directory))
    }

    /// Reads the file. Missing: the defaults. Broken: the defaults and what
    /// is wrong with it, so a typo does not silently turn the source on or off.
    public static func load(from directory: URL) -> (config: T3Config, problem: String?) {
        guard let data = try? Data(contentsOf: file(in: directory)) else { return (T3Config(), nil) }
        do {
            return (try JSONDecoder().decode(T3Config.self, from: data), nil)
        } catch {
            return (T3Config(), "t3.json is not readable; using the defaults")
        }
    }
}

/// What the T3 Code source is doing, for the control API and `glance-watch t3`.
public struct T3Status: Equatable, Sendable {
    /// `off`, `absent` (no T3 Code on this computer and no servers listed),
    /// `stopped` (T3 Code is here but its server is not running), `starting`,
    /// `live`, or `error`.
    public var state: String
    public var detail: String?
    /// T3 Code has run on this computer (its data folder exists).
    public var installed: Bool
    public var servers: [Server]

    public struct Server: Equatable, Sendable {
        /// The cockpit host its sessions are under.
        public var host: String
        public var name: String
        public var url: String
        /// This computer's own T3 server, found by itself.
        public var isLocal: Bool
        public var version: String?
        /// `starting`, `live`, `signin` (needs a pairing code), or `error`.
        public var state: String
        public var detail: String?
        public var machines: [Machine]

        public init(
            host: String, name: String, url: String, isLocal: Bool, version: String? = nil, state: String, detail: String? = nil,
            machines: [Machine] = []
        ) {
            self.host = host
            self.name = name
            self.url = url
            self.isLocal = isLocal
            self.version = version
            self.state = state
            self.detail = detail
            self.machines = machines
        }
    }

    public struct Machine: Equatable, Sendable {
        public var id: String
        public var name: String
        /// Reached through the server's link to it.
        public var linked: Bool
        /// `reachable`, `unreachable` or `expired`.
        public var status: String
        public var threads: Int
        public var running: Int
        public var needsYou: Int

        public init(id: String, name: String, linked: Bool, status: String, threads: Int = 0, running: Int = 0, needsYou: Int = 0) {
            self.id = id
            self.name = name
            self.linked = linked
            self.status = status
            self.threads = threads
            self.running = running
            self.needsYou = needsYou
        }
    }

    public init(state: String, detail: String? = nil, installed: Bool = false, servers: [Server] = []) {
        self.state = state
        self.detail = detail
        self.installed = installed
        self.servers = servers
    }
}

/// Puts T3 Code's threads into the cockpit: those of the T3 server on this
/// computer and of every machine that server is linked to, plus servers
/// listed in `t3.json`.
///
/// It finds the server by its runtime file, signs in by itself with a
/// read-only pairing code from the `t3` command, and polls T3's outside-agent
/// endpoint (`/mcp`): the thread list often, a thread's detail only when it
/// changed. Read-only: T3 does not let an outside client approve, so the
/// board shows the request and says to answer in T3 Code. `docs/t3.md` has
/// the findings behind each choice.
public final class T3Source: @unchecked Sendable {
    public struct Options: Sendable {
        /// Glance's config folder: `t3.json` is read there, and the sign-in
        /// is kept there in `t3-state.json`.
        public var configDirectory: URL
        public var environment: [String: String]
        public var home: URL
        /// Overrides `$GLANCE_T3`, which overrides `t3.json`.
        public var enabled: Bool?
        public var session: URLSession
        public var processAlive: @Sendable (Int32) -> Bool
        /// Makes the one-time code for the local server; tests replace it.
        public var pairingCode: @Sendable (_ command: URL, _ home: URL) throws -> String
        /// Finished threads stay on the board this long after their last change.
        public var recentWindow: TimeInterval = 15 * 60
        /// A machine that stopped answering keeps its sessions this long.
        public var unreachableGrace: TimeInterval = 120
        public var log: (@Sendable (String) -> Void)?

        public init(
            configDirectory: URL = CockpitConfig.standard().directory,
            environment: [String: String] = ProcessInfo.processInfo.environment,
            home: URL = FileManager.default.homeDirectoryForCurrentUser
        ) {
            self.configDirectory = configDirectory
            self.environment = environment
            self.home = home
            session = .shared
            processAlive = { AgentHub.isAlive($0) }
            pairingCode = { try T3Pairing.code(command: $0, home: $1) }
        }
    }

    public let store: CockpitStore
    public let options: Options
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var endpoints: [String: Endpoint] = [:]
    private var supervisor: Task<Void, Never>?
    private var summary = T3Status(state: "starting")
    private var published: T3Status?
    private var onStatus: (@Sendable () -> Void)?
    private var saved: Saved?

    public init(store: CockpitStore, options: Options = Options(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.options = options
        self.clock = clock
    }

    deinit { stop() }

    /// The source for the engine's own cockpit, or nil inside a test run:
    /// it reads the user's real T3 home and signs in to their server, which
    /// no test may do by accident (tests build a `T3Source` with their own
    /// folders instead).
    public static func automatic(store: CockpitStore, log: (@Sendable (String) -> Void)? = nil) -> T3Source? {
        guard !isTestRun else { return nil }
        var options = Options()
        options.log = log
        return T3Source(store: store, options: options)
    }

    static var isTestRun: Bool {
        let environment = ProcessInfo.processInfo.environment
        if environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil { return true }
        // SwiftPM's runners, old and new, on Linux and macOS.
        if let tool = ProcessInfo.processInfo.arguments.first,
           tool.hasSuffix(".xctest") || tool.hasSuffix("/xctest") || tool.hasSuffix("-test-runner") || tool.contains("/swiftpm-testing-helper") {
            return true
        }
        return NSClassFromString("XCTestCase") != nil || NSClassFromString("XCTest.XCTestCase") != nil
    }

    /// `$GLANCE_T3`: `off` or `on` (also 0/1, false/true, no/yes). Nil when
    /// unset or anything else, and `t3.json` decides.
    static func switchValue(_ value: String?) -> Bool? {
        switch value?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "off", "0", "false", "no": return false
        case "on", "1", "true", "yes": return true
        default: return nil
        }
    }

    // MARK: Lifetime

    /// Starts watching: looks for servers every few seconds and follows
    /// each one found until `stop()`.
    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard supervisor == nil else { return }
        supervisor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let delay = self.reconcile(follow: true)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    public func stop() {
        lock.lock()
        let tasks = [supervisor] + endpoints.values.map(\.task)
        supervisor = nil
        for endpoint in endpoints.values { endpoint.task = nil }
        lock.unlock()
        for task in tasks { task?.cancel() }
    }

    /// Reads the settings again now, e.g. right after they were changed,
    /// instead of at the next look a few seconds on.
    public func reload() {
        let following = locked { supervisor != nil }
        _ = reconcile(follow: following)
    }

    public var status: T3Status {
        lock.lock()
        defer { lock.unlock() }
        return summary
    }

    /// Called after `status` changed, on the thread that changed it: the
    /// engine sends its state again, so an app shows T3 Code as found,
    /// signing in or stuck without waiting for a thread to move.
    public var statusChanged: (@Sendable () -> Void)? {
        get { locked { onStatus } }
        set { locked { onStatus = newValue } }
    }

    /// Looks for servers and reads each one once, now. What `start()` does
    /// on a timer; tests and `glance-watch t3` call it directly. Returns how
    /// long to wait before the next round.
    @discardableResult
    public func pollOnce() async -> TimeInterval {
        var delay = reconcile(follow: false)
        let all = locked { Array(endpoints.values) }
        await withTaskGroup(of: TimeInterval.self) { group in
            for endpoint in all { group.addTask { await self.poll(endpoint) } }
            for await next in group { delay = min(delay, next) }
        }
        publish()
        return delay
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: Which servers

    /// One server being followed. Only its own polling touches it, except
    /// `wanted` and `report`, which are read and written under the lock.
    private final class Endpoint: @unchecked Sendable {
        let host: String
        let origin: URL
        var wanted: Wanted
        var report: T3Status.Server
        var task: Task<Void, Never>?

        var client: T3Client?
        var credential: T3Credential?
        var own: T3Environment?
        var links: [T3Link] = []
        var linksAt: Date?
        var machines: [String: Machine] = [:]
        var failingSince: Date?
        var signInAfter: Date?
        var signInFailures = 0

        init(host: String, origin: URL, wanted: Wanted) {
            self.host = host
            self.origin = origin
            self.wanted = wanted
            report = T3Status.Server(
                host: host, name: wanted.name ?? T3Reducer.appName, url: origin.absoluteString, isLocal: wanted.server != nil,
                version: wanted.server?.version, state: "starting", detail: nil, machines: [])
        }
    }

    private struct Wanted: Equatable {
        var origin: URL
        var name: String?
        /// The local server, from its runtime file. Nil for a listed one.
        var server: T3Server?
        var command: String?
        var pairingCode: String?
    }

    /// What is known of one machine between polls.
    private struct Machine {
        var snapshot: T3MachineSnapshot
        var recent: [T3Thread] = []
        var recentAt: Date?
        var projectsAt: Date?
        var driversAt: Date?
        var read: [String: Read] = [:]
        var failingSince: Date?
        var linkStatus = "reachable"

        struct Read {
            var updatedAt: Date?
            var itemCount: Int?
            var status: String
            var at: Date
        }
    }

    static func host(for origin: URL) -> String {
        let address = (origin.host ?? "server") + (origin.port.map { "-\($0)" } ?? "")
        return T3Reducer.localHost + "-" + String(address.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// Reads `t3.json` and the runtime file, starts following servers that
    /// appeared and lets go of those that went. Returns the supervisor's delay.
    private func reconcile(follow: Bool) -> TimeInterval {
        let loaded = T3Config.load(from: options.configDirectory)
        let config = loaded.config
        let enabled = options.enabled ?? T3Source.switchValue(options.environment["GLANCE_T3"]) ?? config.enabled
        var wanted: [String: Wanted] = [:]
        var installed = false
        if enabled {
            let homes = config.home.map { [URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)] }
                ?? T3Discovery.homes(environment: options.environment, home: options.home)
            installed = homes.contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent("userdata").path) }
            if let server = homes.lazy.compactMap({ T3Discovery.server(in: $0, processAlive: self.options.processAlive) }).first {
                wanted[T3Reducer.localHost] = Wanted(origin: server.origin, name: nil, server: server, command: config.command, pairingCode: nil)
            }
            for listed in config.servers where listed.enabled != false {
                guard let url = URL(string: listed.url.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true, url.host != nil else { continue }
                wanted[T3Source.host(for: url)] = Wanted(origin: url, name: listed.name, server: nil, command: nil, pairingCode: listed.pairingCode)
            }
        }

        lock.lock()
        var gone: [Endpoint] = []
        for (host, endpoint) in endpoints where wanted[host]?.origin != endpoint.origin {
            gone.append(endpoint)
            endpoints[host] = nil
        }
        var fresh: [Endpoint] = []
        for (host, want) in wanted {
            if let endpoint = endpoints[host] {
                endpoint.wanted = want
            } else {
                let endpoint = Endpoint(host: host, origin: want.origin, wanted: want)
                endpoints[host] = endpoint
                fresh.append(endpoint)
            }
        }
        if follow {
            for endpoint in endpoints.values where endpoint.task == nil {
                endpoint.task = Task { [weak self, weak endpoint] in
                    while !Task.isCancelled {
                        guard let self, let endpoint else { return }
                        let delay = await self.poll(endpoint)
                        self.publish()
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    }
                }
            }
        }
        summary.installed = installed
        summary.state = !enabled ? "off" : wanted.isEmpty ? (installed ? "stopped" : "absent") : summary.state
        summary.detail = loaded.problem
        lock.unlock()

        for endpoint in gone {
            endpoint.task?.cancel()
            store.update { T3Reducer.remove(host: endpoint.host, from: &$0) }
            options.log?("t3: no longer following \(endpoint.host)")
        }
        for endpoint in fresh {
            store.addBackend(T3HostBackend(hostID: endpoint.host))
            options.log?("t3: found a server (\(endpoint.host))")
        }
        publish()
        return wanted.isEmpty ? 10 : 5
    }

    /// Rebuilds the overall status from each server's.
    private func publish() {
        lock.lock()
        summary.servers = endpoints.values.map(\.report).sorted { ($0.isLocal ? 0 : 1, $0.host) < ($1.isLocal ? 0 : 1, $1.host) }
        if summary.state != "off", !summary.servers.isEmpty {
            let states = Set(summary.servers.map(\.state))
            summary.state = states.contains("live") ? "live" : states.contains("starting") ? "starting" : "error"
            if summary.state != "live", summary.detail == nil { summary.detail = summary.servers.compactMap(\.detail).first }
        }
        let notify = summary != published ? onStatus : nil
        published = summary
        lock.unlock()
        notify?()
    }

    // MARK: Reading one server

    /// Reads one server once and puts the result in the store. Returns how
    /// long to wait before reading it again.
    private func poll(_ e: Endpoint) async -> TimeInterval {
        let now = clock()
        let wanted = locked { e.wanted }
        do {
            try await signIn(e, wanted, now: now)
            guard let client = e.client else { return 10 }
            if e.own == nil { e.own = try await client.environment() }
            guard let own = e.own else { return 10 }
            if e.linksAt.map({ now.timeIntervalSince($0) >= 15 }) ?? true {
                do {
                    e.links = try await client.links().filter { $0.environmentID != own.id }
                } catch T3Error.tool {
                    // The server answered, but not with its links: keep the
                    // ones known and go on with its own threads.
                }
                e.linksAt = now
            }

            // The server's own threads fail the whole read; a linked machine
            // that does not answer only loses its own.
            let ownLabel = wanted.name ?? own.label
            var targets: [(link: T3Link?, previous: Machine)] = [
                (nil, e.machines[own.id] ?? Machine(snapshot: T3MachineSnapshot(environmentID: own.id, label: ownLabel)))
            ]
            targets[0].previous.snapshot.label = ownLabel
            for link in e.links {
                var machine = e.machines[link.environmentID] ?? Machine(snapshot: T3MachineSnapshot(environmentID: link.environmentID, label: link.label, isLinked: true))
                machine.snapshot.label = link.label
                machine.linkStatus = link.status
                targets.append((link, machine))
            }
            let window = options.recentWindow
            var machines: [String: Machine] = [:]
            var ownFailure: Error?
            await withTaskGroup(of: (Machine, Error?).self) { group in
                for target in targets {
                    group.addTask {
                        var machine = target.previous
                        guard target.link?.isReachable ?? true else {
                            machine.failingSince = machine.failingSince ?? now
                            return (machine, nil)
                        }
                        do {
                            try await T3Source.read(&machine, client: client, linked: target.link != nil, now: now, recentWindow: window)
                            machine.failingSince = nil
                            return (machine, nil)
                        } catch {
                            machine.failingSince = machine.failingSince ?? now
                            return (machine, error)
                        }
                    }
                }
                for await (machine, error) in group {
                    machines[machine.snapshot.environmentID] = machine
                    if let error {
                        if !machine.snapshot.isLinked || error as? T3Error == .unauthorized { ownFailure = ownFailure ?? error }
                        else { machines[machine.snapshot.environmentID]?.linkStatus = "unreachable" }
                    }
                }
            }
            if let ownFailure { throw ownFailure }
            e.machines = machines
            e.failingSince = nil
            e.signInFailures = 0
            apply(e, wanted, state: "live", detail: nil, connection: .live, now: now)
            let busy = machines.values.contains { $0.snapshot.threads.contains(where: \.isActive) }
            return busy ? 2 : 5
        } catch {
            return failed(e, wanted, error, now: now)
        }
    }

    private func failed(_ e: Endpoint, _ wanted: Wanted, _ error: Error, now: Date) -> TimeInterval {
        let reason = (error as? T3Error)?.description ?? error.localizedDescription
        var state = "error"
        var connection = HostConnection.unreachable(reason)
        var delay: TimeInterval = 15
        switch error as? T3Error {
        case .unauthorized:
            // Revoked, expired, or another server now answers there: the
            // kept sign-in is of no use, get a new one on the next round.
            forget(e)
            e.signInFailures += 1
            connection = .connecting
            state = "starting"
            delay = min(60, Double(1 << min(e.signInFailures, 6)))
        case .command:
            state = wanted.server == nil ? "signin" : "error"
            connection = .authFailed(reason)
            delay = 30
        case .unreachable:
            e.client = nil
        default:
            break
        }
        e.failingSince = e.failingSince ?? now
        if now.timeIntervalSince(e.failingSince ?? now) >= options.unreachableGrace { e.machines = [:] }
        if state == "error" { options.log?("t3: \(e.host): \(reason)") }
        apply(e, wanted, state: state, detail: reason, connection: connection, now: now)
        return delay
    }

    /// Writes what is known of a server into the store and its status.
    private func apply(_ e: Endpoint, _ wanted: Wanted, state: String, detail: String?, connection: HostConnection, now: Date) {
        let grace = options.unreachableGrace
        let shown = e.machines.values
            .filter { $0.failingSince.map { now.timeIntervalSince($0) < grace } ?? true }
            .map(\.snapshot).sorted { ($0.isLinked ? 1 : 0, $0.label) < ($1.isLinked ? 1 : 0, $1.label) }
        let isLocal = wanted.server != nil
        let name = isLocal ? T3Reducer.appName : "\(T3Reducer.appName) (\(wanted.name ?? e.own?.label ?? e.origin.host ?? "server"))"
        // Nothing to show and nothing wrong: stay out of the host list, as
        // when T3 is not there at all. A failure keeps the host, to say so.
        store.update { cockpit in
            T3Reducer.apply(shown, host: e.host, name: name, isLocalServer: isLocal, now: now, to: &cockpit)
            if let index = cockpit.hosts.firstIndex(where: { $0.id == e.host }) {
                cockpit.hosts[index].name = name
                cockpit.hosts[index].connection = connection
                cockpit.hosts[index].url = e.origin.absoluteString
                cockpit.hosts[index].serverVersion = e.own?.version ?? wanted.server?.version
            }
        }
        let sessions = store.state.sessions
        var report = T3Status.Server(
            host: e.host, name: name, url: e.origin.absoluteString, isLocal: isLocal, version: e.own?.version ?? wanted.server?.version,
            state: state, detail: detail, machines: [])
        for machine in e.machines.values.sorted(by: { ($0.snapshot.isLinked ? 1 : 0, $0.snapshot.label) < ($1.snapshot.isLinked ? 1 : 0, $1.snapshot.label) }) {
            let threads = machine.snapshot.threads
            // Count from the store, so a thread shown through its agent's
            // own hooks still counts for its machine.
            let waiting = threads.filter { thread in
                T3Reducer.waitingText(thread, machine.snapshot.details[thread.id]) != nil
                    || sessions.values.contains { $0.t3Thread == thread.id && $0.needsYou }
            }.count
            report.machines.append(T3Status.Machine(
                id: machine.snapshot.environmentID, name: machine.snapshot.label, linked: machine.snapshot.isLinked,
                status: machine.failingSince == nil ? "reachable" : (machine.linkStatus == "reachable" ? "unreachable" : machine.linkStatus),
                threads: threads.count, running: threads.filter(\.isActive).count, needsYou: waiting))
        }
        lock.lock()
        e.report = report
        lock.unlock()
    }

    /// Lists a machine's threads and reads those that changed.
    private static func read(_ m: inout Machine, client: T3Client, linked: Bool, now: Date, recentWindow: TimeInterval) async throws {
        let environment = linked ? m.snapshot.environmentID : nil
        let active = try await client.threads(environment: environment, statuses: T3Thread.activeStatuses, limit: 50)
        let activeIDs = Set(active.map(\.id))
        // A thread that just left the active list finished: look at once,
        // not at the next slow round.
        let finished = m.snapshot.threads.contains { $0.isActive && !activeIDs.contains($0.id) }
        if finished || m.recentAt.map({ now.timeIntervalSince($0) >= 10 }) ?? true {
            let listed = try await client.threads(environment: environment, unsettled: true, limit: 25)
            m.recent = listed.filter { !$0.isActive }
            m.recentAt = now
        }
        let threads = active + m.recent.filter { thread in
            !activeIDs.contains(thread.id) && now.timeIntervalSince(thread.updatedAt ?? thread.createdAt ?? now) < recentWindow
        }
        m.snapshot.threads = threads
        m.snapshot.reachable = true

        let unknownProject = threads.contains { $0.projectID.map { m.snapshot.projects[$0] == nil } ?? false }
        if m.projectsAt.map({ now.timeIntervalSince($0) >= (unknownProject ? 10 : 120) }) ?? true {
            if let projects = try? await client.projects(environment: environment) {
                m.snapshot.projects = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            }
            m.projectsAt = now
        }
        let unknownProvider = threads.contains { $0.providerInstanceID.map { m.snapshot.drivers[$0] == nil } ?? false }
        if m.driversAt.map({ now.timeIntervalSince($0) >= (unknownProvider ? 60 : 600) }) ?? true {
            if let drivers = try? await client.providerDrivers(environment: environment) { m.snapshot.drivers = drivers }
            m.driversAt = now
        }

        let ids = Set(threads.map(\.id))
        m.snapshot.details = m.snapshot.details.filter { ids.contains($0.key) }
        m.read = m.read.filter { ids.contains($0.key) }
        var due = threads.filter { thread in
            guard let read = m.read[thread.id] else { return true }
            if read.updatedAt != thread.updatedAt || read.itemCount != thread.itemCount || read.status != thread.status { return true }
            // T3 does not promise that every step moves `updatedAt`.
            return thread.isActive && now.timeIntervalSince(read.at) >= 10
        }
        func rank(_ thread: T3Thread) -> Int { thread.status == "waiting" ? 0 : thread.isActive ? 1 : 2 }
        due.sort { (rank($0), $1.updatedAt ?? .distantPast) < (rank($1), $0.updatedAt ?? .distantPast) }
        // A few per round: a board is no reason to read fifty threads at once.
        for thread in due.prefix(8) {
            do {
                m.snapshot.details[thread.id] = try await client.detail(thread: thread, environment: environment)
            } catch let error as T3Error where error == .unauthorized {
                throw error
            } catch T3Error.unreachable(let reason) {
                throw T3Error.unreachable(reason)
            } catch {
                // One thread that cannot be read does not hide the others.
            }
            m.read[thread.id] = Machine.Read(updatedAt: thread.updatedAt, itemCount: thread.itemCount, status: thread.status, at: now)
        }
    }

    // MARK: Signing in

    /// The sign-ins Glance keeps, by server address, and the one-time codes
    /// already spent (as hashes), so a used code is not tried over and over.
    private struct Saved: Codable {
        var credentials: [String: T3Credential] = [:]
        var usedCodes: [String: String] = [:]
    }

    private var stateFile: URL { options.configDirectory.appendingPathComponent("t3-state.json") }

    private func loadSaved() -> Saved {
        lock.lock()
        defer { lock.unlock() }
        if let saved { return saved }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let loaded = (try? Data(contentsOf: stateFile)).flatMap { try? decoder.decode(Saved.self, from: $0) } ?? Saved()
        saved = loaded
        return loaded
    }

    private func save(_ change: (inout Saved) -> Void) {
        var next = loadSaved()
        change(&next)
        lock.lock()
        saved = next
        lock.unlock()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: options.configDirectory, withIntermediateDirectories: true)
            try CockpitConfig.writePrivately(try encoder.encode(next), to: stateFile)
        } catch {
            options.log?("t3: could not keep the sign-in: \(error.localizedDescription)")
        }
    }

    private func forget(_ e: Endpoint) {
        e.client = nil
        e.credential = nil
        e.own = nil
        save { $0.credentials[e.origin.absoluteString] = nil }
    }

    private static func fingerprint(_ code: String) -> String {
        T3Crypto.sha256(Array(code.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Makes sure `e` has a client with a sign-in that still has time left.
    private func signIn(_ e: Endpoint, _ wanted: Wanted, now: Date) async throws {
        // The local sign-in costs nothing to renew, so do it days early; a
        // listed server needs a new code from its owner, so use it to the end.
        let margin: TimeInterval = wanted.server != nil ? 2 * 86400 : 300
        if e.client != nil, let credential = e.credential, credential.expiresAt.timeIntervalSince(now) > margin { return }
        let key = e.origin.absoluteString
        if let kept = loadSaved().credentials[key], kept.expiresAt.timeIntervalSince(now) > margin {
            e.credential = kept
            e.client = T3Client(origin: e.origin, token: kept.token, session: options.session)
            return
        }
        if let after = e.signInAfter, now < after, e.client != nil { return }
        if let after = e.signInAfter, now < after { throw T3Error.command(e.report.detail ?? "waiting to sign in again") }
        e.signInAfter = now.addingTimeInterval(min(600, 30 * Double(1 << min(e.signInFailures, 4))))

        // Is it T3 Code at all? Asked before any code is sent there.
        _ = try await T3Client.environment(at: e.origin, session: options.session)
        let code: String
        if let server = wanted.server {
            let explicit = wanted.command.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            guard let command = explicit ?? T3Discovery.command(t3Home: server.home, environment: options.environment, home: options.home) else {
                throw T3Error.command("T3 Code runs here, but its t3 command was not found. Install it in T3 Code (Settings, About, t3 command) or set GLANCE_T3_CLI to it.")
            }
            let make = options.pairingCode
            code = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try make(command, server.home) })
                }
            }
        } else {
            let name = wanted.name ?? e.origin.host ?? "the server"
            let how = "Run `t3 auth pairing create --scope orchestration:read` on \(name) and put the code in t3.json."
            guard let listed = wanted.pairingCode?.trimmingCharacters(in: .whitespacesAndNewlines), !listed.isEmpty else {
                throw T3Error.command("\(name) needs a pairing code. \(how)")
            }
            guard loadSaved().usedCodes[key] != T3Source.fingerprint(listed) else {
                throw T3Error.command("The sign-in to \(name) ended and its pairing code was already used. \(how)")
            }
            code = listed
        }
        do {
            let credential = try await T3Client.signIn(origin: e.origin, pairingCode: code, session: options.session, now: now)
            e.credential = credential
            e.client = T3Client(origin: e.origin, token: credential.token, session: options.session)
            e.own = nil
            e.signInAfter = nil
            save {
                $0.credentials[key] = credential
                if wanted.server == nil { $0.usedCodes[key] = T3Source.fingerprint(code) }
            }
            options.log?("t3: signed in to \(e.host) (read-only)")
        } catch let error as T3Error {
            e.signInFailures += 1
            if case .tool(let message) = error { throw T3Error.command("T3 Code did not accept the pairing code: \(message)") }
            throw error
        }
    }
}

/// The cockpit's handle on a T3 host. Everything is refused: T3 lets an
/// outside client watch, not act (see `docs/t3.md`).
final class T3HostBackend: CockpitBackend, @unchecked Sendable {
    let hostID: String

    init(hostID: String) { self.hostID = hostID }

    func start(store: CockpitStore) {}
    func stop() {}

    private var refusal: CockpitError { .rejected("Do this in \(T3Reducer.appName); the board can only watch its threads") }

    func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws { throw refusal }
    func replyForm(sessionID: String, formID: String, answer: [String: JSONValue]) async throws { throw refusal }
    func cancelForm(sessionID: String, formID: String) async throws { throw refusal }
    func prompt(sessionID: String, text: String, delivery: PromptDelivery) async throws { throw refusal }
    func interrupt(sessionID: String) async throws { throw refusal }
    func createSession(directory: String, agent: String?, model: ModelRef?, title: String?) async throws -> String { throw refusal }
    func runCommand(sessionID: String, name: String, arguments: String) async throws { throw refusal }
    func commands(directory: String) async throws -> [CommandInfo] { [] }
}
