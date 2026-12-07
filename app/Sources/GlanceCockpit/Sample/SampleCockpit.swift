import Foundation

/// A deterministic fake cockpit for screen development and screenshots.
///
/// Four hosts (two live, one unreachable, one with a bad token) and ten
/// sessions covering every status: running ones that stream text and call
/// tools, a subagent, a pending permission, a pending question, a retrying
/// session, and done, failed and idle ones. An hour of cost history and two
/// minutes of token throughput are filled in, so sparklines are lively at
/// time zero.
///
/// Everything flows through the real reducer as synthetic events, so the
/// sample exercises the same code as a live server. Same seed and time,
/// same state:
///
///     let state = SampleCockpit.state(at: context.time)   // pure, cached
///
/// or, for interactive previews where control actions should do something:
///
///     let store = CockpitStore.sample()
///     store.startSampleAnimation()          // or store.advanceSample(by: 0.5)
public final class SampleCockpit: @unchecked Sendable {
    /// Wall-clock time of `time == 0`: Monday 2026-12-07 14:30 UTC.
    public static let epoch = Date(timeIntervalSince1970: 1_796_653_800)
    /// Seconds simulated before time zero so transcripts and sparklines
    /// already have content.
    static let warmUp: TimeInterval = 90
    static let step: TimeInterval = 0.1

    public let seed: UInt64
    public private(set) var state: CockpitState
    /// Seconds since `epoch`.
    public private(set) var time: TimeInterval
    /// Called with every synthetic event, after it is applied.
    var sink: ((String, EventEnvelope) -> Void)?

    private var rng: SplitMix64
    private var actors: [SessionRef: Actor] = [:]
    private var actorOrder: [SessionRef] = []
    private var counter = 0
    private let lock = NSRecursiveLock()

    public var now: Date { SampleCockpit.epoch.addingTimeInterval(time) }

    public init(seed: UInt64 = 2026) {
        self.seed = seed
        rng = SplitMix64(seed: seed)
        time = -SampleCockpit.warmUp
        state = CockpitState(now: SampleCockpit.epoch.addingTimeInterval(-SampleCockpit.warmUp))
        setUp()
        advanceUnlocked(by: SampleCockpit.warmUp)
    }

    // MARK: Time

