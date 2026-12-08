import Foundation
import GlanceCockpit
import GlanceCore

/// The pet with made-up sessions in every state, for the gallery, the
/// simulator and the tests. Nothing here reads the real configuration or
/// any agent's state.
enum PetSamples {
    /// The simulator's wall clock starts here: 2026-12-07 12:28 UTC.
    static let start = Date(timeIntervalSince1970: 1_796_646_480)
    static let utc = TimeZone(identifier: "UTC")!
    static let host = "studio"

    static let claude = SessionRef(host: "claude", id: "8f3c1e02-claude")
    static let codex = SessionRef(host: "codex", id: "019a4c1e-codex")
    static let openCode = SessionRef(host: "opencode", id: "ses_e41b07c2ffe")

    // MARK: Sessions

    static func session(
        _ ref: SessionRef, _ title: String, in directory: String, created: Date, _ fill: (inout CockpitSession) -> Void = { _ in }
    ) -> CockpitSession {
        var s = CockpitSession(ref: ref, createdAt: created)
        s.kind = AgentKind(ref.host)
        s.capabilities = [.approve, .answer]
        s.title = title
        s.directory = directory
        fill(&s)
        return s
    }

    static func run(_ s: inout CockpitSession, since: Date, tool: String? = nil, _ summary: String = "", phase: SessionPhase = .tool) {
        s.isRunning = true
        s.outcome = nil
        s.runStartedAt = since
        s.runEndedAt = nil
        s.updatedAt = max(s.updatedAt, since)
        s.phase = tool == nil ? phase : .tool
        s.tool = tool.map { ToolActivity(callID: "call-\($0)", name: $0, summary: summary, startedAt: since, called: true) }
    }

    static func end(_ s: inout CockpitSession, _ outcome: RunOutcome, at: Date, error: String? = nil) {
        s.isRunning = false
        s.outcome = outcome
        s.phase = .idle
        s.tool = nil
        s.runEndedAt = at
        s.updatedAt = max(s.updatedAt, at)
        s.lastError = error
    }

    static func ask(_ s: inout CockpitSession, id: String = "perm-1", command: String, at: Date) {
        s.permissions = [PendingPermission(id: id, session: s.ref, action: "shell", detail: command, askedAt: at, options: [.once, .reject])]
        s.updatedAt = max(s.updatedAt, at)
    }

    static func webhooks(created: TimeInterval = -900, _ fill: (inout CockpitSession) -> Void = { _ in }) -> CockpitSession {
        session(claude, "Webhook retries on the job queue", in: "/Users/sam/code/billing-api", created: start.addingTimeInterval(created), fill)
    }

    static func images(created: TimeInterval = -700, _ fill: (inout CockpitSession) -> Void = { _ in }) -> CockpitSession {
        session(codex, "Pin the base images in every Dockerfile", in: "/srv/infra", created: start.addingTimeInterval(created), fill)
    }

    static func wishlist(_ fill: (inout CockpitSession) -> Void = { _ in }) -> CockpitSession {
        session(openCode, "Wishlist on the product page", in: "/Users/sam/code/storefront", created: start.addingTimeInterval(-500), fill)
    }

    // MARK: Stores

    /// A store holding `sessions`, with its clock stopped at `start`.
    static func store(_ sessions: [CockpitSession], now: Date = start) -> CockpitStore {
        let store = CockpitStore(hosts: [HostState(id: "local", name: "Studio", isLocal: true, connection: .live)], clock: { now })
        store.update { state in
            for s in sessions { state.sessions[s.ref] = s }
            state.now = now
        }
        return store
    }

    static func quiet(ago: TimeInterval) -> CockpitStore {
        store([
            webhooks(created: -ago - 900) { end(&$0, .succeeded, at: start.addingTimeInterval(-ago)) },
            images(created: -ago - 1200) { end(&$0, .succeeded, at: start.addingTimeInterval(-ago - 300)) },
        ])
    }

