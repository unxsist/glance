import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlancePrinters
import GlanceProtocol
import GlanceScreens
import GlanceSerial

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The headless core of Glance: boards (real and virtual), their decks, the
/// cockpit store, the control API, widgets and the configuration file. A UI
/// binds to it through the thread-safe methods below and `observe`.
///
/// Threading: one private serial queue owns every board, deck, screen and
/// protocol session. Public methods may be called from any thread; reads
/// hop onto that queue (or run inline when already on it) and changes are
/// applied asynchronously. Observers are called on the queue they choose,
/// with coalesced batches of `EngineChange`.
public final class GlanceEngine: @unchecked Sendable {
    public struct Options {
        /// The configuration file. Nil: `GlanceConfig.defaultURL`.
        public var configURL: URL?
        /// Write configuration changes back to the file.
        public var saveConfig = true
        /// Cockpit store. Nil: `CockpitStore.live()`, started and stopped by
        /// the engine. An injected store is not started or stopped.
        public var cockpit: CockpitStore?
        /// Vitals source. Nil: this machine's.
        public var system: SystemStatsSource?
        /// Watch serial ports for boards.
        public var serial = true
        /// What the port watcher scans with; tests inject fakes.
        public var portLister: (() -> [SerialDevice])?
        public var portScanInterval = 1.0
        /// Run the control server (also subject to the config's `control.enabled`).
        public var controlServer = true
        /// Serve the web studio from the control server (`/studio/`, same
        /// token; see docs/web-studio.md and `studioURLs`).
        public var studio = true
        /// Overrides the config's control port. 0 picks a free port.
        public var controlPort: UInt16?
        /// Where the server writes host, port and token for `glancectl`.
        /// Nil writes nothing.
        public var controlConfigURL: URL? = ControlConfig.defaultPath
        /// Fixed control token; nil reuses the one in `controlConfigURL` or makes one.
        public var controlToken: String?
        /// Overrides the config's widget folder.
        public var widgetFolder: URL?
        /// Run widgets at all.
        public var widgets = true
        /// Opens URLs for screens (deep links). Nil where there is no desktop.
        public var openURL: ((URL) -> Void)?
        /// Pages the host app adds to the catalog (e.g. the Mac app's screen
        /// mirror). Not shown by default; boards opt in through their page list.
        public var extraPages: [ScreenFactory] = []
        /// Log lines (board connects, widget errors, server requests).
        public var log: ((String) -> Void)?
        /// Log every control API request.
        public var logRequests = false
        /// Log touches (down and up) and button events from boards: bring-up.
        public var logInput = false
        /// Seconds; the clock decks render with. Nil: monotonic since start.
        public var clock: (() -> Double)?
        /// Asks the host whether somebody is there (boards with `awayDim`).
        /// Nil: `HostPresenceProbe.system()`.
        public var presenceProbe: (@Sendable () async -> HostPresence)?
        /// Seconds between two such questions.
        public var presenceInterval = 5.0
        /// Runs the sound player for chimes. Nil: `DeskServices.shared.runner`.
        public var chimeRunner: HostRunner?
        /// Finds the sound player by name. Nil: `HostSearchPath.find`.
        public var chimeFinder: ((String) -> String?)?
        /// Wall clock for screens. Nil: `Date()`.
        public var date: (() -> Date)?
        /// Render loop period.
        public var renderInterval = 1.0 / 50
        /// Seconds a board that is finding its place on the line again (a
        /// resync after a lost frame, normally well under a second) still
        /// counts as able to show an agent's request.
        public var resyncGrace = 5.0
        /// Delay that merges bursts of changes into one observer call.
        public var coalesceInterval = 1.0 / 30
        /// Line rate (bits/s) to model on a virtual board's link, by board
        /// id; nil is instant. Default: `$GLANCE_VIRTUAL_BAUD` (docs/wall.md).
        public var virtualLineRate: ((String) -> Int?)?
        /// Making pages (docs/make.md): another agent driver, the agents to
        /// offer, and where job folders go (demos and tests; nil: the real
        /// CLIs, detected, under `PageMaker.defaultStateDirectory`).
        public var makeDriver: MakeAgentDriver?
        public var makeAgents: [MakeAgentInfo]?
        public var makeStateDirectory: URL?
        /// Plan limits (the limits page): where the last numbers are kept
        /// between runs, and whether Codex is asked for its own. Both off
        /// until the host turns them on with `usePlanLimits()`.
        public var limitsFile: URL?
        public var codexLimits = false
        /// Reads Codex's limits instead of running `codex` (tests).
        var codexLimitsReader: CodexLimitsPoller.Reader?
        /// Answers the overhead page's requests instead of the network (tests).
        public var overheadTransport: OverheadTransport?
        public init() {}
    }

    public let options: Options
    /// Frames for the screen mirror page from an app that captures the
    /// screen itself (DesktopMirror.swift).
    public let mirror = DesktopMirror()
    public let configURL: URL
    public let cockpit: CockpitStore
    public let system: SystemStatsSource
    /// The agent-facing logic (cards, drawings, questions) over this engine's boards.
    public private(set) var control: ControlCenter!
    /// Claude Code, Codex and other self-reporting agents (`/v1/agents`).
    public private(set) lazy var agents: AgentHub = makeAgentHub()
    /// Makes pages by describing them (`/v1/make`, `docs/make.md`).
    public private(set) lazy var maker: PageMaker = makePageMaker()
    public let widgetManager: WidgetManager

    let queue = DispatchQueue(label: "glance.engine")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let ownsCockpit: Bool
    private let startUptime = Uptime.seconds
    private var hub: EngineHub!
    private(set) var studio: Studio?
    let wallState = WallState()
    let limitsState = EngineLimits()
    /// Connections to the 3D printers of the configuration (EnginePrinters.swift).
    let printerHub = PrinterHub()
    /// Aircraft for the overhead page (Overhead/EngineOverhead.swift).
    private(set) lazy var overheadFeed = OverheadFeed(transport: options.overheadTransport ?? URLSessionOverheadTransport())