    /// Moves the simulation forward.
    public func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        advanceUnlocked(by: seconds)
    }

    private func advanceUnlocked(by seconds: TimeInterval) {
        guard seconds > 0 else { return }
        let end = time + seconds
        while time + SampleCockpit.step <= end + 1e-9 {
            time += SampleCockpit.step
            for ref in actorOrder { tickActor(ref) }
        }
        time = end
        state.now = max(state.now, now)
    }

    /// The state at `time` seconds after the epoch. Moves forward from the
    /// current time, or starts over when asked for an earlier time.
    public func state(at time: TimeInterval) -> CockpitState {
        lock.lock()
        defer { lock.unlock() }
        if time < self.time - 1e-9 { reset() }
        advanceUnlocked(by: time - self.time)
        return state
    }

    private func reset() {
        rng = SplitMix64(seed: seed)
        time = -SampleCockpit.warmUp
        state = CockpitState(now: now)
        actors = [:]
        actorOrder = []
        counter = 0
        setUp()
        advanceUnlocked(by: SampleCockpit.warmUp)
    }

    private static let shared = SampleCockpit()

    /// Pure-looking convenience for renderers: the default sample at
    /// `time` seconds (0 is the canonical screenshot). Thread-safe.
    public static func state(at time: TimeInterval) -> CockpitState {
        shared.state(at: time)
    }

    // MARK: Setup

    private func setUp() {
        state.hosts = [
            HostState(id: "studio", name: "Studio", url: "http://127.0.0.1:49374", isLocal: true, connection: .live),
            HostState(id: "buildbox", name: "Buildbox", url: "http://192.168.1.40:49374", connection: .live),
            HostState(id: "laptop", name: "Laptop", url: "http://192.168.1.52:49374", connection: .unreachable("connection refused")),
            HostState(id: "pi", name: "Pi", url: "http://192.168.1.60:49374", connection: .authFailed("token expired")),
        ]
        state.hosts[0].serverVersion = "2.4.5"
        state.hosts[1].serverVersion = "2.4.5"

        let sonnet = ModelRef(id: "claude-sonnet-5.5", providerID: "anthropic")
        let opus = ModelRef(id: "claude-opus-5.5", providerID: "anthropic")
        let gpt = ModelRef(id: "gpt-6.2-sol", providerID: "openai")
        let flash = ModelRef(id: "deepseek-v4.1-flash", providerID: "deepseek")
        let start = SampleCockpit.epoch.addingTimeInterval(-SampleCockpit.warmUp)

        func info(_ id: String, _ dir: String, _ title: String, agent: String = "build", model: ModelRef, cost: Double, ageMinutes: Double, parent: String? = nil, outcome: String? = nil) -> SessionInfo {
            let created = (start.timeIntervalSince1970 - ageMinutes * 60) * 1000
            let tokens = TokenUsage(input: cost * 90_000, output: cost * 6_000, reasoning: cost * 1_500, cache: .init(read: cost * 400_000, write: cost * 20_000))
            var json: [String: JSONValue] = [
                "id": .string(id), "projectID": .string("prj_" + dir), "agent": .string(agent),
                "model": ["id": .string(model.id), "providerID": .string(model.providerID)],
                "cost": .number(cost),
                "time": ["created": .number(created), "updated": .number(created + ageMinutes * 30_000)],
                "title": .string(title), "location": ["directory": .string("/Users/sam/code/\(dir)")],
            ]
            if let parent { json["parentID"] = .string(parent) }
            if let outcome { json["outcome"] = .string(outcome) }
            var decoded = try! JSONDecoder().decode(SessionInfo.self, from: JSONEncoder().encode(JSONValue.object(json)))
            decoded.tokens = tokens
            return decoded
        }

        let studio = [
            info("ses_glance01", "glance", "Stream frames over serial", model: sonnet, cost: 2.41, ageMinutes: 38),
            info("ses_glance02", "glance", "Find the serial reset code", agent: "explore", model: flash, cost: 0.06, ageMinutes: 3, parent: "ses_glance01"),
            info("ses_api01", "billing-api", "Migrate billing to Stripe v12", model: opus, cost: 4.87, ageMinutes: 52),
            info("ses_web01", "website", "Pick a chart library", agent: "plan", model: sonnet, cost: 0.38, ageMinutes: 9),
            info("ses_dot01", "dotfiles", "Tidy zsh config", model: flash, cost: 0.04, ageMinutes: 70, outcome: "succeeded"),
            info("ses_notes01", "notes", "Summarise design review", model: sonnet, cost: 0.21, ageMinutes: 95, outcome: "interrupted"),
        ]
        let buildbox = [
            info("ses_infra01", "infra", "Fix flaky deploy pipeline", model: gpt, cost: 1.12, ageMinutes: 24),
            info("ses_ml01", "ml-pipeline", "Speed up feature extraction", model: opus, cost: 3.36, ageMinutes: 31),
            info("ses_docs01", "docs", "Write 0.2 release notes", model: sonnet, cost: 0.92, ageMinutes: 47, outcome: "failed"),
            info("ses_mob01", "mobile", "Dark mode for settings", model: sonnet, cost: 1.58, ageMinutes: 63, outcome: "succeeded"),
        ]
        CockpitReducer.resync(HostSnapshot(sessions: studio, serverVersion: "2.4.5"), host: "studio", in: &state, now: start)
        CockpitReducer.resync(HostSnapshot(sessions: buildbox, serverVersion: "2.4.5"), host: "buildbox", in: &state, now: start)
        for (ref, session) in state.sessions {
            costs[ref] = session.cost
            tokenTotals[ref] = session.tokens
        }

        // An hour of spending and two minutes of throughput, so the
        // sparklines have shape before anything happens.
        for minute in 0..<60 {
            let t = Double(minute)
            let perMinute = 0.15 + 0.07 * sin(t / 6.5) + 0.05 * sin(t / 2.3 + 1) + 0.04 * rng.unit()
                + (minute > 38 && minute < 47 ? 0.12 : 0)
            state.costHistory.add(max(0.01, perMinute), at: start.addingTimeInterval(-Double(60 - minute) * 60))
        }

        add("studio", "ses_glance01", Scripts.glance, loop: true, rate: 210)
        add("studio", "ses_glance02", Scripts.explore, loop: true, rate: 320, delay: 6)
        add("studio", "ses_api01", Scripts.billing, rate: 150)
        add("studio", "ses_web01", Scripts.charts, rate: 180, delay: 2)
        add("studio", "ses_dot01", Scripts.dotfiles, rate: 300, delay: 1)
        add("studio", "ses_notes01", Scripts.notes, rate: 200, delay: 3)
        add("buildbox", "ses_infra01", Scripts.infra, loop: true, rate: 170, delay: 4)
        add("buildbox", "ses_ml01", Scripts.ml, rate: 140, delay: 30)
        add("buildbox", "ses_docs01", Scripts.docs, rate: 230, delay: 5)
        add("buildbox", "ses_mob01", Scripts.mobile, rate: 260, delay: 2)
    }

    private var costs: [SessionRef: Double] = [:]
    private var tokenTotals: [SessionRef: TokenUsage] = [:]

    private func add(_ host: String, _ id: String, _ script: [Beat], loop: Bool = false, rate: Double, delay: TimeInterval = 0) {
        let ref = SessionRef(host: host, id: id)
        var actor = Actor(script: script, loop: loop, charsPerSecond: rate)
        actor.wait = delay
        actors[ref] = actor
        actorOrder.append(ref)
    }

    // MARK: Simulation

    private func nextID(_ prefix: String) -> String {
        counter += 1
        return "\(prefix)_\(String(format: "%05d", counter))"
    }

    private func emit(_ host: String, _ type: String, _ data: [String: JSONValue]) {
        guard let envelope = EventDecoder.decode(Self.encode(type: type, created: now, data: data)) else { return }
        CockpitReducer.apply(envelope, host: host, to: &state, now: now)
        sink?(host, envelope)
    }

    static func encode(type: String, created: Date, data: [String: JSONValue]) -> Data {
        let envelope: JSONValue = [
            "id": .string("evt_sample"), "type": .string(type),
            "created": .number((created.timeIntervalSince1970 * 1000).rounded()), "data": .object(data),
        ]
        return (try? JSONEncoder().encode(envelope)) ?? Data()
    }

    private func tickActor(_ ref: SessionRef) {
        guard var actor = actors[ref] else { return }
        defer { actors[ref] = actor }
        if actor.blocked != nil || actor.finished { return }
        if actor.wait > 0 {
            actor.wait -= SampleCockpit.step
            return
        }
        guard actor.index < actor.script.count else {
            if actor.loop {
                actor.index = 0
            } else {
                actor.finished = true
            }
            return
        }
        let host = ref.host, sid = ref.id
        let dt = SampleCockpit.step
        let beat = actor.script[actor.index]

        func openStep() {
            guard actor.messageID == nil else { return }
            actor.messageID = nextID("msg")
            let model = state.sessions[ref]?.model ?? ModelRef(id: "m", providerID: "p")
            emit(host, "session.step.started", [
                "sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!),
                "agent": .string(state.sessions[ref]?.agent ?? "build"),
                "model": ["id": .string(model.id), "providerID": .string(model.providerID)], "started": .number(0),
            ])
        }
        func closeStep() {
            guard let messageID = actor.messageID else { return }
            let output = actor.stepChars / 4 + 20
            let input = 900 + rng.unit() * 2500
            let cacheRead = 12_000 + rng.unit() * 30_000
            // Scaled so six busy sessions burn roughly $10 an hour.
            let cost = (input * 3 + output * 15 + cacheRead * 0.3) / 4_000_000 * (state.sessions[ref]?.model?.id.contains("opus") == true ? 1.6 : 1)
            costs[ref, default: 0] += cost
            var totals = tokenTotals[ref] ?? TokenUsage()
            totals.input += input
            totals.output += output
            totals.cache = .init(read: (totals.cache?.read ?? 0) + cacheRead, write: totals.cache?.write ?? 0)
            tokenTotals[ref] = totals
            let tokens: JSONValue = [
                "input": .number(input.rounded()), "output": .number(output.rounded()), "reasoning": 0,
                "cache": ["read": .number(cacheRead.rounded()), "write": 0],
            ]
            emit(host, "session.step.ended", [
                "sessionID": .string(sid), "assistantMessageID": .string(messageID), "finish": "stop",
                "cost": .number(cost), "tokens": tokens,
            ])
            emit(host, "session.usage.updated", [
                "sessionID": .string(sid), "cost": .number(costs[ref]!),
                "tokens": [
                    "input": .number(totals.input.rounded()), "output": .number(totals.output.rounded()),
                    "reasoning": .number(totals.reasoning), "cache": ["read": .number((totals.cache?.read ?? 0).rounded()), "write": 0],
                ],
            ])
            actor.messageID = nil
            actor.stepChars = 0
        }
        func next() {
            actor.index += 1
            actor.progress = 0
            actor.callID = nil
        }

        switch beat {
        case .prompt(let text):
            let inbox = nextID("msg")
            emit(host, "session.inbox.enqueued", [
                "sessionID": .string(sid), "inboxID": .string(inbox),
                "item": ["type": "user", "payload": ["text": .string(text)], "delivery": "steer"],
            ])
            emit(host, "session.execution.started", ["sessionID": .string(sid)])
            emit(host, "session.inbox.delivered", ["sessionID": .string(sid), "inboxID": .string(inbox)])
            next()

        case .think(let seconds, let text):
            openStep()
            if actor.progress == 0 {
                emit(host, "session.reasoning.started", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "ordinal": 0])
            }
            let before = Int(Double(text.count) * actor.progress / seconds)
            actor.progress += dt
            let after = min(text.count, Int(Double(text.count) * actor.progress / seconds))
            if after > before {
                let chunk = String(text.dropFirst(before).prefix(after - before))
                actor.stepChars += Double(chunk.count)
                emit(host, "session.reasoning.delta", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "ordinal": 0, "delta": .string(chunk)])
            }
            if actor.progress >= seconds {
                emit(host, "session.reasoning.ended", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "ordinal": 0, "text": .string(text)])
                next()
            }

        case .write(let text):
            openStep()
            if actor.progress == 0 {
                emit(host, "session.text.started", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "ordinal": 0])
            }
            let jitter = 0.6 + rng.unit() * 0.8
            let before = Int(actor.progress)
            actor.progress += actor.charsPerSecond * dt * jitter
            let after = min(text.count, Int(actor.progress))
            if after > before {
                let chunk = String(text.dropFirst(before).prefix(after - before))
                actor.stepChars += Double(chunk.count)
                emit(host, "session.text.delta", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "ordinal": 0, "delta": .string(chunk)])
            }
            if after >= text.count {
                emit(host, "session.text.ended", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "ordinal": 0, "text": .string(text)])
                next()
                if actor.index >= actor.script.count || !actor.script[actor.index].continuesStep { closeStep() }
            }

        case .tool(let name, let input, let seconds, let failure):
            openStep()
            if actor.progress == 0 {
                let call = nextID("call")
                actor.callID = call
                emit(host, "session.tool.input.started", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "id": .string(call), "name": .string(name)])
                emit(host, "session.tool.called", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "id": .string(call), "input": input, "executed": false])
            }
            actor.progress += dt
            if actor.progress >= seconds, let call = actor.callID {
                if let failure {
                    emit(host, "session.tool.failed", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "id": .string(call), "error": ["type": "tool.execution", "message": .string(failure)], "executed": true])
                } else {
                    emit(host, "session.tool.success", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "id": .string(call), "content": [["type": "text", "text": "ok"]], "executed": true])
                }
                closeStep()
                next()
            }

        case .permission(let action, let resources, let save):
            openStep()
            let call = nextID("call")
            let tool = action == "shell" ? "shell" : action
            emit(host, "session.tool.input.started", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "id": .string(call), "name": .string(tool)])
            let input: JSONValue = action == "shell" ? ["command": .string(resources.first ?? "")] : ["path": .string(resources.first ?? "")]
            emit(host, "session.tool.called", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "id": .string(call), "input": input, "executed": false])
            let requestID = nextID("per")
            emit(host, "permission.asked", [
                "id": .string(requestID), "sessionID": .string(sid), "action": .string(action),
                "resources": .array(resources.map(JSONValue.string)), "save": .array(save.map(JSONValue.string)),
                "source": ["type": "tool", "messageID": .string(actor.messageID!), "id": .string(call)],
            ])
            actor.callID = call
            actor.blocked = .permission(requestID)

        case .question(let header, let question, let options, let multiple):
            openStep()
            let call = nextID("call")
            emit(host, "session.tool.input.started", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "id": .string(call), "name": "question"])
            emit(host, "session.tool.called", ["sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "id": .string(call), "input": ["questions": [["header": .string(header), "question": .string(question)]]], "executed": false])
            let formID = nextID("frm")
            let field: JSONValue = [
                "key": "q0", "title": .string(header), "description": .string(question),
                "type": .string(multiple ? "multiselect" : "string"), "custom": true,
                "options": .array(options.map { ["value": .string($0.0), "label": .string($0.0), "description": .string($0.1)] }),
            ]
            emit(host, "form.created", [
                "form": [
                    "id": .string(formID), "sessionID": .string(sid), "title": "Questions",
                    "metadata": ["kind": "question", "tool": ["messageID": .string(actor.messageID!), "id": .string(call)]],
                    "fields": [field],
                ],
            ])
            actor.callID = call
            actor.blocked = .question(formID)

        case .retry(let attempt, let message, let seconds):
            openStep()
            if actor.progress == 0 {
                let at = (now.timeIntervalSince1970 + seconds) * 1000
                emit(host, "session.retry.scheduled", [
                    "sessionID": .string(sid), "assistantMessageID": .string(actor.messageID!), "attempt": .number(Double(attempt)),
                    "at": .number(at), "error": ["type": "provider.rate_limit", "message": .string(message), "status": 429],
                ])
            }
            actor.progress += dt
            if actor.progress >= seconds {
                actor.messageID = nil
                actor.stepChars = 0
                next()
            }

        case .finish(let outcome, let error):
            closeStep()
            switch outcome {
            case .succeeded: emit(host, "session.execution.succeeded", ["sessionID": .string(sid)])
            case .interrupted: emit(host, "session.execution.interrupted", ["sessionID": .string(sid), "reason": "user"])
            case .failed:
                emit(host, "session.execution.failed", ["sessionID": .string(sid), "error": ["type": "provider.context", "message": .string(error ?? "failed")]])
            }
            next()

        case .pause(let seconds):
            actor.progress += dt
            if actor.progress >= seconds { next() }
        }
    }

    // MARK: Control (used by the sample backend)

    private func actorRef(_ host: String, _ sessionID: String) throws -> SessionRef {
        let ref = SessionRef(host: host, id: sessionID)
        guard state.sessions[ref] != nil else { throw CockpitError.notFound("session \(sessionID)") }
        return ref
    }

    func replyPermission(host: String, sessionID: String, requestID: String, decision: PermissionDecision) throws {
        lock.lock()
        defer { lock.unlock() }
        let ref = try actorRef(host, sessionID)
        guard var actor = actors[ref], case .permission(let pending) = actor.blocked, pending == requestID else {
            throw CockpitError.notFound("permission \(requestID)")
        }
        emit(host, "permission.replied", ["sessionID": .string(sessionID), "requestID": .string(requestID), "reply": .string(decision.rawValue)])
        actor.blocked = nil
        actor.index += 1
        if let call = actor.callID {
            if decision == .reject {
                emit(host, "session.tool.failed", ["sessionID": .string(sessionID), "id": .string(call), "error": ["type": "permission.rejected", "message": "the user rejected this"], "executed": false])
            } else {
                emit(host, "session.tool.success", ["sessionID": .string(sessionID), "id": .string(call), "content": [], "executed": true])
            }
        }
        actor.callID = nil
        actor.messageID = nil
        actors[ref] = actor
    }

    func replyForm(host: String, sessionID: String, formID: String, answer: [String: JSONValue], cancelled: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        let ref = try actorRef(host, sessionID)
        guard var actor = actors[ref], case .question(let pending) = actor.blocked, pending == formID else {
            throw CockpitError.alreadyAnswered
        }
        if cancelled {
            emit(host, "form.cancelled", ["id": .string(formID), "sessionID": .string(sessionID)])
        } else {
            emit(host, "form.replied", ["id": .string(formID), "sessionID": .string(sessionID), "answer": .object(answer)])
        }
        if let call = actor.callID {
            emit(host, cancelled ? "session.tool.failed" : "session.tool.success", [
                "sessionID": .string(sessionID), "id": .string(call), "executed": true,
                "error": ["type": "form.cancelled", "message": "dismissed"], "content": [],
            ])
        }
        let choice = answer.values.first?.compactText ?? "that"
        actor.blocked = nil
        actor.index += 1
        actor.callID = nil
        actor.messageID = nil
        if !cancelled {
            actor.script.insert(.write("Going with \(choice). I'll wire it in and add a smoke test."), at: actor.index)
        }
        actors[ref] = actor
    }

    func prompt(host: String, sessionID: String, text: String, delivery: PromptDelivery) throws {
        lock.lock()
        defer { lock.unlock() }
        let ref = try actorRef(host, sessionID)
        var actor = actors[ref] ?? Actor(script: [], loop: false, charsPerSecond: 220)
        if state.sessions[ref]?.isRunning == true {
            let inbox = nextID("msg")
            emit(host, "session.inbox.enqueued", [
                "sessionID": .string(sessionID), "inboxID": .string(inbox),
                "item": ["type": "user", "payload": ["text": .string(text)], "delivery": .string(delivery.rawValue)],
            ])
            if delivery == .steer { emit(host, "session.inbox.delivered", ["sessionID": .string(sessionID), "inboxID": .string(inbox)]) }
        } else {
            actor.script = [.prompt(text)] + Scripts.reply(to: text)
            actor.index = 0
            actor.loop = false
            actor.finished = false
            actor.blocked = nil
            actor.progress = 0
            actor.wait = 0
        }
        if actors[ref] == nil { actorOrder.append(ref) }
        actors[ref] = actor
    }

    func interrupt(host: String, sessionID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let ref = try actorRef(host, sessionID)
        guard state.sessions[ref]?.isRunning == true else { return }
        if var actor = actors[ref] {
            if let call = actor.callID {
                emit(host, "session.tool.failed", ["sessionID": .string(sessionID), "id": .string(call), "error": ["type": "aborted", "message": "interrupted"], "executed": true])
            }
            actor.finished = true
            actor.blocked = nil
            actor.callID = nil
            actor.messageID = nil
            actors[ref] = actor
        }
        emit(host, "session.execution.interrupted", ["sessionID": .string(sessionID), "reason": "user"])
    }

    func createSession(host: String, directory: String, agent: String?, model: ModelRef?, title: String?) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard state.host(host)?.connection == .live else { throw CockpitError.hostOffline(host) }
        let id = nextID("ses_new")
        let model = model ?? ModelRef(id: "claude-sonnet-5.5", providerID: "anthropic")
        var data: [String: JSONValue] = [
            "sessionID": .string(id), "projectID": "prj_new", "location": ["directory": .string(directory)],
            "agent": .string(agent ?? "build"), "model": ["id": .string(model.id), "providerID": .string(model.providerID)],
            "slug": "new", "version": "2.4.5",
        ]
        if let title { data["title"] = .string(title) }
        emit(host, "session.created", data)
        let ref = SessionRef(host: host, id: id)
        actors[ref] = Actor(script: [], loop: false, charsPerSecond: 240)
        actors[ref]!.finished = true
        actorOrder.append(ref)
        return id
    }

    private struct Actor {
        var script: [Beat]
        var loop: Bool
        var charsPerSecond: Double
        var index = 0
        var progress: Double = 0
        var wait: TimeInterval = 0
        var messageID: String?
        var callID: String?
        var stepChars: Double = 0
        var blocked: Blocker?
        var finished = false

        init(script: [Beat], loop: Bool, charsPerSecond: Double) {
            self.script = script
            self.loop = loop
            self.charsPerSecond = charsPerSecond
        }
    }

    private enum Blocker { case permission(String), question(String) }
}

