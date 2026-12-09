import Foundation
import GlanceControl
import GlanceCore

/// Settings for making pages, kept in `make.json` next to the config.
public struct MakeSettings: Equatable, Sendable {
    /// `auto` (Claude Code if installed, else Codex), `claude` or `codex`.
    public var agent = "auto"
    /// Nil: the user's own default model for that CLI.
    public var model: String?
    /// Agent turns per page: the first, plus retries after a failed check.
    public var maxAttempts = 3
    /// The longest a page may take, all attempts together.
    public var minutes = 12.0
    /// Claude Code stops past this many dollars for one page (its own
    /// estimate). Codex reports tokens, not dollars, so only time bounds it.
    public var budgetUSD = 3.0
    /// Whether clients on the LAN (with the token) may start a page and
    /// approve one. Off: only this machine and the board itself.
    public var allowRemote = false

    public init() {}

    public static func load(from url: URL) -> MakeSettings {
        var s = MakeSettings()
        guard let data = try? Data(contentsOf: url), let json = try? JSONValue.parse(data) else { return s }
        if let a = json["agent"]?.string, ["auto", "claude", "codex"].contains(a) { s.agent = a }
        if let m = json["model"]?.string, !m.isEmpty { s.model = m }
        if let n = json["maxAttempts"]?.double { s.maxAttempts = max(1, min(6, Int(n))) }
        if let m = json["minutes"]?.double { s.minutes = max(2, min(60, m)) }
        if let b = json["budgetUSD"]?.double { s.budgetUSD = max(0.1, min(50, b)) }
        if let r = json["allowRemote"]?.bool { s.allowRemote = r }
        return s
    }

    public var json: JSONValue {
        .object([("agent", .string(agent)), ("model", model.map { .string($0) }), ("maxAttempts", JSONValue(maxAttempts)),
                 ("minutes", .number(minutes)), ("budgetUSD", .number(budgetUSD)), ("allowRemote", .bool(allowRemote))])
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try MakeStore.pretty(json).write(to: url, options: .atomic)
    }
}

public struct MakeError: Error, CustomStringConvertible {
    public var status: Int
    public var message: String
    public init(_ status: Int, _ message: String) {
        self.status = status
        self.message = message
    }
    public var description: String { message }
}

/// Makes pages by describing them: has the user's coding agent write a
/// widget, checks it, offers it for approval and installs it. Owned by the
/// engine (`engine.maker`); the HTTP API (`/v1/make`), `glancectl make`, the
/// studio and the board's "being made" page all go through it.
///
/// One page is made at a time. Nothing runs until someone asks for it
/// (a paid agent run on the user's account), every run can be cancelled,
/// and generated code becomes a page only once a person approves it.
public final class PageMaker: @unchecked Sendable {
    public struct Options {
        /// Job folders and saved jobs (default `$XDG_STATE_HOME/glance/make`).
        public var stateDirectory: URL
        public var settingsURL: URL
        /// The `glanced` binary that runs `./try` and `./preview` for the agent.
        public var glanced: URL?
        public var driver: MakeAgentDriver
        public var finder = InterpreterFinder()
        public var check = WidgetCheck.Options()
        /// Which agents are installed; nil detects them.
        public var agents: [MakeAgentInfo]?
        public var machine: (() -> MachineFacts)?

        public init(stateDirectory: URL, settingsURL: URL, glanced: URL? = PageMaker.findGlanced(), driver: MakeAgentDriver = CLIAgentDriver()) {
            self.stateDirectory = stateDirectory
            self.settingsURL = settingsURL
            self.glanced = glanced
            self.driver = driver
        }
    }

    /// What the maker needs from the engine. All optional, so it runs alone in tests.
    public struct Host {
        public var widgetFolder: () -> URL
        public var showPage: (String, String) -> Bool = { _, _ in false }
        public var pagesChanged: () -> Void = {}
        public var redraw: () -> Void = {}
        public var widgetInstalled: (String) -> Void = { _ in }
        public var log: (String) -> Void = { _ in }
        public init(widgetFolder: @escaping () -> URL) { self.widgetFolder = widgetFolder }
    }

    public let options: Options
    public var host: Host
    private let lock = NSLock()
    private var _settings: MakeSettings
    private var _jobs: [MakeJob] = []
    private var _agents: [MakeAgentInfo]?
    private var observers: [UUID: () -> Void] = [:]

