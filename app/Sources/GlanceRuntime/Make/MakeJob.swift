import Foundation
import GlanceControl
import GlanceCore

/// Where a page being made stands.
public enum MakeStatus: String, Sendable {
    /// The agent or the checker is at work.
    case working
    /// Checked and waiting for the user to look and approve.
    case ready
    /// Approved and copied into the widget folder.
    case installed
    case failed
    /// The agent found that the request cannot be met with real data here.
    case declined
    case cancelled
    case discarded

    public var isFinal: Bool { self != .working && self != .ready }
}

/// What the agent is doing, derived from its tool calls (not a timer).
public enum MakeStage: String, CaseIterable, Sendable {
    case starting, reading, exploring, writing, previewing, checking, fixing, done

    /// How far along a first attempt is at this stage.
    var progress: Double {
        switch self {
        case .starting: return 0.03
        case .reading: return 0.1
        case .exploring: return 0.22
        case .writing: return 0.42
        case .previewing: return 0.62
        case .checking: return 0.86
        case .fixing: return 0.5
        case .done: return 1
        }
    }
}

/// One line in a job's activity log.
public struct MakeActivity: Equatable, Sendable {
    public enum Kind: String, Sendable { case read, ran, wrote, preview, message, check, note, problem }
    public var at: Date
    public var kind: Kind
    public var text: String
}

/// A step on the progress list, as the studio and the board show it.
public struct MakeStep: Equatable, Sendable {
    public enum State: String, Sendable { case pending, active, done, failed }
    public var id: String
    public var label: String
    public var state: State
    public var detail: String?
}

/// A request to make or change a page.
public struct MakeRequest: Sendable {
    public var prompt: String
    /// The made widget to change (its name), or nil for a new page.
    public var refine: String?
    public var agent: MakeAgentKind?
    public var model: String?
    /// Boards that show the "being made" page; empty means none.
    public var boards: [String] = []
    /// Who asked: "studio 127.0.0.1", "glancectl", "app". Recorded in the history.
    public var origin = "api"

    public init(prompt: String, refine: String? = nil, agent: MakeAgentKind? = nil, model: String? = nil, boards: [String] = [], origin: String = "api") {
        self.prompt = prompt
        self.refine = refine
        self.agent = agent
        self.model = model
        self.boards = boards
        self.origin = origin
    }
}

/// The state of one job, safe to read from any thread. The runner thread
/// changes it under the lock and bumps `version`, which long-polling
/// clients wait on.
public final class MakeJob: @unchecked Sendable {
    public let id: String
    public let request: MakeRequest
    public let agent: MakeAgentKind
    public let model: String?
    public let directory: URL
    public let started: Date

    let lock = NSLock()
    private let changed = NSCondition()
    private(set) var version = 1
    var status: MakeStatus = .working
    var stage: MakeStage = .starting
    var progress = 0.0
    var attempt = 1
    var maxAttempts = 3
    var reached = Set<MakeStage>()
    var activity: [MakeActivity] = []
    var message: String?
    var finished: Date?
    var costUSD: Double?
    var inputTokens = 0
    var outputTokens = 0
    var session: String?
    var lastCommand: String?
    var drafts = 0
    var draftAt: Date?
    var report: WidgetCheckReport?
    var reports: [JSONValue] = []
    var manifest: JSONValue?
    var trust: MakeTrustSummary?
    /// The exact text that approval installs (with its provenance comment).
    var finalSource: String?
    var widgetFileName: String?
    /// The widget name approval will install under (chosen when ready).
    var plannedName: String?
    var installedName: String?
    var approvedBy: String?
    var cancelRequested = false
    var summary: String?

    init(id: String, request: MakeRequest, agent: MakeAgentKind, model: String?, directory: URL, maxAttempts: Int, started: Date = Date()) {
        self.id = id
        self.request = request
        self.agent = agent
        self.model = model
        self.directory = directory
        self.maxAttempts = maxAttempts
        self.started = started
    }

    /// Changes the job and wakes anyone waiting for a new version.
    func update(_ body: (MakeJob) -> Void) {
        lock.lock()
        body(self)
        version += 1
        lock.unlock()
        changed.lock()
        changed.broadcast()
        changed.unlock()
    }

