import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceRuntime
import GlanceScreens
import GlanceSerial
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(AppKit)
import AppKit
import ServiceManagement
#endif

/// `Glance --doctor`: a self-test whose text output is the only window we
/// have into a Mac we cannot reach. Every line says ok, info, warn or FAIL,
/// and names the thing it looked at, so a pasted report answers the usual
/// questions (which build, which ports, which servers, does the engine run)
/// without a round trip.
final class SelfTest {
    enum Level: String {
        case ok = "ok"
        case info = "info"
        case warn = "warn"
        case fail = "FAIL"
    }

    private(set) var counts: [Level: Int] = [:]
    let outDir: URL
    /// `--doctor-live`: also run the checks that change something on this
    /// Mac for a moment (volume, mute, opening an app, a key press, a
    /// listener on every interface). CI passes it; people need not.
    var live = false
    /// Pages the app adds to the engine (the screen mirror), so the smoke
    /// test runs the same catalog the app does.
    var extraPages: [ScreenFactory] = []

    init(outDir: URL?) {
        self.outDir = outDir ?? AppPaths.logs
    }

    func line(_ level: Level, _ area: String, _ text: String) {
        counts[level, default: 0] += 1
        let pad = { (s: String, n: Int) in s.count >= n ? s + " " : s + String(repeating: " ", count: n - s.count) }
        let body = text.replacingOccurrences(of: "\n", with: "\n" + String(repeating: " ", count: 17))
        print("  " + pad(level.rawValue, 6) + pad(area, 9) + body)
        fflush(stdout)
    }

    /// Runs every check; returns the process exit status (1 if anything failed).
    func run() -> Int32 {
        let started = Date()
        print("Glance \(AppInfo.version) (build \(AppInfo.build)\(AppInfo.commit.map { ", \($0)" } ?? "")) self-test, \(ISO8601DateFormatter().string(from: started))")
        print("")
        checkApp()
        checkSystem()
        checkAssets()
        checkFirmware()
        checkTools()
        checkConfig()
        checkSerial()
        checkOpenCode()
        checkControl()
        checkWidgets()
        checkMac()
        checkSandbox()
        checkCLIs()
        checkHookInstaller()
        checkPictures()
        checkDesk()
        checkNowPlaying()
        smokeTest()
        checkLog()
        print("")
        let ok = counts[.ok] ?? 0, warn = counts[.warn] ?? 0, fail = counts[.fail] ?? 0
        print("Summary: \(ok) ok, \(warn) warning\(warn == 1 ? "" : "s"), \(fail) failed (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)")
        return fail == 0 ? 0 : 1
    }

    // MARK: Checks

