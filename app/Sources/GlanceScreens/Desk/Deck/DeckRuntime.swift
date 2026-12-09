import Foundation
import GlanceCore

/// What a key's state probe found.
public struct KeyReading: Equatable, Sendable {
    public var lit: Bool
    /// Short text shown big on the key (`45%`, `PASS`, `3`).
    public var value: String?
    /// Replaces the key's label.
    public var label: String?
    public var icon: String?
    public var tone: HUD.Tone?
    /// The probe itself failed (shown small on the key).
    public var error: String?
    /// A unit drawn small after `value` (`°C`, `%`, `W`).
    public var unit: String?
    /// A few small words beside the main thing (`70%`, `PLAYING`, `SET 21.0`).
    public var note: String?
    /// The key is drawn faded: what it shows is old, or the thing is out of reach.
    public var dimmed: Bool

    public init(
        lit: Bool, value: String? = nil, label: String? = nil, icon: String? = nil, tone: HUD.Tone? = nil, error: String? = nil,
        unit: String? = nil, note: String? = nil, dimmed: Bool = false
    ) {
        self.lit = lit
        self.value = value
        self.label = label
        self.icon = icon
        self.tone = tone
        self.error = error
        self.unit = unit
        self.note = note
        self.dimmed = dimmed
    }
}

/// Turns a state command's output into a reading. Pure, for tests.
public enum DeckStateReader {
    /// - `field` picks a value out of JSON output first.
    /// - Output that is a JSON object with `lit`, `value`, `label`, `icon`
    ///   or `tone` sets those directly (a script can drive the whole key).
    /// - Otherwise `on` (a regular expression) decides lit; without it,
    ///   success does. `show` puts the first line on the key.
    public static func read(_ spec: DeckStateSpec, output: String, succeeded: Bool) -> KeyReading {
        var text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if let field = spec.field {
            guard let value = jsonValue(text, path: field) else {
                return KeyReading(lit: false, error: succeeded ? "no \(field) in reply" : "failed")
            }
            text = value
        } else if text.hasPrefix("{"), let rich = richReading(text) {
            return rich
        }
        let lit: Bool
        if let on = spec.on, let re = try? NSRegularExpression(pattern: on, options: [.caseInsensitive]) {
            lit = succeeded && re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        } else {
            lit = succeeded
        }
        var value: String?
        if spec.show {
            value = text.split(whereSeparator: \.isNewline).first.map { String($0.trimmingCharacters(in: .whitespaces).prefix(24)) }
            if value?.isEmpty ?? true { value = nil }
        }
        return KeyReading(lit: lit, value: value)
    }

    static func richReading(_ text: String) -> KeyReading? {
        guard let data = text.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let known = ["lit", "value", "label", "icon", "tone"]
        guard known.contains(where: { o[$0] != nil }) else { return nil }
        func string(_ k: String) -> String? {
            guard let v = o[k], !(v is NSNull) else { return nil }
            return (v as? String) ?? "\(v)"
        }
        return KeyReading(
            lit: (o["lit"] as? Bool) ?? false, value: string("value"), label: string("label"), icon: string("icon"),
            tone: string("tone").flatMap(DeckParser.parseTone))
    }

    /// `state`, `attributes.brightness`, `items.0.name`.
    static func jsonValue(_ text: String, path: String) -> String? {
        guard let data = text.data(using: .utf8), var node = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        for part in path.split(separator: ".") {
            if let o = node as? [String: Any], let next = o[String(part)] {
                node = next
            } else if let a = node as? [Any], let i = Int(part), a.indices.contains(i) {
                node = a[i]
            } else {
                return nil
            }
        }
        switch node {
        case let s as String: return s
        case let b as Bool: return b ? "true" : "false"
        case let n as NSNumber: return n.stringValue
        case is NSNull: return nil
        default:
            guard let d = try? JSONSerialization.data(withJSONObject: node) else { return nil }
            return String(decoding: d, as: UTF8.self)
        }
    }
}

/// How an action ended.
public enum DeckOutcome: Equatable, Sendable {
    case done(String?)
    case failed(String)
}