    public init(options: Options, host: Host) {
        self.options = options
        self.host = host
        _settings = MakeSettings.load(from: options.settingsURL)
        _agents = options.agents
    }

    /// `$XDG_STATE_HOME/glance/make`, beside the deck approvals: outside the
    /// config and widget folders.
    public static var defaultStateDirectory: URL {
        let env = ProcessInfo.processInfo.environment
        #if os(Windows)
        return WindowsFolders.state(env).appendingPathComponent("make")
        #else
        let base = env["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state")
        return base.appendingPathComponent("glance/make")
        #endif
    }

    /// `glanced` next to this executable (the daemon itself, the Mac app's
    /// bundle, a build folder), else on the PATH.
    public static func findGlanced() -> URL? {
        let me = URL(fileURLWithPath: CommandLine.arguments.first ?? "").resolvingSymlinksInPath()
        if me.lastPathComponent == "glanced" { return me }
        for dir in [me.deletingLastPathComponent(), me.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")] {
            let candidate = dir.appendingPathComponent("glanced")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return InterpreterFinder().find("glanced")
    }

    // MARK: Reading

    public var settings: MakeSettings { lock.locked { _settings } }

    public func updateSettings(_ change: (inout MakeSettings) -> Void) throws {
        let s: MakeSettings = lock.locked {
            change(&_settings)
            return _settings
        }
        try s.save(to: options.settingsURL)
        notify()
    }

    /// Installed agent CLIs (detected once, then cached).
    public var agents: [MakeAgentInfo] {
        if let a = lock.locked({ _agents }) { return a }
        let found = MakeAgentInfo.detect(finder: options.finder)
        lock.locked { _agents = found }
        return found
    }

    /// The agent `auto` picks: Claude Code when installed, else Codex.
    public func chooseAgent(_ wanted: MakeAgentKind?) throws -> MakeAgentKind {
        let installed = agents.filter(\.installed).map(\.kind)
        let preferred = wanted ?? MakeAgentKind(rawValue: settings.agent)
        if let preferred {
            guard installed.contains(preferred) else {
                throw MakeError(409, "\(preferred.displayName) is not installed. Install it and sign in, or choose \(installed.first?.displayName ?? "another agent").")
            }
            return preferred
        }
        guard let first = installed.first else {
            throw MakeError(409, "No coding agent found. Making pages uses your own Claude Code (`claude`) or Codex (`codex`); install one and sign in.")
        }
        return first
    }

    public var jobs: [MakeJob] { lock.locked { _jobs } }

    public func job(_ id: String) -> MakeJob? { lock.locked { _jobs.first { $0.id == id } } }

    /// The job being worked on, if any.
    public var active: MakeJob? { lock.locked { _jobs.first { $0.read { $0.status == .working } } } }

    /// Calls `handler` (on the job's thread) whenever any job changes.
    public func observe(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        lock.locked { observers[id] = handler }
        return id
    }

    public func removeObserver(_ id: UUID) { lock.locked { observers[id] = nil } }

    func notify() {
        for h in lock.locked({ Array(observers.values) }) { h() }
    }

    // MARK: Starting and stopping

    /// Starts making (or changing) a page. Throws when one is already being
    /// made, the request is empty, or no agent is installed.
    @discardableResult
    public func start(_ request: MakeRequest) throws -> MakeJob {
        #if os(Windows)
        throw MakeError(501, WidgetSandbox.windowsRefusal)
        #endif
        let prompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw MakeError(400, "Describe the page you want.") }
        guard prompt.count <= 2000 else { throw MakeError(400, "Keep the description under 2000 characters.") }
        if let busy = active { throw MakeError(409, "A page is already being made (\(busy.request.prompt.prefix(60))). Cancel it or wait for it.") }
        var briefRequest = MakeBrief.Request(text: prompt)
        if let name = request.refine {
            guard let made = MakeStore.made(name, in: host.widgetFolder()) else {
                throw MakeError(404, "No page called \(name) in the widget folder.")
            }
            briefRequest.currentSource = made.source
            briefRequest.currentFileName = made.file.lastPathComponent
            briefRequest.currentManifest = made.manifest
            briefRequest.history = made.requests
        }
        let kind = try chooseAgent(request.agent)
        guard let glanced = options.glanced else {
            throw MakeError(500, "glanced was not found; the agent needs it to preview its page. Put glanced on the PATH.")
        }
        let s = settings
        let id = MakeStore.newID()
        let dir = options.stateDirectory.appendingPathComponent("jobs/\(id)")
        var req = request
        req.prompt = prompt
        let job = MakeJob(id: id, request: req, agent: kind, model: request.model ?? s.model, directory: dir, maxAttempts: s.maxAttempts)
        do {
            let machine = options.machine?() ?? MachineFacts.probe(finder: options.finder)
            try MakeBrief.prepare(dir, request: briefRequest, machine: machine, glanced: glanced, hidden: options.check.hidden)
        } catch {
            throw MakeError(500, "Could not prepare the job folder \(dir.path): \(error)")
        }
        lock.locked {
            // Finished jobs that nobody looks at any more go after a while.
            _jobs.removeAll { j in j.read { $0.status.isFinal && $0.finished.map { Date().timeIntervalSince($0) > 3600 } ?? false } }
            _jobs.append(job)
        }
        job.update { $0.log(.note, "Asked \(kind.displayName)" + (job.model.map { " (\($0))" } ?? "") + " to " + (request.refine == nil ? "make" : "change") + " the page") }
        host.log("make \(id): \(kind.rawValue) \"\(prompt.prefix(80))\"")
        host.pagesChanged()
        for board in req.boards { _ = host.showPage(board, MakeScreen.pageID(id)) }
        notify()
        let brief = briefRequest
        // The thread holds the maker until the job ends.
        let thread = Thread { self.runJob(job, brief: brief, settings: s) }
        thread.name = "glance.make.\(id)"
        thread.start()
        return job
    }

