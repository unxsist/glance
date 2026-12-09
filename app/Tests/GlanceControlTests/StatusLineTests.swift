import Foundation
import XCTest

@testable import GlanceControl

/// `glancectl statusline`: what it reads from Claude Code's JSON, that the
/// user's own status line still prints, the throttle, and the installer.
/// Everything runs in a scratch folder; no engine and no real settings file.
final class StatusLineTests: XCTestCase {
    var dir: URL!
    let exe = "/Applications/Glance.app/Contents/MacOS/glancectl"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-statusline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    // The sample from Claude Code's status-line documentation, trimmed.
    static let documented = """
        {"session_id":"abc","model":{"id":"claude-opus-5-5","display_name":"Opus"},
         "context_window":{"used_percentage":8},
         "cost":{"total_cost_usd":0.42},
         "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1796780000},
                        "seven_day":{"used_percentage":41.2,"resets_at":1797200000}}}
        """

    func payload(_ text: String = StatusLineTests.documented) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }

    func payload(five: Double? = 23.5, week: Double? = 41.2, session: String = "abc") -> Data {
        var windows: [String] = []
        if let five { windows.append(#""five_hour":{"used_percentage":\#(five),"resets_at":1796780000}"#) }
        if let week { windows.append(#""seven_day":{"used_percentage":\#(week),"resets_at":1797200000}"#) }
        return Data(#"{"session_id":"\#(session)","model":{"display_name":"Opus"},"rate_limits":{\#(windows.joined(separator: ","))}}"#.utf8)
    }

    // MARK: Parsing

    func testBothWindowsContextAndCost() throws {
        let at = Date(timeIntervalSince1970: 1_796_770_000.25)
        let report = try XCTUnwrap(StatusLine.report(payload(), at: at))
        XCTAssertEqual(report["agent"]?.string, "claude")
        XCTAssertEqual(report["session"]?.string, "abc")
        XCTAssertEqual(report["event"]?.string, "update")
        XCTAssertEqual(report["at"]?.double, 1_796_770_000.25)
        XCTAssertEqual(report["contextPercent"]?.double, 8)
        XCTAssertEqual(report["cost"]?.double, 0.42)
        let limits = try XCTUnwrap(report["limits"]?.array)
        XCTAssertEqual(limits.count, 2)
        XCTAssertEqual(limits[0]["name"]?.string, "five_hour")
        XCTAssertEqual(limits[0]["usedPercent"]?.double, 23.5)
        XCTAssertEqual(limits[0]["resetsAt"]?.double, 1_796_780_000)
        XCTAssertEqual(limits[0]["windowMinutes"]?.double, 300)
        XCTAssertEqual(limits[1]["name"]?.string, "seven_day")
        XCTAssertEqual(limits[1]["usedPercent"]?.double, 41.2)
        XCTAssertEqual(limits[1]["windowMinutes"]?.double, 10_080)
        // Nothing from the payload that says who or where: no cwd, no transcript path.
        XCTAssertEqual(Set(report.object?.keys.map { $0 } ?? []), ["agent", "session", "event", "at", "machine", "limits", "contextPercent", "cost"])
    }

    func testOneWindowOnly() throws {
        let limits = StatusLine.limits(try payload(#"{"session_id":"abc","rate_limits":{"seven_day":{"used_percentage":100,"resets_at":1797200000}}}"#))
        XCTAssertEqual(limits.count, 1)
        XCTAssertEqual(limits[0]["name"]?.string, "seven_day")
        XCTAssertEqual(limits[0]["usedPercent"]?.double, 100)
    }

    func testNoRateLimitsSendsAnEmptyList() throws {
        // An API-key user, or a session before its first answer: nothing to
        // show, and `limits: []` marks the report as one that makes no row.
        let report = try XCTUnwrap(StatusLine.report(payload(#"{"session_id":"abc","context_window":{"used_percentage":null}}"#), at: Date()))
        XCTAssertEqual(report["limits"], .array([]))
        XCTAssertNil(report["contextPercent"])
        XCTAssertNil(report["cost"])
    }

    func testAResetInThePastAWindowWithoutOneAndJunk() throws {
        let past = StatusLine.limits(try payload(#"{"session_id":"abc","rate_limits":{"five_hour":{"used_percentage":64,"resets_at":1000}}}"#))
        XCTAssertEqual(past[0]["resetsAt"]?.double, 1000, "kept: the page shows it as reset")
        let bare = StatusLine.limits(try payload(#"{"session_id":"abc","rate_limits":{"five_hour":{"used_percentage":3}}}"#))
        XCTAssertNil(bare[0]["resetsAt"])
        XCTAssertTrue(StatusLine.limits(try payload(#"{"session_id":"abc","rate_limits":{"five_hour":{"used_percentage":"lots"},"seven_day":7}}"#)).isEmpty)
        XCTAssertNil(StatusLine.report(try payload(#"{"rate_limits":{}}"#), at: Date()), "no session id: nothing to report")
    }

    func testItsOwnLine() throws {
        XCTAssertEqual(StatusLine.ownLine(try payload()), "Opus · ctx 8% · 5h 24% · week 41%")
        XCTAssertEqual(StatusLine.ownLine(try payload(#"{"model":{"display_name":"Sonnet"}}"#)), "Sonnet")
        XCTAssertEqual(StatusLine.ownLine(try payload("{}")), "Glance")
    }

    // MARK: Running

    struct NotSetUp: Error {}

    final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var reports: [JSONValue] = []
        func add(_ r: JSONValue) { lock.lock(); reports.append(r); lock.unlock() }
        var all: [JSONValue] { lock.lock(); defer { lock.unlock() }; return reports }
    }

    /// A status line whose reports land in `sent` instead of an engine.
    func line(chain: String? = nil, sent: Sent, clock: @escaping () -> Date = { Date() }) -> StatusLine {
        #if os(Windows)
        // Git Bash finds cat and the rest through the real PATH.
        let environment = ProcessInfo.processInfo.environment
        #else
        let environment = ["PATH": "/usr/bin:/bin"]
        #endif
        let line = StatusLine(chain: chain, environment: environment, connect: { ControlClient(host: "127.0.0.1", port: 9, token: "x", timeout: 1) })
        line.stateDirectory = dir.appendingPathComponent("state")
        line.now = clock
        line.send = { _, report, _ in
            sent.add(report)
            return ["status": "limits"]
        }
        return line
    }

    func testTheChainedCommandPrintsUnchangedWithNoEngine() throws {
        // Glance not set up at all: no token.
        let missing = StatusLine(chain: "printf hi", environment: ["PATH": "/usr/bin:/bin"], connect: { throw NotSetUp() })
        missing.stateDirectory = dir.appendingPathComponent("state")
        let a = missing.run(input: Data(Self.documented.utf8))
        XCTAssertEqual(String(decoding: a.stdout, as: UTF8.self), "hi")
        XCTAssertEqual(a.status, 0)
        XCTAssertEqual(a.outcome, "skipped: Glance is not set up")

        // Set up, but nothing listens there.
        let down = StatusLine(chain: "printf hi", environment: ["PATH": "/usr/bin:/bin"], connect: { ControlClient(host: "127.0.0.1", port: 9, token: "x", timeout: 1) })
        down.stateDirectory = dir.appendingPathComponent("state")
        let started = Date()
        let b = down.run(input: Data(Self.documented.utf8))
        XCTAssertEqual(String(decoding: b.stdout, as: UTF8.self), "hi")
        XCTAssertEqual(b.status, 0)
        XCTAssertTrue(b.outcome.hasPrefix("engine unreachable"), b.outcome)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testTheChainedCommandGetsTheSameInputAndItsStatusComesBack() throws {
        let sent = Sent()
        // Its stdin is the JSON; bytes that are not text come through untouched.
        let echo = line(chain: "cat; printf '\\033[32m\\377ok'", sent: sent).run(input: Data(Self.documented.utf8))
        XCTAssertEqual(echo.stdout, Data(Self.documented.utf8) + Data([0x1B] + Array("[32m".utf8) + [0xFF] + Array("ok".utf8)))
        XCTAssertEqual(echo.outcome, "reported: limits")
        XCTAssertEqual(sent.all.count, 1)
        // A command that fails still fails, as it did before it was chained.
        let failing = line(chain: "echo partial; exit 7", sent: sent).run(input: payload(session: "other"))
        XCTAssertEqual(String(decoding: failing.stdout, as: UTF8.self), "partial\n")
        XCTAssertEqual(failing.status, 7)
        // One that never reads its input does not hang us, however much there is.
        var big = Self.documented
        big.removeLast()
        big += #","padding":""# + String(repeating: "x", count: 400_000) + "\"}"
        XCTAssertEqual(String(decoding: line(chain: "printf done", sent: sent).run(input: Data(big.utf8)).stdout, as: UTF8.self), "done")
    }

    func testWithoutAChainItPrintsItsOwnLine() {
        let sent = Sent()
        let result = line(sent: sent).run(input: Data(Self.documented.utf8))
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "Opus · ctx 8% · 5h 24% · week 41%\n")
        XCTAssertEqual(result.status, 0)
        // Input that is not JSON: nothing printed, nothing sent, no failure.
        let junk = line(sent: Sent()).run(input: Data("not json".utf8))
        XCTAssertEqual(junk.stdout, Data())
        XCTAssertEqual(junk.status, 0)
        XCTAssertEqual(junk.outcome, "ignored: input is not a JSON object")
    }

    func testAtMostOneReportEveryFiveSecondsUnlessANumberChanged() {
        let sent = Sent()
        var time = Date(timeIntervalSince1970: 1_796_770_000)
        let line = line(sent: sent, clock: { time })
        XCTAssertEqual(line.run(input: payload()).outcome, "reported: limits")
        time += 1
        XCTAssertEqual(line.run(input: payload()).outcome, "throttled")
        // The number moved: at once.
        time += 1
        XCTAssertEqual(line.run(input: payload(five: 24.1)).outcome, "reported: limits")
        time += 1
        XCTAssertEqual(line.run(input: payload(five: 24.1)).outcome, "throttled")
        // Another session has its own stamp.
        XCTAssertEqual(line.run(input: payload(five: 24.1, session: "other")).outcome, "reported: limits")
        // Five seconds on, the same numbers go out again.
        time += 5
        XCTAssertEqual(line.run(input: payload(five: 24.1)).outcome, "reported: limits")
        XCTAssertEqual(sent.all.count, 4)
        // GLANCE_HOOK_DISABLE turns the report off, not the line.
        let off = StatusLine(chain: "printf hi", environment: ["PATH": "/usr/bin:/bin", "GLANCE_HOOK_DISABLE": "1"], connect: { throw NotSetUp() })
        off.stateDirectory = dir.appendingPathComponent("state")
        let result = off.run(input: payload())
        XCTAssertEqual(result.outcome, "disabled")
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "hi")
    }

    func testStampsUseSafeNamesAndOldOnesAreCleared() throws {
        let sent = Sent()
        var time = Date(timeIntervalSince1970: 1_796_770_000)
        let line = line(sent: sent, clock: { time })
        XCTAssertEqual(line.stampURL("abc-123_x").lastPathComponent, "abc-123_x.stamp")
        let odd = line.stampURL("../../etc/passwd")
        XCTAssertEqual(odd.deletingLastPathComponent().path, line.stateDirectory.path)
        XCTAssertFalse(odd.lastPathComponent.contains("/"))
        _ = line.run(input: payload(session: "old"))
        time += 4 * 86_400
        _ = line.run(input: payload(session: "new"))
        let names = try FileManager.default.contentsOfDirectory(atPath: line.stateDirectory.path)
        XCTAssertEqual(names, ["new.stamp"])
    }

    // MARK: Installer

    func file(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    @discardableResult
    func apply(_ installer: StatusLineInstaller, remove: Bool = false) throws -> Bool {
        let change = try installer.plan(remove: remove)
        guard change.changed else { return false }
        try HookInstaller.apply([change])
        return true
    }

    func testInstallWithNoStatusLineAddsOursAndRemoveTakesItOut() throws {
        let path = file("settings.json")
        let original = "{\n  \"model\": \"opus\"\n}\n"
        try original.write(toFile: path, atomically: true, encoding: .utf8)
        let installer = StatusLineInstaller(executable: exe, target: path)
        XCTAssertEqual(try installer.state(), StatusLineInstaller.State.none)
        XCTAssertTrue(try apply(installer))
        let json = try OrderedJSON.parse(XCTUnwrap(read(path)))
        XCTAssertEqual(json["model"]?.string, "opus")
        XCTAssertEqual(json["statusLine"], .object([("type", .string("command")), ("command", .string(exe + " statusline"))]))
        XCTAssertNil(json["statusLine"]?["refreshInterval"], "a timer is the user's choice")
        XCTAssertEqual(try installer.state(), .ours)
        XCTAssertTrue(installer.isInstalled())
        // Twice: nothing to do.
        XCTAssertFalse(try apply(installer))
        XCTAssertTrue(try apply(installer, remove: true))
        XCTAssertEqual(read(path), original)
        XCTAssertFalse(try apply(installer, remove: true), "remove twice: nothing to do")
    }

    #if os(Windows)
    func testInstallIntoAMissingFile() throws {
        // Git Bash and PowerShell both run it: a path without quotes and
        // with forward slashes; one with a space and no 8.3 name is refused.
        let path = file("fresh/settings.json")
        let installer = StatusLineInstaller(executable: "C:\\Glance\\glancectl.exe", target: path)
        XCTAssertFalse(try installer.plan(remove: true).changed)
        XCTAssertTrue(try apply(installer))
        XCTAssertEqual(try OrderedJSON.parse(XCTUnwrap(read(path)))["statusLine"]?["command"]?.string, "C:/Glance/glancectl.exe statusline")
        XCTAssertEqual(try installer.state(), .ours)
        XCTAssertTrue(try apply(installer, remove: true))
        XCTAssertEqual(try OrderedJSON.parse(XCTUnwrap(read(path))), .object([]))
        XCTAssertThrowsError(try StatusLineInstaller(executable: "C:\\No Such Folder\\glancectl.exe", target: path).plan())
    }
    #else
    func testInstallIntoAMissingFile() throws {
        let path = file("fresh/settings.json")
        let installer = StatusLineInstaller(executable: "/opt/my tools/glancectl", target: path)
        XCTAssertFalse(try installer.plan(remove: true).changed)
        XCTAssertTrue(try apply(installer))
        XCTAssertEqual(try OrderedJSON.parse(XCTUnwrap(read(path)))["statusLine"]?["command"]?.string, "'/opt/my tools/glancectl' statusline")
        XCTAssertEqual(try installer.state(), .ours, "a quoted path is still ours")
        XCTAssertTrue(try apply(installer, remove: true))
        XCTAssertEqual(try OrderedJSON.parse(XCTUnwrap(read(path))), .object([]))
    }
    #endif

    // A file as a person keeps it: their own indentation, their own status line.
    static let withTheirs = """
        {
            "model": "opus",
            "statusLine": {
                "type": "command",
                "command": "jq -r '\\"[\\\\(.model.display_name)] \\\\(.context_window.used_percentage // 0)% context\\"'",
                "padding": 2,
                "refreshInterval": 10
            },
            "permissions": { "allow": ["Bash(npm test:*)"] }
        }

        """

    func testAnExistingStatusLineIsWrappedAndRemoveRestoresItByteForByte() throws {
        let path = file("settings.json")
        try Self.withTheirs.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let theirs = #"jq -r '"[\(.model.display_name)] \(.context_window.used_percentage // 0)% context"'"#
        let installer = StatusLineInstaller(executable: exe, target: path)
        XCTAssertEqual(try installer.state(), .other(theirs))
        XCTAssertFalse(installer.isInstalled())

        XCTAssertTrue(try apply(installer))
        let after = try XCTUnwrap(read(path))
        let json = try OrderedJSON.parse(after)
        XCTAssertEqual(try installer.state(), .chained(theirs))
        // Every other key of the setting stays, and so does the rest of the file.
        XCTAssertEqual(json["statusLine"]?["padding"], .number("2"))
        XCTAssertEqual(json["statusLine"]?["refreshInterval"], .number("10"))
        XCTAssertEqual(json["permissions"], try OrderedJSON.parse(Self.withTheirs)["permissions"])
        XCTAssertEqual(after.components(separatedBy: "\n").count, Self.withTheirs.components(separatedBy: "\n").count, "only the command line changed")
        // What the shell would run is our command with theirs as one argument.
        let command = try XCTUnwrap(json["statusLine"]?["command"]?.string)
        #if os(Windows)
        XCTAssertEqual(StatusLineInstaller.words(command), [exe, "statusline", "--chain-base64", Data(theirs.utf8).base64EncodedString()])
        #else
        XCTAssertEqual(StatusLineInstaller.words(command), [exe, "statusline", "--chain", theirs])
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        #endif
        XCTAssertEqual(read(path + ".glance-backup"), Self.withTheirs)

        // Twice changes nothing; a moved glancectl replaces ours and keeps theirs.
        XCTAssertFalse(try apply(installer))
        let moved = StatusLineInstaller(executable: "/usr/local/bin/glancectl", target: path)
        XCTAssertTrue(try apply(moved))
        XCTAssertEqual(try moved.state(), .chained(theirs))
        XCTAssertFalse(try XCTUnwrap(read(path)).contains(exe))

        XCTAssertTrue(try apply(moved, remove: true))
        XCTAssertEqual(read(path), Self.withTheirs, "byte for byte")
        XCTAssertFalse(try apply(moved, remove: true))
    }

    func testTheShellReallyRunsTheChainedCommand() throws {
        // The command the installer writes, run by sh with a stand-in for
        // glancectl that prints its arguments: the chain arrives whole.
        let fake = dir.appendingPathComponent("glancectl-fake")
        try "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let theirs = #"echo "it's $HOME" | sed 's/a/b/' # 100% & more"#
        let command = StatusLineInstaller(executable: fake.path, target: file("unused.json")).command(chain: theirs)
        let process = Process()
        #if os(Windows)
        // Through Git Bash, as Claude Code runs it there; the chain travels
        // as base64, which no shell changes.
        let bash = (ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:\\Program Files") + "\\Git\\bin\\bash.exe"
        guard FileManager.default.fileExists(atPath: bash) else { throw XCTSkip("needs Git for Windows' bash") }
        process.executableURL = URL(fileURLWithPath: bash)
        #else
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        #endif
        process.arguments = ["-c", command]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #if os(Windows)
        let encoded = Data(theirs.utf8).base64EncodedString()
        XCTAssertEqual(output, "statusline\n--chain-base64\n\(encoded)\n")
        XCTAssertEqual(StatusLineInstaller.words(command), [fake.path, "statusline", "--chain-base64", encoded])
        XCTAssertEqual(try StatusLineInstaller.state(of: .object([("statusLine", .object([("type", .string("command")), ("command", .string(command))]))]), path: "x"), .chained(theirs))
        #else
        XCTAssertEqual(output, "statusline\n--chain\n\(theirs)\n")
        XCTAssertEqual(StatusLineInstaller.words(command), [fake.path, "statusline", "--chain", theirs])
        #endif
    }

    func testAShortWindowsPathIsStillOurs() throws {
        // GetShortPathNameW names a folder with spaces like this; a `~`
        // inside a word is plain to sh and PowerShell.
        let theirs = "echo hi"
        let command = "C:/PROGRA~1/Glance/glancectl.exe statusline --chain-base64 " + Data(theirs.utf8).base64EncodedString()
        XCTAssertEqual(StatusLineInstaller.words(command)?.first, "C:/PROGRA~1/Glance/glancectl.exe")
        let setting = OrderedJSON.object([("statusLine", .object([("type", .string("command")), ("command", .string(command))]))])
        XCTAssertEqual(try StatusLineInstaller.state(of: setting, path: "x"), .chained(theirs))
        // At the start of a word, sh reads it as a home folder: not one of ours.
        XCTAssertNil(StatusLineInstaller.words("~/bin/glancectl statusline"))
    }

    func testFilesItCannotUnderstandAreRefused() throws {
        let path = file("settings.json")
        for text in ["[1, 2]", "\"text\"", "{ not json"] {
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try StatusLineInstaller(executable: exe, target: path).plan(), text)
            XCTAssertEqual(read(path), text)
        }
        // A status line that is not a command, or one of ours somebody rewrote.
        for setting in [#""statusLine": "~/bin/line.sh""#, #""statusLine": {"type": "static", "text": "hi"}"#, #""statusLine": {"type": "command", "command": "/x/glancectl statusline --verbose"}"#] {
            let text = "{\(setting)}"
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try StatusLineInstaller(executable: exe, target: path).plan(), setting)
            XCTAssertThrowsError(try StatusLineInstaller(executable: exe, target: path).plan(remove: true), setting)
            XCTAssertEqual(read(path), text)
        }
        // Somebody else's status line is left alone by remove.
        try Self.withTheirs.write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertFalse(try StatusLineInstaller(executable: exe, target: path).plan(remove: true).changed)
    }

    func testHooksAndStatusLineInstallIntoTheSameFileWithoutTreadingOnEachOther() throws {
        let path = file("settings.json")
        try Self.withTheirs.write(toFile: path, atomically: true, encoding: .utf8)
        let hooks = HookInstaller(agent: .claude, executable: exe, target: path)
        let line = StatusLineInstaller(executable: exe, target: path)
        try HookInstaller.apply(try hooks.plan().filter(\.changed))
        XCTAssertTrue(try apply(line))
        XCTAssertTrue(hooks.isInstalled())
        XCTAssertTrue(line.isInstalled())
        try HookInstaller.apply(try hooks.plan(remove: true).filter(\.changed))
        XCTAssertTrue(line.isInstalled(), "removing the hooks leaves the status line")
        XCTAssertTrue(try apply(line, remove: true))
        XCTAssertEqual(try OrderedJSON.parse(XCTUnwrap(read(path))), try OrderedJSON.parse(Self.withTheirs))
    }
}