    // Engine-queue state.
    var config: GlanceConfig
    private var configBroken = false
    var controllers: [String: BoardController] = [:]
    private var nextOrder = 0
    /// Links by port path (serial) or board id (virtual).
    var links: [String: BoardLink] = [:]
    private var devices: [SerialDevice] = []
    private var failedPorts: [String: (message: String, at: Double)] = [:]
    /// The base rate the board last answered at, per port, so a reconnect
    /// starts there (a port that cannot do 921600 would otherwise search
    /// again each time).
    private var portBaseRates: [String: Int] = [:]
    /// Faster rates that never carried anything on a port: not tried again.
    private var portDeadRates: [String: Set<Int>] = [:]
    private var flashingPorts: Set<String> = []
    var cockpitAttention = 0
    /// What changed for the person at the desk (a failure, a finished run).
    var signals = SessionSignals()
    /// When a run last failed, on the engine's clock: the LED shows it.
    var lastFailureAt: Double?
    /// Whether somebody is at the computer, as last probed (`awayDim`).
    var hostPresence = HostPresence.active
    var presenceProbing = false
    /// When a chime last played, on the engine's clock.
    var lastChimeAt = -Double.infinity
    var chimeComplained = false
    var lastPresenceProbe = -Double.infinity
    private var environment: ScreenEnvironment
    private var watcher: PortWatcher?
    private var server: ControlServer?
    private var controlStatus = ControlStatus(running: false)
    private var renderTimer: DispatchSourceTimer?
    private var housekeeping: DispatchSourceTimer?
    private var cockpitObservation: CockpitObservation?
    var running = false
    private var flashJobs: [String: FlashStatus] = [:]
    lazy var wirelessState = makeWirelessState()

    // Shared under `lock`: frames, observers, pending changes.
    private let lock = NSLock()
    private var frames: [String: Bitmap] = [:]
    private var observers: [UUID: (DispatchQueue, (Set<EngineChange>) -> Void)] = [:]
    private var pendingChanges = Set<EngineChange>()
    private var flushScheduled = false
    private let notifyQueue = DispatchQueue(label: "glance.engine.notify")
    private let saveQueue = DispatchQueue(label: "glance.engine.config")
    private var saveScheduled = false

    public init(options: Options = Options()) {
        self.options = options
        configURL = options.configURL ?? GlanceConfig.defaultURL
        var loaded = GlanceConfig()
        var broken = false
        do {
            loaded = try GlanceConfig.load(from: configURL)
        } catch {
            options.log?("config: \(error); using defaults (the file is kept as .bad on the next save)")
            broken = true
        }
        config = loaded
        configBroken = broken
        widgetRuntime = loaded.widgetRuntime
        if let c = options.cockpit {
            cockpit = c
            ownsCockpit = false
        } else {
            cockpit = CockpitStore.live()
            ownsCockpit = true
        }
        system = options.system ?? GlanceEngine.defaultSystemStats()
        environment = ScreenEnvironment(cockpit: cockpit, system: system, mediaDirectory: loaded.mediaFolderURL, openURL: options.openURL)
        // The pet page sleeps in the same hours in which the boards dim.
        PetServices.night = (loaded.night.start, loaded.night.end)
        let finder = InterpreterFinder()
        widgetManager = WidgetManager(folder: options.widgetFolder ?? loaded.widgetFolderURL, finder: finder)
        queue.setSpecific(key: queueKey, value: 1)
        hub = EngineHub(engine: self)
        control = ControlCenter(hub: hub)
        widgetManager.log = { [weak self] in self?.log($0) }
        widgetManager.onListChanged = { [weak self] in
            guard let self else { return }
            self.queue.async { self.widgetsChanged() }
        }
        widgetManager.onWidgetUpdate = { [weak self] host in
            guard let self else { return }
            self.queue.async { self.widgetUpdated(host) }
        }
        widgetEnv = WidgetEnvironment.variables(theme: GlanceConfig.theme(named: loaded.theme))
        // Read under the lock, never through the engine queue: widget queues
        // must not wait on the engine (the engine waits on them when stopping).
        widgetManager.environment = { [weak self] in self?.currentWidgetEnvironment ?? [:] }
        widgetManager.runtime = { [weak self] in self?.currentWidgetRuntime }
        if options.studio { studio = Studio(engine: self) }
    }

    deinit {
        renderTimer?.cancel()
        housekeeping?.cancel()
    }

    /// Seconds on the clock the decks render with.
    public var time: Double { options.clock?() ?? (Uptime.seconds - startUptime) }
    var now: Date { options.date?() ?? Date() }

    // MARK: - Lifecycle

