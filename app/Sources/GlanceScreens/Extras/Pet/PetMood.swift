import Foundation
import GlanceCockpit

/// What the pet is doing. Every state follows from something the agents
/// did, never from a timer of its own.
public enum PetState: String, CaseIterable, Sendable {
    /// Nothing has run for ten minutes, or it is night.
    case sleep
    /// Sessions were active lately, none runs now.
    case idle
    /// One or more sessions run.
    case busy
    /// A session waits for the user.
    case attention
    /// A run finished well a moment ago.
    case celebrate
    /// A run failed a moment ago, or a session retries.
    case dizzy
    /// The user answered a request or tapped the pet.
    case heart

    /// Short uppercase label for the HUD.
    public var label: String {
        switch self {
        case .sleep: return "ASLEEP"
        case .idle: return "IDLE"
        case .busy: return "WORKING"
        case .attention: return "NEEDS YOU"
        case .celebrate: return "DONE"
        case .dizzy: return "TROUBLE"
        case .heart: return "THANKS"
        }
    }
}

/// What a tap on the pet opens while it wants attention.
public enum PetTarget: Equatable, Sendable {
    /// A permission request or question the board can answer.
    case request(AttentionItem)
    /// A session that waits in its own terminal: its detail says for what.
    case session(SessionRef)
}

/// The three numbers beside the pet.
public struct PetCounters: Equatable, Sendable {
    public var needsYou = 0
    public var running = 0
    public var doneToday = 0

    public init(needsYou: Int = 0, running: Int = 0, doneToday: Int = 0) {
        self.needsYou = needsYou
        self.running = running
        self.doneToday = doneToday
    }
}

/// The last request the user answered.
public struct PetAnswer: Equatable, Sendable {
    public var at: Date
    /// Seconds from the agent asking to the answer.
    public var took: TimeInterval
    /// Answered from the pet's own page.
    public var here: Bool

    public init(at: Date, took: TimeInterval, here: Bool = false) {
        self.at = at
        self.took = took
        self.here = here
    }
}

/// The little the pet remembers besides the cockpit state.
public struct PetMemory: Equatable, Sendable {
    /// Runs that finished well since local midnight.
    public var doneToday = 0
    public var lastAnswer: PetAnswer?
    /// When the pet was last tapped with nothing waiting.
    public var lastPet: Date?

    public init(doneToday: Int = 0, lastAnswer: PetAnswer? = nil, lastPet: Date? = nil) {
        self.doneToday = doneToday
        self.lastAnswer = lastAnswer
        self.lastPet = lastPet
    }
}

/// The pet's state, how strongly it shows it, and the real thing behind it
/// in one line. A pure function of the cockpit state, the time and
/// `PetMemory`, so every row of the table can be tested with a fixed clock.
public struct PetMood: Equatable, Sendable {
    public var state: PetState
    /// Busy: 0 for one session, 1 for two, 2 for three or more.
    /// Attention: 0 looks at you, 1 knocks on the glass, 2 waves.
    /// Dizzy: 0 while a session retries, 1 after a failed run.
    public var intensity: Int
    /// The event behind the mood, in plain words.
    public var line: String
    public var counters: PetCounters
    /// What a tap opens; nil unless something waits.
    public var target: PetTarget?

    public init(state: PetState, intensity: Int = 0, line: String, counters: PetCounters = PetCounters(), target: PetTarget? = nil) {
        self.state = state
        self.intensity = intensity
        self.line = line
        self.counters = counters
        self.target = target
    }

    // MARK: Timing

    /// With nothing running for this long the pet falls asleep.
    public static let quietTime: TimeInterval = 600
    /// How long it celebrates a finished run or reels from a failed one.
    public static let reactionTime: TimeInterval = 8
    /// How long the thanks last.
    public static let heartTime: TimeInterval = 3
    /// An answer this fast earns thanks wherever it was given.
    public static let quickAnswer: TimeInterval = 10
    /// Waiting this long, it knocks on the glass.
    public static let knockAfter: TimeInterval = 30
    /// Waiting this long, it waves.
    public static let waveAfter: TimeInterval = 120
    /// The text line is cut to this many characters.
    public static let lineLimit = 96

    // MARK: The table

