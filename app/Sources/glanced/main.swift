import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceRuntime
import GlanceScreens
import GlanceSerial

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

// glanced: the Glance engine without a UI. Runs boards (real and virtual),
// the cockpit, widgets and the control API; takes screenshots; flashes boards.

#if os(Windows)
let defaultFolders = (demo: "%LOCALAPPDATA%\\Glance\\Cache\\demo", config: "%LOCALAPPDATA%\\Glance\\config.json")
#else
let defaultFolders = (demo: "~/.cache/glance/demo", config: "~/.config/glance/config.json")
#endif

let usage = """
    glanced: Glance without the Mac app. Runs the engine (boards, cockpit, widgets,
    control API) and the web studio, where you see and touch every board.

    start here:
      glanced demo                     two virtual boards, sample agents, the studio; prints its URL
      glanced run                      the real thing: boards on USB, live OpenCode, the studio
      glanced studio                   print the studio URL of the engine that is running

    usage:
      glanced demo [options]           a self-contained demo that never touches your config
        --boards N                     virtual boards (default 2)
        --wall                         the boards as one wall, paced like real links (default 3 boards; docs/wall.md)
        --lan                          reachable from your phone (prints LAN URLs; the token still guards it)
        --port P                       port (default 47474, or a free one if that is taken)
        --dir DIR                      demo state: config and token (default \(defaultFolders.demo))
        --reset                        start the demo from scratch
        --theme NAME                   neon, amber or matrix
        --widgets DIR                  run the widget scripts in DIR
        --quiet | --verbose            less, or more (every API request)
      glanced run [options]            run the engine until Ctrl-C
        --virtual N                    make sure there are at least N virtual boards
        --cockpit live|sample|none     OpenCode data (default live: the local server and hosts.json)
        --opencode URL [--password P]  live data from one server ($OPENCODE_PASSWORD if no --password)
        --t3 on|off                    T3 Code's threads (default: on when T3 Code runs here, with --cockpit live; docs/t3.md)
        --animate                      move the sample cockpit forward in real time
        --no-serial                    do not look for boards on serial ports
        --board PATH                   treat this serial port as a board (repeatable; for bridges and odd adapters)
        --port P                       control API and studio port (default from the config, 47474)
        --no-control                   no control API and no studio
        --no-studio                    control API without the studio
        --lan                          control API and studio on all interfaces (saved in the config)
        --config PATH                  config file (default \(defaultFolders.config))
        --control-config PATH          where to write the API address and token for glancectl
        --widgets DIR                  widget folder (overrides the config)
        --theme NAME                   global theme (neon, amber, matrix), saved
        --no-save                      do not write the config file
        --stop-on-eof                  stop cleanly when standard input ends (an app that started
                                       the engine closes it, or goes away)
        --quiet | --verbose            less, or more (every API request)
      glanced studio [--control-config PATH]
                                       print the studio URLs (with the token) of a running engine
      glanced shot [--board B] [--out FILE] [--scale N] [--host H:P] [--token T]
                                       save a board's current frame from a running engine as PNG
      glanced shot --standalone [--pages all|deck|ID,ID] [--out DIR] [--scale N] [--cockpit sample|none]
                   [--widgets DIR] [--wait S] [--theme NAME]
                                       start an engine with one virtual board, show each page, save PNGs
      glanced flash PORT IMAGE [--offset 0x0] [--compress] [--baud N]
                                       write a firmware image (merged images go to offset 0)
      glanced flash PORT [--board 2432s024|2432s028] [--firmware DIR]
                                       write Glance for that board (ESP32-2432S024, 2.4";
                                       ESP32-2432S028, 2.8"); without --board, the board
                                       running Glance on PORT is asked which it is. Images
                                       come from DIR, $GLANCE_FIRMWARE, the app or docs/flash.
                                       --channel NAME writes another channel than stable,
                                       when the images have one
      glanced pages                    list the pages a board can show
      glanced ports                    list serial ports and which look like boards

    The studio URL carries the access token after '#': anyone with the full link can
    drive your boards and answer your agents, so share it like a password.
    """

