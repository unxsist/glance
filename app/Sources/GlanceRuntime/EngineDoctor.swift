import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceScreens
import GlanceSerial

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The self-test of a running engine, for the desktop app's Self-test tab:
/// one line per check, marked `ok`, `info`, `warn` or `FAIL`, as the Mac
/// app's `--doctor` prints them. It looks at this engine as it runs (its
/// config, boards, ports, listener, agents, API and widgets) and at what
/// was installed with it (assets, firmware images, the command-line tools).
/// It changes nothing.
struct EngineDoctor {
    enum Level: String {
        case ok
        case info
        case warn
        case fail = "FAIL"
    }

    struct Line: Equatable {
        var level: Level
        var area: String
        var text: String
    }

    let engine: GlanceEngine
    let studio: Studio?

    func run() -> [Line] {
        var lines: [Line] = []
        func line(_ level: Level, _ area: String, _ text: String) { lines.append(Line(level: level, area: area, text: text)) }

        // The system.
        let p = ProcessInfo.processInfo
        let memory = Double(p.physicalMemory) / 1_073_741_824
        line(.info, "system", "\(p.operatingSystemVersionString), \(EngineDoctor.machine), \(p.activeProcessorCount) cores, \(String(format: "%.0f", memory)) GB")

        // The engine and its config.
        let c = engine.configuration
        let configPath = Studio.shownPath(engine.configURL.path)
        if FileManager.default.fileExists(atPath: engine.configURL.path) {
            do {
                _ = try GlanceConfig.load(from: engine.configURL)
                line(.ok, "config", "\(configPath): theme \(c.theme), \(c.boards.count) known board\(c.boards.count == 1 ? "" : "s"), \(c.virtualBoards.count) virtual")
            } catch {
                line(.fail, "config", "\(configPath): \(error)")
            }
        } else {
            line(.info, "config", "\(configPath) does not exist yet (defaults)")
        }

        // What came with it.
        if let root = Assets.shared.root {
            let fonts = Assets.shared.fontNames.count, images = Assets.shared.imageNames.count
            line(fonts >= 10 && images >= 50 ? .ok : .fail, "assets", "\(fonts) fonts, \(images) images in \(Studio.shownPath(root.path))")
        } else {
            line(.fail, "assets", "the assets folder was not found (GLANCE_ASSETS)")
        }
        if let folder = StudioApp.firmwareFolder {
            let images = FirmwareImages(folder: folder)
            for channel in images.channels {
                for board in BoardModel.allCases {
                    guard let url = images.image(channel, board), let data = try? Data(contentsOf: url) else {
                        line(channel == .stable && board == .esp32_2432S024 ? .fail : .warn, "firmware",
                             "\(channel.rawValue) \(board.screenSize): no image in this build")
                        continue
                    }
                    // A merged ESP32 image has the bootloader at 0x1000, starting with 0xE9.
                    let magic = data.count > 0x1000 && data[data.startIndex + 0x1000] == 0xE9
                    let version = images.version(channel, board)
                    line(magic && version != nil ? .ok : .fail, "firmware",
                         "\(channel.rawValue) \(board.screenSize) \(version ?? "(no manifest)"): \(url.lastPathComponent), \(data.count / 1024) KB"
                             + (magic ? "" : ", no ESP32 image header at 0x1000"))
                }
            }
            if images.channels.isEmpty { line(.fail, "firmware", "no firmware images in \(Studio.shownPath(folder.path))") }
        } else {
            line(.info, "firmware", "this engine has no firmware images (flashing is in the Glance app)")
        }
        for name in CommandLineTools.names {
            let mine = CommandLineTools.bundled(name)
            let found = CommandLineTools.onPath(name)
            switch (mine, found) {
            case (nil, nil):
                line(.warn, "cli", "\(name) is neither beside this engine nor on PATH")
            case (nil, let found?):
                line(.info, "cli", "\(name) on PATH at \(Studio.shownPath(found.path))")
            case (let mine?, nil):
                line(.info, "cli", "\(name) beside the engine, not on PATH (Settings, Agent access links it)")
                _ = mine
            case (let mine?, let found?):
                let same = found.resolvingSymlinksInPath().path == mine.resolvingSymlinksInPath().path
                line(same ? .ok : .info, "cli", "\(name) on PATH at \(Studio.shownPath(found.path))" + (same ? "" : " (another copy than this engine's)"))
            }
        }

        // Boards and how they are attached.
        let ports = engine.serialPorts
        if engine.options.serial {
            let likely = ports.filter(\.isLikelyBoard)
            line(likely.isEmpty ? .warn : .ok, "serial",
                 "\(ports.count) serial port\(ports.count == 1 ? "" : "s"), \(likely.count) likely board\(likely.count == 1 ? "" : "s")"
                     + (likely.isEmpty ? " (plug a board in with a data cable, not a charge-only one)" : ""))
            for d in ports {
                line(.info, "serial", "\(d.path): \(d.bridge.displayName)\(d.usb.map { " \($0.vidPid)" } ?? "")\(d.isLikelyBoard ? ", likely a board" : "")")
            }
        } else {
            line(.info, "serial", "this engine does not watch serial ports")
        }
        for b in engine.boards {
            let how: String
            switch b.kind {
            case .serial(let path): how = "USB \(path)"
            case .wireless(let address): how = "Wi-Fi \(address)"
            case .virtual: how = "virtual"
            }
            let level: Level
            switch b.status {
            case .live: level = .ok
            case .failed: level = .fail
            case .unplugged, .connecting, .flashing: level = .info
            }
            let frame = engine.frame(of: b.id) == nil ? ", no frame yet" : ""
            line(level, "board", "\(b.name) (\(how)): \(b.status.label)\(b.firmware.map { ", firmware \($0.version)" } ?? "")\(frame)")
        }
        let wireless = engine.wirelessHostStatus
        if wireless.running {
            line(.ok, "wifi", "listening on UDP \(wireless.port.map(String.init) ?? "?"), \(wireless.pairedBoards.count) paired board\(wireless.pairedBoards.count == 1 ? "" : "s")")
        } else if let error = wireless.error {
            line(.warn, "wifi", "the listener is not running: \(error)")
        } else {
            line(.info, "wifi", "the listener is not running")
        }

        // The control API.
        let control = engine.controlServerStatus
        if control.running {
            line(.ok, "control", "\(control.url ?? "running")\(c.control.lan ? ", reachable on the local network" : ", this computer only")")
        } else {
            line(.fail, "control", control.error ?? "not running")
        }

        // Agents.
        let hosts = engine.cockpit.state.hosts
        for h in hosts {
            let level: Level = h.connection.isLive ? .ok : (h.isLocal ? .warn : .fail)
            line(level, "opencode", "\(h.isLocal ? "this computer" : h.name)\(h.url.map { " \($0)" } ?? ""): \(h.connection.label)\(h.connection.detail.map { " (\($0))" } ?? "")")
        }
        if hosts.isEmpty { line(.info, "opencode", "no OpenCode servers followed") }
        if let studio {
            studio.checkHooks()
            for entry in studio.reportingState().array ?? [] {
                let name = entry["name"]?.string ?? "?"
                switch entry["state"]?.string {
                case "reporting": line(entry["current"]?.bool == false ? .warn : .ok, "hooks", "\(name) reports to Glance" + (entry["current"]?.bool == false ? "; its hook is outdated (Agents, Update)" : ""))
                case "self": line(.ok, "hooks", "\(name) is followed through its own server")
                default: line(.info, "hooks", "\(name) is installed and does not report yet (Agents, Install)")
                }
            }
        }

        // Widgets.
        #if os(Windows)
        line(.info, "widgets", WidgetSandbox.windowsRefusal)
        #else
        let folder = engine.widgetManager.folder
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let scripts = names.filter { name in
            let url = folder.appendingPathComponent(name)
            return WidgetFiles.isWidget(url, isExecutable: FileManager.default.isExecutableFile(atPath: url.path))
        }.sorted()
        line(.info, "widgets", "\(Studio.shownPath(folder.path)): "
             + (FileManager.default.fileExists(atPath: folder.path) ? "\(scripts.count) script\(scripts.count == 1 ? "" : "s")" + (scripts.isEmpty ? "" : " (\(scripts.joined(separator: ", ")))") : "does not exist"))
        let finder = InterpreterFinder()
        let found = (InterpreterFinder.javaScriptRuntimes + ["python3"]).compactMap { name in finder.find(name).map { "\(name) \(Studio.shownPath($0.path))" } }
        let hasJS = InterpreterFinder.javaScriptRuntimes.contains { finder.find($0) != nil }
        line(hasJS ? .ok : .warn, "widgets", found.isEmpty ? "no runtimes found (install bun, node or deno for .ts widgets)"
             : found.joined(separator: ", ") + (hasJS ? "" : "; no JavaScript runtime for .ts widgets"))
        let sandbox = WidgetSandbox.detected
        line(sandbox.kind == .none ? .warn : .ok, "sandbox", sandbox.summary)
        for w in engine.widgets {
            if case .failed(let message, _) = w.state { line(.warn, "widgets", "\(w.name): \(message)") }
        }
        #endif
        return lines
    }

    static var machine: String {
        #if os(Windows)
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
        #else
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
    }
}
