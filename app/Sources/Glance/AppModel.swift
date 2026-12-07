#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceRuntime
import GlanceScreens
import GlanceSerial
import SwiftUI

/// The engine as SwiftUI sees it: published copies of its state, refreshed
/// from `observe` batches. Frames go to per-board `MirrorFeed`s so a new
/// frame redraws one mirror, not the whole window.
@MainActor
final class AppModel: ObservableObject {
    let engine: GlanceEngine
    let launch: LaunchOptions

    @Published private(set) var boards: [BoardSnapshot] = []
    @Published private(set) var summary = CockpitSummary()
    @Published private(set) var cockpit: CockpitState
    @Published private(set) var widgets: [WidgetSnapshot] = []
    @Published private(set) var control: ControlStatus
    @Published private(set) var flash: [FlashStatus] = []
    @Published private(set) var ports: [SerialDevice] = []
    @Published private(set) var config: GlanceConfig
    @Published private(set) var pages: [PageInfo] = []
    @Published var selectedBoard: String?
    @Published var tab: StudioTab = .boards

    var palette: Palette { Palette(theme: GlanceConfig.theme(named: config.theme)) }

    private var feeds: [String: MirrorFeed] = [:]
    private var observation: EngineObservation?
    private var cockpitRefreshPending = false

    init(launch: LaunchOptions) {
        self.launch = launch
        var o = GlanceEngine.Options()
        o.configURL = launch.configURL
        o.controlConfigURL = launch.controlConfigURL
        if launch.demo {
            o.cockpit = CockpitStore.sample()
            o.controlPort = 0
            o.serial = !launch.capture
        }
        o.widgetFolder = launch.widgetFolder
        o.extraPages = [ScreenMirror.factory]
        o.openURL = { url in DispatchQueue.main.async { NSWorkspace.shared.open(url) } }
        o.log = { LogFile.shared.write($0) }
        engine = GlanceEngine(options: o)
        cockpit = engine.cockpit.state
        config = engine.configuration
        control = engine.controlServerStatus
        if launch.demo { engine.cockpit.startSampleAnimation() }
        engine.start()
        if launch.demo { Demo.prepare(engine) }
        observation = engine.observe(on: .main) { [weak self] changes in
            MainActor.assumeIsolated { self?.apply(changes) }
        }
        refreshAll()
        selectedBoard = boards.first(where: \.identified)?.id
    }

    func stop() {
        observation?.cancel()
        engine.stop()
    }

    // MARK: Refresh

    private func refreshAll() {
        boards = engine.boards
        summary = engine.cockpitSummary
        cockpit = engine.cockpit.state
        widgets = engine.widgets
        control = engine.controlServerStatus
        flash = engine.flashStatus
        ports = SerialDevice.sortedForDisplay(engine.serialPorts)
        config = engine.configuration
        pages = engine.availablePages
        for b in boards { feed(b.id).update(engine.frame(of: b.id)) }
    }

    private func apply(_ changes: Set<EngineChange>) {
        for change in changes {
            switch change {
            case .frame(let id):
                feeds[id]?.update(engine.frame(of: id))
            case .boards:
                let next = engine.boards
                if next != boards { boards = next }
                let p = SerialDevice.sortedForDisplay(engine.serialPorts)
                if p != ports { ports = p }
                if selectedBoard == nil || !boards.contains(where: { $0.id == selectedBoard }) {
                    selectedBoard = boards.first(where: \.identified)?.id
                }
            case .cockpit:
                scheduleCockpitRefresh()
            case .widgets:
                widgets = engine.widgets
                pages = engine.availablePages
            case .settings:
                config = engine.configuration
            case .flash:
                flash = engine.flashStatus
            case .control:
                control = engine.controlServerStatus
            }
        }
    }