    static func working(_ count: Int) -> CockpitStore {
        var sessions = [webhooks { run(&$0, since: start.addingTimeInterval(-240), tool: "edit", "app/Sources/GlanceRuntime/Engine.swift") }]
        if count > 1 { sessions.append(images { run(&$0, since: start.addingTimeInterval(-95), tool: "apply_patch", "docker/api.Dockerfile") }) }
        if count > 2 { sessions.append(wishlist { run(&$0, since: start.addingTimeInterval(-40), phase: .thinking) }) }
        return store(sessions)
    }

    static func waiting(for seconds: TimeInterval) -> CockpitStore {
        store([
            webhooks {
                run(&$0, since: start.addingTimeInterval(-300), tool: "shell", "git push origin v0.9.0")
                ask(&$0, command: "git push origin v0.9.0", at: start.addingTimeInterval(-seconds))
            },
            images { run(&$0, since: start.addingTimeInterval(-95), tool: "apply_patch", "docker/api.Dockerfile") },
        ])
    }

    static func finished() -> CockpitStore {
        store([
            webhooks {
                run(&$0, since: start.addingTimeInterval(-721))
                end(&$0, .succeeded, at: start.addingTimeInterval(-1))
            },
        ])
    }

    static func failed() -> CockpitStore {
        store([
            images {
                run(&$0, since: start.addingTimeInterval(-64))
                end(&$0, .failed, at: start.addingTimeInterval(-1), error: "docker build exited with code 1")
            },
        ])
    }

    // MARK: Screens

    /// The pet's saved counts on an ordinary day: level 3, three runs done.
    static func settings(fed: Int = 412_000, done: Int = 3, at date: Date = start) -> MemoryPageSettings {
        MemoryPageSettings(["pet.fed": fed, "pet.answered": 37, "pet.done": done, "pet.day": PetTracker.day(of: date, in: utc)])
    }

    /// - Parameter phase: seconds into the state's animation that a still
    ///   taken at time zero shows.
    static func screen(_ store: CockpitStore, night: Bool = false, phase: Double = 0, settings: PageSettings? = nil) -> PetScreen {
        let screen = PetScreen(
            store: store, settings: settings ?? PetSamples.settings(), host: host, night: { _ in night }, timeZone: utc,
            openURL: nil, config: CockpitConfigSource(presets: []))
        screen.pane.phase = phase
        return screen
    }

    static let entries: [Gallery.Entry] = [
        Gallery.Entry("pet", "Pet, idle: nothing runs, it looks around") { screen(quiet(ago: 180)) },
        Gallery.Entry("pet-sleep", "Pet asleep: nothing has run for ten minutes (or it is night)") { screen(quiet(ago: 8040), phase: 2.5) },
        Gallery.Entry("pet-busy", "Pet at work: one agent runs") { screen(working(1), phase: -0.5) },
        Gallery.Entry("pet-busy-many", "Pet flat out: three agents run") { screen(working(3)) },
        Gallery.Entry("pet-attention", "Pet wants you: an agent waits for a permission; tap to answer") { screen(waiting(for: 12)) },
        Gallery.Entry("pet-attention-knock", "Pet knocks on the glass: the agent has waited thirty seconds") { screen(waiting(for: 45), phase: -0.2) },
        Gallery.Entry("pet-attention-wave", "Pet waves: the agent has waited two minutes") { screen(waiting(for: 200)) },
        Gallery.Entry("pet-request", "Pet, after the tap: the request with Allow and Deny") {
            let s = screen(waiting(for: 45))
            if let target = s.pane.evaluate(s.nav.store.state, at: start).target { s.pane.open(target) }
            return s
        },
        Gallery.Entry("pet-celebrate", "Pet jumps: a run finished well") { screen(finished(), phase: -0.5) },
        Gallery.Entry("pet-dizzy", "Pet reels: a run failed") { screen(failed()) },
        Gallery.Entry("pet-heart", "Pet thanks you: tapped with nothing waiting") {
            let s = screen(working(1))
            s.tracker.pet(at: start)
            return s
        },
        Gallery.Entry("pet-card", "Pet card (long press): name, level, tokens fed, requests answered") {
            let s = screen(quiet(ago: 180))
            s.pane.card = true
            return s
        },
        Gallery.Entry("pet-day", "Pet through a day, scripted: idle, agents start, one needs you, allowed, done, night") { PetDay() },
    ]
}