/// One key's run-time status.
public struct DeckKeyStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case running(since: Date)
        case done(at: Date, message: String?)
        case failed(at: Date, reason: String)
    }

    public var phase: Phase = .idle
    public var reading: KeyReading?
    var polling = false
    var lastPoll = Date.distantPast

    public init(phase: Phase = .idle, reading: KeyReading? = nil) {
        self.phase = phase
        self.reading = reading
    }

    public var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }
}

/// Carries out deck actions and polls key state, off the drawing queue.
/// Results land in `status`, read by the screen on every frame.
public final class DeckRuntime: @unchecked Sendable {
    let services: DeskServices
    /// Starts an agent from a preset by name; returns its title.
    let launch: (@Sendable (String) async throws -> String)?
    /// Shows a page on this board (board nil) or another one.
    let showPage: (@Sendable (String, String?) -> Bool)?
    let now: @Sendable () -> Date

    private let lock = NSLock()
    private var statuses: [String: DeckKeyStatus] = [:]
    private var pendingDeckPage: String?
    private var pollEverything = false
    private var tasks: [Task<Void, Never>] = []

    /// How long a result stays on a key.
    static let doneTime: TimeInterval = 1.6
    static let failedTime: TimeInterval = 5
    static let defaultTimeout: TimeInterval = 30

    public init(
        services: DeskServices, launch: (@Sendable (String) async throws -> String)? = nil,
        showPage: (@Sendable (String, String?) -> Bool)? = nil, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.services = services
        self.launch = launch
        self.showPage = showPage
        self.now = now
    }

    // MARK: Status

    public func status(_ id: String) -> DeckKeyStatus {
        lock.locked { statuses[id] ?? DeckKeyStatus() }
    }

    /// Gallery and tests: put a key into a state without running anything.
    public func preset(_ id: String, _ status: DeckKeyStatus) {
        lock.locked { statuses[id] = status }
    }

    /// Whether anything runs or a result is still showing (the page then
    /// keeps redrawing).
    public var isAnimating: Bool {
        let t = now()
        return lock.locked {
            statuses.values.contains { s in
                switch s.phase {
                case .idle: return false
                case .running: return true
                case .done(let at, _): return t.timeIntervalSince(at) < DeckRuntime.doneTime
                case .failed(let at, _): return t.timeIntervalSince(at) < DeckRuntime.failedTime
                }
            }
        }
    }

    /// A deck page asked for by a `deck` action inside `steps`, once.
    func takeDeckPageRequest() -> String? {
        lock.locked {
            defer { pendingDeckPage = nil }
            return pendingDeckPage
        }
    }

    // MARK: Polling

    /// Starts state polls that are due for the keys on the visible page.
    /// `allowed` says whether a key may run its state command (approved, and
    /// the file is trusted). Call on every frame.
    func poll(_ keys: [(id: String, key: DeckKey)], allowed: (DeckKey) -> Bool) {
        let t = now()
        let everything = lock.locked { () -> Bool in
            defer { pollEverything = false }
            return pollEverything
        }
        for (id, key) in keys {
            guard let spec = key.state else { continue }
            if case .probe(.playing) = spec.source {
                let playing = services.nowPlaying.snapshot().current?.state == .playing
                lock.locked { statuses[id, default: DeckKeyStatus()].reading = KeyReading(lit: playing) }
                continue
            }
            guard allowed(key) else { continue }
            let due: Bool = lock.locked {
                let s = statuses[id, default: DeckKeyStatus()]
                guard !s.polling else { return false }
                guard everything || t.timeIntervalSince(s.lastPoll) >= spec.interval else { return false }
                statuses[id, default: DeckKeyStatus()].polling = true
                statuses[id, default: DeckKeyStatus()].lastPoll = t
                return true
            }
            guard due else { continue }
            track(Task.detached { [self] in
                let reading = await self.readState(spec, key: key, previous: self.status(id).reading)
                self.lock.locked {
                    statuses[id, default: DeckKeyStatus()].reading = reading
                    statuses[id, default: DeckKeyStatus()].polling = false
                }
            })
        }
    }

