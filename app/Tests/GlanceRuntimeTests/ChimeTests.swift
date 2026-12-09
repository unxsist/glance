import Foundation
import GlanceCockpit
import GlanceCore
import GlanceScreens
import XCTest

@testable import GlanceRuntime

/// The chime: which sound, which player, and when the engine plays one.
final class ChimeTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?

    override func setUp() { dir = temporaryDirectory("glance-chime") }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// Records what would be played; nothing makes a sound in a test.
    final class Runner: HostRunner, @unchecked Sendable {
        let played = Locked<[HostCommand]>([])
        func run(_ command: HostCommand, timeout: TimeInterval) async -> HostResult {
            played.mutate { $0.append(command) }
            return HostResult(status: 0)
        }
    }

    func testNeedsYouBeforeDoneAndNothingUnlessTurnedOn() {
        var settings = ChimeSettings()
        XCTAssertNil(Chime.sound(for: [.needsYou, .done, .failed], settings: settings), "off by default")
        settings.done = true
        XCTAssertNil(Chime.sound(for: [.needsYou], settings: settings))
        XCTAssertEqual(Chime.sound(for: [.needsYou, .done], settings: settings), .done)
        settings.needsYou = true
        XCTAssertEqual(Chime.sound(for: [.needsYou, .done], settings: settings), .needsYou)
        XCTAssertEqual(Chime.sound(for: [.done], settings: settings), .done)
        XCTAssertNil(Chime.sound(for: [.failed], settings: settings), "a failure has the LED, not a sound")
        XCTAssertNil(Chime.sound(for: [], settings: settings))
    }

    func testThePlayerIsTheSystemsOwn() {
        let file = URL(fileURLWithPath: "/opt/glance/Assets/sounds/done.wav")
        func linux(_ installed: [String]) -> String? {
            Chime.player(for: file, mac: false) { installed.contains($0) ? "/usr/bin/\($0)" : nil }?.description
        }
        XCTAssertEqual(linux(["aplay", "paplay", "pw-play"]), "/usr/bin/pw-play /opt/glance/Assets/sounds/done.wav")
        XCTAssertEqual(linux(["aplay", "paplay"]), "/usr/bin/paplay /opt/glance/Assets/sounds/done.wav")
        XCTAssertEqual(linux(["aplay"]), "/usr/bin/aplay -q /opt/glance/Assets/sounds/done.wav")
        XCTAssertNil(linux([]))
        XCTAssertEqual(Chime.player(for: file, mac: true) { _ in nil }?.description, "/usr/bin/afplay /opt/glance/Assets/sounds/done.wav")
        XCTAssertEqual(Chime.player(for: file, mac: false, windowsHelper: "glanced.exe") { _ in nil },
                       HostCommand("glanced.exe", ["desk-input", "play", file.path]), "Windows plays it itself")
    }

    /// The sounds are in the assets folder, short and quiet.
    func testTheSoundsAreShortQuietWaveFiles() throws {
        for chime in Chime.allCases {
            let url = try XCTUnwrap(chime.file(), "Assets/sounds/\(chime.rawValue).wav is missing: run scripts/build-sounds.py")
            let data = try Data(contentsOf: url)
            XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
            XCTAssertEqual(String(decoding: data[8..<12], as: UTF8.self), "WAVE")
            func le(_ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(data[at + $1]) << (8 * $1) } }
            // The canonical 44-byte header build-sounds.py writes.
            XCTAssertEqual(le(20, 2), 1, "PCM")
            XCTAssertEqual(le(22, 2), 1, "mono")
            XCTAssertEqual(le(34, 2), 16, "16 bit")
            let rate = le(24, 4), bytes = le(40, 4)
            let seconds = Double(bytes / 2) / Double(rate)
            XCTAssertGreaterThan(seconds, 0.2)
            XCTAssertLessThan(seconds, 1, "\(chime.rawValue) is \(seconds) s")
            var peak = 0
            for i in stride(from: 44, to: 44 + bytes - 1, by: 2) {
                peak = max(peak, abs(Int(Int16(truncatingIfNeeded: le(i, 2)))))
            }
            XCTAssertGreaterThan(peak, 3000, "not silence")
            XCTAssertLessThan(peak, 16_384, "never more than half of full scale")
        }
        XCTAssertNil(Chime.done.file(assets: dir), "no file, no sound")
    }

    func testTheEnginePlaysOneSoundAtATimeAndNoneAtNight() throws {
        let runner = Runner()
        let skipped = Locked(0.0)
        let started = ProcessInfo.processInfo.systemUptime
        // Noon; the night starts at 22:00.
        var noon = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        noon.hour = 12
        let date = Locked(try XCTUnwrap(Calendar.current.date(from: noon)))
        var options = testOptions(dir)
        options.clock = { ProcessInfo.processInfo.systemUptime - started + skipped.current }
        options.date = { date.current }
        options.chimeRunner = runner
        options.chimeFinder = { $0 == "pw-play" ? "/usr/bin/pw-play" : nil }
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        func played() -> [String] { runner.played.current.map { URL(fileURLWithPath: $0.arguments.last ?? "").lastPathComponent } }
        func report(_ session: String, _ event: AgentReport.Event, waitingFor: String? = nil) {
            var r = AgentReport(agent: .claude, session: session, event: event)
            r.waitingFor = waitingFor
            e.agents.report(r)
        }
        // Long enough for the engine to have seen the reports and played.
        func settle() { Thread.sleep(forTimeInterval: 0.4) }

        // Off unless turned on.
        report("a", .prompt)
        report("a", .waiting, waitingFor: "approve in terminal")
        report("a", .tool)
        report("a", .done)
        settle()
        XCTAssertEqual(played(), [])

        e.updateConfiguration {
            $0.chime.needsYou = true
            $0.chime.done = true
        }
        report("a", .prompt)
        settle()
        XCTAssertEqual(played(), [], "starting a run is no news")
        report("a", .waiting, waitingFor: "approve in terminal")
        XCTAssertTrue(eventually { played() == ["needs-you.wav"] }, "\(played())")
        #if os(macOS)
        XCTAssertEqual(runner.played.current.first?.executable, "/usr/bin/afplay")
        #elseif os(Windows)
        XCTAssertEqual(runner.played.current.first?.arguments.prefix(2), ["desk-input", "play"], "the engine's own player")
        #else
        XCTAssertEqual(runner.played.current.first?.executable, "/usr/bin/pw-play")
        #endif

        // Seconds later the run is done: too soon for another sound.
        report("a", .tool)
        report("a", .done)
        settle()
        XCTAssertEqual(played(), ["needs-you.wav"])

        // Ten seconds on, the next one is heard.
        skipped.mutate { $0 += 11 }
        report("b", .prompt)
        settle()
        report("b", .done)
        XCTAssertTrue(eventually { played() == ["needs-you.wav", "done.wav"] }, "\(played())")

        // An agent's own question counts as needing you.
        skipped.mutate { $0 += 11 }
        let id = e.addVirtualBoard()
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        _ = try e.control.ask(["prompt": "Deploy?", "options": ["Yes", "No"], "wait": false, "focus": false, "board": .string(id)])
        XCTAssertTrue(eventually { played().count == 3 }, "\(played())")
        XCTAssertEqual(played().last, "needs-you.wav")

        // At night the computer stays quiet.
        skipped.mutate { $0 += 11 }
        date.mutate { $0 = $0.addingTimeInterval(11 * 3600) }
        report("c", .prompt)
        report("c", .waiting, waitingFor: "approve in terminal")
        settle()
        XCTAssertEqual(played().count, 3, "23:00 is night")
    }

    func testTheSwitchesAreKeptAndLeftOutWhenOff() throws {
        var config = GlanceConfig()
        XCTAssertFalse(config.chime.needsYou)
        XCTAssertFalse(config.chime.done)
        XCTAssertNil(config.json["chime"])
        config.chime.needsYou = true
        XCTAssertEqual(config.json["chime"]?["needsYou"]?.bool, true)
        XCTAssertEqual(config.json["chime"]?["done"]?.bool, false)
        let again = GlanceConfig(json: config.json)
        XCTAssertEqual(again.chime, config.chime)
    }
}
