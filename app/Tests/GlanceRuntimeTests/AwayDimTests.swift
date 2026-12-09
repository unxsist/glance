import Foundation
import GlanceCockpit
import GlanceScreens
import XCTest

@testable import GlanceRuntime

/// Dimming while the computer is locked or idle: the level rule, what the
/// host is asked and how its answer is read, and what a board is sent.
final class AwayDimTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?

    override func setUp() { dir = temporaryDirectory("glance-away") }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// Answers every command from `reply` and remembers what was asked.
    final class Runner: HostRunner, @unchecked Sendable {
        let asked = Locked<[HostCommand]>([])
        let reply: @Sendable (HostCommand) -> HostResult
        init(_ reply: @escaping @Sendable (HostCommand) -> HostResult) { self.reply = reply }
        func run(_ command: HostCommand, timeout: TimeInterval) async -> HostResult {
            asked.mutate { $0.append(command) }
            return reply(command)
        }
    }

    func testLockedDimsToTheNightLevelOrOffAndAWaitingRequestOverrides() {
        var settings = BoardSettings()
        let night = NightSettings(), sensor = LightSensorSettings()
        var away = AwaySettings()
        func level(_ presence: HostPresence, waiting: Bool = false, minute: Int = 12 * 60, ambient: Double? = nil) -> UInt8 {
            Backlight.level(settings: settings, ambient: ambient, minuteOfDay: minute, night: night, sensor: sensor,
                            presence: presence, away: away, waiting: waiting)
        }
        // Without the switch nothing changes.
        XCTAssertEqual(level(.locked), 255)
        XCTAssertEqual(level(.idle), 255)

        settings.awayDim = true
        XCTAssertEqual(level(.active), 255)
        XCTAssertEqual(level(.idle), 64, "the night level: a quarter")
        XCTAssertEqual(level(.locked), 64)
        XCTAssertEqual(level(.locked, waiting: true), 255, "a board that asks is lit")
        XCTAssertEqual(level(.idle, waiting: true), 255)

        away.locked = .off
        XCTAssertEqual(level(.locked), 0)
        XCTAssertEqual(level(.idle), 64, "idle only dims")
        XCTAssertEqual(level(.locked, waiting: true), 255)

        // It is one more factor: the others still hold, and the lowest wins.
        settings.brightness = 0.5
        away.locked = .dim
        XCTAssertEqual(level(.locked), 32)
        settings.brightness = 1
        settings.nightDim = true
        XCTAssertEqual(level(.locked, waiting: true, minute: 23 * 60), 64, "a request does not undo the night")
        settings.nightDim = false
        settings.autoDim = true
        XCTAssertEqual(level(.locked, ambient: 0), UInt8((sensor.minimum * 255).rounded()), "a dark room is darker than the night level")
        XCTAssertEqual(level(.locked, ambient: 1), 64)
    }

    func testWhatLogindIsAskedAndHowItsAnswerIsRead() async {
        XCTAssertEqual(HostPresenceProbe.loginctl(environment: ["XDG_SESSION_ID": "3"]),
                       HostCommand("loginctl", ["show-session", "3", "-p", "LockedHint", "-p", "IdleHint"]))
        // A service has no session of its own: the user's display session.
        XCTAssertEqual(HostPresenceProbe.loginctl(environment: [:]).arguments[1], "auto")
        XCTAssertEqual(HostPresenceProbe.loginctl(environment: ["XDG_SESSION_ID": ""]).arguments[1], "auto")

        XCTAssertEqual(HostPresenceProbe.parseLoginctl("IdleHint=no\nLockedHint=no\n"), .active)
        XCTAssertEqual(HostPresenceProbe.parseLoginctl("IdleHint=yes\nLockedHint=no\n"), .idle)
        XCTAssertEqual(HostPresenceProbe.parseLoginctl("IdleHint=no\nLockedHint=yes\n"), .locked)
        XCTAssertEqual(HostPresenceProbe.parseLoginctl("LockedHint=yes\nIdleHint=yes\n"), .locked, "locked says more")
        XCTAssertNil(HostPresenceProbe.parseLoginctl("Failed to get session: No session 'auto' known\n"))
        XCTAssertNil(HostPresenceProbe.parseLoginctl(""))

        let locked = Runner { _ in HostResult(status: 0, output: "IdleHint=no\nLockedHint=yes\n") }
        let presence = await HostPresenceProbe.read(runner: locked, mac: false, environment: ["XDG_SESSION_ID": "7"])
        XCTAssertEqual(presence, .locked)
        XCTAssertEqual(locked.asked.current.map(\.description), ["loginctl show-session 7 -p LockedHint -p IdleHint"])

        // No logind, an old one, a hang: nobody is dimmed on a guess.
        for result in [
            HostResult(status: 1, error: "Failed to get session"), HostResult(status: nil, launchError: "not found: loginctl"),
            HostResult(status: nil, timedOut: true), HostResult(status: 0, output: "nonsense"),
        ] {
            let runner = Runner { _ in result }
            let presence = await HostPresenceProbe.read(runner: runner, mac: false, environment: [:])
            XCTAssertEqual(presence, .active, "\(result)")
        }
    }

    /// Windows answers from the session itself: locked, else idle after ten minutes.
    func testTheWindowsAnswer() {
        XCTAssertEqual(HostPresenceProbe.windows(locked: 1, idleSeconds: 0), .locked)
        XCTAssertEqual(HostPresenceProbe.windows(locked: 1, idleSeconds: 9999), .locked, "locked says more")
        XCTAssertEqual(HostPresenceProbe.windows(locked: 0, idleSeconds: 599), .active)
        XCTAssertEqual(HostPresenceProbe.windows(locked: 0, idleSeconds: 600), .idle)
        XCTAssertEqual(HostPresenceProbe.windows(locked: -1, idleSeconds: 10), .active, "Windows not saying is active")
    }

    /// The macOS side reads `ioreg`. The sample text follows Apple's key
    /// names but was written by hand: it has not been compared with a Mac.
    func testTheMacAnswerIsReadFromTheRegistry() async {
        let unlocked = """
            +-o Root  <class IORegistryEntry, id 0x100000100, retain 31>
                {
                  "IOConsoleLocked" = No
                  "IOConsoleUsers" = ({"kCGSSessionOnConsoleKey"=Yes,"kCGSSessionUserNameKey"="sam","kCGSSessionLoginDoneKey"=Yes})
                }
            """
        let lockedRoot = unlocked.replacingOccurrences(of: "\"IOConsoleLocked\" = No", with: "\"IOConsoleLocked\" = Yes")
        let lockedUser = unlocked.replacingOccurrences(of: "\"kCGSSessionLoginDoneKey\"=Yes", with: "\"CGSSessionScreenIsLocked\"=Yes,\"kCGSSessionLoginDoneKey\"=Yes")
        XCTAssertFalse(HostPresenceProbe.parseIoregLocked(unlocked))
        XCTAssertTrue(HostPresenceProbe.parseIoregLocked(lockedRoot))
        XCTAssertTrue(HostPresenceProbe.parseIoregLocked(lockedUser))
        func hid(_ nanoseconds: String) -> String { "    | |   \"HIDIdleTime\" = \(nanoseconds)\n    | |   \"HIDParameters\" = {}\n" }
        XCTAssertEqual(HostPresenceProbe.parseIoregIdleSeconds(hid("4250000000")), 4.25)
        XCTAssertNil(HostPresenceProbe.parseIoregIdleSeconds("no such key"))

        func read(root: String, idle: String) async -> (HostPresence, [String]) {
            let runner = Runner { command in
                HostResult(status: 0, output: command.arguments.contains("Root") ? root : idle)
            }
            let presence = await HostPresenceProbe.read(runner: runner, mac: true, environment: [:])
            return (presence, runner.asked.current.map(\.description))
        }
        var (presence, asked) = await read(root: lockedRoot, idle: hid("1000000000"))
        XCTAssertEqual(presence, .locked)
        XCTAssertEqual(asked, ["/usr/sbin/ioreg -n Root -d1"], "locked: no need to ask more")
        (presence, asked) = await read(root: unlocked, idle: hid("900000000000"))
        XCTAssertEqual(presence, .idle, "fifteen minutes without input")
        XCTAssertEqual(asked, ["/usr/sbin/ioreg -n Root -d1", "/usr/sbin/ioreg -c IOHIDSystem -d 4"])
        (presence, _) = await read(root: unlocked, idle: hid("599000000000"))
        XCTAssertEqual(presence, .active, "under ten minutes")
        (presence, _) = await read(root: "", idle: "")
        XCTAssertEqual(presence, .active)
    }

    func testABoardDimsWhileTheScreenIsLockedAndLightsForARequest() throws {
        let presence = Locked(HostPresence.active)
        let asked = Locked(0)
        var options = testOptions(dir)
        options.presenceInterval = 0
        options.presenceProbe = {
            asked.mutate { $0 += 1 }
            return presence.current
        }
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        let id = e.addVirtualBoard()
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let board = try XCTUnwrap(e.virtualBoard(id))

        // Nobody asked for it: the host is not even probed.
        presence.mutate { $0 = .locked }
        Thread.sleep(forTimeInterval: 2.2)
        XCTAssertEqual(asked.current, 0)
        XCTAssertEqual(board.backlight, 255)

        e.setAwayDim(id, true)
        XCTAssertTrue(eventually { board.backlight == 64 }, "the night level while locked, got \(board.backlight)")
        XCTAssertTrue(eventually { (try? GlanceConfig.load(from: options.configURL!))?.boards[id]?.awayDim == true }, "saved")

        // Something needs an answer: the board is lit, locked or not.
        var waiting = AgentReport(agent: .claude, session: "a", event: .waiting)
        waiting.waitingFor = "approve in terminal"
        e.agents.report(waiting)
        XCTAssertTrue(eventually(timeout: 3) { board.backlight == 255 }, "lit for a request, got \(board.backlight)")
        e.agents.report(AgentReport(agent: .claude, session: "a", event: .tool))
        XCTAssertTrue(eventually(timeout: 3) { board.backlight == 64 }, "dim again once answered, got \(board.backlight)")

        // Off instead of dim, by setting.
        e.updateConfiguration { $0.away.locked = .off }
        XCTAssertTrue(eventually { board.backlight == 0 }, "off while locked, got \(board.backlight)")
        presence.mutate { $0 = .idle }
        XCTAssertTrue(eventually { board.backlight == 64 }, "idle only dims, got \(board.backlight)")

        // Back at the desk.
        presence.mutate { $0 = .active }
        XCTAssertTrue(eventually { board.backlight == 255 }, "full again, got \(board.backlight)")

        // Turned off while locked: the old answer is forgotten.
        presence.mutate { $0 = .locked }
        XCTAssertTrue(eventually { board.backlight == 0 })
        e.setAwayDim(id, false)
        XCTAssertTrue(eventually { board.backlight == 255 })
    }

    func testTheSettingsAreKeptAndLeftOutWhenDefault() throws {
        var config = GlanceConfig()
        config.boards["a1"] = BoardSettings()
        XCTAssertNil(config.json["boards"]?["a1"]?["awayDim"])
        XCTAssertNil(config.json["away"])
        config.boards["a1"]?.awayDim = true
        config.away.locked = .off
        XCTAssertEqual(config.json["away"]?["locked"]?.string, "off")
        let again = GlanceConfig(json: config.json)
        XCTAssertEqual(again.boards["a1"]?.awayDim, true)
        XCTAssertEqual(again.away.locked, .off)
        // A value this version does not know keeps the default.
        XCTAssertEqual(GlanceConfig(json: try ControlJSON.parse(Data(#"{"away": {"locked": "blink"}}"#.utf8))).away.locked, .dim)
    }
}