    /// - Parameters:
    ///   - night: the time falls in the night window of the configuration.
    ///   - timeZone: for the clock times in the text line.
    public static func evaluate(
        _ state: CockpitState, now: Date, night: Bool = false, memory: PetMemory = PetMemory(),
        timeZone: TimeZone = .current
    ) -> PetMood {
        let counters = PetCounters(needsYou: state.attentionCount, running: state.runningCount, doneToday: memory.doneToday)
        func mood(_ petState: PetState, _ intensity: Int = 0, _ line: String, target: PetTarget? = nil) -> PetMood {
            PetMood(state: petState, intensity: intensity, line: cut(line, to: lineLimit), counters: counters, target: target)
        }

        // 1. Something waits for the user: nothing else matters.
        if let (target, since, line) = waiting(state) {
            let waited = now.timeIntervalSince(since)
            return mood(.attention, waited >= waveAfter ? 2 : (waited >= knockAfter ? 1 : 0), line, target: target)
        }

        // 2. Thanks: an answer given fast or on the pet's own page, or a tap.
        if let answer = memory.lastAnswer, within(now, answer.at, heartTime), answer.here || answer.took <= quickAnswer {
            return mood(.heart, 1, "answered in \(XFormat.duration(answer.took)). thanks.")
        }
        if let pet = memory.lastPet, within(now, pet, heartTime) {
            return mood(.heart, 0, status(counters))
        }

        // 3. Trouble: a failed run a moment ago, or a session that retries.
        let sessions = state.orderedSessions
        let failed = sessions.filter { $0.outcome == .failed && !$0.isRunning && ($0.runEndedAt.map { within(now, $0, reactionTime) } ?? false) }
            .max { ($0.runEndedAt ?? .distantPast) < ($1.runEndedAt ?? .distantPast) }
        if let failed {
            let why = failed.lastError.map { ": " + oneLine($0) } ?? ""
            return mood(.dizzy, 1, "\(who(failed)) failed\(why)")
        }
        if let retrying = sessions.first(where: { $0.status == .retrying }) {
            let detail = retrying.retry.map { " (#\($0.attempt)): " + oneLine($0.message) } ?? ""
            return mood(.dizzy, 0, "\(who(retrying)) retries\(detail)")
        }

        // 4. A run finished well a moment ago.
        let finished = sessions.filter { $0.outcome == .succeeded && !$0.isRunning && ($0.runEndedAt.map { within(now, $0, reactionTime) } ?? false) }
            .max { ($0.runEndedAt ?? .distantPast) < ($1.runEndedAt ?? .distantPast) }
        if let finished {
            var took = ""
            if let start = finished.runStartedAt, let end = finished.runEndedAt, end > start {
                took = " in " + XFormat.duration(end.timeIntervalSince(start))
            }
            return mood(.celebrate, 0, "\(who(finished)) finished\(took): \(oneLine(finished.displayTitle))")
        }

        // 5. Work.
        let running = sessions.filter(\.isRunning)
        if let lead = running.first {
            return mood(.busy, min(2, running.count - 1), "\(who(lead)) is \(doing(lead))")
        }

        // 6. Quiet: idle for ten minutes, then asleep. Asleep at night.
        let live = sessions.filter { !$0.isPlaceholder }
        guard let last = live.map(\.updatedAt).max() else {
            return mood(.sleep, 0, "asleep. no agents yet.")
        }
        let since = "quiet since " + clock(last, timeZone)
        if night { return mood(.sleep, 0, "asleep for the night. " + since) }
        if now.timeIntervalSince(last) >= quietTime { return mood(.sleep, 0, "asleep. " + since) }
        let recent = live.max { $0.updatedAt < $1.updatedAt }
        let title = recent.flatMap { $0.title }.map { ". last: " + oneLine($0) } ?? ""
        return mood(.idle, 0, since + title)
    }