    /// Starts everything: cockpit (if owned), widgets, virtual boards from
    /// the config, the control server and the serial watcher.
    public func start() {
        #if os(Windows)
        Win32.fineTimers()
        #else
        signal(SIGPIPE, SIG_IGN)
        #endif
        sync {
            guard !running else { return }
            running = true
            if ownsCockpit { cockpit.start() }
            cockpitObservation = cockpit.observe { [weak self] state in
                guard let self else { return }
                self.queue.async { self.cockpitChanged(state) }
            }
            cockpitChanged(cockpit.state)
            startLimits()
            startPrinters()
            startOverhead()
            for id in config.virtualBoards { createVirtualBoard(id: id) }
            if options.widgets { widgetManager.start() }
            studio?.start()
            startControlServer()
            startWireless()
            if options.serial { startWatcher() }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: options.renderInterval, leeway: .milliseconds(2))
            t.setEventHandler { [weak self] in self?.renderTick() }
            t.resume()
            renderTimer = t
            let h = DispatchSource.makeTimerSource(queue: queue)
            h.schedule(deadline: .now() + 1, repeating: 1)
            h.setEventHandler { [weak self] in self?.housekeep() }
            h.resume()
            housekeeping = h
            log("engine started (config \(configURL.path))")
        }
    }

    /// Stops cleanly: boards are told to show their idle screen, widgets
    /// are killed, the server closes and pending config changes are written.
    public func stop() {
        sync {
            guard running else { return }
            running = false
            renderTimer?.cancel()
            renderTimer = nil
            housekeeping?.cancel()
            housekeeping = nil
            watcher?.stop()
            watcher = nil
            cockpitObservation?.cancel()
            cockpitObservation = nil
            stopLimits()
            stopPrinters()
            stopWireless()
            // The board keeps its LED as it is when the host leaves.
            for c in controllers.values where c.led != AttentionLED.off { c.link?.session.setLED(r: 0, g: 0, b: 0) }
            for link in links.values { link.session.close() }
            links.removeAll()
            server?.stop()
            server = nil
            controlStatus = ControlStatus(running: false)
        }
        studio?.stop()
        widgetManager.stop()
        control.stop()
        agents.stop()
        maker.stop()
        if ownsCockpit { cockpit.stop() }
        saveNow()
        log("engine stopped")
    }

    // MARK: - Reading state (any thread)

    /// Every board: identified boards in a stable order, then ports that
    /// have not identified themselves yet.
    public var boards: [BoardSnapshot] { sync { snapshotsLocked() } }

    public func board(_ id: String) -> BoardSnapshot? { boards.first { $0.id == id } }

    /// The newest rendered frame of a board: what it shows, or would show if
    /// it were connected. Cheap; no queue hop.
    public func frame(of boardID: String) -> Bitmap? {
        lock.lock()
        defer { lock.unlock() }
        return frames[boardID]
    }

    /// Every page a board can be given: catalog pages, the agent pages and
    /// the widgets.
    public var availablePages: [PageInfo] {
        var pages = (ScreenCatalog.all + hostPages).map { PageInfo(id: $0.id, name: $0.name, summary: $0.summary, source: .catalog) }
        pages.append(PageInfo(id: AgentFeedScreen.screenID, name: "Agent feed", summary: "Cards and questions from agents.", source: .agent))
        pages.append(PageInfo(id: AgentCanvasScreen.screenID, name: "Agent canvas", summary: "Drawings from agents.", source: .agent))
        for host in widgetManager.hosts {
            pages.append(PageInfo(id: host.pageID, name: host.title, summary: host.url.lastPathComponent, source: .widget))
        }
        return pages
    }

    public var widgets: [WidgetSnapshot] { widgetManager.hosts.map(\.snapshot) }

    /// The host app's pages, and the screen mirror fed over the studio
    /// socket unless the host app has its own.
    var hostPages: [ScreenFactory] {
        options.extraPages.contains { $0.id == DesktopMirror.pageID } ? options.extraPages : options.extraPages + [mirror.factory()]
    }

    public var cockpitSummary: CockpitSummary {
        let agent = sync { controllers.values.reduce(0) { $0 + $1.agentPending } }
        return CockpitSummary(cockpit.state, agentQuestions: agent)
    }

    /// A copy of the configuration in effect.
    public var configuration: GlanceConfig { sync { config } }

    public var controlServerStatus: ControlStatus { sync { controlStatus } }

    /// Serial ports seen by the last scan (empty when serial is off).
    public var serialPorts: [SerialDevice] { sync { devices } }

    public var flashStatus: [FlashStatus] { sync { Array(flashJobs.values) } }

    // MARK: - Observing

    /// Calls `handler` on `queue` with what changed, at most about every
    /// `coalesceInterval`. Keep the returned object alive.
    public func observe(on queue: DispatchQueue = .main, _ handler: @escaping (Set<EngineChange>) -> Void) -> EngineObservation {
        let id = UUID()
        lock.lock()
        observers[id] = (queue, handler)
        lock.unlock()
        return EngineObservation { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.observers[id] = nil
            self.lock.unlock()
        }
    }

    func emit(_ change: EngineChange) {
        lock.lock()
        pendingChanges.insert(change)
        let schedule = !flushScheduled
        flushScheduled = true
        lock.unlock()
        guard schedule else { return }
        notifyQueue.asyncAfter(deadline: .now() + options.coalesceInterval) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let changes = self.pendingChanges
            self.pendingChanges.removeAll()
            self.flushScheduled = false
            let targets = Array(self.observers.values)
            self.lock.unlock()
            for (q, handler) in targets { q.async { handler(changes) } }
        }
    }

    // MARK: - Input (any thread)

    /// A raw touch, as from a mouse on a board mirror. Virtual boards get it
    /// through their protocol link, exactly like a touch on the panel.
    public func touch(_ boardID: String, _ phase: TouchEvent.Phase, at point: Point) {
        queue.async { [self] in
            guard let c = controllers[boardID] else { return }
            if let vb = c.virtualBoard, c.link != nil {
                vb.touch(phase, at: point)
            } else {
                handleTouch(c, TouchEvent(phase, point, time: time))
            }
        }
    }

    /// A tap at a point (down then up).
    public func tap(_ boardID: String, at point: Point) {
        touch(boardID, .down, at: point)
        touch(boardID, .up, at: point)
    }

    /// A swipe across the middle of the screen; left shows the next page.
    public func swipe(_ boardID: String, _ direction: Direction) {
        let c = Point(Display.width / 2, Display.height / 2)
        let d = 90
        let to: Point
        switch direction {
        case .left: to = Point(c.x - d, c.y)
        case .right: to = Point(c.x + d, c.y)
        case .up: to = Point(c.x, c.y - d)
        case .down: to = Point(c.x, c.y + d)
        }
        touch(boardID, .down, at: c)
        touch(boardID, .move, at: to)
        touch(boardID, .up, at: to)
    }

    /// Presses the board's BOOT button: a short press shows the next page.
    /// Virtual boards only; a real board's button is physical.
    public func pressButton(_ boardID: String, long: Bool = false) {
        queue.async { [self] in
            controllers[boardID]?.virtualBoard?.pressBoot(long: long)
        }
    }

    /// Shows a page. Returns false for an unknown board or page.
    @discardableResult
    public func showPage(_ boardID: String, page: String) -> Bool {
        sync {
            guard let c = controllers[boardID] else { return false }
            return c.deck.show(page, at: time)
        }
    }

    /// Does what tapping the "needs you" marker does: shows the cockpit
    /// with the oldest request open, or the agent feed. False when nothing
    /// is waiting on this board.
    @discardableResult
    public func openAttention(_ boardID: String) -> Bool {
        sync {
            guard let c = controllers[boardID], c.deck.attention > 0 else { return false }
            attentionTapped(c)
            return true
        }
    }

    /// Shows the cockpit page with one session's detail open. False when
    /// the board has no cockpit page or the cockpit does not know the session.
    @discardableResult
    public func showSession(_ boardID: String, host: String, session: String) -> Bool {
        sync {
            guard let c = controllers[boardID],
                  let screen = c.deck.screens.first(where: { $0.id == "cockpit" }) as? CockpitScreen else { return false }
            guard screen.showSession(SessionRef(host: host, id: session)) else { return false }
            c.deck.show("cockpit", at: time)
            c.deck.invalidate()
            emit(.boards)
            return true
        }
    }

    // MARK: - Board settings (any thread)

    /// Changes a board's settings; the change takes effect at once and is saved.
    public func updateBoard(_ boardID: String, _ change: @escaping (inout BoardSettings) -> Void) {
        queue.async { [self] in
            guard let c = controllers[boardID] else { return }
            var s = c.settings
            change(&s)
            s.brightness = max(0, min(1, s.brightness))
            apply(s, to: c)
        }
    }

    public func rename(_ boardID: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updateBoard(boardID) { $0.name = trimmed.isEmpty ? nil : trimmed }
    }

    /// Sets the pages and their order. Widgets left out stay hidden (they
    /// are not appended automatically). The agent feed and canvas are added
    /// at the end if missing, because agents expect them.
    public func setPages(_ boardID: String, _ pages: [String]) {
        let widgetIDs = widgetManager.hosts.map(\.pageID)
        updateBoard(boardID) { s in
            var seen = Set<String>()
            s.pages = pages.filter { seen.insert($0).inserted }
            let hidden = Set(s.hiddenPages).union(widgetIDs).subtracting(pages)
            s.hiddenPages = hidden.sorted()
        }
    }

    /// Back to the default pages.
    public func resetPages(_ boardID: String) {
        updateBoard(boardID) { s in
            s.pages = nil
            s.hiddenPages = []
        }
    }

    /// A theme name, or nil for the global theme.
    public func setTheme(_ boardID: String, _ theme: String?) { updateBoard(boardID) { $0.theme = theme } }
    public func setBrightness(_ boardID: String, _ value: Double) { updateBoard(boardID) { $0.brightness = value } }
    public func setFlipped(_ boardID: String, _ flipped: Bool) { updateBoard(boardID) { $0.flipped = flipped } }
    public func setAutoDim(_ boardID: String, _ on: Bool) { updateBoard(boardID) { $0.autoDim = on } }
    public func setNightDim(_ boardID: String, _ on: Bool) { updateBoard(boardID) { $0.nightDim = on } }
    /// The board's LED as a "needs you" light (off unless turned on).
    public func setAttentionLED(_ boardID: String, _ on: Bool) { updateBoard(boardID) { $0.attentionLED = on } }
    /// Dim while the computer is locked or idle (off unless turned on).
    public func setAwayDim(_ boardID: String, _ on: Bool) { updateBoard(boardID) { $0.awayDim = on } }

    /// Changes global settings (theme, default pages, control server, folders,
    /// night hours, light sensor). Takes effect at once and is saved.
    public func updateConfiguration(_ change: @escaping (inout GlanceConfig) -> Void) {
        queue.async { [self] in
            let old = config
            var new = config
            change(&new)
            config = new
            applyGlobal(old: old, new: new)
            save()
            emit(.settings)
            emit(.boards)
        }
    }

    // MARK: - Virtual boards (any thread)

    /// Creates a virtual board, remembered in the config. Returns its id.
    @discardableResult
    public func addVirtualBoard(name: String? = nil) -> String {
        sync {
            var id: String
            repeat {
                id = "02676c" + (0..<3).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            } while controllers[id] != nil
            config.virtualBoards.append(id)
            if let name { config.boards[id, default: BoardSettings()].name = name }
            createVirtualBoard(id: id)
            save()
            return id
        }
    }

    /// Removes a virtual board and forgets its settings.
    public func removeVirtualBoard(_ boardID: String) {
        queue.async { [self] in
            guard let c = controllers[boardID], c.isVirtual else { return }
            c.link?.session.close()
            links[boardID] = nil
            controllers[boardID] = nil
            config.virtualBoards.removeAll { $0 == boardID }
            config.boards[boardID] = nil
            lock.lock(); frames[boardID] = nil; lock.unlock()
            save()
            emit(.boards)
        }
    }

    // MARK: - Internals: queue helpers

    /// Runs `body` on the engine queue, inline when already there.
    func sync<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return try body() }
        return try queue.sync(execute: body)
    }

    func log(_ line: String) { options.log?(line) }

    // MARK: Boards and links

    private func controller(for id: String, isVirtual: Bool) -> BoardController {
        if let c = controllers[id] { return c }
        let settings = config.boards[id] ?? BoardSettings()
        let c = BoardController(id: id, order: nextOrder, isVirtual: isVirtual, settings: settings,
                                theme: GlanceConfig.theme(named: settings.theme ?? config.theme))
        nextOrder += 1
        controllers[id] = c
        c.deck.onAttentionTap = { [weak self, weak c] in
            guard let self, let c else { return }
            self.attentionTapped(c)
        }
        c.deck.onSlide = { [weak self, weak c] direction in
            // A board that scrolls its own panel slides the page in itself
            // (docs/protocol.md 5.1). A wall moves its boards together and
            // keeps the slide the host renders.
            guard let self, let c, let session = c.link?.session, session.canSlide,
                  !self.wallOwnsFrame(c.id), self.wallState.settings?.boardIDs.contains(c.id) != true else { return false }
            c.pendingSlide = direction
            return true
        }
        rebuildDeck(c)
        updateAttention(c)
        c.render(time: time, date: now)
        publishFrame(c)
        if config.boards[id] == nil, !isVirtual {
            config.boards[id] = settings
            save()
        }
        emit(.boards)
        return c
    }

    private func createVirtualBoard(id: String) {
        guard controllers[id]?.link == nil else { return }
        let uid = stride(from: 0, to: min(12, id.count), by: 2).compactMap { i -> UInt8? in
            let start = id.index(id.startIndex, offsetBy: i)
            return UInt8(id[start..<id.index(start, offsetBy: 2)], radix: 16)
        }
        let board = VirtualBoard(uid: uid.count == 6 ? uid : nil)
        let c = controller(for: id, isVirtual: true)
        c.virtualBoard = board
        let transport = virtualTransport(board.makeTransport(queue: DispatchQueue(label: "glance.virtual.\(id)")), id: id)
        let link = makeLink(.virtual(board), transport: transport)
        links[id] = link
        board.boot()
        link.session.start()
    }

    func makeLink(_ source: BoardLink.Source, transport: ByteTransport) -> BoardLink {
        let session = BoardSession(transport: transport, queue: queue, clock: { [weak self] in self?.time ?? 0 })
        session.apply(config.link)
        let link = BoardLink(source: source, transport: transport, session: session, openedAt: time)
        session.onInfo = { [weak self, weak link] info in
            guard let self, let link else { return }
            self.received(info, on: link)
        }
        session.onStateChange = { [weak self, weak link] state in
            guard let self, let link else { return }
            self.linkStateChanged(link, state)
        }
        session.onTouch = { [weak self, weak link] event in
            guard let self, let c = link?.board else { return }
            if self.options.logInput, event.phase != .move {
                self.log("touch \(c.id) \(event.phase == .down ? "down" : "up") at \(event.point.x),\(event.point.y)")
            }
            self.handleTouch(c, event)
        }
        session.onButton = { [weak self, weak link] button, event in
            guard let self, let c = link?.board else { return }
            if self.options.logInput { self.log("button \(c.id) \(button) \(event)") }
            self.handleButton(c, button, event)
        }
        session.onLight = { [weak self, weak link] level in
            guard let self, let c = link?.board else { return }
            c.light = Int(level)
            let sensor = self.config.lightSensor
            c.smoothedAmbient = Backlight.smooth(c.smoothedAmbient, sensor.ambient(raw: Int(level)))
            self.updateBacklight(c)
        }
        session.onLog = { [weak self, weak link] line in
            guard let self else { return }
            let who = link?.board?.name ?? link?.portPath ?? "board"
            self.log("[\(who)] \(line)")
        }
        session.nextFrame = { [weak self, weak link] _ in
            guard let c = link?.board else { return nil }
            // Render when the line is free, not when the timer last fired:
            // the frame that goes out is as new as it can be, and a busy
            // line gets every frame the deck can make instead of the last
            // one a 20 ms timer happened to leave.
            self?.renderForLink(c)
            return c.takeUnsentFrame()
        }
        session.onSlideFrame = { [weak self, weak link] picture in
            guard let self, let c = link?.board, c.slideFrame != nil else { return }
            c.slideFrame = picture
            self.publishFrame(c)
        }
        session.onSlideEnd = { [weak self, weak link] in
            guard let self, let c = link?.board, c.slideFrame != nil else { return }
            c.slideFrame = nil
            self.publishFrame(c)
        }
        attachWireless(link)
        return link
    }

    private func received(_ info: GlanceProtocol.BoardInfo, on link: BoardLink) {
        if let c = link.board {
            c.info = info
            emit(.boards)
            return
        }
        let id = info.boardID
        let isVirtual: Bool
        if case .virtual = link.source { isVirtual = true } else { isVirtual = false }
        let c = controller(for: id, isVirtual: isVirtual)
        if refuseSecondLink(c, link) { return }
        if let old = c.link, old !== link, !old.isClosed {
            log("board \(c.name) appeared on a second link; closing the old one")
            old.session.close()
        }
        c.link = link
        c.info = info
        c.resyncingSince = nil
        if let path = link.portPath { c.lastPath = path }
        link.board = c
        c.sentVersion = -1
        // Settings the board keeps across handshakes.
        if let flipped = c.settings.flipped { link.session.setFlipped(flipped) }
        updateBacklight(c, force: true)
        updateLED(c, force: true)
        let model = c.isVirtual ? "" : " for the \(info.boardModel?.displayName ?? "board \(info.board)")"
        log("board \(c.name) (\(id)) \(link.place), firmware \(info.firmwareString)\(model)")
        emit(.boards)
    }

    private func linkStateChanged(_ link: BoardLink, _ state: BoardSession.State) {
        switch state {
        case .ready:
            if let c = link.board {
                if c.link === link { c.resyncingSince = nil }
                log("board \(c.name) live")
            }
        case .closed:
            if let path = link.portPath, links[path] === link {
                links[path] = nil
                // A port that closed while its device is still listed (a
                // driver hiccup, or a new device that took the same name
                // between two scans) never shows up as "added": look again.
                let delay = max(0.5, 2 * options.portScanInterval)
                queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, let device = self.devices.first(where: { $0.path == path }) else { return }
                    self.openPort(device)
                }
            }
            if let c = link.board, c.link === link {
                c.resyncingSince = nil
                log("board \(c.name) \(c.isVirtual ? "closed" : "unplugged")")
            }
        case .connecting:
            // A session starts out connecting, so this is one that was
            // ready: the board is still there, the two are out of step.
            if let c = link.board, c.link === link { c.resyncingSince = time }
        }
        emit(.boards)
    }

    private func handleTouch(_ c: BoardController, _ event: TouchEvent) {
        switch event.phase {
        case .down:
            c.touchHeld = true
            c.lastHeldTick = event.time
        case .up:
            c.touchHeld = false
        case .move:
            break
        }
        if wallHandleTouch(c, event) { return }
        let before = c.deck.current?.id
        c.deck.handle(event)
        if c.deck.current?.id != before { emit(.boards) }
        // Answer the finger now, not at the next timer tick.
        c.link?.session.pump()
    }

    private func handleButton(_ c: BoardController, _ button: UInt8, _ event: Packet.ButtonEvent) {
        guard button == 0 else { return }
        switch event {
        case .shortPress:
            c.nextPage(time: time)
            emit(.boards)
        case .longPress:
            // The firmware turned the picture itself; remember it so the
            // next handshake does not turn it back.
            let flipped = !(c.settings.flipped ?? c.info?.flags.contains(.flipped) ?? false)
            var s = c.settings
            s.flipped = flipped
            apply(s, to: c)
        default:
            break
        }
    }

    // MARK: Serial

    private func startWatcher() {
        let w = PortWatcher(interval: options.portScanInterval, lister: options.portLister ?? SerialDiscovery.list)
        w.onChange = { [weak self] changes, all in
            guard let self else { return }
            self.queue.async { self.portsChanged(changes, all) }
        }
        w.start()
        watcher = w
    }

    private func portsChanged(_ changes: PortChanges, _ all: [SerialDevice]) {
        devices = all
        for device in changes.removed {
            failedPorts[device.path] = nil
            if let link = links[device.path] {
                log("port \(device.path) went away")
                link.session.close()
                links[device.path] = nil
            }
        }
        for device in changes.added where device.isLikelyBoard {
            openPort(device)
        }
        emit(.boards)
    }

    private func openPort(_ device: SerialDevice) {
        guard running, links[device.path] == nil, !flashingPorts.contains(device.path) else { return }
        do {
            let port = try SerialPort(path: device.path)
            let link = makeLink(.serial(device), transport: port)
            link.session.preferredBaseRate = portBaseRates[device.path]
            link.session.onBaseRate = { [weak self] rate in self?.portBaseRates[device.path] = rate }
            if let dead = portDeadRates[device.path] { link.session.fasterRates.removeAll { dead.contains($0) } }
            link.session.onFasterRate = { [weak self] rate, carried in
                if !carried { self?.portDeadRates[device.path, default: []].insert(rate) }
            }
            links[device.path] = link
            failedPorts[device.path] = nil
            log("port \(device.path) opened (\(device.bridge.displayName)); waiting for the board")
            link.session.start()
        } catch {
            if failedPorts[device.path] == nil { log("port \(device.path): \(error)") }
            failedPorts[device.path] = ("\(error)", time)
        }
        emit(.boards)
    }

    // MARK: Rendering

    private func renderTick() {
        let t = time
        let date = now
        let wallDriven = wallTick(t, date)
        for c in controllers.values where !wallDriven.contains(c.id) && c.renderIfNeeded(time: t, date: date) {
            publishFrame(c)
            c.link?.session.pump()
        }
    }

    /// For a session whose line is free: renders the board's deck if it has
    /// something new. A board the wall draws gets its frames from there.
    private func renderForLink(_ c: BoardController) {
        guard !wallOwnsFrame(c.id) else { return }
        if c.renderIfNeeded(time: time, date: now) { publishFrame(c) }
    }

    func publishFrame(_ c: BoardController) {
        guard let frame = c.shownFrame else { return }
        lock.lock()
        frames[c.id] = frame
        lock.unlock()
        emit(.frame(c.id))
    }

    /// For the control API: the frame as it is now, rendering first if the
    /// deck has pending changes.
    func currentFrame(_ boardID: String) -> Bitmap? {
        sync {
            guard let c = controllers[boardID] else { return nil }
            if wallOwnsFrame(boardID) { return c.latestFrame }
            if c.renderIfNeeded(time: time, date: now) || c.latestFrame == nil {
                if c.latestFrame == nil { c.render(time: time, date: now) }
                publishFrame(c)
            }
            return c.latestFrame
        }
    }

    private func housekeep() {
        let t = time
        for link in links.values { link.sample(at: t) }
        probePresence()
        for c in controllers.values {
            updateBacklight(c)
            updateLED(c)
        }
        // Retry ports that failed to open while they are still there.
        for (path, failure) in failedPorts where t - failure.at >= 5 {
            if let device = devices.first(where: { $0.path == path }) { openPort(device) }
        }
        emit(.boards)
    }

    // MARK: Decks

    /// The page ids a board shows, in order.
    func pageIDs(for c: BoardController) -> [String] {
        var ids = c.settings.pages ?? config.defaultPages ?? ScreenCatalog.defaultPageIDs
        for agent in [AgentFeedScreen.screenID, AgentCanvasScreen.screenID] where !ids.contains(agent) {
            ids.append(agent)
        }
        let hidden = Set(c.settings.hiddenPages)
        for host in widgetManager.hosts where !ids.contains(host.pageID) && !hidden.contains(host.pageID) {
            ids.append(host.pageID)
        }
        ids += makePageIDs(c.id)
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    private func screen(_ id: String, for c: BoardController) -> Screen? {
        if let cached = c.screenCache[id] { return cached }
        let made: Screen?
        switch id {
        case AgentFeedScreen.screenID: made = control.screens(for: c.id).feedScreen
        case AgentCanvasScreen.screenID: made = control.screens(for: c.id).canvasScreen
        default:
            if id.hasPrefix("widget:") {
                made = widgetManager.host(pageID: id).map { WidgetScreen(host: $0, boardID: c.id) }
            } else if id.hasPrefix("make:") {
                made = makeScreen(id, board: c.id)
            } else {
                made = (hostPages.first { $0.id == id } ?? ScreenCatalog.factory(id))?.make(boardEnvironment(environment, board: c.id))
            }
        }
        if let made { c.screenCache[id] = made }
        return made
    }

    private func rebuildDeck(_ c: BoardController) {
        let current = c.deck.current?.id
        let ids = pageIDs(for: c)
        // Widget screens whose script is gone are dropped from the cache.
        for (id, screen) in c.screenCache {
            if let w = screen as? WidgetScreen, widgetManager.host(pageID: id) !== w.host { c.screenCache[id] = nil }
        }
        c.deck.setScreens(ids.compactMap { screen($0, for: c) })
        if let current { c.deck.show(current) }
        c.deck.invalidate()
    }

    private func apply(_ s: BoardSettings, to c: BoardController) {
        let old = c.settings
        c.settings = s
        config.boards[c.id] = s
        if old.pages != s.pages || old.hiddenPages != s.hiddenPages { rebuildDeck(c) }
        if old.theme != s.theme {
            c.deck.theme = GlanceConfig.theme(named: s.theme ?? config.theme)
            c.deck.invalidate()
        }
        if old.flipped != s.flipped, let f = s.flipped { c.link?.session.setFlipped(f) }
        updateBacklight(c, force: true)
        updateLED(c)
        save()
        emit(.boards)
    }

    private func applyGlobal(old: GlanceConfig, new: GlanceConfig) {
        lock.lock()
        widgetEnv = WidgetEnvironment.variables(theme: GlanceConfig.theme(named: new.theme))
        widgetRuntime = new.widgetRuntime
        lock.unlock()
        if old.theme != new.theme {
            for c in controllers.values where c.settings.theme == nil {
                c.deck.theme = GlanceConfig.theme(named: new.theme)
                c.deck.invalidate()
            }
            widgetManager.restartAll()
        }
        if old.mediaFolder != new.mediaFolder {
            environment = ScreenEnvironment(cockpit: cockpit, system: system, mediaDirectory: new.mediaFolderURL, openURL: options.openURL)
            for c in controllers.values {
                c.screenCache = c.screenCache.filter { $0.key.hasPrefix("agent-") || $0.key.hasPrefix("widget:") }
                rebuildDeck(c)
            }
        }
        if old.defaultPages != new.defaultPages {
            for c in controllers.values where c.settings.pages == nil { rebuildDeck(c) }
        }
        if old.widgetFolder != new.widgetFolder, options.widgetFolder == nil {
            // Off the engine queue: stopping widgets waits on their queues.
            let manager = widgetManager, url = new.widgetFolderURL
            DispatchQueue.global().async { manager.setFolder(url) }
        }
        if old.widgetRuntime != new.widgetRuntime { widgetManager.restartAll() }
        if old.control != new.control, running {
            server?.stop()
            server = nil
            startControlServer()
        }
        if old.night != new.night || old.lightSensor != new.lightSensor || old.away != new.away {
            for c in controllers.values { updateBacklight(c) }
        }
        if old.night != new.night { PetServices.night = (new.night.start, new.night.end) }
        if old.limits != new.limits { updateCodexPoll() }
        if old.overhead != new.overhead { overheadFeed.configure(new.overhead) }
    }

    // MARK: Attention

    private func cockpitChanged(_ state: CockpitState) {
        cockpitAttention = state.attentionCount
        let events = signals.observe(state)
        if events.contains(.failed) { lastFailureAt = time }
        chime(events)
        for c in controllers.values {
            updateAttention(c)
            updateLED(c)
            // A new request lights a board that was dimmed for being alone.
            updateBacklight(c)
            c.deck.invalidate()
        }
        limitsChanged(state)
        emit(.cockpit)
    }

    func agentQuestionsChanged(_ boardID: String, count: Int) {
        guard let c = controllers[boardID] else { return }
        // One more question from an agent on this board.
        if count > c.agentPending { chime([.needsYou]) }
        c.agentPending = count
        updateAttention(c)
        updateLED(c)
        updateBacklight(c)
        emit(.cockpit)
        emit(.boards)
    }

    private func updateAttention(_ c: BoardController) {
        let total = cockpitAttention + c.agentPending
        if c.deck.attention != total {
            c.deck.attention = total
            c.deck.invalidate()
        }
    }

    /// The marker was tapped: show what is waiting, cockpit requests first.
    private func attentionTapped(_ c: BoardController) {
        let t = time
        if cockpitAttention > 0, let cockpit = c.deck.screens.first(where: { $0.id == "cockpit" }) {
            c.deck.show(cockpit.id, at: t)
            if let screen = cockpit as? CockpitScreen { _ = screen.showNextAttention() }
        } else if c.agentPending > 0 || cockpitAttention > 0 {
            c.deck.show(AgentFeedScreen.screenID, at: t)
        }
        c.deck.invalidate()
        emit(.boards)
    }

    // MARK: LED

    /// The LED follows what waits (`AttentionLED`); it is sent only when it
    /// changes, and again after every handshake.
    private func updateLED(_ c: BoardController, force: Bool = false) {
        let color = AttentionLED.color(enabled: c.settings.attentionLED, waiting: cockpitAttention + c.agentPending > 0,
                                       sinceFailure: lastFailureAt.map { time - $0 })
        guard force || color != c.led else { return }
        c.led = color
        c.link?.session.setLED(r: color.r, g: color.g, b: color.b)
    }

    // MARK: Backlight

    func updateBacklight(_ c: BoardController, force: Bool = false) {
        let date = now
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        let minute = (comps.hour ?? 12) * 60 + (comps.minute ?? 0)
        let level = Backlight.level(settings: c.settings, ambient: c.smoothedAmbient, minuteOfDay: minute,
                                    night: config.night, sensor: config.lightSensor,
                                    presence: hostPresence, away: config.away, waiting: cockpitAttention + c.agentPending > 0)
        // Hysteresis: small sensor wobble does not resend.
        guard force || abs(Int(level) - Int(c.backlight)) >= 4 || (level == 0) != (c.backlight == 0) else { return }
        c.backlight = level
        c.link?.session.setBacklight(level)
    }

    // MARK: Widgets

    private var widgetEnv: [String: String] = [:]
    private var widgetRuntime: String?

    var currentWidgetEnvironment: [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return widgetEnv
    }

    var currentWidgetRuntime: String? {
        lock.lock()
        defer { lock.unlock() }
        return widgetRuntime
    }

    func widgetsChanged() {
        for c in controllers.values { rebuildDeck(c) }
        emit(.widgets)
        emit(.boards)
    }

    private func widgetUpdated(_ host: WidgetHost) {
        for c in controllers.values where c.deck.current?.id == host.pageID { c.deck.invalidate() }
        emit(.widgets)
    }

    // MARK: Control server

    /// The control API's answer to `request`, as if it had come over the
    /// network (`ControlServer.response(to:)`). Nil while the API is off.
    func controlResponse(_ request: HTTPRequest) -> HTTPResponse? {
        let running = sync { server }
        return running?.response(to: request)
    }

    private func startControlServer() {
        guard options.controlServer, config.control.enabled else {
            controlStatus = ControlStatus(running: false)
            emit(.control)
            return
        }
        var o = ControlServer.Options()
        o.host = config.control.lan ? "0.0.0.0" : "127.0.0.1"
        o.port = options.controlPort ?? config.control.port
        o.token = options.controlToken
        o.configPath = options.controlConfigURL
        if options.logRequests { o.log = { [weak self] in self?.log("api: \($0)") } }
        var studioRoutes: (@Sendable (HTTPRequest, Bool) -> HTTPResponse?)?
        if let studio { studioRoutes = { [weak studio] request, authorized in studio?.route(request, authorized: authorized) } }
        o.routes = wallRoutes(then: panelRoutes(then: agentRoutes(then: printerRoutes(then: wirelessRoutes(then: makeRoutes(then: studioRoutes))))))
        o.routes = overheadRoutes(then: o.routes)
        let s = ControlServer(center: control, options: o)
        do {
            try s.start()
            server = s
            let host = o.host == "0.0.0.0" ? "127.0.0.1" : o.host
            controlStatus = ControlStatus(running: true, url: "http://\(host):\(s.port)", token: s.token)
            log("control API on \(o.host):\(s.port)")
        } catch {
            controlStatus = ControlStatus(running: false, error: "\(error)")
            log("control API failed to start on port \(o.port): \(error)")
        }
        emit(.control)
    }

    // MARK: Snapshots

    private func snapshotsLocked() -> [BoardSnapshot] {
        var list = controllers.values.sorted { $0.order < $1.order }.map { snapshot($0) }
        // Ports that have not said who they are.
        for (path, link) in links where link.board == nil {
            guard let device = link.device else { continue }
            list.append(pendingSnapshot(path: path, device: device, status: flashingPorts.contains(path) ? .flashing(progress: flashJobs[path]?.fraction ?? 0) : .connecting, link: link))
        }
        for (path, failure) in failedPorts where links[path] == nil {
            guard let device = devices.first(where: { $0.path == path }) else { continue }
            list.append(pendingSnapshot(path: path, device: device, status: .failed(failure.message), link: nil))
        }
        for path in flashingPorts where links[path] == nil && !controllers.values.contains(where: { $0.lastPath == path && $0.flashProgress != nil }) {
            let device = devices.first(where: { $0.path == path }) ?? SerialDevice(path: path, usb: nil)
            list.append(pendingSnapshot(path: path, device: device, status: .flashing(progress: flashJobs[path]?.fraction ?? 0), link: nil))
        }
        return list
    }

    private func pendingSnapshot(path: String, device: SerialDevice, status: BoardStatus, link: BoardLink?) -> BoardSnapshot {
        BoardSnapshot(id: "port:" + path, name: device.usb?.product ?? device.bridge.displayName, kind: .serial(path: path),
                      status: status, firmware: nil, link: link.map(statistics) ?? LinkStatistics(), page: nil, pages: [],
                      settings: BoardSettings(), themeName: config.theme, backlight: 0, light: nil, attention: 0, identified: false)
    }

    private func statistics(_ link: BoardLink) -> LinkStatistics {
        let s = link.session.stats
        var out = LinkStatistics()
        out.framesSent = s.framesSent
        out.bytesSent = s.bytesSent
        out.fullFrames = s.fullFrames
        out.acks = s.acks
        out.timeouts = s.timeouts
        out.handshakes = s.handshakes
        out.receiveErrors = s.rxErrors
        out.boardErrors = s.boardErrors
        let r = link.rates
        out.framesPerSecond = r.fps
        out.bytesPerSecond = r.bps
        out.addLinkDetails(link.session)
        return out
    }

    private func snapshot(_ c: BoardController) -> BoardSnapshot {
        let catalog = Dictionary(availablePagesLocked().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let pages = c.deck.screens.map { s in
            catalog[s.id] ?? PageInfo(id: s.id, name: s.title.capitalized, summary: "", source: s.id.hasPrefix("widget:") ? .widget : .catalog)
        }
        let kind = boardKind(c)
        return BoardSnapshot(id: c.id, name: c.name, kind: kind, status: c.status, firmware: c.info?.firmware,
                             link: c.link.map(statistics) ?? LinkStatistics(), page: c.deck.current?.id, pages: pages,
                             settings: c.settings, themeName: c.deck.theme.name.lowercased(), backlight: Int(c.backlight),
                             light: c.light, attention: c.deck.attention, identified: true)
    }

    private func availablePagesLocked() -> [PageInfo] { availablePages }

    /// The software board behind a virtual board (tests and tools).
    func virtualBoard(_ boardID: String) -> VirtualBoard? { sync { controllers[boardID]?.virtualBoard } }

    // MARK: Hub support

    func hubBoards() -> [GlanceControl.BoardInfo] {
        sync {
            controllers.values.sorted { $0.order < $1.order }.map {
                GlanceControl.BoardInfo(id: $0.id, name: $0.name, connected: $0.status == .live)
            }
        }
    }

    func withDeck<T>(_ boardID: String, _ body: (Deck) throws -> T) rethrows -> T? {
        try sync {
            guard let c = controllers[boardID] else { return nil }
            return try body(c.deck)
        }
    }

    func requestRedraw(_ boardID: String) {
        queue.async { [self] in controllers[boardID]?.deck.invalidate() }
    }

    /// Redraws every board whose current page is `page` (after a file the
    /// page reads was changed, e.g. `deck.json` by an editor).
    public func redrawBoards(showing page: String) {
        queue.async { [self] in
            for c in controllers.values where c.deck.current?.id == page { c.deck.invalidate() }
        }
    }

    // MARK: Config file

    /// Schedules a save (coalesced).
    func save() {
        guard options.saveConfig else { return }
        lock.lock()
        let schedule = !saveScheduled
        saveScheduled = true
        lock.unlock()
        guard schedule else { return }
        saveQueue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.saveNow() }
    }

    /// Writes the config now.
    public func saveNow() {
        guard options.saveConfig else { return }
        lock.lock()
        saveScheduled = false
        lock.unlock()
        let (snapshot, broken) = sync { () -> (GlanceConfig, Bool) in
            defer { configBroken = false }
            return (config, configBroken)
        }
        do {
            if broken, FileManager.default.fileExists(atPath: configURL.path) {
                let bad = configURL.appendingPathExtension("bad")
                try? FileManager.default.removeItem(at: bad)
                try? FileManager.default.moveItem(at: configURL, to: bad)
            }
            try snapshot.write(to: configURL)
        } catch {
            log("config: cannot write \(configURL.path): \(error)")
        }
    }

    // MARK: Flashing support

    func flashBegan(_ path: String, image: String) {
        flashingPorts.insert(path)
        flashJobs[path] = FlashStatus(port: path, image: image, phase: .running, stage: "connecting", fraction: 0)
        failedPorts[path] = nil
        if let link = links[path] {
            link.board?.flashProgress = 0
            link.session.close()
            links[path] = nil
        }
        for c in controllers.values where c.lastPath == path && c.link == nil { c.flashProgress = 0 }
        emit(.flash)
        emit(.boards)
    }

    func flashProgressed(_ path: String, _ p: FlashProgress) {
        flashJobs[path]?.stage = p.stage.rawValue
        flashJobs[path]?.fraction = p.fraction
        for c in controllers.values where c.lastPath == path && c.flashProgress != nil { c.flashProgress = p.fraction }
        emit(.flash)
        emit(.boards)
    }

    func flashEnded(_ path: String, _ phase: FlashStatus.Phase) {
        flashingPorts.remove(path)
        flashJobs[path]?.phase = phase
        if case .done = phase { flashJobs[path]?.fraction = 1 }
        for c in controllers.values where c.lastPath == path { c.flashProgress = nil }
        // Reconnect: the board restarts into the new firmware.
        if options.serial, let device = devices.first(where: { $0.path == path }), device.isLikelyBoard {
            queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.openPort(device) }
        }
        emit(.flash)
        emit(.boards)
    }

    // MARK: System stats

    /// This machine's vitals where there is a reader for it.
    static func defaultSystemStats() -> SystemStatsSource {
        makePlatformSystemStats()
    }
}