var args = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("glanced: " + message + "\n").utf8))
    exit(code)
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count else { fail("\(name) needs a value") }
    let value = args[i + 1]
    args.removeSubrange(i...i + 1)
    return value
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

func positional(_ what: String) -> String {
    guard let i = args.firstIndex(where: { !$0.hasPrefix("--") }) else { fail("missing \(what)\n\n\(usage)") }
    return args.remove(at: i)
}

func finishArgs() {
    if let unknown = args.first { fail("unknown argument \(unknown)\n\n\(usage)") }
}

func expand(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }

let stamp: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

func logLine(_ line: String) {
    FileHandle.standardError.write(Data("\(stamp.string(from: Date())) \(line)\n".utf8))
}

func makeCockpit(_ mode: String, url: String?, password: String?) -> (CockpitStore, Bool)? {
    if let url {
        guard let u = URL(string: url) else { fail("bad --opencode URL \(url)") }
        let pw = password ?? ProcessInfo.processInfo.environment["OPENCODE_PASSWORD"]
        return (CockpitStore.single(id: "local", name: u.host, endpoint: ServerEndpoint(url: u, password: pw)), true)
    }
    switch mode {
    case "live": return nil
    case "sample": return (CockpitStore.sample(), false)
    case "none": return (CockpitStore(), false)
    default: fail("--cockpit must be live, sample or none")
    }
}

/// Ctrl-C and SIGTERM stop the engine cleanly. On Linux libdispatch reads
/// signals through signalfd, which only sees blocked signals, so block them
/// before any thread exists (threads inherit the mask). On macOS a dispatch
/// source needs the default action turned off instead.
func prepareStopSignals() {
    #if os(Windows)
    // Console stop events need no preparation (see `runForever`).
    #elseif os(Linux)
    var stopSignals = sigset_t()
    sigemptyset(&stopSignals)
    sigaddset(&stopSignals, SIGINT)
    sigaddset(&stopSignals, SIGTERM)
    pthread_sigmask(SIG_BLOCK, &stopSignals, nil)
    #else
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    #endif
}

/// Prints where the studio is, in a box that stands out from the log.
func announceStudio(_ engine: GlanceEngine, lanRequested: Bool) {
    let status = engine.controlServerStatus
    guard status.running else {
        if let error = status.error { logLine("control API and studio did not start: \(error)") }
        return
    }
    let urls = engine.studioURLs()
    guard let local = urls.first else { return }
    var lines = ["GLANCE STUDIO", "", "open   \(local.absoluteString)"]
    for url in urls.dropFirst() { lines.append("phone  \(url.absoluteString)") }
    if lanRequested && urls.count == 1 { lines.append("(no LAN address found; is the network up?)") }
    if !lanRequested { lines.append("(this machine only; add --lan to open it from your phone)") }
    lines += ["", "The link carries the access token. Treat it like a password."]
    let width = lines.map(\.count).max() ?? 0
    var out = "\n  ┌" + String(repeating: "─", count: width + 2) + "┐\n"
    for l in lines { out += "  │ " + l + String(repeating: " ", count: width - l.count) + " │\n" }
    out += "  └" + String(repeating: "─", count: width + 2) + "┘\n"
    #if DEBUG
    out += "  This is a debug build: rendering is slow. For a smooth studio use\n"
    out += "  swift build -c release --product glanced\n"
    #endif
    print(out)
    fflush(stdout)
}

/// True when nothing listens on `port` at `host` yet.
func portIsFree(_ port: UInt16, host: String) -> Bool {
    #if os(Windows)
    WinSock.start()
    let s = socket(AF_INET, Int32(SOCK_STREAM), 0)
    guard s != INVALID_SOCKET else { return true }
    defer { closesocket(s) }
    var addr = sockaddr_in()
    addr.sin_family = ADDRESS_FAMILY(AF_INET)
    addr.sin_port = port.bigEndian
    inet_pton(AF_INET, host, &addr.sin_addr)
    return withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
    } == 0
    #else
    #if canImport(Darwin)
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    #else
    let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #endif
    guard fd >= 0 else { return true }
    defer { close(fd) }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    inet_pton(AF_INET, host, &addr.sin_addr)
    return withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    } == 0
    #endif
}