    private func checkApp() {
        if let bundle = AppPaths.bundle {
            line(.ok, "app", bundle.path)
            #if os(macOS)
            let sig = run("/usr/bin/codesign", ["-dv", "--verbose=2", bundle.path])
            let fields = sig.output.split(separator: "\n").map(String.init)
            let signature = fields.first { $0.hasPrefix("Signature=") }.map { String($0.dropFirst(10)) } ?? "none"
            let identifier = fields.first { $0.hasPrefix("Identifier=") }.map { String($0.dropFirst(11)) } ?? "?"
            let verify = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.path])
            line(verify.status == 0 ? .ok : .warn, "signing",
                 "\(identifier), signature \(signature)" + (verify.status == 0 ? ", verifies" : ", does not verify: \(verify.output.trimmingCharacters(in: .whitespacesAndNewlines))"))
            let quarantine = run("/usr/bin/xattr", ["-p", "com.apple.quarantine", bundle.path])
            if quarantine.status == 0 { line(.warn, "signing", "quarantine flag set; run: xattr -cr \(bundle.path)") }
            #endif
        } else {
            line(.info, "app", "not running from an app bundle: \(Bundle.main.executableURL?.path ?? "?")")
        }
    }

    private func checkSystem() {
        let p = ProcessInfo.processInfo
        #if os(Windows)
        #if arch(arm64)
        let machine = "arm64"
        #else
        let machine = "x86_64"
        #endif
        #else
        var u = utsname()
        uname(&u)
        let machine = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
        let memory = Double(p.physicalMemory) / 1_073_741_824
        line(.info, "system", "\(p.operatingSystemVersionString), \(machine), \(p.activeProcessorCount) cores, \(String(format: "%.0f", memory)) GB, host \(p.hostName)")
    }

    private func checkAssets() {
        let assets = Assets.shared
        guard let root = assets.root else {
            line(.fail, "assets", "assets folder not found (looked in the bundle's Resources/Assets)")
            return
        }
        let fonts = assets.fontNames.count, images = assets.imageNames.count
        line(fonts >= 10 && images >= 50 ? .ok : .fail, "assets", "\(fonts) fonts, \(images) images in \(root.path)")
        let bezel = AppPaths.bezel, studioFonts = AppPaths.fonts
        let ttf = studioFonts.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }?.filter { $0.hasSuffix(".ttf") } ?? []
        line(bezel != nil && ttf.count >= 3 ? .ok : .warn, "assets", "studio art: bezel \(bezel == nil ? "missing" : "found"), \(ttf.count) fonts")
    }

    private func checkFirmware() {
        for channel in AppPaths.FirmwareChannel.allCases {
            // Stable has to be there; a preview only when the build has one.
            if channel != .stable && !AppPaths.firmwareChannels.contains(channel) { continue }
            for board in BoardModel.allCases {
                guard let url = AppPaths.firmware(channel, board: board), let data = try? Data(contentsOf: url) else {
                    let missing = channel == .stable && board == .esp32_2432S024 ? Level.fail : .warn
                    line(missing, "firmware", "\(channel.rawValue) \(board.screenSize): bundled image \(FirmwareImages.relativePath(for: board)) not found")
                    continue
                }
                // A merged ESP32 image has the bootloader at 0x1000, starting with 0xE9.
                let magic = data.count > 0x1000 && data[data.startIndex + 0x1000] == 0xE9
                let version = AppPaths.firmwareVersion(channel, board: board)
                line(magic && version != nil ? .ok : .fail, "firmware",
                     "\(channel.rawValue) \(board.screenSize) \(version ?? "(no manifest)"): \(url.lastPathComponent), \(data.count / 1024) KB\(magic ? "" : ", no ESP32 image header at 0x1000")")
            }
        }
    }

    private func checkTools() {
        for name in ["glancectl", "glanced"] {
            guard let tool = AppPaths.tool(name) else {
                line(.warn, "cli", "\(name) is not bundled next to the app")
                continue
            }
            if let onPath = which(name) {
                let target = onPath.resolvingSymlinksInPath().path
                let same = target == tool.resolvingSymlinksInPath().path
                line(same ? .ok : .info, "cli", "\(name) on PATH at \(onPath.path)\(same ? "" : " -> \(target) (not this app's copy)")")
            } else {
                line(.info, "cli", "\(name) bundled, not on PATH (Studio > Agent access links it)")
            }
        }
    }

    private func checkConfig() {
        let url = GlanceConfig.defaultURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            line(.info, "config", "\(url.path) does not exist yet (defaults)")
            return
        }
        do {
            let c = try GlanceConfig.load(from: url)
            line(.ok, "config", "\(url.path): theme \(c.theme), \(c.boards.count) known boards, \(c.virtualBoards.count) virtual, control \(c.control.enabled ? "on port \(c.control.port)\(c.control.lan ? " (LAN)" : "")" : "off")")
        } catch {
            line(.fail, "config", "\(error)")
        }
    }

    private func checkSerial() {
        let devices = SerialDiscovery.list()
        let boards = devices.filter(\.isLikelyBoard)
        line(boards.isEmpty ? .warn : .ok, "serial", "\(devices.count) serial port\(devices.count == 1 ? "" : "s"), \(boards.count) likely board\(boards.count == 1 ? "" : "s")" + (boards.isEmpty ? " (plug a board in with a data cable, not a charge-only one)" : ""))
        for d in devices {
            let usb = d.usb.map { " \($0.vidPid)\($0.product.map { " \"\($0)\"" } ?? "")\($0.location.map { " at \($0)" } ?? "")" } ?? ""
            line(.info, "serial", "\(d.path): \(d.bridge.displayName)\(usb), \(likelihood(d.likelihood))")
        }
    }

    private func likelihood(_ l: BoardLikelihood) -> String {
        switch l {
        case .glanceBoard: return "Glance board (CH340)"
        case .esp32Board: return "ESP32 bridge"
        case .possible: return "possible"
        case .unlikely: return "not a board"
        }
    }

    private func checkOpenCode() {
        if let service = OpenCodeDiscovery.discover() {
            probe(name: "local", service: service)
        } else {
            var seen = Set<String>()
            let looked = OpenCodeDiscovery.registrationFiles().map(\.path).filter { seen.insert($0).inserted }.joined(separator: ", ")
            line(.warn, "opencode", "no local OpenCode 2 server registered (looked in \(looked)); start OpenCode or its background service")
        }
        let config = CockpitConfig.standard()
        let hosts = config.hosts
        if hosts.isEmpty {
            line(.info, "opencode", "no other machines paired (\(config.hostsFile.path))")
        }
        for host in hosts {
            guard host.isEnabled else {
                line(.info, "opencode", "host \(host.id) \(host.url) is disabled")
                continue
            }
            if let expiry = host.expiresAt, expiry < Date() {
                line(.fail, "opencode", "host \(host.id): its paired token expired \(expiry); pair it again")
                continue
            }
            probe(name: "host \(host.id)", service: OpenCodeService(url: host.url, password: host.password))
        }
    }

    private func probe(name: String, service: OpenCodeService) {
        let result: Result<(String, Int, Int), Error>? = waitAsync(timeout: 6) {
            let client = try OpenCodeClient(service: service)
            let info = try await client.info()
            let sessions = try await client.sessions()
            let active = try await client.activeSessionIDs()
            return (info.version, sessions.count, active.count)
        }
        switch result {
        case .success(let (version, sessions, running)):
            line(.ok, "opencode", "\(name) \(service.url): OpenCode \(version), \(sessions) sessions, \(running) running")
        case .failure(let error):
            line(.fail, "opencode", "\(name) \(service.url): \(error)")
        case nil:
            line(.fail, "opencode", "\(name) \(service.url): no answer within 6 s")
        }
    }

    private func checkControl() {
        guard let config = ControlConfig.load() else {
            line(.info, "control", "no \(ControlConfig.defaultPath.path) yet (written when the app runs)")
            return
        }
        let client = ControlClient(host: "127.0.0.1", port: config.port, token: config.token, timeout: 2)
        do {
            let reply = try client.call("GET", "/v1/boards")
            let count = reply.array?.count ?? reply["boards"]?.array?.count ?? 0
            line(.ok, "control", "a Glance engine answers on port \(config.port) with \(count) board\(count == 1 ? "" : "s") (the app is running)")
        } catch {
            line(.info, "control", "nothing answers on port \(config.port) (the app is not running): \(error)")
        }
    }

    private func checkWidgets() {
        let config = (try? GlanceConfig.load(from: GlanceConfig.defaultURL)) ?? GlanceConfig()
        let folder = config.widgetFolderURL
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let scripts = names.filter { name in
            let url = folder.appendingPathComponent(name)
            return WidgetFiles.isWidget(url, isExecutable: FileManager.default.isExecutableFile(atPath: url.path))
        }
        line(.info, "widgets", "\(folder.path): \(FileManager.default.fileExists(atPath: folder.path) ? "\(scripts.count) script\(scripts.count == 1 ? "" : "s")\(scripts.isEmpty ? "" : " (\(scripts.sorted().joined(separator: ", ")))")" : "does not exist")")
        let finder = InterpreterFinder()
        var found: [String] = []
        for program in InterpreterFinder.javaScriptRuntimes + ["python3"] {
            if let url = finder.find(program) { found.append("\(program) \(url.path)") }
        }
        let hasJS = InterpreterFinder.javaScriptRuntimes.contains { finder.find($0) != nil }
        line(hasJS ? .ok : .warn, "widgets", found.isEmpty ? "no runtimes found (install bun, node or deno for .ts widgets)" : found.joined(separator: ", ") + (hasJS ? "" : "; no JavaScript runtime for .ts widgets"))
    }

    private func checkMac() {
        #if canImport(AppKit)
        let screen = CGPreflightScreenCaptureAccess()
        line(screen ? .ok : .info, "screen", screen ? "screen recording allowed (the screen mirror page works)" : "screen recording not allowed yet (only needed for the screen mirror page)")
        let login: String
        switch SMAppService.mainApp.status {
        case .enabled: login = "on"
        case .notRegistered: login = "off"
        case .requiresApproval: login = "waiting for approval in System Settings > General > Login Items"
        case .notFound: login = "not available (app not found by the system)"
        @unknown default: login = "unknown"
        }
        line(.info, "login", "launch at login: \(login)")
        #endif
    }

    // MARK: Engine smoke test

    private func smokeTest() {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("glance-doctor-\(getpid())")
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        var o = GlanceEngine.Options()
        o.configURL = temp.appendingPathComponent("config.json")
        o.cockpit = CockpitStore.sample()
        o.serial = false
        o.controlPort = 0
        o.controlConfigURL = temp.appendingPathComponent("control.json")
        o.controlToken = "doctor"
        o.widgets = false
        o.widgetFolder = temp.appendingPathComponent("widgets")
        o.extraPages = extraPages
        let log = LockedLines()
        o.log = { log.append($0) }
        let standIns = prepareWireless(config: o.configURL!, dir: temp, log: log)
        let engine = GlanceEngine(options: o)
        var t = Date()
        engine.start()
        line(.ok, "engine", "started in \(ms(since: t))")
        defer {
            let stopAt = Date()
            engine.stop()
            line(.ok, "engine", "stopped in \(ms(since: stopAt))")
        }

        t = Date()
        let id = engine.addVirtualBoard(name: "Doctor")
        guard waitUntil(5, { engine.board(id)?.status == .live }), let live = engine.board(id) else {
            line(.fail, "engine", "virtual board never went live (status \(engine.board(id)?.status.label ?? "missing"))")
            dumpLog(log)
            return
        }
        let fw = live.firmware.map { "firmware \($0.version), panel \($0.panel)" } ?? "no firmware info"
        line(.ok, "engine", "virtual board live in \(ms(since: t)), \(fw)")

        Thread.sleep(forTimeInterval: 1.5)
        let stats = engine.board(id)?.link ?? LinkStatistics()
        if stats.framesSent > 0, engine.frame(of: id) != nil {
            line(.ok, "engine", "frames flow: \(stats.framesSent) sent, \(stats.bytesSent / 1024) KB, \(stats.acks) acknowledged, \(stats.timeouts) timeouts")
        } else {
            line(.fail, "engine", "no frames reached the board (\(stats.framesSent) sent, \(stats.acks) acks)")
            dumpLog(log)
        }

        let before = engine.board(id)?.page
        engine.swipe(id, .left)
        if waitUntil(3, { engine.board(id)?.page != before }) {
            line(.ok, "engine", "a swipe on the panel changed the page: \(before ?? "none") -> \(engine.board(id)?.page ?? "none")")
        } else {
            line(.fail, "engine", "a swipe did not change the page (still \(before ?? "none"))")
        }

        let status = engine.controlServerStatus
        if status.running, let url = status.url, let port = URL(string: url)?.port {
            let client = ControlClient(host: "127.0.0.1", port: UInt16(port), token: "doctor", timeout: 3)
            do {
                _ = try client.call("POST", "/v1/notify", .object(["title": .string("Self-test"), "body": .string("The control API works.")]))
                let png = try client.screenshot(board: id, scale: 1)
                line(.ok, "engine", "control API on port \(port): notify and screenshot (\(png.count / 1024) KB PNG) work")
            } catch {
                line(.fail, "engine", "control API on port \(port): \(error)")
            }
        } else {
            line(.fail, "engine", "control API did not start: \(status.error ?? "unknown")")
        }
        let control = status.url.flatMap { URL(string: $0)?.port }.map { UInt16($0) }
        checkAgentHooks(engine, port: control, dir: temp)
        checkMedia(engine, board: id, dir: temp)
        checkWireless(engine, standIns: standIns, log: log)

        // The page the board starts on, as the user would see it.
        engine.showPage(id, page: engine.board(id)?.pages.first?.id ?? "cockpit")
        Thread.sleep(forTimeInterval: 0.8)
        if let frame = engine.frame(of: id) {
            let file = outDir.appendingPathComponent("doctor-board.png")
            do {
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                try PNG.write(frame.scaled(width: frame.width * 2, height: frame.height * 2), to: file)
                line(.ok, "engine", "board frame saved: \(file.path)")
            } catch {
                line(.warn, "engine", "cannot save the board frame to \(file.path): \(error)")
            }
        }
    }

    private func checkLog() {
        let file = AppPaths.logFile
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n").suffix(12)
        guard !lines.isEmpty else { return }
        line(.info, "log", "last lines of \(file.path):\n" + lines.joined(separator: "\n"))
    }

    func dumpLog(_ log: LockedLines) {
        let lines = log.all.suffix(15)
        if !lines.isEmpty { line(.info, "engine", "engine log:\n" + lines.joined(separator: "\n")) }
    }

    // MARK: Helpers

    func ms(since date: Date) -> String {
        let s = Date().timeIntervalSince(date)
        return s < 1 ? "\(Int(s * 1000)) ms" : String(format: "%.1f s", s)
    }

    func waitUntil(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }

    private func which(_ name: String) -> URL? {
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "\(NSHomeDirectory())/.local/bin", "\(NSHomeDirectory())/bin"]
        for dir in path + extra {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    func run(_ tool: String, _ args: [String], environment: [String: String]? = nil, input: Data? = nil) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let environment { p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
        let stdin = Pipe()
        p.standardInput = input == nil ? FileHandle.nullDevice : stdin
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        if let input {
            stdin.fileHandleForWriting.write(input)
            try? stdin.fileHandleForWriting.close()
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Runs async work from synchronous code, giving up after `timeout`.
    private func waitAsync<T>(timeout: Double, _ body: @escaping @Sendable () async throws -> T) -> Result<T, Error>? {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        let task = Task.detached {
            do { box.set(.success(try await body())) } catch { box.set(.failure(error)) }
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            task.cancel()
            return nil
        }
        return box.value
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<T, Error>?
    func set(_ r: Result<T, Error>) { lock.lock(); stored = r; lock.unlock() }
    var value: Result<T, Error>? { lock.lock(); defer { lock.unlock() }; return stored }
}

final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