/// The `ControlHub` the control centre sees. A separate object so the
/// centre (which holds its hub strongly) does not keep the engine alive.
final class EngineHub: ControlHub {
    weak var engine: GlanceEngine?
    init(engine: GlanceEngine) { self.engine = engine }

    func boards() -> [GlanceControl.BoardInfo] { engine?.hubBoards() ?? [] }

    func withDeck<T>(_ board: String, _ body: (Deck) throws -> T) rethrows -> T? {
        guard let engine else { return nil }
        return try engine.withDeck(board, body)
    }

    func requestRedraw(_ board: String) { engine?.requestRedraw(board) }

    func currentFrame(_ board: String) -> Bitmap? { engine?.currentFrame(board) }

    var time: Double { engine?.time ?? 0 }

    func pendingQuestionsChanged(_ board: String, count: Int) {
        guard let engine else { return }
        engine.queue.async { engine.agentQuestionsChanged(board, count: count) }
    }
}

/// What every widget process finds in its environment.
public enum WidgetEnvironment {
    public static func variables(theme: Theme) -> [String: String] {
        func hex(_ c: Color) -> String { String(format: "#%02x%02x%02x", c.r, c.g, c.b) }
        let colors: [(String, Color)] = [
            ("background", theme.background), ("panel", theme.panel), ("edge", theme.edge), ("text", theme.text),
            ("dim", theme.textDim), ("accent", theme.accent), ("accent2", theme.accent2), ("ok", theme.ok),
            ("warn", theme.warn), ("danger", theme.danger),
        ]
        var env: [String: String] = [
            "GLANCE_WIDTH": String(Display.width), "GLANCE_HEIGHT": String(Display.height),
            "GLANCE_THEME": theme.name.lowercased(),
        ]
        for (name, color) in colors { env["GLANCE_COLOR_" + name.uppercased()] = hex(color) }
        env["GLANCE_THEME_JSON"] = JSONValue.object(Dictionary(uniqueKeysWithValues: colors.map { ($0.0, JSONValue.string(hex($0.1))) }))
            .serialized()
        return env
    }
}