    /// The longest-waiting request the board can answer; without one, the
    /// session that waits longest in its terminal.
    static func waiting(_ state: CockpitState) -> (PetTarget, Date, String)? {
        if let item = state.attention.first {
            let name = state.session(item.session).map(who) ?? "an agent"
            switch item {
            case .permission(let p):
                return (.request(item), p.askedAt, "waiting on you: \(name) wants to \(p.title.lowercased()): \(oneLine(p.detail))")
            case .question(let q):
                return (.request(item), q.askedAt, "waiting on you: \(name) asks: \(oneLine(q.headline))")
            }
        }
        let stuck = state.sessions.values.filter { $0.waitingFor != nil }
            .min { $0.updatedAt != $1.updatedAt ? $0.updatedAt < $1.updatedAt : $0.ref.description < $1.ref.description }
        guard let stuck, let what = stuck.waitingFor else { return nil }
        return (.session(stuck.ref), stuck.updatedAt, "waiting on you: \(who(stuck)) in its terminal: \(oneLine(what))")
    }

    // MARK: Words

    /// `claude`, `codex`, `opencode`: how the line names an agent.
    static func who(_ session: CockpitSession) -> String { session.kind.tag.lowercased() }

    /// What a running session does, as the rest of "claude is ...".
    static func doing(_ session: CockpitSession) -> String {
        switch session.phase {
        case .thinking: return "thinking"
        case .writing: return "writing"
        case .compacting: return "compacting its context"
        case .tool, .starting, .idle:
            guard let tool = session.tool else { return "working" }
            let summary = oneLine(tool.summary)
            func with(_ verb: String, _ object: String) -> String { object.isEmpty ? verb : "\(verb) \(object)" }
            switch tool.name.lowercased() {
            case "shell", "bash", "exec_command", "write_stdin":
                return with("running", summary.isEmpty ? "a command" : summary)
            case "edit", "write", "multiedit", "patch", "apply_patch", "notebookedit":
                return with("editing", fileName(summary))
            case "read":
                return with("reading", fileName(summary))
            case "grep", "glob", "list", "ls", "search":
                return with("searching", summary)
            case "webfetch", "fetch":
                return with("fetching", summary)
            case "websearch":
                return with("searching the web:", summary)
            case "subagent", "task", "agent", "spawn_agent":
                return "starting a subagent"
            default:
                return summary.isEmpty ? "using \(tool.name)" : "using \(tool.name): \(summary)"
            }
        }
    }

    /// `Engine.swift` from `app/Sources/GlanceRuntime/Engine.swift`; a
    /// summary that names several files is kept as it is.
    static func fileName(_ path: String) -> String {
        guard !path.contains(" "), let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { return path }
        return String(last)
    }

    /// The line after a tap with nothing waiting.
    static func status(_ counters: PetCounters) -> String {
        let work = counters.running == 0 ? "all quiet" : "\(counters.running) running"
        return "\(work). \(counters.doneToday) done today."
    }

