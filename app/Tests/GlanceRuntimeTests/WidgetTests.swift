import Foundation
import GlanceControl
import GlanceCore
import XCTest

@testable import GlanceRuntime

/// The widget runner with small inline scripts.
final class WidgetTests: XCTestCase {
    var dir: URL!
    var hosts: [WidgetHost] = []

    override func setUp() {
        dir = temporaryDirectory("glance-widgets")
    }

    override func tearDown() {
        for h in hosts { h.stop() }
        hosts = []
        try? FileManager.default.removeItem(at: dir)
    }

    func script(_ name: String, _ body: String, executable: Bool = false) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        return url
    }

    func host(_ url: URL, limits: WidgetLimits = WidgetLimits(), finder: InterpreterFinder = InterpreterFinder()) -> WidgetHost {
        var l = limits
        l.firstRetry = min(l.firstRetry, 0.3)
        let h = WidgetHost(url: url, queue: DispatchQueue(label: "test.widget"), finder: finder, limits: l,
                           environment: { WidgetEnvironment.variables(theme: .amber) })
        hosts.append(h)
        if ProcessInfo.processInfo.environment["GLANCE_TEST_LOG"] != nil { h.log = { print("LOG \($0)") } }
        h.start()
        return h
    }

    func text(_ h: WidgetHost) -> String { h.program.0?.json.serialized() ?? "" }

    func failure(_ h: WidgetHost) -> String? {
        if case .failed(let message, _) = h.state { return message }
        return nil
    }

    // MARK: Running

    func testSuccessfulRunShowsItsFrameAndWaits() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("ok.sh", #"""
            # glance: interval=30 title="Hello world"
            echo '[{"op":"clear","color":"ok"},{"op":"text","text":"'"$GLANCE_WIDTH"'x'"$GLANCE_HEIGHT $GLANCE_THEME $GLANCE_COLOR_ACCENT"'","x":4,"y":4}]'
            """#))
        XCTAssertTrue(eventually { h.program.0 != nil })
        XCTAssertTrue(text(h).contains("320x240 amber #ffa400"), text(h))
        XCTAssertEqual(h.title, "Hello world")
        XCTAssertTrue(eventually {
            if case .waiting = h.state { return true }
            return false
        }, "\(h.state)")
        XCTAssertEqual(h.snapshot.runs, 1)

        #endif

    }

    func testScriptThatExitsRunsAgainOnItsInterval() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("tick.sh", #"""
            # glance: interval=1
            echo '[{"op":"text","text":"run '"$GLANCE_RUN"'","x":4,"y":4}]'
            """#))
        XCTAssertTrue(eventually { self.text(h).contains("run 1") })
        XCTAssertTrue(eventually(timeout: 5) { self.text(h).contains("run 3") }, text(h))

        #endif

    }

    func testLongRunningScriptAnimates() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("anim.sh", #"""
            i=0
            while [ $i -lt 6 ]; do
              echo '[{"op":"text","text":"frame '$i'","x":4,"y":4}]'
              i=$((i+1)); sleep 0.1
            done
            sleep 30
            """#))
        XCTAssertTrue(eventually { self.text(h).contains("frame 5") }, text(h))
        XCTAssertGreaterThanOrEqual(h.snapshot.frames, 2)
        XCTAssertEqual(h.state, .running, "still running")

        #endif

    }

    func testTouchesArriveOnStdin() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("touch.sh", #"""
            echo '[{"op":"text","text":"ready","x":4,"y":4}]'
            while read -r line; do
              x=$(echo "$line" | sed 's/.*"x":\([0-9]*\).*/\1/')
              echo '[{"op":"text","text":"got '"$x"'","x":4,"y":4}]'
            done
            """#))
        XCTAssertTrue(eventually { self.text(h).contains("ready") })
        h.send(touch: ["type": "tap", "x": 42, "y": 17, "board": "b1"])
        XCTAssertTrue(eventually { self.text(h).contains("got") }, text(h))
        XCTAssertTrue(text(h).contains("got 42"), text(h))

        #endif

    }

    func testTapStartsAWaitingScriptWithTheTouch() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("tap.sh", #"""
            # glance: interval=600
            echo '[{"op":"text","text":"touch='"${GLANCE_TOUCH:+yes}"'","x":4,"y":4}]'
            """#))
        XCTAssertTrue(eventually { self.text(h).contains("touch=\"") })
        XCTAssertTrue(eventually { if case .waiting = h.state { return true }; return false })
        h.send(touch: ["type": "tap", "x": 1, "y": 2])
        XCTAssertTrue(eventually { h.snapshot.runs == 2 && self.text(h).contains("touch=yes") }, text(h))

        #endif

    }

    // MARK: Failures

    func testCrashShowsStderrAndBacksOff() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("crash.sh", "echo 'something went boom' >&2\nexit 3\n"))
        XCTAssertTrue(eventually { self.failure(h) == "Exited with status 3." && h.stderrTail.last == "something went boom" },
                      "\(h.state) \(h.stderrTail)")
        // Retries, with growing delays (0.3, 0.6, ...).
        XCTAssertTrue(eventually(timeout: 5) { h.snapshot.runs >= 3 }, "runs \(h.snapshot.runs)")
        if case .failed(_, let retry) = h.state { XCTAssertGreaterThan(retry.timeIntervalSinceNow, -1) }

        // The error page renders without trouble.
        let screen = WidgetScreen(host: h, boardID: "b")
        let canvas = Canvas(width: Display.width, height: Display.height)
        screen.draw(canvas, RenderContext(theme: .neon))
        XCTAssertEqual(screen.framesPerSecond, 1)

        #endif

    }

    func testBadOutputIsReported() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let notJSON = host(try script("text.sh", "echo hello there\n"))
        XCTAssertTrue(eventually { self.failure(notJSON)?.contains("not JSON") == true }, "\(notJSON.state)")
        let unknown = host(try script("unknown.sh", #"echo '[{"op":"teleport"}]'"# + "\n"))
        XCTAssertTrue(eventually { self.failure(unknown)?.contains("nothing to draw") == true }, "\(unknown.state)")
        let silent = host(try script("silent.sh", "true\n"))
        XCTAssertTrue(eventually { self.failure(silent) == WidgetError.noOutput.description }, "\(silent.state)")
        let reported = host(try script("reported.sh", #"echo '{"error":"gh is not signed in"}'"# + "\n"))
        XCTAssertTrue(eventually { self.failure(reported) == "gh is not signed in" }, "\(reported.state)")

        #endif

    }

    func testGoodFrameAfterBadLineRecovers() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("recover.sh", #"""
            echo 'oops'
            sleep 0.3
            echo '[{"op":"text","text":"fine","x":4,"y":4}]'
            sleep 30
            """#))
        XCTAssertTrue(eventually { self.failure(h) != nil })
        XCTAssertTrue(eventually { h.state == .running && self.text(h).contains("fine") }, "\(h.state)")

        #endif

    }

    func testTimeoutsKillTheScript() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("slow.sh", "# glance: timeout=1\nsleep 20\n"))
        XCTAssertTrue(eventually(timeout: 5) { self.failure(h)?.contains("No frame within 1 s") == true }, "\(h.state)")
        let stuck = host(try script("stuck.sh", "# glance: interval=10 timeout=1\necho '[{\"op\":\"background\"}]'\nsleep 20\n"))
        XCTAssertTrue(eventually(timeout: 5) { self.failure(stuck)?.contains("must exit") == true }, "\(stuck.state)")

        #endif

    }

    func testRunawayOutputIsStopped() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("flood.sh", #"yes '[{"op":"background"}]'"# + "\n"))
        XCTAssertTrue(eventually { self.failure(h)?.contains("frames per second") == true }, "\(h.state)")
        var limits = WidgetLimits()
        limits.maxLineBytes = 1000
        let long = host(try script("long.sh", #"head -c 5000 /dev/zero | tr '\0' 'a'; echo"# + "\n"), limits: limits)
        XCTAssertTrue(eventually { self.failure(long)?.contains("longer than") == true }, "\(long.state)")

        #endif

    }

    func testMissingInterpreterIsReadable() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("w.ts", "console.log('[]')\n"), finder: InterpreterFinder(searchPath: []))
        XCTAssertTrue(eventually { self.failure(h)?.contains("No JavaScript runtime found") == true }, "\(h.state)")
        let odd = host(try script("w.rb", "puts 1\n"), finder: InterpreterFinder(searchPath: []))
        XCTAssertTrue(eventually { self.failure(odd)?.contains("Don't know how to run .rb") == true }, "\(odd.state)")

        #endif

    }

    func testExecutableFilesRunDirectly() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let h = host(try script("direct", "#!/bin/sh\necho '[{\"op\":\"background\"}]'\n", executable: true))
        XCTAssertTrue(eventually { h.program.0 != nil }, "\(h.state)")

        #endif

    }

    // MARK: The folder

    /// Like the deck file and ssh's config: code that someone else could
    /// have written does not run as you.
    func testWidgetsOthersCouldWriteDoNotRun() throws {
        #if os(Windows)
        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")
        #else
        let manager = WidgetManager(folder: dir, pollInterval: 3600)
        let file = try script("shared.sh", #"echo '[{"op":"background"}]'; sleep 30"# + "\n")
        defer { manager.stop() }
        chmod(file.path, 0o666)
        manager.scanNow()
        XCTAssertEqual(manager.hosts.map(\.pageID), [], "a widget file others may write")
        chmod(file.path, 0o644)
        chmod(dir.path, 0o777)
        defer { chmod(dir.path, 0o755) }
        manager.scanNow()
        XCTAssertEqual(manager.hosts.map(\.pageID), [], "a widget folder others may write")
        chmod(dir.path, 0o1777)
        manager.scanNow()
        XCTAssertEqual(manager.hosts.map(\.pageID), ["widget:shared"], "the sticky bit keeps others from replacing the file")
        manager.stop()
        chmod(dir.path, 0o755)
        #endif
    }

    func testManagerHotReloadsAddsAndRemoves() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let manager = WidgetManager(folder: dir, pollInterval: 3600)
        let lists = Locked(0)
        manager.onListChanged = { lists.mutate { $0 += 1 } }
        let file = try script("live.sh", #"echo '[{"op":"text","text":"one","x":4,"y":4}]'; sleep 30"# + "\n")
        _ = try script("glance.ts", "// a helper, not a page\n")
        _ = try script("_private.sh", "exit 1\n")
        _ = try script("notes.md", "# notes\n")
        manager.start()
        manager.scanNow()
        defer { manager.stop() }
        XCTAssertEqual(manager.hosts.map(\.pageID), ["widget:live"])
        let h = try XCTUnwrap(manager.host(pageID: "widget:live"))
        XCTAssertTrue(eventually { self.text(h).contains("one") })

        // Edit: the running script is replaced.
        let edited = #"echo '[{"op":"text","text":"two","x":4,"y":4}]'; sleep 30"# + "\n"
        try edited.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        manager.scanNow()
        XCTAssertTrue(eventually { self.text(h).contains("two") }, text(h))

        // New file, removed file.
        _ = try script("second.py", "print('[{\"op\": \"background\"}]')\n")
        manager.scanNow()
        XCTAssertEqual(manager.hosts.map(\.pageID), ["widget:live", "widget:second"])
        try FileManager.default.removeItem(at: file)
        manager.scanNow()
        XCTAssertEqual(manager.hosts.map(\.pageID), ["widget:second"])
        XCTAssertGreaterThanOrEqual(lists.current, 3)

        #endif

    }

    /// The shipped TypeScript helper, run by whichever runtime is installed.
    func testTypeScriptHelperRuns() throws {
        #if os(Windows)
        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")
        #else
        let finder = InterpreterFinder()
        guard InterpreterFinder.javaScriptRuntimes.contains(where: { finder.find($0) != nil }) else {
            throw XCTSkip("no JavaScript runtime installed")
        }
        let helper = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../widgets/glance.ts").standardized
        try FileManager.default.copyItem(at: helper, to: dir.appendingPathComponent("glance.ts"))
        let h = host(try script("hello.ts", """
            // glance: interval=60 title="TS"
            import { draw, show, theme, type Command } from "./glance.ts";
            const page: Command[] = [draw.background(), draw.header("Hello"), draw.text(theme.accent, 10, 40, { font: "mono" })];
            show(page);
            """))
        XCTAssertTrue(eventually(timeout: 20) { h.program.0 != nil }, "\(h.state) \(h.stderrTail)")
        XCTAssertTrue(text(h).contains("#ffa400"), "the theme reached the script: \(text(h))")
        XCTAssertEqual(h.title, "TS")
        #endif
    }
}

/// Header parsing, config files and dimming: pure functions.
final class RuntimeUnitTests: XCTestCase {
    func testWidgetHeader() {
        var spec = WidgetSpec.parse("#!/usr/bin/env node\n// glance: interval=30 title=\"CI runs\" timeout=2m runtime=deno\nconsole.log(1)")
        XCTAssertEqual(spec.interval, 30)
        XCTAssertEqual(spec.title, "CI runs")
        XCTAssertEqual(spec.timeout, 120)
        XCTAssertEqual(spec.runtime, "deno")
        spec = WidgetSpec.parse("# glance: interval=5m\n")
        XCTAssertEqual(spec.interval, 300)
        spec = WidgetSpec.parse("/* glance: title='Clock' */\n")
        XCTAssertEqual(spec.title, "Clock")
        spec = WidgetSpec.parse("const s = 'glance: interval=3'\n")
        XCTAssertNil(spec.interval, "only in comments")
        XCTAssertEqual(WidgetSpec().effectiveInterval, WidgetSpec.defaultInterval)
    }

    func testWhichFilesAreWidgets() {
        func w(_ n: String, x: Bool = false) -> Bool { WidgetFiles.isWidget(URL(fileURLWithPath: "/w/" + n), isExecutable: x) }
        XCTAssertTrue(w("ci.ts"))
        XCTAssertTrue(w("clock.mjs"))
        XCTAssertTrue(w("disks.py"))
        XCTAssertTrue(w("tool", x: true))
        XCTAssertFalse(w("tool"))
        XCTAssertFalse(w("glance.ts"))
        XCTAssertFalse(w("types.d.ts"))
        XCTAssertFalse(w("_lib.ts"))
        XCTAssertFalse(w(".hidden.ts"))
        XCTAssertFalse(w("README.md", x: true))
    }

    func testConfigIsTolerantAndKeepsUnknownFields() throws {
        let text = """
            {"theme": "amber", "future": {"x": 1}, "boards": {"aabbccddeeff": {"name": "Left", "pages": ["clock", 3], "brightness": "nope", "color": "red"}},
             "virtualBoards": ["02676c000001", {"id": "02676c000002", "name": "Two"}], "control": {"port": "not a number", "lan": true},
             "night": {"start": "23:15", "end": "bad"}, "widgetFolder": "~/w"}
            """
        let config = GlanceConfig(json: try JSONValue.parse(text))
        XCTAssertEqual(config.theme, "amber")
        XCTAssertEqual(config.boards["aabbccddeeff"]?.name, "Left")
        XCTAssertEqual(config.boards["aabbccddeeff"]?.pages, ["clock"])
        XCTAssertEqual(config.boards["aabbccddeeff"]?.brightness, 1)
        XCTAssertEqual(config.virtualBoards, ["02676c000001", "02676c000002"])
        XCTAssertEqual(config.boards["02676c000002"]?.name, "Two")
        XCTAssertEqual(config.control.port, ControlConfig.defaultPort)
        XCTAssertTrue(config.control.lan)
        XCTAssertEqual(config.night.start, 23 * 60 + 15)
        XCTAssertEqual(config.night.end, 7 * 60)
        XCTAssertTrue(config.widgetFolderURL.path.hasSuffix("/w"))
        XCTAssertFalse(config.widgetFolderURL.path.contains("~"))

        // Unknown fields survive a round trip through the file.
        let url = temporaryDirectory().appendingPathComponent("sub/config.json")
        try config.write(to: url)
        let back = try GlanceConfig.load(from: url)
        XCTAssertEqual(back, config)
        XCTAssertEqual(back.extra["future"], ["x": 1])
        XCTAssertEqual(back.boards["aabbccddeeff"]?.extra["color"], "red")

        // Missing file: defaults. Broken file: an error.
        XCTAssertEqual(try GlanceConfig.load(from: url.appendingPathExtension("missing")), GlanceConfig())
        try "{ nope".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try GlanceConfig.load(from: url))
    }

    func testBrokenConfigIsKeptAside() throws {
        let dir = temporaryDirectory()
        let url = dir.appendingPathComponent("config.json")
        try "{ not json".write(to: url, atomically: true, encoding: .utf8)
        var o = testOptions(dir)
        o.configURL = url
        let e = GlanceEngine(options: o)
        e.saveNow()
        XCTAssertEqual(try String(contentsOf: url.appendingPathExtension("bad"), encoding: .utf8), "{ not json")
        XCTAssertNoThrow(try GlanceConfig.load(from: url))
    }

    func testNightWindowAndBacklight() {
        var night = NightSettings()
        night.start = 22 * 60
        night.end = 7 * 60
        night.level = 0.2
        XCTAssertTrue(night.contains(minute: 23 * 60))
        XCTAssertTrue(night.contains(minute: 3 * 60))
        XCTAssertFalse(night.contains(minute: 12 * 60))
        var s = BoardSettings()
        let sensor = LightSensorSettings()
        XCTAssertEqual(Backlight.level(settings: s, ambient: 0, minuteOfDay: 0, night: night, sensor: sensor), 255)
        s.nightDim = true
        XCTAssertEqual(Backlight.level(settings: s, ambient: nil, minuteOfDay: 0, night: night, sensor: sensor), 51)
        XCTAssertEqual(Backlight.level(settings: s, ambient: nil, minuteOfDay: 720, night: night, sensor: sensor), 255)
        s.nightDim = false
        s.autoDim = true
        XCTAssertEqual(Backlight.level(settings: s, ambient: 0, minuteOfDay: 720, night: night, sensor: sensor), UInt8((sensor.minimum * 255).rounded()))
        XCTAssertEqual(Backlight.level(settings: s, ambient: 1, minuteOfDay: 720, night: night, sensor: sensor), 255)
        s.brightness = 0
        XCTAssertEqual(Backlight.level(settings: s, ambient: 1, minuteOfDay: 720, night: night, sensor: sensor), 0)
        XCTAssertEqual(sensor.ambient(raw: sensor.dark), 0)
        XCTAssertEqual(sensor.ambient(raw: sensor.bright), 1)
    }
}
