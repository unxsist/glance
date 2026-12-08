import Foundation
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceRuntime
import GlanceScreens
#if canImport(AppKit) && canImport(AVFoundation)
import AppKit
import AVFoundation
import ImageIO
#endif

/// The parts of the self-test that exercise what only runs on a Mac: the
/// widget sandbox, the bundled tools, hooks written into (throwaway) agent
/// settings, pictures through ImageIO and video through AVFoundation, the
/// AppleScript desk actions, the now-playing gate, and Wi-Fi boards over
/// the real listener. Nothing here touches the user's agent settings,
/// config or players; `--doctor-live` adds the few checks that change
/// something for a moment (volume, mute, an app, a key) and put it back.
extension SelfTest {
    // MARK: Sandbox

    func checkSandbox() {
        let sandbox = WidgetSandbox.detected
        #if os(macOS)
        line(sandbox.kind == .seatbelt ? .ok : .fail, "sandbox", sandbox.summary)
        #else
        line(sandbox.kind == .none ? .warn : .ok, "sandbox", sandbox.summary)
        #endif
        guard sandbox.kind != .none else { return }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("glance-sandbox-\(getpid())")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let inside = work.appendingPathComponent("inside.txt"), outside = outDir.appendingPathComponent("sandbox-probe.txt")
        try? FileManager.default.removeItem(at: outside)
        let script = #"echo in > "$1"; (echo out > "$2") 2>/dev/null; head -c 1 /etc/hosts > /dev/null && echo can-read"#
        let (exe, args) = sandbox.wrap(URL(fileURLWithPath: "/bin/sh"), ["-c", script, "sh", inside.path, outside.path], writable: [work])
        let r = run(exe.path, args)
        let wroteInside = FileManager.default.fileExists(atPath: inside.path)
        let wroteOutside = FileManager.default.fileExists(atPath: outside.path)
        try? FileManager.default.removeItem(at: outside)
        let ok = wroteInside && !wroteOutside && r.output.contains("can-read")
        line(ok ? .ok : .fail, "sandbox", "a confined script \(wroteInside ? "wrote" : "could NOT write") its own folder, \(wroteOutside ? "COULD write" : "could not write") outside it, \(r.output.contains("can-read") ? "can" : "could NOT") read files")

        // The whole widget check, through the bundled daemon, as `glanced widget-check` does it.
        guard let glanced = AppPaths.tool("glanced"), let examples = AppPaths.widgetExamples else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: examples.path)) ?? []).sorted()
        let hasPython = run("/usr/bin/env", ["python3", "-c", "print(1)"]).status == 0
        guard let pick = files.first(where: { hasPython && $0.hasSuffix(".py") }) ?? files.first(where: { $0.hasSuffix(".ts") }) else { return }
        let t = Date()
        let check = run(glanced.path, ["widget-check", examples.appendingPathComponent(pick).path])
        let last = check.output.split(separator: "\n").map(String.init).filter { !$0.isEmpty }.suffix(3).joined(separator: " | ")
        line(check.status == 0 ? .ok : .warn, "sandbox", "glanced widget-check \(pick): exit \(check.status) in \(ms(since: t)): \(last)")
    }

    // MARK: Bundled tools

    func checkCLIs() {
        for name in ["glancectl", "glanced"] {
            guard let tool = AppPaths.tool(name) else { continue }
            let r = run(tool.path, ["help"])
            let first = r.output.split(separator: "\n").first.map(String.init) ?? ""
            #if os(macOS)
            let archs = run("/usr/bin/lipo", ["-archs", tool.path]).output.trimmingCharacters(in: .whitespacesAndNewlines)
            #else
            let archs = "?"
            #endif
            line(r.status == 0 && !first.isEmpty ? .ok : .fail, "cli", "bundled \(name) runs (\(archs)): \(first.prefix(70))")
        }
    }

    // MARK: Hook installer (in process, throwaway files)

    func checkHookInstaller() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-hooks-\(getpid())")
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("codex"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let exe = AppPaths.tool("glancectl")?.path ?? "/usr/local/bin/glancectl"
        let claude = dir.appendingPathComponent("settings.json")
        let mine = #"{"permissions": {"allow": ["Bash(ls)"]}, "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "my-own-hook"}]}]}}"#
        try? Data(mine.utf8).write(to: claude)
        try? Data("model = \"gpt-5\"\n".utf8).write(to: dir.appendingPathComponent("codex/config.toml"))
        for (agent, target) in [(HookInstaller.Agent.claude, claude.path), (.codex, dir.appendingPathComponent("codex").path),
                                (.opencode, dir.appendingPathComponent("opencode").path)] {
            let installer = HookInstaller(agent: agent, executable: exe, target: target)
            do {
                let plan = try installer.plan().filter(\.changed)
                try HookInstaller.apply(plan)
                let installed = installer.isInstalled()
                let again = try installer.plan().filter(\.changed)
                let files = plan.map { ($0.path as NSString).lastPathComponent }
                var kept = true
                if agent == .claude, let text = try? String(contentsOf: claude, encoding: .utf8) {
                    kept = text.contains("my-own-hook") && text.contains("Bash(ls)")
                }
                let backup = agent == .claude ? FileManager.default.fileExists(atPath: claude.path + ".glance-backup") : true
                try HookInstaller.apply(installer.plan(remove: true).filter(\.changed))
                let removed = !installer.isInstalled()
                var keptAfter = true
                if agent == .claude, let text = try? String(contentsOf: claude, encoding: .utf8) { keptAfter = text.contains("my-own-hook") }
                let ok = installed && again.isEmpty && kept && backup && removed && keptAfter
                line(ok ? .ok : .fail, "hooks", "\(agent.displayName) on fixture files: install wrote \(files.joined(separator: ", ")), "
                     + "\(installed ? "detected" : "NOT detected"), \(again.isEmpty ? "idempotent" : "NOT idempotent"), "
                     + "\(kept && keptAfter ? "own settings kept" : "OWN SETTINGS LOST"), \(backup ? "backup kept" : "no backup"), "
                     + "\(removed ? "removed cleanly" : "NOT removed")")
            } catch {
                line(.fail, "hooks", "\(agent.displayName) on fixture files: \(error)")
            }
        }
    }

    /// The bundled `glancectl` as an agent runs it: install into a fixture
    /// settings file, then the hook itself reporting a session to the
    /// self-test's engine, then the session listed, then uninstall.
    func checkAgentHooks(_ engine: GlanceEngine, port: UInt16?, dir: URL) {
        guard let tool = AppPaths.tool("glancectl")?.path, let port else {
            line(.info, "hooks", "bundled glancectl or the control API missing; skipped the hook round trip")
            return
        }
        let settings = dir.appendingPathComponent("claude-settings.json")
        try? Data("{}\n".utf8).write(to: settings)
        let env = ["GLANCE_HOST": "127.0.0.1:\(port)", "GLANCE_TOKEN": "doctor",
                   "GLANCE_CONTROL_CONFIG": dir.appendingPathComponent("no-control.json").path, "GLANCE_HOOK_WAIT": "0"]
        let install = runSpinning(tool, ["hooks", "install", "claude", "--settings", settings.path, "--yes", "--command", tool], environment: env)
        let status = runSpinning(tool, ["hooks", "status", "--settings", settings.path, "--codex-home", dir.appendingPathComponent("codex-home").path], environment: env)
        let text = (try? String(contentsOf: settings, encoding: .utf8)) ?? ""
        let entries = text.components(separatedBy: "\"\(tool)\"").count - 1
        line(install.status == 0 && entries > 0 ? .ok : .fail, "hooks",
             "glancectl hooks install claude --settings FIXTURE: exit \(install.status), \(entries) hook entries; status says: "
             + (status.output.split(separator: "\n").first.map(String.init) ?? "?"))

        let session = "doctor-\(getpid())"
        let start = #"{"hook_event_name": "SessionStart", "session_id": "\#(session)", "cwd": "/tmp/doctor-project", "source": "startup"}"#
        let prompt = #"{"hook_event_name": "UserPromptSubmit", "session_id": "\#(session)", "cwd": "/tmp/doctor-project", "prompt": "check the self-test"}"#
        // The plain report first (no stdin), then the hook as Claude Code runs it.
        let direct = runSpinning(tool, ["agent", "report", "--agent", "codex", "--session", session + "-direct", "--event", "prompt",
                                        "--prompt", "self-test", "--directory", "/tmp/doctor-project"], environment: env)
        var hookEnv = env
        let hookLog = dir.appendingPathComponent("hook.log")
        hookEnv["GLANCE_HOOK_LOG"] = hookLog.path
        let t = Date()
        let a = runSpinning(tool, ["hook", "claude"], environment: hookEnv, input: Data(start.utf8))
        let b = runSpinning(tool, ["hook", "claude"], environment: hookEnv, input: Data(prompt.utf8))
        let took = ms(since: t)
        let list = runSpinning(tool, ["agent", "list"], environment: env)
        let rows = list.output.split(separator: "\n").map(String.init)
        let row = rows.first { $0.contains(session) && !$0.contains("-direct") }
        let directRow = rows.first { $0.contains(session + "-direct") }
        line(direct.status == 0 && directRow != nil ? .ok : .fail, "hooks",
             "glancectl agent report reached the engine: " + (directRow.map { $0.replacingOccurrences(of: "\t", with: " | ") } ?? "NOT listed (exit \(direct.status) \(direct.output.prefix(200)))"))
        let logged = ((try? String(contentsOf: hookLog, encoding: .utf8)) ?? "").split(separator: "\n").map { String($0.split(separator: " ").dropFirst().joined(separator: " ")) }
        line(a.status == 0 && b.status == 0 && row != nil ? .ok : .fail, "hooks",
             "glancectl hook claude (SessionStart, UserPromptSubmit) in \(took): "
             + (row.map { $0.replacingOccurrences(of: "\t", with: " | ") } ?? "session NOT listed; exit \(a.status)/\(b.status), output \(a.output.prefix(120))\(b.output.prefix(120)), hook log: \(logged.joined(separator: "; "))"))
        let remove = runSpinning(tool, ["hooks", "uninstall", "claude", "--settings", settings.path, "--yes"], environment: env)
        let after = (try? String(contentsOf: settings, encoding: .utf8)) ?? ""
        let left = after.contains("\"\(tool)\"")
        line(remove.status == 0 && !left ? .ok : .fail, "hooks", "glancectl hooks uninstall: exit \(remove.status), \(left ? "hooks LEFT" : "hooks gone")")
    }

    /// Runs a tool while the main thread keeps turning: the engine answers
    /// agent reports through the main queue, as it does in the app.
    func runSpinning(_ tool: String, _ args: [String], environment: [String: String]? = nil, input: Data? = nil) -> (status: Int32, output: String) {
        let box = DoctorBox<(status: Int32, output: String)>()
        let lock = NSLock()
        DispatchQueue.global().async {
            let r = self.run(tool, args, environment: environment, input: input)
            lock.lock(); box.value = r; lock.unlock()
        }
        while true {
            lock.lock(); let r = box.value; lock.unlock()
            if let r { return r }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    // MARK: Pictures (ImageIO)

    func checkPictures() {
        #if canImport(AppKit) && canImport(AVFoundation)
        ImageDecoders.register()
        for (type, name) in [("public.jpeg", "JPEG"), ("public.heic", "HEIC")] {
            guard let data = SelfTest.testPicture(type: type) else {
                line(type == "public.jpeg" ? .fail : .info, "pictures", "ImageIO cannot write \(name) here")
                continue
            }
            do {
                let t = Date()
                let image = try MediaLoader.decode(data, ext: name == "JPEG" ? "jpg" : "heic").frames[0]
                // Left half red, right half blue, as drawn.
                let left = image.pixels[(image.height / 2) * image.width + image.width / 4]
                let right = image.pixels[(image.height / 2) * image.width + image.width * 3 / 4]
                let ok = image.width == 640 && image.height == 480 && left >> 24 > 200 && (left >> 8) & 0xFF < 60 && (right >> 8) & 0xFF > 200 && right >> 24 < 60
                line(ok ? .ok : .fail, "pictures", "\(name) \(data.count / 1024) KB decoded through ImageIO in \(ms(since: t)): \(image.width)x\(image.height), colours \(ok ? "right" : String(format: "WRONG (%08x, %08x)", left, right))")
            } catch {
                line(.fail, "pictures", "\(name) decode: \(error)")
            }
        }
        #else
        line(.info, "pictures", "ImageIO is macOS only; PNG, GIF and QOI decode everywhere")
        #endif
    }

    #if canImport(AppKit) && canImport(AVFoundation)
    /// 640x480: red left half, blue right half, a white disc in the middle.
    static func testPicture(type: String) -> Data? {
        guard let ctx = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 480))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.95, alpha: 1))
        ctx.fill(CGRect(x: 320, y: 0, width: 320, height: 480))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 280, y: 200, width: 80, height: 80))
        guard let image = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// 24 frames of 320x240 H.264 at 12 frames/s, the colour sweeping.
    static func testVideo(_ url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MediaError.unreadable }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<24 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                throw MediaError.unreadable
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<240 {
                for x in 0..<320 {
                    let p = base + y * row + x * 4
                    p[0] = UInt8((x + i * 10) & 0xFF); p[1] = UInt8(y); p[2] = UInt8(i * 10); p[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: 12))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw writer.error ?? MediaError.unreadable }
    }
    #endif

    /// A dropped picture and video, as the Boards tab sends them, to the
    /// self-test's virtual board (which decodes JPEG like firmware 0.2+).
    func checkMedia(_ engine: GlanceEngine, board id: String, dir: URL) {
        #if canImport(AppKit) && canImport(AVFoundation)
        let control = engine.control!
        let photo = dir.appendingPathComponent("photo.jpg")
        guard let data = SelfTest.testPicture(type: "public.jpeg"), (try? data.write(to: photo)) != nil else {
            line(.fail, "media", "cannot write a test JPEG")
            return
        }
        let before = engine.board(id)?.link.jpegBytes ?? 0
        do {
            try MediaSender.showPicture(photo, board: id, look: .colour, theme: .neon, control: control)
            let arrived = waitUntil(4) { (engine.board(id)?.link.jpegBytes ?? 0) > before }
            let kb = Double((engine.board(id)?.link.jpegBytes ?? 0) - before) / 1024
            line(arrived ? .ok : .fail, "media", arrived ? String(format: "dropped photo shown in colour: %.1f KB went as JPEG", kb)
                 : "dropped photo shown, but no JPEG reached the board (\(engine.board(id)?.link.framesSent ?? 0) frames)")
            try MediaSender.showPicture(photo, board: id, look: .holo, theme: .neon, control: control)
            line(.ok, "media", "dropped photo shown in holo (the theme's colours)")
        } catch {
            line(.fail, "media", "dropped photo: \(error)")
        }

        let video = dir.appendingPathComponent("clip.mp4")
        do {
            let t = Date()
            try SelfTest.testVideo(video)
            let written = ms(since: t)
            let playback = VideoPlayback(url: video, board: id, control: control) { _ in }
            let started = Date()
            let error = playback.run()
            let status = control.handleMedia(HTTPRequest(method: "GET", path: "/v1/boards/\(id)/video")).flatMap { try? JSONValue.parse($0.body) }
            let frames = status?["frames"]?.int ?? 0
            line(error == nil && frames >= 6 ? .ok : .fail, "media",
                 "video (AVAssetWriter wrote 24 frames in \(written); AVAssetReader played them in \(ms(since: started))): \(frames) frames reached the canvas, link \(status?["linkFPS"]?.double.map { String(format: "%.0f", $0) } ?? "?") fps\(error.map { ", error: \($0)" } ?? "")")
            _ = control.handleMedia(HTTPRequest(method: "DELETE", path: "/v1/boards/\(id)/video"))
        } catch {
            line(.fail, "media", "test video: \(error)")
        }
        #else
        line(.info, "media", "dropping pictures and videos on a board is in the Mac app")
        #endif
    }

    // MARK: Desk actions (AppleScript)

    func checkDesk() {
        #if os(macOS)
        let platform = MacDeskPlatform()
        // Text and key names go to osascript as argv after "--": they must arrive as one item.
        let argv = HostProcess.runBlocking(HostCommand("/usr/bin/osascript", ["-e", "on run argv", "-e", "return ((count of argv) as text) & \":\" & (item 1 of argv)", "-e", "end run", "--", "a \"b\" c"]), timeout: 10)
        line(argv.output.trimmingCharacters(in: .whitespacesAndNewlines) == "1:a \"b\" c" ? .ok : .fail, "desk",
             "osascript argv after --: \(argv.output.trimmingCharacters(in: .whitespacesAndNewlines))\(argv.error.isEmpty ? "" : " (\(argv.error.trimmingCharacters(in: .whitespacesAndNewlines)))")")
        func probe() -> (volume: Int?, muted: Bool?, raw: String) {
            guard let command = platform.probeCommand(.volume) else { return (nil, nil, "no probe") }
            let r = HostProcess.runBlocking(command, timeout: 10)
            let fields = Dictionary(r.output.split(separator: ",").compactMap { part -> (String, String)? in
                let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                return kv.count == 2 ? (kv[0], kv[1]) : nil
            }, uniquingKeysWith: { a, _ in a })
            return (fields["output volume"].flatMap { Int($0) }, fields["output muted"].map { $0 == "true" }, r.succeeded ? r.output.trimmingCharacters(in: .whitespacesAndNewlines) : r.error)
        }
        let start = probe()
        let reading = platform.readProbe(.volume, HostProcess.runBlocking(platform.probeCommand(.volume)!, timeout: 10))
        line(reading != nil ? .ok : .warn, "desk", "volume probe: \(start.raw) -> key shows \(reading?.value ?? "nothing")")
        guard live else {
            line(.info, "desk", "volume, mute, open and key press not tried (pass --doctor-live)")
            return
        }
        if let v = start.volume {
            _ = HostProcess.runBlocking((try? platform.media(.volumeDown).get())!, timeout: 10)
            let down = probe().volume
            _ = HostProcess.runBlocking(HostCommand("/usr/bin/osascript", ["-e", "set volume output volume \(v)"]), timeout: 10)
            let back = probe().volume
            line(down != nil && (down! < v || v == 0) && back == v ? .ok : .fail, "desk", "volume down key: \(v)% -> \(down.map { "\($0)%" } ?? "?") -> put back \(back.map { "\($0)%" } ?? "?")")
        } else {
            line(.warn, "desk", "no output volume to change (no audio device?): \(start.raw)")
        }
        if let m = start.muted {
            _ = HostProcess.runBlocking((try? platform.media(.mute).get())!, timeout: 10)
            let flipped = probe().muted
            _ = HostProcess.runBlocking((try? platform.media(.mute).get())!, timeout: 10)
            let back = probe().muted
            line(flipped == !m && back == m ? .ok : .fail, "desk", "mute key: \(m) -> \(flipped.map(String.init) ?? "?") -> \(back.map(String.init) ?? "?")")
        }
        // Opening an app and a file, as deck keys do; both quit again.
        for (label, command, process) in [("app Calculator", try? platform.app("Calculator").get(), "Calculator"),
                                          ("a .txt file", try? platform.open(writeNote()).get(), "TextEdit")] {
            guard let command else { continue }
            let wasRunning = pgrep(process)
            let r = HostProcess.runBlocking(command, timeout: 15)
            let up = waitUntil(10) { pgrep(process) }
            if !wasRunning { _ = HostProcess.runBlocking(HostCommand("/usr/bin/osascript", ["-e", "tell application \"\(process)\" to quit saving no"]), timeout: 10) }
            line(r.succeeded && up ? .ok : .fail, "desk", "open \(label): \(r.succeeded ? "ok" : r.error.trimmingCharacters(in: .whitespacesAndNewlines)), \(process) \(up ? "started" : "did NOT start")")
        }
        // A key press needs the Accessibility permission for whatever runs Glance.
        if let esc = try? platform.keystroke(KeyChord(modifiers: [], key: "esc")).get() {
            let r = HostProcess.runBlocking(esc, timeout: 10)
            let why = r.error.trimmingCharacters(in: .whitespacesAndNewlines)
            line(r.succeeded ? .ok : .warn, "desk", r.succeeded ? "key press (esc) sent through System Events" : "key press refused: \(why) (allow Glance under Privacy & Security > Accessibility)")
        }
        #else
        line(.info, "desk", "AppleScript desk actions are macOS only")
        #endif
    }

    private func writeNote() -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("glance-doctor-note.txt")
        try? Data("Opened by Glance --doctor-live.\n".utf8).write(to: url)
        return url.path
    }

    func pgrep(_ process: String) -> Bool {
        run("/usr/bin/pgrep", ["-x", process]).status == 0
    }

    // MARK: Now playing

    func checkNowPlaying() {
        #if os(macOS)
        let before = ["Music", "Spotify"].filter(pgrep)
        let t = Date()
        let players = waitBlocking(timeout: 15) { await AppleScriptSource().players() }
        Thread.sleep(forTimeInterval: 1)
        let after = ["Music", "Spotify"].filter(pgrep)
        let launched = Set(after).subtracting(before)
        line(launched.isEmpty ? .ok : .fail, "playing",
             "now-playing poll in \(ms(since: t)): \(players.map { "\($0.count) player\($0.count == 1 ? "" : "s")" } ?? "no answer"); running before \(before.isEmpty ? "none" : before.joined(separator: ", ")), after \(after.isEmpty ? "none" : after.joined(separator: ", "))"
             + (launched.isEmpty ? " (no player launched)" : " - LAUNCHED \(launched.sorted().joined(separator: ", "))"))
        #else
        line(.info, "playing", "Music and Spotify are polled on macOS only (MPRIS here)")
        #endif
    }

    private func waitBlocking<T: Sendable>(timeout: Double, _ body: @escaping @Sendable () async -> T) -> T? {
        let box = DoctorBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await body()
            done.signal()
        }
        return done.wait(timeout: .now() + timeout) == .timedOut ? nil : box.value
    }

    // MARK: Wi-Fi boards

    /// Before the engine starts: Wi-Fi on a free port, and stand-in boards
    /// (the firmware's model on the real wireless code) paired with it. One
    /// finds the host by a query to 127.0.0.1; with `--doctor-live` the
    /// host listens on every interface and a second one uses broadcast.
    func prepareWireless(config: URL, dir: URL, log: LockedLines) -> [(WirelessStandIn, String)] {
        guard let port = WirelessStandIn.freePort() else {
            line(.warn, "wifi", "no free port for the listener")
            return []
        }
        let bind = live ? "0.0.0.0" : "127.0.0.1"
        let json = #"{"version": 1, "wireless": {"enabled": true, "port": \#(port), "bind": "\#(bind)"}}"#
        try? Data(json.utf8).write(to: config)
        var out: [(WirelessStandIn, String)] = []
        let keys = dir.appendingPathComponent("wireless-keys.json")
        let variants: [([UInt8], [String], String)] = [([0x24, 0x0a, 0xc4, 0xd0, 0xc7, 0x01], ["127.0.0.1"], "query to 127.0.0.1")]
            + (live ? [([0x24, 0x0a, 0xc4, 0xd0, 0xc7, 0x02], ["255.255.255.255"], "broadcast")] : [])
        for (uid, targets, how) in variants {
            do {
                let board = try WirelessStandIn(uid: uid, ssid: "Doctor", dir: dir.appendingPathComponent("wifi"), keysFile: keys, port: port, targets: targets,
                                                log: { log.append("wifi stand-in: \($0)") })
                out.append((board, how))
            } catch {
                line(.fail, "wifi", "stand-in board: \(error)")
            }
        }
        return out
    }

    func checkWireless(_ engine: GlanceEngine, standIns: [(WirelessStandIn, String)], log: LockedLines) {
        guard !standIns.isEmpty else { return }
        _ = waitUntil(5) { engine.wirelessHostStatus.running }
        let host = engine.wirelessHostStatus
        line(host.running ? .ok : .fail, "wifi", host.running ? "listener on \(host.bind) port \(host.port.map(String.init) ?? "?") (UDP discovery and TCP), \(host.pairedBoards.count) paired"
             : "listener did not start: \(host.error ?? "unknown")")
        guard host.running else { return }
        for (board, how) in standIns {
            let t = Date()
            board.start()
            let live = waitUntil(15) { engine.board(board.id)?.status == .live }
            var wireless = false
            if case .wireless? = engine.board(board.id)?.kind { wireless = true }
            if live {
                Thread.sleep(forTimeInterval: 1.5)
                let link = engine.board(board.id)?.link ?? LinkStatistics()
                let info = engine.wirelessInfo(board.id)
                line(wireless && link.framesSent > 0 ? .ok : .fail, "wifi",
                     "board found by \(how) and live over Wi-Fi in \(ms(since: t)): \(link.framesSent) frames, \(link.bytesSent / 1024) KB encrypted, link \(info?.link.rawValue ?? "?"), key \(info?.keyMatches == true ? "matches" : "unknown")")
            } else {
                line(how == "broadcast" ? .warn : .fail, "wifi", "board using \(how) did not connect within 15 s (status \(engine.board(board.id)?.status.label ?? "never seen"))"
                     + (how == "broadcast" ? "; a broadcast from this Mac may not come back to it, so this proves nothing about boards on the network" : ""))
                dumpLog(log)
            }
            board.stop()
        }
        let s = engine.wirelessHostStatus.stats
        line(.info, "wifi", "listener saw \(s.queries) discovery queries, \(s.offers) offers, \(s.handshakes) handshakes, \(s.failedHandshakes) failed, \(s.refused) refused")
    }
}

private final class DoctorBox<T>: @unchecked Sendable {
    var value: T?
}