    func read<T>(_ body: (MakeJob) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    /// Blocks until the version passes `since` or the timeout ends.
    func wait(since: Int, timeout: Double) {
        let deadline = Date().addingTimeInterval(timeout)
        changed.lock()
        while read({ $0.version }) <= since, Date() < deadline {
            _ = changed.wait(until: min(deadline, Date().addingTimeInterval(0.5)))
        }
        changed.unlock()
    }

    // MARK: Progress from what the agent does

    func log(_ kind: MakeActivity.Kind, _ text: String) {
        let line = text.count > 300 ? String(text.prefix(299)) + "…" : text
        activity.append(MakeActivity(at: Date(), kind: kind, text: line))
        if activity.count > 200 { activity.removeFirst(activity.count - 200) }
    }

    func advance(to stage: MakeStage) {
        self.stage = stage
        reached.insert(stage)
        // A later attempt starts from "fixing" and climbs to the same end.
        var p = stage.progress
        if attempt > 1, stage != .done {
            let base = 0.5 + 0.4 * Double(attempt - 2) / Double(max(1, maxAttempts - 1))
            p = base + (min(stage.progress, 0.9) - 0.4) * 0.35
        }
        progress = max(progress, min(0.97, p))
        if stage == .done { progress = 1 }
    }

    /// Folds one agent event into the job.
    func apply(_ event: MakeAgentEvent) {
        switch event {
        case .session(let s):
            session = s
        case .model:
            break
        case .read(let path):
            let name = (path as NSString).lastPathComponent
            log(.read, "Reading " + (path.contains("reference/") ? "reference/" + name : name))
            if stage == .starting || stage == .fixing && !reached.contains(.writing) { advance(to: .reading) }
        case .wrote(let path):
            let name = (path as NSString).lastPathComponent
            log(.wrote, "Writing " + name)
            if name.hasPrefix("widget.") { widgetFileName = name; advance(to: .writing) }
        case .ran(let command):
            // Codex works through the shell: `cat BRIEF.md && ./try git status`,
            // `cat > widget.ts <<'EOF'`. Each part counts for what it does.
            for part in Self.commandParts(command) { ranOne(part) }
        case .ranResult(let command, let code, _):
            if let code, code != 0, !command.hasPrefix("./preview") {
                log(.note, "Exit \(code): " + (command.hasPrefix("./try ") ? String(command.dropFirst(6)) : command))
            }
            if command.hasPrefix("./preview") { draftAt = Date() }
        case .message(let text):
            let first = text.split(separator: "\n").first.map(String.init) ?? text
            log(.message, first)
        case .denied(let what):
            log(.note, "Not allowed: " + what)
        case .tokens(let input, let output):
            inputTokens += input
            outputTokens += output
        }
    }

    private func ranOne(_ command: String) {
        // `./try cat file` is still reading a file.
        let c = command.hasPrefix("./try ") && !command.hasPrefix("./try ./") ? String(command.dropFirst(6)) : command
        let words = c.split(separator: " ").map(String.init)
        let first = words.first ?? ""
        if c.hasPrefix("./preview") || c.contains("widget-check") {
            drafts += 1
            draftAt = Date()
            log(.preview, "Looking at draft \(drafts)")
            advance(to: .previewing)
        } else if let target = Self.writeTarget(c) {
            apply(.wrote(target))
        } else if ["cat", "sed", "head", "tail", "nl", "less"].contains(first), let file = words.last(where: { !$0.hasPrefix("-") && !$0.hasPrefix("'") && $0 != first }) {
            apply(.read(file))
        } else if ["ls", "rg", "grep", "find", "wc", "pwd", "printf", "echo", "true", "jq"].contains(first) {
            return
        } else {
            lastCommand = c
            log(.ran, "Trying " + c)
            if [.starting, .reading, .exploring, .fixing].contains(stage) { advance(to: .exploring) }
        }
    }

    /// The commands in a shell script, split at `&&`, `||`, `;`, `|` and
    /// newlines; a heredoc's body is not commands.
    static func commandParts(_ command: String) -> [String] {
        var parts: [String] = []
        var heredocEnd: String?
        for rawLine in command.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            if let end = heredocEnd {
                if line.trimmingCharacters(in: .whitespaces) == end { heredocEnd = nil }
                continue
            }
            parts += splitLine(line)
            if let r = line.range(of: #"<<-?\s*['"]?([A-Za-z_]+)['"]?"#, options: .regularExpression) {
                heredocEnd = String(line[r]).trimmingCharacters(in: CharacterSet(charactersIn: "<-'\" "))
            }
        }
        return parts
    }