/// One scripted beat of a sample session.
enum Beat {
    case prompt(String)
    case think(TimeInterval, String)
    case write(String)
    case tool(name: String, input: JSONValue, seconds: TimeInterval, failure: String?)
    case permission(action: String, resources: [String], save: [String])
    case question(header: String, question: String, options: [(String, String)], multiple: Bool)
    case retry(attempt: Int, message: String, seconds: TimeInterval)
    case finish(RunOutcome, String?)
    case pause(TimeInterval)

    /// Text followed by a tool call stays in the same model step.
    var continuesStep: Bool {
        switch self {
        case .tool, .permission, .question: return true
        default: return false
        }
    }

    static func shell(_ command: String, _ seconds: TimeInterval, fail: String? = nil) -> Beat {
        .tool(name: "shell", input: ["command": .string(command)], seconds: seconds, failure: fail)
    }

    static func read(_ path: String) -> Beat { .tool(name: "read", input: ["path": .string(path)], seconds: 0.6, failure: nil) }
    static func edit(_ path: String) -> Beat { .tool(name: "edit", input: ["path": .string(path)], seconds: 1.2, failure: nil) }
    static func grep(_ pattern: String, _ path: String) -> Beat {
        .tool(name: "grep", input: ["pattern": .string(pattern), "path": .string(path)], seconds: 0.8, failure: nil)
    }
}

