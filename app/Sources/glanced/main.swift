import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceRuntime
import GlanceScreens
import GlanceSerial

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// glanced: the Glance engine without a UI. Runs boards (real and virtual),
// the cockpit, widgets and the control API; takes screenshots; flashes boards.

let usage = """
    glanced: run Glance without the Mac app.

    usage:
      glanced run [options]            run the engine until Ctrl-C
        --virtual N                    make sure there are at least N virtual boards
        --cockpit live|sample|none     OpenCode data (default live: the local server and hosts.json)
        --opencode URL [--password P]  live data from one server ($OPENCODE_PASSWORD if no --password)
        --animate                      move the sample cockpit forward in real time
        --no-serial                    do not look for boards on serial ports
        --port P                       control API port (default from the config, 47474)
        --no-control                   no control API
        --lan                          control API on all interfaces
        --config PATH                  config file (default ~/.config/glance/config.json)
        --control-config PATH          where to write the API address and token for glancectl
        --widgets DIR                  widget folder (overrides the config)
        --theme NAME                   global theme (neon, amber, matrix), saved
        --no-save                      do not write the config file
        --quiet | --verbose            less, or more (every API request)
      glanced shot [--board B] [--out FILE] [--scale N] [--host H:P] [--token T]
                                       save a board's current frame from a running engine as PNG
      glanced shot --standalone [--pages all|deck|ID,ID] [--out DIR] [--scale N] [--cockpit sample|none]
                   [--widgets DIR] [--wait S] [--theme NAME]
                                       start an engine with one virtual board, show each page, save PNGs
      glanced flash PORT IMAGE [--offset 0x0] [--compress] [--baud N]
                                       write a firmware image (merged images go to offset 0)
      glanced pages                    list the pages a board can show
      glanced ports                    list serial ports and which look like boards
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
    #if os(Linux)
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

func runForever(_ engine: GlanceEngine, cleanup: @escaping () -> Void) -> Never {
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
}

let command = args.isEmpty ? "help" : args.removeFirst()

switch command {
case "run":
    prepareStopSignals()
    let virtualCount = option("--virtual").flatMap(Int.init) ?? 0
    let cockpitMode = option("--cockpit") ?? "live"
    let opencodeURL = option("--opencode")
    let password = option("--password")
    let animate = flag("--animate")
    let noSerial = flag("--no-serial")
    let port: UInt16? = option("--port").map { text in
        guard let p = UInt16(text) else { fail("bad --port \(text)") }
        return p
    }
    let noControl = flag("--no-control")
    let lan = flag("--lan")
    let configPath = option("--config")
    let controlConfig = option("--control-config")
    let widgets = option("--widgets")
    let theme = option("--theme")
    let noSave = flag("--no-save")
    let quiet = flag("--quiet")
    let verbose = flag("--verbose")
    finishArgs()

    var o = GlanceEngine.Options()
    o.configURL = configPath.map(expand)
    o.saveConfig = !noSave
    let cockpit = makeCockpit(cockpitMode, url: opencodeURL, password: password)
    o.cockpit = cockpit?.0
    o.serial = !noSerial
    o.controlServer = !noControl
    o.controlPort = port
    if let controlConfig { o.controlConfigURL = expand(controlConfig) }
    o.widgetFolder = widgets.map(expand)
    o.log = quiet ? nil : logLine
    o.logRequests = verbose
    let engine = GlanceEngine(options: o)
    if cockpit?.1 == true { cockpit?.0.start() }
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
    runForever(engine) { withExtendedLifetime(observation) {} }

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
    let portPath = positional("PORT")
    let imagePath = positional("IMAGE")
    finishArgs()
    let cleaned = offsetText.lowercased().hasPrefix("0x") ? String(offsetText.dropFirst(2)) : offsetText
    guard let offset = UInt32(cleaned, radix: offsetText.lowercased().hasPrefix("0x") ? 16 : 10) else { fail("bad --offset") }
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
    engine.flash(port: portPath, image: expand(imagePath), offset: offset, options: flashOptions, callbackQueue: callbacks,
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

case "help", "--help", "-h":
    print(usage)

default:
    fail("unknown command \(command)\n\n\(usage)")
}