    /// Stops a job that is being made. Its folder is kept until discarded.
    public func cancel(_ id: String) throws {
        guard let job = job(id) else { throw MakeError(404, "No job \(id).") }
        guard job.read({ $0.status == .working }) else { throw MakeError(409, "That job is not running.") }
        job.update { $0.cancelRequested = true; $0.log(.note, "Cancelling") }
    }

    /// Throws away a page that was made but not installed, or clears a
    /// finished job from the list. The job folder is deleted.
    public func discard(_ id: String) throws {
        guard let job = job(id) else { throw MakeError(404, "No job \(id).") }
        if job.read({ $0.status == .working }) { try cancel(id) }
        let wasInstalled = job.read { $0.status == .installed }
        job.update {
            if !wasInstalled { $0.status = .discarded }
            $0.finished = $0.finished ?? Date()
            $0.log(.note, wasInstalled ? "Cleared from the list" : "Discarded")
        }
        lock.locked { _jobs.removeAll { $0 === job } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { try? FileManager.default.removeItem(at: job.directory) }
        host.pagesChanged()
        notify()
    }

    /// Installs a page that is ready: writes it into the widget folder with
    /// its history, where the engine picks it up as `widget:<name>`.
    /// `acceptRisks` must be true when the trust summary marks something
    /// dangerous. Returns the widget's name.
    @discardableResult
    public func approve(_ id: String, by who: String, acceptRisks: Bool = false) throws -> String {
        guard let job = job(id) else { throw MakeError(404, "No job \(id).") }
        let (status, source, trust) = job.read { ($0.status, $0.finalSource, $0.trust) }
        guard status == .ready, let source else { throw MakeError(409, "Only a page that is ready can be installed (this one is \(status.rawValue)).") }
        if trust?.needsCare == true, !acceptRisks {
            throw MakeError(428, "This page does something that needs care (\(trust!.flags.filter(\.danger).map(\.text).joined(separator: "; "))). Read the source, then approve with acceptRisks.")
        }
        let folder = host.widgetFolder()
        let name = try MakeStore.install(job, source: source, approvedBy: who, folder: folder)
        job.update {
            $0.status = .installed
            $0.installedName = name
            $0.approvedBy = who
            $0.finished = Date()
            $0.log(.note, "Installed as widget:\(name) by \(who)")
        }
        host.log("make \(id): installed \(name) (approved by \(who))")
        host.widgetInstalled(name)
        host.pagesChanged()
        for board in job.request.boards { _ = host.showPage(board, WidgetHost.pageID(name)) }
        notify()
        return name
    }

    /// Stops every running job (the engine is stopping).
    public func stop() {
        for job in jobs where job.read({ $0.status == .working }) { job.update { $0.cancelRequested = true } }
    }

    /// Page ids of "being made" pages for a board: jobs that are not
    /// finished, and finished ones that still have something to say.
    public func pageIDs(board: String) -> [String] {
        jobs.filter { j in j.read { $0.request.boards.contains(board) && ($0.status == .working || $0.status == .ready || $0.status == .failed || $0.status == .declined) } }
            .map { MakeScreen.pageID($0.id) }
    }

    /// Made widgets in the widget folder, newest first.
    public func madeWidgets() -> [MakeStore.Made] { MakeStore.list(in: host.widgetFolder()) }

    // MARK: The attempt loop

    private func runJob(_ job: MakeJob, brief: MakeBrief.Request, settings s: MakeSettings) {
        let deadline = job.started.addingTimeInterval(s.minutes * 60)
        var prompt = MakeBrief.prompt(brief)
        var session: String?
        var lastProblem: String?
        var spent = 0.0

        func finish(_ status: MakeStatus, _ message: String?) {
            job.update {
                $0.status = status
                $0.message = message
                $0.finished = Date()
                if status == .ready { $0.advance(to: .done) }
                if let message { $0.log(status == .ready ? .check : .problem, message) }
            }
            try? MakeStore.pretty(job.json(lines: 200)).write(to: job.directory.appendingPathComponent("job.json"))
            host.log("make \(job.id): \(status.rawValue)" + (message.map { ": " + $0 } ?? ""))
            host.pagesChanged()
            host.redraw()
            notify()
        }

        for attempt in 1...max(1, s.maxAttempts) {
            job.update {
                $0.attempt = attempt
                if attempt > 1 { $0.advance(to: .fixing); $0.log(.note, "Attempt \(attempt) of \(s.maxAttempts)") }
            }
            notify()
            var request = MakeAgentRequest(directory: job.directory, prompt: prompt, resume: session, model: job.model,
                                           budgetUSD: job.agent == .claude ? max(0.05, s.budgetUSD - spent) : nil)
            request.maxTurns = 60
            let outcome = options.driver.run(request, kind: job.agent, events: { [weak self] event in
                job.update { $0.apply(event) }
                self?.notify()
            }, shouldStop: { job.read { $0.cancelRequested } || Date() > deadline })
            session = outcome.session ?? job.read { $0.session } ?? session
            spent += outcome.costUSD ?? 0
            job.update {
                if let c = outcome.costUSD { $0.costUSD = ($0.costUSD ?? 0) + c }
                if let i = outcome.inputTokens, $0.agent == .claude { $0.inputTokens += i }
                if let o = outcome.outputTokens, $0.agent == .claude { $0.outputTokens += o }
                if let summary = outcome.summary { $0.summary = summary }
            }
            if job.read({ $0.cancelRequested }) {
                finish(.cancelled, "Cancelled.")
                return
            }
            let timedOut = Date() > deadline
            let manifest = MakeStore.readManifest(job.directory)
            if let manifest {
                job.update { $0.manifest = manifest }
            }
            if manifest?["feasible"]?.bool == false {
                let reason = manifest?["reason"]?.string ?? outcome.summary.map(MakeAgentCLI.firstLine) ?? "The agent found no real data source for this page."
                finish(.declined, reason)
                return
            }
            guard let file = MakeStore.widgetFile(in: job.directory) else {
                if outcome.isError, let error = outcome.error, session == nil || attempt == s.maxAttempts || timedOut || Self.isFatal(error) {
                    finish(.failed, "\(job.agent.displayName) did not finish: \(error)")
                    return
                }
                lastProblem = outcome.isError ? (outcome.error ?? "it stopped") : "No widget file was written."
                if timedOut { break }
                job.update { $0.log(.problem, lastProblem!) }
                prompt = MakeBrief.feedback("ERROR missing: there is no widget.ts (or widget.py, widget.sh) in the folder. Write the widget there.", attempt: attempt + 1, of: s.maxAttempts)
                continue
            }
            job.update { $0.widgetFileName = file.lastPathComponent; $0.advance(to: .checking); $0.log(.check, "Glance is checking \(file.lastPathComponent)") }
            notify()
            host.redraw()
            let report = check(file, job: job)
            job.update {
                $0.report = report
                $0.reports.append(report.json)
                $0.log(report.passed ? .check : .problem, report.passed ? "Check passed" + (report.warnings.isEmpty ? "" : " with \(report.warnings.count) warning(s)")
                                                         : "Check found: " + report.errors.map(\.message).prefix(2).joined(separator: " · "))
            }
            if report.passed {
                let source = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                let name = MakeStore.chooseName(for: job, folder: host.widgetFolder())
                let final = MakeStore.withProvenance(source, fileName: file.lastPathComponent, job: job, name: name, earlier: brief.history)
                let trust = MakeTrust.analyze(source: final, fileName: file.lastPathComponent)
                job.update { $0.finalSource = final; $0.trust = trust; $0.plannedName = name }
                finish(.ready, "Checked and ready. Look at it, then install or discard it.")
                return
            }
            lastProblem = "the check still found: " + report.errors.map(\.message).prefix(3).joined(separator: "; ")
            if outcome.isError, let error = outcome.error, Self.isFatal(error) {
                finish(.failed, "\(job.agent.displayName) stopped: \(error)")
                return
            }
            if timedOut || attempt == s.maxAttempts { break }
            prompt = MakeBrief.feedback(report.text(pictures: ["previews/neon.png", "previews/amber.png", "previews/matrix.png"]), attempt: attempt + 1, of: s.maxAttempts)
        }
        let tries = job.read { $0.attempt }
        if Date() > deadline {
            let limit = s.minutes >= 1 ? "\(Int(s.minutes)) minute\(Int(s.minutes) == 1 ? "" : "s")" : "\(Int(s.minutes * 60)) seconds"
            finish(.failed, "It took longer than the \(limit) it may take" + (lastProblem.map { "; " + $0 } ?? "") + ".")
        } else {
            finish(.failed, "After \(tries) attempt\(tries == 1 ? "" : "s") " + (lastProblem ?? "it did not produce a working page") + ".")
        }
    }

    /// Failures another attempt cannot fix.
    static func isFatal(_ error: String) -> Bool {
        let e = error.lowercased()
        return e.contains("not signed in") || e.contains("not installed") || e.contains("usage or rate limit") || e.contains("cost limit")
            || e.contains("does not understand") || e.contains("does not know the model") || e.contains("could not start")
    }

    /// Glance's own check, in a copy of the widget so its state and anything
    /// it writes stay out of the agent's folder.
    func check(_ file: URL, job: MakeJob) -> WidgetCheckReport {
        let fm = FileManager.default
        let dir = job.directory.appendingPathComponent("check")
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appendingPathComponent(file.lastPathComponent)
        try? fm.copyItem(at: file, to: copy)
        let helper = job.directory.appendingPathComponent("glance.ts")
        if fm.fileExists(atPath: helper.path) { try? fm.copyItem(at: helper, to: dir.appendingPathComponent("glance.ts")) }
        var o = options.check
        o.finder = options.finder
        let report = WidgetCheck.run(copy, options: o)
        let renders = job.directory.appendingPathComponent("final")
        try? fm.createDirectory(at: renders, withIntermediateDirectories: true)
        for (theme, bitmap) in report.renders { try? PNG.write(bitmap, to: renders.appendingPathComponent("\(theme).png")) }
        return report
    }

    // MARK: Pictures for clients

    /// A PNG of the page: the checked render (`final`) or the agent's latest
    /// draft, in a theme, at 1x.
    public func picture(_ id: String, theme: String, draft: Bool) -> Data? {
        guard let job = job(id) else { return nil }
        let name = theme.lowercased()
        if !draft, let data = try? Data(contentsOf: job.directory.appendingPathComponent("final/\(name).png")) { return data }
        // Drafts are saved at 2x for the agent; the studio scales them itself.
        return try? Data(contentsOf: job.directory.appendingPathComponent("previews/\(name).png"))
    }

    /// The draft as a bitmap for the board, in a theme, or nil.
    func draftBitmap(_ job: MakeJob, theme: String) -> Bitmap? {
        let final = job.directory.appendingPathComponent("final/\(theme).png")
        let draft = job.directory.appendingPathComponent("previews/\(theme).png")
        for url in [final, draft] {
            guard let data = try? Data(contentsOf: url), let bitmap = try? Bitmap(png: data) else { continue }
            return bitmap.width == 320 ? bitmap : bitmap.scaled(width: 320, height: 240)
        }
        return nil
    }

    /// The source that approval would install, or the current draft.
    public func source(_ id: String) -> (name: String, text: String)? {
        guard let job = job(id) else { return nil }
        if let final = job.read({ $0.finalSource }), let name = job.read({ $0.widgetFileName }) { return (name, final) }
        guard let file = MakeStore.widgetFile(in: job.directory), let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return (file.lastPathComponent, text)
    }
}

extension NSLock {
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