/// A day in about seventy seconds, for the preview: the pet page driven by
/// a script of made-up agent events and two scripted taps. Its wall clock
/// is its own, so thirty seconds of waiting or the evening can pass in a
/// frame.
final class PetDay: Screen {
    let id = "pet"
    let title = "PET"
    let framesPerSecond = 8

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var now: Date {
            get { lock.locked { value } }
            set { lock.locked { value = newValue } }
        }
    }

    /// Answers nothing: the store takes an answered request out by itself.
    private final class Backend: CockpitBackend, @unchecked Sendable {
        let hostID: String
        init(_ hostID: String) { self.hostID = hostID }
        func start(store: CockpitStore) {}
        func stop() {}
        func replyPermission(sessionID: String, requestID: String, decision: PermissionDecision) async throws {}
        func replyForm(sessionID: String, formID: String, answer: [String: JSONValue]) async throws {}
        func cancelForm(sessionID: String, formID: String) async throws {}
        func prompt(sessionID: String, text: String, delivery: PromptDelivery) async throws {}
        func interrupt(sessionID: String) async throws {}
        func createSession(directory: String, agent: String?, model: ModelRef?, title: String?) async throws -> String {
            throw CockpitError.failed("a scripted demo")
        }
        func runCommand(sessionID: String, name: String, arguments: String) async throws {}
        func commands(directory: String) async throws -> [CommandInfo] { [] }
    }

    /// 09:12 UTC on the simulator's day.
    static let morning = PetSamples.start.addingTimeInterval(-(3 * 3600 + 16 * 60))

    private let clock: Clock
    let store: CockpitStore
    let pet: PetScreen
    private var skipped: TimeInterval = 0
    private var next = 0
    private var steps: [(at: Double, caption: String, run: (PetDay) -> Void)] = []

    /// What happens when, for captions under the preview.
    var captions: [(at: Double, text: String)] { steps.map { ($0.at, $0.caption) } }

    init() {
        let clock = Clock(PetDay.morning)
        self.clock = clock
        store = CockpitStore(
            hosts: [HostState(id: "local", name: "Studio", isLocal: true, connection: .live)],
            backends: [Backend("claude"), Backend("codex"), Backend("opencode")], clock: { clock.now })
        let review = PetSamples.session(
            SessionRef(host: "claude", id: "51e0c3d4-claude"), "Review the open pull request", in: "/Users/sam/code/glance",
            created: PetDay.morning.addingTimeInterval(-900)
        ) { PetSamples.end(&$0, .succeeded, at: PetDay.morning.addingTimeInterval(-180)) }
        store.update { $0.sessions[review.ref] = review }
        pet = PetScreen(
            store: store, settings: PetSamples.settings(fed: 286_000, done: 1, at: PetDay.morning), host: PetSamples.host,
            night: { date in
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = PetSamples.utc
                let hour = calendar.component(.hour, from: date)
                return hour >= 22 || hour < 7
            },
            timeZone: PetSamples.utc, openURL: nil, config: CockpitConfigSource(presets: []))
        steps = PetDay.script
    }

    private func edit(_ ref: SessionRef, _ body: (inout CockpitSession, Date) -> Void) {
        let now = clock.now
        store.update { state in
            guard var s = state.sessions[ref] else { return }
            body(&s, now)
            s.updatedAt = max(s.updatedAt, now)
            state.sessions[ref] = s
        }
    }

    private func add(_ session: CockpitSession) { store.update { $0.sessions[session.ref] = session } }

    private func tap(_ point: Point, _ context: RenderContext) {
        pet.setPressed(nil)
        _ = pet.handle(.tap(point), context)
    }

    private static let script: [(at: Double, caption: String, run: (PetDay) -> Void)] = [
        (0, "09:12. Nothing runs: it looks around", { _ in }),
        (5, "An agent starts", { d in
            let now = d.clock.now
            d.add(PetSamples.session(PetSamples.claude, "Webhook retries on the job queue", in: "/Users/sam/code/billing-api", created: now) {
                PetSamples.run(&$0, since: now, tool: "edit", "Sources/Jobs/RetryQueue.swift")
                $0.tokens.output = 400
            })
        }),
        (9, "The line says what it does", { d in
            d.edit(PetSamples.claude) { s, now in
                s.tool = ToolActivity(callID: "call-test", name: "shell", summary: "swift test --filter WebhookRetryTests", startedAt: now, called: true)
                s.tokens.output = 6_200
            }
        }),
        (12, "A second one: it taps faster", { d in
            let now = d.clock.now
            d.add(PetSamples.session(PetSamples.codex, "Pin the base images in every Dockerfile", in: "/srv/infra", created: now) {
                PetSamples.run(&$0, since: now, tool: "apply_patch", "docker/api.Dockerfile")
            })
        }),
        (16, "Three run: a panel each", { d in
            let now = d.clock.now
            d.add(PetSamples.session(PetSamples.openCode, "Wishlist on the product page", in: "/Users/sam/code/storefront", created: now) {
                PetSamples.run(&$0, since: now, phase: .thinking)
            })
        }),
        (22, "One needs you: it turns to you", { d in
            d.edit(PetSamples.claude) { s, now in PetSamples.ask(&s, command: "git push origin retry-queue", at: now) }
        }),
        (27, "Thirty seconds later: it knocks on the glass", { d in d.skipped += 30 }),
        (33, "Two minutes: it waves", { d in d.skipped += 90 }),
        (40.5, "One tap opens the request", { d in d.pet.setPressed(PetPane.feet.offset(dy: -40)) }),
        (41, "One tap opens the request", { d in d.tapPet = true }),
        (44, "Allow", { d in d.tapAllow = true }),
        (48, "Back to work", { _ in }),
        (51, "A run finishes well: two jumps and a salute", { d in
            d.edit(PetSamples.codex) { s, now in PetSamples.end(&s, .succeeded, at: now) }
        }),
        (60, "The rest finish", { d in
            d.edit(PetSamples.claude) { s, now in PetSamples.end(&s, .succeeded, at: now) }
            d.edit(PetSamples.openCode) { s, now in PetSamples.end(&s, .succeeded, at: now) }
        }),
        (69, "Quiet again", { _ in }),
        (73, "23:40. Night: it sleeps", { d in d.skipped += 14 * 3600 + 26 * 60 }),
    ]

    /// Total length of the script, in seconds.
    static let length = 81.0

    private var tapPet = false
    private var tapAllow = false

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        var context = context
        while next < steps.count, steps[next].at <= context.time + 0.001 {
            clock.now = PetDay.morning.addingTimeInterval(steps[next].at + skipped)
            steps[next].run(self)
            next += 1
        }
        clock.now = PetDay.morning.addingTimeInterval(context.time + skipped)
        context.date = clock.now
        store.tick()
        if tapPet {
            tapPet = false
            tap(PetPane.feet.offset(dy: -40), context)
        }
        if tapAllow {
            tapAllow = false
            // The Allow button of the permission prompt that is open.
            if let prompt = pet.nav.top as? PermissionPane, let allow = prompt.hits["once"] {
                tap(Point(allow.midX, allow.midY), context)
                // The answer is sent in the background; a preview is
                // rendered faster than real time, so wait for it here.
                let actions = pet.nav.actions
                let done = DispatchSemaphore(value: 0)
                Task.detached {
                    await actions.settle()
                    done.signal()
                }
                done.wait()
            }
        }
        pet.draw(canvas, context)
    }

    func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool { pet.handle(gesture, context) }

    func setPressed(_ point: Point?) { pet.setPressed(point) }
}

extension Point {
    fileprivate func offset(dy: Int) -> Point { Point(x, y + dy) }
}

extension ScreensGallery {
    static let petGallery: [Gallery.Entry] = PetSamples.entries
}