    static func splitLine(_ line: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if let q = quote {
                if ch == q { quote = nil }
                current.append(ch)
            } else if ch == "'" || ch == "\"" {
                quote = ch
                current.append(ch)
            } else if ch == ";" || ch == "|" || (ch == "&" && i + 1 < chars.count && chars[i + 1] == "&") {
                parts.append(current)
                current = ""
                if i + 1 < chars.count, chars[i + 1] == ch { i += 1 }
            } else {
                current.append(ch)
            }
            i += 1
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The widget or manifest file a shell command writes, if any.
    static func writeTarget(_ c: String) -> String? {
        let pattern = #"(?:>>?|\btee(?:\s+-a)?)\s*['"]?((?:[\w./-]*/)?(?:widget\.\w+|manifest\.json))"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)),
              let r = Range(m.range(at: 1), in: c) else { return nil }
        return String(c[r])
    }

    // MARK: Reading

    /// The steps, as shown on the board and in the studio.
    var steps: [MakeStep] {
        func state(_ s: MakeStage, after later: [MakeStage]) -> MakeStep.State {
            if status == .failed || status == .declined, stage == s { return .failed }
            if later.contains(where: reached.contains) || status == .ready || status == .installed { return .done }
            // While the agent starts up, the first step is the one under way.
            if stage == s || (s == .reading && stage == .starting && status == .working) { return .active }
            return reached.contains(s) ? .done : .pending
        }
        let checkDetail: String? = report.map { $0.passed ? "passed" + ($0.warnings.isEmpty ? "" : ", \($0.warnings.count) warning\($0.warnings.count == 1 ? "" : "s")") : "\($0.errors.count) problem\($0.errors.count == 1 ? "" : "s")" }
        return [
            MakeStep(id: "read", label: "Read the brief", state: state(.reading, after: [.exploring, .writing, .previewing, .checking, .fixing, .done]), detail: nil),
            MakeStep(id: "explore", label: "Find the data", state: state(.exploring, after: [.writing, .previewing, .checking, .fixing, .done]), detail: lastCommand),
            MakeStep(id: "write", label: attempt > 1 ? "Fix the page" : "Write the page", state: state(.writing, after: [.previewing, .checking, .done]), detail: widgetFileName),
            MakeStep(id: "look", label: "Look at it", state: state(.previewing, after: [.checking, .done]), detail: drafts > 0 ? "draft \(drafts)" : nil),
            MakeStep(id: "check", label: "Check it", state: stage == .checking ? .active : (status == .ready || status == .installed ? .done : (report != nil && status == .failed ? .failed : .pending)),
                     detail: attempt > 1 ? "attempt \(attempt) of \(maxAttempts)" + (checkDetail.map { ": " + $0 } ?? "") : checkDetail),
        ]
    }

    var stageLabel: String {
        switch status {
        case .ready: return "Ready to install"
        case .installed: return "Installed"
        case .failed: return "Could not make it"
        case .declined: return "Cannot be done here"
        case .cancelled: return "Cancelled"
        case .discarded: return "Discarded"
        case .working:
            switch stage {
            case .starting: return "Starting \(agent.displayName)"
            case .reading: return "Reading the brief"
            case .exploring: return "Finding the data"
            case .writing: return attempt > 1 ? "Fixing the page" : "Writing the page"
            case .previewing: return "Looking at draft \(max(1, drafts))"
            case .checking: return "Checking it"
            case .fixing: return "Fixing what the check found"
            case .done: return "Done"
            }
        }
    }

    /// Everything a client needs, as JSON. `activity` is cut to the last `lines`.
    func json(lines: Int = 40) -> JSONValue {
        read { j in
            let elapsed = (j.finished ?? Date()).timeIntervalSince(j.started)
            return .object([
                ("id", .string(j.id)), ("version", JSONValue(j.version)), ("prompt", .string(j.request.prompt)),
                ("kind", .string(j.request.refine == nil ? "make" : "refine")), ("refine", j.request.refine.map { .string($0) }),
                ("boards", .array(j.request.boards.map { .string($0) })), ("origin", .string(j.request.origin)),
                ("agent", .string(j.agent.rawValue)), ("agentName", .string(j.agent.displayName)), ("model", j.model.map { .string($0) }),
                ("status", .string(j.status.rawValue)), ("stage", .string(j.stage.rawValue)), ("stageLabel", .string(j.stageLabel)),
                ("progress", .number((j.progress * 1000).rounded() / 1000)), ("attempt", JSONValue(j.attempt)), ("maxAttempts", JSONValue(j.maxAttempts)),
                ("started", .number(j.started.timeIntervalSince1970.rounded())), ("elapsed", .number(elapsed.rounded())),
                ("finished", j.finished.map { .number($0.timeIntervalSince1970.rounded()) }),
                ("costUSD", j.costUSD.map { .number(($0 * 10000).rounded() / 10000) }),
                ("tokens", j.inputTokens + j.outputTokens > 0 ? .object([("input", JSONValue(j.inputTokens)), ("output", JSONValue(j.outputTokens))]) : nil),
                ("message", j.message.map { .string($0) }), ("summary", j.summary.map { .string($0) }),
                ("steps", .array(j.steps.map { .object([("id", .string($0.id)), ("label", .string($0.label)), ("state", .string($0.state.rawValue)), ("detail", $0.detail.map { .string($0) })]) })),
                ("activity", .array(j.activity.suffix(lines).map { .object([("at", .number($0.at.timeIntervalSince1970.rounded())), ("kind", .string($0.kind.rawValue)), ("text", .string($0.text))]) })),
                ("drafts", JSONValue(j.drafts)), ("hasDraft", .bool(FileManager.default.fileExists(atPath: j.directory.appendingPathComponent("previews/neon.png").path))), ("check", j.report?.json), ("checks", .array(j.reports)),
                ("manifest", j.manifest), ("trust", j.trust?.json),
                ("file", j.widgetFileName.map { .string($0) }), ("name", (j.installedName ?? j.plannedName).map { .string($0) }), ("installed", j.installedName.map { .string($0) }),
                ("page", j.installedName.map { .string(WidgetHost.pageID($0)) }), ("approvedBy", j.approvedBy.map { .string($0) }),
            ])
        }
    }
}