    /// `previous` is what the key shows now: an entity key keeps it when
    /// its instance does not answer.
    func readState(_ spec: DeckStateSpec, key: DeckKey, previous: KeyReading? = nil) async -> KeyReading {
        switch spec.source {
        case .entity(let entity):
            let r = await services.http.send(HomeAssistant.stateRequest(entity.server, entity.id), timeout: spec.timeout)
            return HomeAssistant.reading(entity, status: r.status, body: r.body, error: r.error, previous: previous)
        case .run(let script, let cwd):
            let r = await services.runner.run(.shell(script, directory: cwd, environment: ["GLANCE_KEY": key.label]), timeout: spec.timeout)
            if r.launchError != nil || r.timedOut { return KeyReading(lit: false, error: r.failureReason) }
            return DeckStateReader.read(spec, output: r.output, succeeded: r.succeeded)
        case .http(let request):
            let r = await services.http.send(request, timeout: spec.timeout)
            if let error = r.error { return KeyReading(lit: false, error: error) }
            return DeckStateReader.read(spec, output: r.body, succeeded: (200..<300).contains(r.status ?? 0))
        case .probe(let probe):
            guard let command = services.platform.probeCommand(probe) else { return KeyReading(lit: false, error: "not supported here") }
            let r = await services.runner.run(command, timeout: spec.timeout)
            guard let reading = services.platform.readProbe(probe, r) else { return KeyReading(lit: false, error: r.succeeded ? "no reading" : r.failureReason) }
            return KeyReading(lit: reading.lit, value: spec.show ? reading.value : nil)
        }
    }

    // MARK: Actions

    /// Runs `action` for key `id` in the background.
    func perform(_ action: DeckAction, key: DeckKey, id: String) {
        let started = now()
        let fresh: Bool = lock.locked {
            if statuses[id]?.isRunning == true { return false }
            statuses[id, default: DeckKeyStatus()].phase = .running(since: started)
            return true
        }
        guard fresh else { return }
        track(Task.detached { [self] in
            let outcome = await self.execute(action, key: key)
            if case .entity = action, case .done = outcome, let spec = key.state, key.entity?.kind.showsState == true {
                // A lamp's key ends in the lamp's new state, not in a tick:
                // give Home Assistant a moment, read the entity again, and
                // show that. The other keys on the page look again too.
                try? await Task.sleep(nanoseconds: UInt64(HomeAssistant.rereadDelay * 1e9))
                let reading = await self.readState(spec, key: key, previous: self.status(id).reading)
                let t = self.now()
                self.lock.locked {
                    statuses[id, default: DeckKeyStatus()].reading = reading
                    statuses[id, default: DeckKeyStatus()].lastPoll = t
                    statuses[id, default: DeckKeyStatus()].phase = .idle
                    pollEverything = true
                }
                return
            }
            let t = self.now()
            self.lock.locked {
                switch outcome {
                case .done(let message): statuses[id, default: DeckKeyStatus()].phase = .done(at: t, message: message)
                case .failed(let reason): statuses[id, default: DeckKeyStatus()].phase = .failed(at: t, reason: reason)
                }
                // A press usually changes some state (mute, a lamp): look again now.
                pollEverything = true
            }
        })
    }