/// What the sample sessions do. Root sessions run in `/Users/sam/code/<project>`.
enum Scripts {
    static let glance: [Beat] = [
        .think(3, "The framer drops bytes when a chunk ends inside an escape sequence. I should keep the pending escape across calls and add a test that splits every frame at every offset."),
        .write("The decoder loses state when a chunk boundary lands right after an escape byte. I'll keep the escape flag across `feed` calls."),
        .read("/Users/sam/code/glance/app/Sources/GlanceProtocol/Framer.swift"),
        .edit("/Users/sam/code/glance/app/Sources/GlanceProtocol/Framer.swift"),
        .write("Now a test that splits a frame at every possible offset."),
        .edit("/Users/sam/code/glance/app/Tests/GlanceProtocolTests/FramerTests.swift"),
        .shell("swift test --filter FramerTests", 7),
        .write("All 14 framer tests pass, including the new split-at-every-offset case. Next I'll measure throughput over the real serial link at 921600 baud."),
        .shell("swift run glance-proto bench --port /dev/cu.usbserial-110 --seconds 5", 9),
        .write("Throughput is 88 KB/s, close to the 90 KB/s ceiling. Frame diffs keep full redraws under 40 ms."),
    ]

    static let explore: [Beat] = [
        .grep("DTR|RTS", "/Users/sam/code/glance/app/Sources"),
        .read("/Users/sam/code/glance/app/Sources/GlanceSerial/ResetSequence.swift"),
        .write("The reset pulse lives in `ResetSequence.swift`: DTR low, RTS high for 100 ms, then both released."),
        .grep("usbserial", "/Users/sam/code/glance/app/Sources/GlanceSerial"),
        .pause(2),
    ]