/// Cards on the first board's agent feed, so the demo has something there.
func seedAgentFeed(_ engine: GlanceEngine) {
    let control = engine.control!
    _ = try? control.pushCard(["title": "Deploy finished", "body": "api v2.4.0 is live on prod-eu. 0 errors in 5 min.",
                               "tone": "ok", "source": "ci · api", "icon": "done"], kind: .notification)
    _ = try? control.pushCard(["id": "migrate", "title": "Migrating billing", "detail": "copying invoices", "value": 0.62,
                               "source": "opencode · billing"], kind: .progress)
    _ = try? control.pushCard(["id": "p95", "title": "API p95", "values": [212, 198, 240, 231, 187, 176, 190, 205, 168, 159],
                               "unit": "ms", "chart": "line", "source": "grafana"], kind: .metric)
    _ = try? control.ask(["prompt": "Merge the billing migration?", "options": ["Merge", "Wait", "Close PR"],
                          "body": "All checks green. 14 files, +620 -212.", "timeout": 3600, "wait": false, "focus": false])
}

/// `--stop-on-eof`: `runForever` also stops when standard input ends.
nonisolated(unsafe) var stopsOnEOF = false

func stopWhenInputEnds() { stopsOnEOF = true }

func runForever(_ engine: GlanceEngine, cleanup: @escaping () -> Void) -> Never {
    if stopsOnEOF {
        // What the parent writes is ignored; its end (closed, or the parent
        // gone) stops the engine as Ctrl-C would.
        nonisolated(unsafe) let stopNow = { engine.stop(); cleanup() }
        let watcher = Thread {
            while !FileHandle.standardInput.availableData.isEmpty {}
            DispatchQueue.main.async {
                logLine("stopping: standard input ended")
                stopNow()
                exit(0)
            }
        }
        watcher.name = "glance.stdin-watch"
        watcher.start()
    }
    #if os(Windows)
    // Ctrl-C, Ctrl-Break, closing the console, signing out: stop cleanly
    // before Windows ends the process.
    nonisolated(unsafe) let stop = { engine.stop(); cleanup() }
    Win32.onConsoleStop { _ in
        logLine("stopping")
        stop()
        exit(0)
    }
    dispatchMain()
    #else
    var sources: [DispatchSourceSignal] = []
    for sig in [SIGINT, SIGTERM] {
        let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        s.setEventHandler {
            logLine("stopping")
            engine.stop()
            cleanup()
            exit(0)
        }
        s.resume()
        sources.append(s)
    }
    withExtendedLifetime(sources) { dispatchMain() }
    #endif
}

let command = args.isEmpty ? "help" : args.removeFirst()

/// LAN addresses, the way the engine lists them for the studio.
func engineLANAddresses() -> [String] { GlanceEngine.lanAddresses() }