    /// Does one action and says how it went.
    public func execute(_ action: DeckAction, key: DeckKey) async -> DeckOutcome {
        let platform = services.platform
        switch action {
        case .run(let script, let cwd, let timeout):
            let r = await services.runner.run(
                .shell(script, directory: cwd, environment: ["GLANCE_KEY": key.label]), timeout: timeout ?? DeckRuntime.defaultTimeout)
            return r.succeeded ? .done(DeckRuntime.lastLine(r.output)) : .failed(r.failureReason)
        case .open(let target):
            return await runPlatform(platform.open(target))
        case .app(let name):
            return await runPlatform(platform.app(name))
        case .keys(let chord):
            return await runPlatform(platform.keystroke(chord))
        case .text(let text):
            return await runPlatform(platform.type(text))
        case .media(let key):
            if key.isTransport, services.nowPlaying.snapshot().current != nil {
                do {
                    try await services.nowPlaying.send(DeckRuntime.control(key))
                    return .done(nil)
                } catch {
                    return .failed("\(error)")
                }
            }
            return await runPlatform(platform.media(key))
        case .http(let request, let timeout):
            let r = await services.http.send(request, timeout: timeout ?? 10)
            if let error = r.error { return .failed(error) }
            guard let status = r.status else { return .failed("no reply") }
            return (200..<300).contains(status) ? .done(nil) : .failed("HTTP \(status)")
        case .page(let page, let board):
            guard let showPage else { return .failed("no pages here") }
            return showPage(page, board) ? .done(nil) : .failed(board == nil ? "no page \(page)" : "no page \(page) on \(board!)")
        case .deck(let page):
            lock.locked { pendingDeckPage = page }
            return .done(nil)
        case .launch(let preset):
            guard let launch else { return .failed("no agent cockpit") }
            do {
                return .done(try await launch(preset))
            } catch {
                return .failed("\(error)")
            }
        case .entity(let call):
            return await callHome(call)
        case .steps(let steps, let delay):
            var last: String?
            for (i, step) in steps.enumerated() {
                if i > 0, delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
                switch await execute(step, key: key) {
                case .done(let message): last = message ?? last
                case .failed(let reason): return .failed("step \(i + 1): \(reason)")
                }
            }
            return .done(last)
        }
    }

    /// Calls a Home Assistant service. A lock or an alarm is asked for its
    /// state first and gets the opposite.
    private func callHome(_ call: HomeCall) async -> DeckOutcome {
        func failure(_ r: (status: Int?, body: String, error: String?)) -> DeckOutcome? {
            if let error = r.error { return .failed("Home Assistant: \(error)") }
            guard let status = r.status else { return .failed("Home Assistant: no reply") }
            if status == 401 || status == 403 { return .failed("Home Assistant refused the token") }
            return (200..<300).contains(status) ? nil : .failed("Home Assistant: HTTP \(status)")
        }
        var service = call.service
        if service == nil {
            let r = await services.http.send(HomeAssistant.stateRequest(call.server, call.entity), timeout: 5)
            if let failed = failure(r) { return failed }
            let state = ((try? JSONSerialization.jsonObject(with: Data(r.body.utf8))) as? [String: Any])?["state"] as? String
            guard let state, state != "unavailable", let found = HomeKind(entity: call.entity).service(forState: state) else {
                return .failed("\(call.entity) is unavailable")
            }
            service = found
        }
        guard let service else { return .failed("no service") }
        let r = await services.http.send(HomeAssistant.callRequest(call, service: service), timeout: 10)
        return failure(r) ?? .done(nil)
    }

    private func runPlatform(_ command: Result<HostCommand, DeskError>) async -> DeckOutcome {
        switch command {
        case .failure(let e): return .failed(e.description)
        case .success(let c):
            let r = await services.runner.run(c, timeout: 10)
            return r.succeeded ? .done(nil) : .failed(r.failureReason)
        }
    }

    static func control(_ key: MediaKey) -> MediaControl {
        switch key {
        case .play: return .play
        case .pause: return .pause
        case .next: return .next
        case .previous: return .previous
        case .stop: return .stop
        default: return .playPause
        }
    }

    /// The last non-empty output line, short enough for a banner.
    static func lastLine(_ output: String) -> String? {
        output.split(whereSeparator: \.isNewline).last.map { String($0.trimmingCharacters(in: .whitespaces).prefix(48)) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func track(_ task: Task<Void, Never>) {
        lock.locked {
            tasks.removeAll { $0.isCancelled }
            if tasks.count > 64 { tasks.removeFirst(tasks.count - 64) }
            tasks.append(task)
        }
    }

    /// Waits for everything started so far (tests).
    public func settle() async {
        let all = lock.locked { tasks }
        for t in all { await t.value }
    }
}