    static let billing: [Beat] = [
        .prompt("Migrate the billing service to Stripe API v12 and push a branch when the tests pass."),
        .think(2.5, "v12 renames payment_intent.charges to latest_charge and drops the legacy sources API. Tests are already green locally, so pushing is next."),
        .write("Tests pass against the v12 mocks (212 passed). I'll push the branch so CI can run the contract tests."),
        .permission(action: "shell", resources: ["git push -u origin billing-stripe-v12"], save: ["git push *"]),
        .shell("gh pr create --fill --draft", 3),
        .write("Pushed and opened a draft PR. CI is running the contract suite now."),
        .finish(.succeeded, nil),
    ]

    static let charts: [Beat] = [
        .prompt("We need charts on the usage page. Which library should we use?"),
        .think(3, "Three real options: uPlot is tiny and fast, Recharts fits React well, ECharts has everything but is heavy. The user should pick."),
        .read("/Users/sam/code/website/package.json"),
        .write("Three libraries fit the usage page. They trade bundle size against features."),
        .question(header: "Chart library", question: "Which chart library should the usage page use?", options: [
            ("uPlot", "45 KB, very fast, canvas only"),
            ("Recharts", "React components, SVG, 140 KB"),
            ("ECharts", "Everything included, 320 KB"),
        ], multiple: false),
        .shell("pnpm add uplot", 3),
        .write("Added the dependency and a first sparkline component."),
        .finish(.succeeded, nil),
    ]