switch command {
case "run":
    prepareStopSignals()
    let virtualCount = option("--virtual").flatMap(Int.init) ?? 0
    let cockpitMode = option("--cockpit") ?? "live"
    let opencodeURL = option("--opencode")
    let password = option("--password")
    let t3 = option("--t3")
    if let t3, t3 != "on", t3 != "off" { fail("--t3 must be on or off") }
    // The source reads this where it reads t3.json, so the flag wins over the file.
    if let t3 { setenv("GLANCE_T3", t3, 1) }
    let animate = flag("--animate")
    let noSerial = flag("--no-serial")
    var boardPaths: [String] = []
    while let path = option("--board") { boardPaths.append(path) }
    let port: UInt16? = option("--port").map { text in
        guard let p = UInt16(text) else { fail("bad --port \(text)") }
        return p
    }
    let noControl = flag("--no-control")
    let noStudio = flag("--no-studio")
    let lan = flag("--lan")
    let configPath = option("--config")
    let controlConfig = option("--control-config")
    let widgets = option("--widgets")
    let theme = option("--theme")
    let noSave = flag("--no-save")
    let stopOnEOF = flag("--stop-on-eof")
    let quiet = flag("--quiet")
    let verbose = flag("--verbose")
    finishArgs()
    if stopOnEOF { stopWhenInputEnds() }

    var o = GlanceEngine.Options()
    o.configURL = configPath.map(expand)
    o.saveConfig = !noSave
    // The real engine keeps plan limits over a restart and asks Codex for its own.
    o.usePlanLimits()
    let cockpit = makeCockpit(cockpitMode, url: opencodeURL, password: password)
    o.cockpit = cockpit?.0
    o.serial = !noSerial
    if !boardPaths.isEmpty {
        // Ports named on the command line count as boards whatever they look
        // like: a pseudo-terminal from a serial-over-network bridge, an
        // adapter with an unknown USB id.
        o.portLister = {
            var devices = SerialDiscovery.list().filter { !boardPaths.contains($0.path) }
            for path in boardPaths where FileManager.default.fileExists(atPath: path) {
                var device = SerialDevice(path: path, usb: nil)
                device.likelihood = .glanceBoard
                devices.append(device)
            }
            return devices
        }
    }
    o.controlServer = !noControl
    o.studio = !noStudio
    o.controlPort = port
    if let controlConfig { o.controlConfigURL = expand(controlConfig) }
    o.widgetFolder = widgets.map(expand)
    o.log = quiet ? nil : logLine
    o.logRequests = verbose
    o.logInput = verbose
    let engine = GlanceEngine(options: o)
    if cockpit?.1 == true { cockpit?.0.start() }
    if t3 == "on", engine.agents.t3 == nil {
        // Asked for by name next to a cockpit that is not the engine's own.
        var options = T3Source.Options()
        if !quiet { options.log = { line in logLine(line) } }
        let source = T3Source(store: engine.cockpit, options: options)
        engine.agents.t3 = source
        source.start()
    }
    if animate { engine.cockpit.startSampleAnimation() }
    if lan { engine.updateConfiguration { $0.control.lan = true } }
    if let theme { engine.updateConfiguration { $0.theme = theme } }
    engine.start()
    let existing = engine.boards.filter { $0.kind == .virtual }.count
    for _ in existing..<max(existing, virtualCount) {
        let id = engine.addVirtualBoard()
        logLine("added virtual board \(id)")
    }

    // Log status changes and the cockpit headline as they happen.
    var lastStatus: [String: String] = [:]
    var lastCockpit = ""
    let observation = engine.observe(on: .main) { changes in
        guard !quiet else { return }
        if changes.contains(.boards) {
            for b in engine.boards {
                let line = "\(b.status.label) page=\(b.page ?? "-") pages=\(b.pages.count)"
                if lastStatus[b.id] != line {
                    lastStatus[b.id] = line
                    logLine("board \(b.name) [\(b.id)] \(line)")
                }
            }
        }
        if changes.contains(.cockpit) {
            let s = engine.cockpitSummary
            let line = "cockpit: \(s.sessions) sessions, \(s.running) running, \(s.attention) need you, \(s.agentQuestions) agent questions; hosts " +
                s.hosts.map { "\($0.id)=\($0.connection)" }.joined(separator: " ")
            if line != lastCockpit {
                lastCockpit = line
                logLine(line)
            }
        }
    }
    let status = engine.controlServerStatus
    if status.running, let url = status.url { logLine("control API at \(url) (glancectl finds it through \(o.controlConfigURL?.path ?? "--host/--token"))") }
    if !noStudio { announceStudio(engine, lanRequested: engine.configuration.control.lan) }
    runForever(engine) { withExtendedLifetime(observation) {} }

case "demo":
    prepareStopSignals()
    let boardCount = max(1, min(8, option("--boards").flatMap(Int.init) ?? (args.contains("--wall") ? 3 : 2)))
    let wall = flag("--wall")
    let lan = flag("--lan")
    let portText = option("--port")
    let dirText = option("--dir")
    let reset = flag("--reset")
    let theme = option("--theme")
    let widgets = option("--widgets")
    let quiet = flag("--quiet")
    let verbose = flag("--verbose")
    finishArgs()

    #if os(Windows)
    let dir = dirText.map(expand) ?? WindowsFolders.cache().appendingPathComponent("demo")
    #else
    let cacheHome = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"].map(expand)
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache")
    let dir = dirText.map(expand) ?? cacheHome.appendingPathComponent("glance/demo")
    #endif
    if reset { try? FileManager.default.removeItem(at: dir.appendingPathComponent("config.json")) }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let host = lan ? "0.0.0.0" : "127.0.0.1"
    var port: UInt16 = 47474
    if let portText {
        guard let p = UInt16(portText) else { fail("bad --port \(portText)") }
        port = p
    } else if !portIsFree(port, host: host) {
        port = (47475...47499).first { portIsFree($0, host: host) } ?? 0
        logLine("port 47474 is taken (is Glance running?); the demo uses \(port == 0 ? "a free port" : String(port))")
    }

    var o = GlanceEngine.Options()
    o.configURL = dir.appendingPathComponent("config.json")
    o.controlConfigURL = dir.appendingPathComponent("control.json")
    o.controlPort = port
    o.cockpit = CockpitStore.sample()
    o.serial = false
    o.widgets = widgets != nil
    o.widgetFolder = widgets.map(expand) ?? dir.appendingPathComponent("widgets")
    o.log = quiet ? nil : logLine
    o.logRequests = verbose
    if wall { o.virtualLineRate = { _ in GlanceEngine.demoLineRate } }
    let engine = GlanceEngine(options: o)
    engine.cockpit.startSampleAnimation()
    engine.updateConfiguration { c in
        c.control.lan = lan
        c.control.enabled = true
        if let theme { c.theme = theme }
    }
    engine.start()
    let existing = engine.boards.filter { $0.kind == .virtual }.count
    let names = ["Desk", "Side", "Shelf", "Rack", "Lab", "Den", "Loft", "Bay"]
    for i in existing..<max(existing, boardCount) { engine.addVirtualBoard(name: names[i % names.count]) }
    if existing == 0, let side = engine.boards.dropFirst().first {
        // A different first page on the second board, so the two differ at a glance.
        engine.showPage(side.id, page: "clock")
    }
    seedAgentFeed(engine)
    if wall { engine.makeDemoWall() }
    // The control server starts on the engine queue; give it a moment.
    for _ in 0..<50 where !engine.controlServerStatus.running && engine.controlServerStatus.error == nil { usleep(20_000) }
    logLine("demo state in \(dir.path); glancectl works with GLANCE_CONTROL_CONFIG=\(o.controlConfigURL!.path)")
    announceStudio(engine, lanRequested: lan)
    runForever(engine) {}

case "studio":
    let controlConfig = option("--control-config")
    finishArgs()
    let path = controlConfig.map(expand) ?? ControlConfig.defaultPath
    guard let config = ControlConfig.load(from: path) else {
        fail("no running engine found (\(path.path) is missing). Start one with: glanced demo, or glanced run")
    }
    #if os(Windows)
    let gone = config.pid.map { !Win32.processExists($0) } ?? false
    #else
    let gone = config.pid.map { kill($0, 0) != 0 } ?? false
    #endif
    if gone, let pid = config.pid {
        FileHandle.standardError.write(Data("glanced: warning: process \(pid) from \(path.path) is not running\n".utf8))
    }
    var hosts = ["127.0.0.1"]
    if config.host == "0.0.0.0" {
        hosts += engineLANAddresses()
    } else if config.host != "127.0.0.1" {
        hosts = [config.host]
    }
    for h in hosts { print("http://\(h):\(config.port)/studio/#token=\(config.token)") }

case "shot" where args.contains("--standalone"):
    _ = flag("--standalone")
    let pagesArg = option("--pages") ?? "all"
    let out = expand(option("--out") ?? "glance-shots")
    let scale = max(1, min(4, option("--scale").flatMap(Int.init) ?? 2))
    let cockpitMode = option("--cockpit") ?? "sample"
    let widgets = option("--widgets")
    let wait = option("--wait").flatMap(Double.init) ?? 2
    let theme = option("--theme")
    finishArgs()

    var o = GlanceEngine.Options()
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("glanced-shot-\(getpid())")
    o.configURL = temp.appendingPathComponent("config.json")
    o.saveConfig = false
    o.cockpit = makeCockpit(cockpitMode, url: nil, password: nil)?.0 ?? CockpitStore.sample()
    o.serial = false
    o.controlServer = false
    o.widgetFolder = widgets.map(expand) ?? temp.appendingPathComponent("widgets")
    o.widgets = widgets != nil
    o.log = logLine
    let engine = GlanceEngine(options: o)
    if let theme { engine.updateConfiguration { $0.theme = theme } }
    engine.start()
    let board = engine.addVirtualBoard(name: "Shot")
    Thread.sleep(forTimeInterval: wait)
    guard var snap = engine.board(board) else { fail("virtual board did not appear") }
    let ids: [String]
    switch pagesArg {
    case "deck":
        ids = snap.pages.map(\.id)
    case "all":
        // Every page there is, not only the default deck.
        engine.setPages(board, engine.availablePages.map(\.id))
        Thread.sleep(forTimeInterval: 0.5)
        snap = engine.board(board) ?? snap
        ids = snap.pages.map(\.id)
    default:
        let wanted = pagesArg.split(separator: ",").map(String.init)
        engine.setPages(board, snap.pages.map(\.id).filter { !wanted.contains($0) } + wanted)
        ids = wanted
    }
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    var failures = 0
    for id in ids {
        guard engine.showPage(board, page: id) else {
            logLine("no page \(id)")
            failures += 1
            continue
        }
        Thread.sleep(forTimeInterval: 0.6)
        guard let frame = engine.frame(of: board) else { failures += 1; continue }
        let name = id.replacingOccurrences(of: ":", with: "-")
        let file = out.appendingPathComponent("\(name).png")
        let image = scale == 1 ? frame : frame.scaled(width: frame.width * scale, height: frame.height * scale)
        do { try PNG.write(image, to: file) } catch { fail("cannot write \(file.path): \(error)") }
        print(file.path)
    }
    engine.stop()
    try? FileManager.default.removeItem(at: temp)
    exit(failures == 0 ? 0 : 1)

case "shot":
    let host = option("--host")
    let token = option("--token")
    let board = option("--board")
    let out = option("--out") ?? "glance-shot.png"
    let scale = option("--scale").flatMap(Int.init) ?? 2
    finishArgs()
    do {
        let client = try ControlClient.resolve(host: host, token: token)
        let png = try client.screenshot(board: board, scale: scale)
        try png.write(to: expand(out))
        print(expand(out).path)
    } catch {
        fail("\(error)")
    }

case "flash":
    let offsetText = option("--offset") ?? "0"
    let compress = flag("--compress")
    let baud = option("--baud").flatMap(Int.init)
    let boardName = option("--board")
    let channelName = option("--channel")
    let firmwareDir = option("--firmware")
    let portPath = positional("PORT")
    let imagePath = args.contains { !$0.hasPrefix("--") } ? positional("IMAGE") : nil
    finishArgs()
    let cleaned = offsetText.lowercased().hasPrefix("0x") ? String(offsetText.dropFirst(2)) : offsetText
    guard let offset = UInt32(cleaned, radix: offsetText.lowercased().hasPrefix("0x") ? 16 : 10) else { fail("bad --offset") }
    let image: URL
    if let imagePath {
        if boardName != nil || channelName != nil || firmwareDir != nil { fail("give an IMAGE, or --board/--channel/--firmware to pick one, not both") }
        image = expand(imagePath)
    } else {
        var requested: BoardModel?
        if let boardName {
            guard let b = BoardModel(name: boardName) else {
                fail("unknown board \(boardName): \(BoardModel.allCases.map { "\($0.slug) (\($0.screenSize))" }.joined(separator: " or "))")
            }
            requested = b
        }
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard let folder = FirmwareImages.locate(explicit: firmwareDir, environment: ProcessInfo.processInfo.environment,
                                                 executable: Bundle.main.executableURL, checkout: checkout) else {
            fail(firmwareDir.map { "no Glance firmware images in \($0)" } ?? "no firmware images found: give an IMAGE, --firmware DIR or GLANCE_FIRMWARE")
        }
        let images = FirmwareImages(folder: folder)
        // Before the board is asked anything: a channel that is not there
        // is the whole answer.
        if let why = images.unavailable(channelName ?? "stable") {
            fail("\(why), in \(folder.path).\(channelName == nil ? "" : " Leave out --channel to write the stable firmware.")")
        }
        let channel = FirmwareImages.Channel(rawValue: channelName ?? "stable") ?? .stable
        var reported: BoardModel?
        if requested == nil {
            FileHandle.standardError.write(Data("asking the board on \(portPath) which board it is\n".utf8))
            do {
                if let info = try BoardProbe.info(port: portPath) {
                    guard let model = info.boardModel else { fail("the board on \(portPath) runs firmware for a board this glanced does not know (\(info.board)); say --board") }
                    reported = model
                    FileHandle.standardError.write(Data("it runs Glance \(info.firmwareString) for the \(model.displayName)\n".utf8))
                }
            } catch {
                fail("cannot open \(portPath): \(error)")
            }
        }
        guard let board = FirmwareImages.board(requested: requested, reported: reported) else {
            fail("no Glance firmware answered on \(portPath), so which board it is is not known. Say it with --board 2432s024 (the 2.4\" ESP32-2432S024) or --board 2432s028 (the 2.8\" ESP32-2432S028). The screen tells them apart: about 61 mm corner to corner on the 2.4\", 71 mm on the 2.8\"")
        }
        guard let found = images.image(channel, board) else { fail("no \(channel.rawValue) image for the \(board.displayName) in \(folder.path)") }
        FileHandle.standardError.write(Data("\(channel.rawValue) firmware \(images.version(channel, board) ?? "?") for the \(board.displayName): \(found.path)\n".utf8))
        image = found
    }
    var o = GlanceEngine.Options()
    o.saveConfig = false
    o.configURL = FileManager.default.temporaryDirectory.appendingPathComponent("glanced-flash-\(getpid()).json")
    o.cockpit = CockpitStore()
    o.serial = false
    o.controlServer = false
    o.widgets = false
    let engine = GlanceEngine(options: o)
    var flashOptions = ESP32Flasher.Options()
    flashOptions.compress = compress
    if let baud { flashOptions.transferBaudRate = baud }
    let done = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0
    var lastLine = ""
    let callbacks = DispatchQueue(label: "glanced.flash")
    engine.flash(port: portPath, image: image, offset: offset, options: flashOptions, callbackQueue: callbacks,
                 progress: { p in
                     let line = "\(p.stage.rawValue) \(Int(p.fraction * 100))%"
                     if line != lastLine {
                         lastLine = line
                         FileHandle.standardError.write(Data("\r\(line)   ".utf8))
                     }
                 }, log: { logLine($0) },
                 completion: { result in
                     FileHandle.standardError.write(Data("\n".utf8))
                     switch result {
                     case .success(let chip): print("flashed \(chip.description), MAC \(chip.macString)")
                     case .failure(let e):
                         FileHandle.standardError.write(Data("glanced: flash failed: \(e)\n".utf8))
                         exitCode = 1
                     }
                     done.signal()
                 })
    done.wait()
    exit(exitCode)

case "pages":
    finishArgs()
    for f in ScreenCatalog.all { print("\(f.id)\t\(f.name)\t\(f.summary)") }
    print("agent-feed\tAgent feed\tCards and questions from agents.")
    print("agent-canvas\tAgent canvas\tDrawings from agents.")
    print("widget:<name>\t(widget)\tEvery script in the widget folder.")
    print("\ndefault: \(ScreenCatalog.defaultPageIDs.joined(separator: ", "))")

case "ports":
    finishArgs()
    for d in SerialDiscovery.list() {
        print("\(d.path)\t\(d.bridge.displayName)\t\(d.usb?.vidPid ?? "-")\t\(d.isLikelyBoard ? "likely board" : "\(d.likelihood)")")
    }

case "widget-check":
    #if os(Windows)
    fail(WidgetSandbox.windowsRefusal, code: 2)
    #else
    widgetCheckCommand()
    #endif

case "sandbox-run":
    #if os(Windows)
    fail(WidgetSandbox.windowsRefusal, code: 2)
    #else
    sandboxRunCommand()
    #endif

#if os(Windows)
case "desk-input":
    // The deck's key presses and opens (see `WindowsDeskPlatform`).
    exit(WindowsInput.run(args))
#endif

case "help", "--help", "-h", "help-all":
    print(usage)
    print(makeUsage)

default:
    fail("unknown command \(command)\n\n\(usage)")
}