    static func clock(_ date: Date, _ timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private static func within(_ now: Date, _ then: Date, _ window: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(then)
        return age >= 0 && age < window
    }

    /// The first line of `text` with runs of white space as one space and
    /// nothing a pixel font cannot show (control and invisible characters).
    static func oneLine(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var out = ""
        var space = false
        for scalar in first.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate, .spaceSeparator:
                space = true
            default:
                if space, !out.isEmpty { out += " " }
                space = false
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// `text` in at most `limit` characters: cut at the end of a word, with
    /// no dangling punctuation, and ending in an ellipsis when cut.
    public static func cut(_ text: String, to limit: Int) -> String {
        guard text.count > limit, limit > 1 else { return text }
        var head = String(text.prefix(limit - 1))
        // Back to the last word boundary, unless that throws away most of it
        // (one long path or command with no spaces).
        if !(text.dropFirst(limit - 1).first?.isWhitespace ?? true), let space = head.lastIndex(of: " "),
           head.distance(from: head.startIndex, to: space) >= limit / 2 {
            head = String(head[..<space])
        }
        while let last = head.last, last.isWhitespace || ",.;:-–—(/".contains(last) { head.removeLast() }
        return head + "…"
    }
}

/// Keeps the pet's memory up to date: runs finished today, tokens fed,
/// requests answered. It watches the cockpit state for those events (also
/// while the pet's page is not on screen) and stores the totals in
/// `PageSettings`, so the pet is the same pet after a restart.
public final class PetTracker: @unchecked Sendable {
    private let settings: PageSettings
    private var calendar: Calendar
    private let lock = NSLock()

    private var primed = false
    private var ends: [SessionRef: Date] = [:]
    private var tokens: [SessionRef: Double] = [:]
    private var requests: [String: (asked: Date, session: SessionRef)] = [:]
    private var openedHere: Set<String> = []
    private var lastAnswer: PetAnswer?
    private var lastPet: Date?
    private var fedValue: Int
    private var fedSaved: Int
    private var fedSavedAt = Date.distantPast
    private var answeredValue: Int
    private var doneValue: Int
    private var day: Int

    /// - Parameter timeZone: where "today" ends.
    public init(settings: PageSettings, timeZone: TimeZone = .current) {
        self.settings = settings
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        fedValue = settings.integer("pet.fed") ?? 0
        fedSaved = fedValue
        answeredValue = settings.integer("pet.answered") ?? 0
        doneValue = settings.integer("pet.done") ?? 0
        day = settings.integer("pet.day") ?? 0
    }

    /// Output tokens the agents have produced since the pet moved in.
    public var fed: Int { lock.locked { fedValue } }
    /// Requests the user has answered.
    public var answered: Int { lock.locked { answeredValue } }

    public func memory(at now: Date) -> PetMemory {
        lock.locked {
            rollDay(now)
            return PetMemory(doneToday: doneValue, lastAnswer: lastAnswer, lastPet: lastPet)
        }
    }

    /// The pet was tapped with nothing waiting.
    public func pet(at now: Date) { lock.locked { lastPet = now } }

    /// The request with this id was opened from the pet's page: its answer
    /// earns thanks however long it took.
    public func opened(_ id: String) { lock.locked { _ = openedHere.insert(id) } }

    /// Folds in a new cockpit state. Safe to call from any thread and as
    /// often as wanted: each event counts once.
    public func observe(_ state: CockpitState, now: Date) {
        lock.locked {
            rollDay(now)
            for session in state.sessions.values {
                // Finished runs: top-level sessions only, a subagent's end
                // is part of its parent's run.
                if session.parentID == nil, session.outcome == .succeeded, !session.isRunning, let end = session.runEndedAt {
                    if ends[session.ref] != end {
                        ends[session.ref] = end
                        if primed {
                            doneValue += 1
                            settings.set(doneValue, for: "pet.done")
                        }
                    }
                }
                // Tokens: what a session had when the pet first saw the
                // cockpit is not counted twice after a restart.
                let total = session.tokens.output + session.tokens.reasoning
                let before = tokens[session.ref] ?? (primed ? 0 : total)
                if total > before { fedValue += Int((total - before).rounded()) }
                tokens[session.ref] = max(total, before)
            }
            // Requests that went away while their session carried on were
            // answered (here, on another board or in the terminal). One
            // that ran out moves to the terminal and still waits.
            let pending = Dictionary(state.attention.map { ($0.id, (asked: $0.askedAt, session: $0.session)) }, uniquingKeysWith: { a, _ in a })
            for (id, request) in requests where pending[id] == nil {
                if let session = state.session(request.session), session.isRunning, !session.ended, session.waitingFor == nil {
                    answeredValue += 1
                    settings.set(answeredValue, for: "pet.answered")
                    lastAnswer = PetAnswer(at: now, took: max(0, now.timeIntervalSince(request.asked)), here: openedHere.contains(id))
                }
                openedHere.remove(id)
            }
            requests = pending
            primed = true
            // Tokens change many times a second while agents write.
            if fedValue != fedSaved, now.timeIntervalSince(fedSavedAt) >= 20 || now < fedSavedAt {
                settings.set(fedValue, for: "pet.fed")
                fedSaved = fedValue
                fedSavedAt = now
            }
        }
    }

    /// Writes the token total now (before the engine stops).
    public func flush() {
        lock.locked {
            guard fedValue != fedSaved else { return }
            settings.set(fedValue, for: "pet.fed")
            fedSaved = fedValue
        }
    }

    /// The number `pet.day` holds for the day `date` falls on in `timeZone`.
    public static func day(of date: Date, in timeZone: TimeZone = .current) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.ordinality(of: .day, in: .era, for: date) ?? 0
    }

    private func rollDay(_ now: Date) {
        let today = calendar.ordinality(of: .day, in: .era, for: now) ?? 0
        guard today != day else { return }
        // The first day ever keeps a count restored from the settings.
        if day != 0 {
            doneValue = 0
            settings.set(0, for: "pet.done")
        }
        day = today
        settings.set(today, for: "pet.day")
    }
}