    static let dotfiles: [Beat] = [
        .prompt("Clean up my zsh config, it takes two seconds to start."),
        .shell("zsh -i -c exit", 2),
        .read("/Users/sam/code/dotfiles/zsh/.zshrc"),
        .edit("/Users/sam/code/dotfiles/zsh/.zshrc"),
        .shell("hyperfine 'zsh -i -c exit'", 3),
        .write("Startup is down from 2.1 s to 0.18 s: nvm now loads lazily and compinit runs once a day."),
        .finish(.succeeded, nil),
    ]

    static let notes: [Beat] = [
        .prompt("Summarise the design review notes in notes/2026-12-04.md"),
        .read("/Users/sam/code/notes/2026-12-04.md"),
        .write("Key decisions: ship USB-C only, keep the HUD look, defer the drag-and-drop designer to"),
        .finish(.interrupted, nil),
    ]

    static let infra: [Beat] = [
        .think(2, "The deploy fails intermittently at the health check. Probably the readiness probe fires before migrations finish."),
        .shell("kubectl logs deploy/api --since=1h | grep -i readiness", 4),
        .retry(attempt: 2, message: "rate limited by openai (429), retrying", seconds: 18),
        .write("The readiness probe starts 5 s after boot but migrations take up to 40 s. I'll gate readiness on a migration flag."),
        .edit("/Users/sam/code/infra/k8s/api/deployment.yaml"),
        .shell("kubectl diff -f k8s/api/", 3),
        .retry(attempt: 3, message: "rate limited by openai (429), retrying", seconds: 22),
    ]