    /// The sample cockpit changes ten times a second; the window does not
    /// need to follow that closely.
    private func scheduleCockpitRefresh() {
        guard !cockpitRefreshPending else { return }
        cockpitRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.cockpitRefreshPending = false
            let s = self.engine.cockpitSummary
            if s != self.summary { self.summary = s }
            self.cockpit = self.engine.cockpit.state
        }
    }

    func feed(_ id: String) -> MirrorFeed {
        if let f = feeds[id] { return f }
        let f = MirrorFeed()
        f.update(engine.frame(of: id))
        feeds[id] = f
        return f
    }

    // MARK: Derived

    var liveBoards: [BoardSnapshot] { boards.filter(\.identified) }

    func board(_ id: String?) -> BoardSnapshot? {
        guard let id else { return nil }
        return boards.first { $0.id == id }
    }

    /// The page list as configured (ids in order).
    func pageIDs(of board: BoardSnapshot) -> [String] { board.pages.map(\.id) }

    func pageName(_ id: String?) -> String {
        guard let id else { return "—" }
        return pages.first { $0.id == id }?.name ?? id
    }

    // MARK: Actions

    @discardableResult
    func addVirtualBoard() -> String {
        let n = boards.filter { $0.kind == .virtual }.count + 1
        let id = engine.addVirtualBoard(name: n == 1 ? "Virtual" : "Virtual \(n)")
        selectedBoard = id
        boards = engine.boards
        return id
    }

    func removeBoard(_ id: String) {
        engine.removeVirtualBoard(id)
    }

    func movePage(_ board: BoardSnapshot, from: IndexSet, to: Int) {
        var ids = pageIDs(of: board)
        ids.move(fromOffsets: from, toOffset: to)
        engine.setPages(board.id, ids)
    }

    func removePage(_ board: BoardSnapshot, _ page: String) {
        engine.setPages(board.id, pageIDs(of: board).filter { $0 != page })
    }

    func addPage(_ board: BoardSnapshot, _ page: String) {
        engine.setPages(board.id, pageIDs(of: board) + [page])
        engine.showPage(board.id, page: page)
    }

    func setTheme(_ name: String) {
        engine.updateConfiguration { $0.theme = name }
    }
}

/// The newest frame of one board as an image.
@MainActor
final class MirrorFeed: ObservableObject {
    @Published private(set) var image: CGImage?
    private weak var last: Bitmap?

    func update(_ frame: Bitmap?) {
        guard let frame else { return }
        // The engine hands out the same object when nothing was re-rendered.
        if frame === last { return }
        last = frame
        image = frame.cgImage(opaque: true)
    }
}

/// Command-line options of the app.
struct LaunchOptions {
    /// Sample agents, virtual boards and a throwaway config (for screenshots and trying it out).
    var demo = false
    /// Folder for the CI capture walk-through; implies opening the studio.
    var captureDir: URL?
    var capture: Bool { captureDir != nil }
    /// Open the studio at launch, on this tab.
    var studioTab: StudioTab?
    var configURL: URL?
    var controlConfigURL: URL? = ControlConfig.defaultPath
    var widgetFolder: URL?

    static func parse(_ args: [String]) -> LaunchOptions {
        var o = LaunchOptions()
        var i = 1
        func value() -> String? {
            i += 1
            return i < args.count ? args[i] : nil
        }
        while i < args.count {
            switch args[i] {
            case "--demo": o.demo = true
            case "--capture": o.captureDir = value().map { URL(fileURLWithPath: $0) }
            case "--studio": o.studioTab = value().flatMap(StudioTab.init(rawValue:)) ?? .boards
            case "--config": o.configURL = value().map { URL(fileURLWithPath: $0) }
            default: break
            }
            i += 1
        }
        if o.demo {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-demo-\(getpid())")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            o.configURL = o.configURL ?? dir.appendingPathComponent("config.json")
            o.controlConfigURL = dir.appendingPathComponent("control.json")
            o.widgetFolder = Demo.widgetFolder(in: dir)
        }
        if o.capture, o.studioTab == nil { o.studioTab = .boards }
        return o
    }
}
#endif