    static let ml: [Beat] = [
        .prompt("Feature extraction takes 14 minutes. Make it faster without changing outputs."),
        .think(3, "Profile first. The hot path is probably the per-row pandas apply in tokenize_features."),
        .shell("python -m cProfile -s cumtime extract.py --sample 10000 | head -30", 8),
        .write("82% of the time is in a row-wise `apply`. Switching to vectorised polars expressions should help."),
        .edit("/Users/sam/code/ml-pipeline/features/extract.py"),
        .shell("pytest tests/test_extract.py -q", 6),
        .shell("python bench.py --runs 5", 55),
        .write("Down from 14 min to 1 min 50 s. polars 1.x would shave off another 20 s; checking the latest release."),
        .permission(action: "webfetch", resources: ["https://pypi.org/pypi/polars/json"], save: ["https://pypi.org/*"]),
        .write("polars 1.18 is current and already pinned. Extraction takes 1 min 50 s, outputs identical on the 10k sample."),
        .finish(.succeeded, nil),
    ]

    static let docs: [Beat] = [
        .prompt("Write release notes for 0.2 from the git log since 0.1."),
        .shell("git log v0.1..HEAD --oneline", 2),
        .read("/Users/sam/code/docs/CHANGELOG.md"),
        .write("Drafting notes from 214 commits"),
        .finish(.failed, "prompt is too long: 212480 tokens > 200000 maximum"),
    ]

    static let mobile: [Beat] = [
        .prompt("Add dark mode to the settings screen."),
        .edit("/Users/sam/code/mobile/src/screens/Settings.tsx"),
        .shell("pnpm test settings", 3),
        .write("Settings now follows the system theme, with a manual override stored in preferences."),
        .finish(.succeeded, nil),
    ]

    static func reply(to text: String) -> [Beat] {
        [
            .think(1.5, "The user said: \(text). Act on it directly."),
            .write("On it."),
            .shell(text.lowercased().contains("test") ? "npm test" : "git status --short", 3),
            .write("Done. Everything is in order."),
            .finish(.succeeded, nil),
        ]
    }
}

/// Small deterministic PRNG (SplitMix64).
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
