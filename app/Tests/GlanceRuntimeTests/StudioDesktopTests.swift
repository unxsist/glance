import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceScreens
import XCTest

@testable import GlanceRuntime

/// The studio commands the desktop app uses (StudioDesktop.swift): the API
/// over the socket, hook previews, pictures, the screen mirror, folders,
/// the command-line tools and the self-test. Everything runs in a temporary
/// folder; agent settings live in a throwaway home.
final class StudioDesktopTests: XCTestCase {
    static let token = "5747a2c0ffee0000000000000000000000000000000000000000000000000003"

    var dir: URL!
    var engine: GlanceEngine!
    var port: UInt16 = 0
    var board = ""
    var home: URL!

    override func setUp() {
        dir = temporaryDirectory("glance-studio-desktop")
        home = dir.appendingPathComponent("home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        StudioApp.hookEnvironment = ["HOME": home.path]
        StudioApp.hookPrograms = [.claude, .codex]
        StudioApp.firmwareFolder = nil
        Studio.cockpitConfig = CockpitConfig(directory: dir.appendingPathComponent("cockpit"))
        var o = testOptions(dir)
        o.controlServer = true
        o.controlPort = 0
        o.controlToken = StudioDesktopTests.token
        engine = GlanceEngine(options: o)
        engine.start()
        board = engine.addVirtualBoard(name: "Desk")
        XCTAssertTrue(eventually { self.engine.board(self.board)?.status == .live })
        let url = engine.controlServerStatus.url ?? ""
        port = UInt16(url.split(separator: ":").last.flatMap { Int($0) } ?? 0)
        XCTAssertGreaterThan(port, 0)
    }

    override func tearDown() {
        engine.stop()
        engine = nil
        StudioApp.hookEnvironment = nil
        StudioApp.hookPrograms = nil
        Studio.cockpitConfig = nil
        CommandLineTools.bundleFolder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        CommandLineTools.environment = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func socket() throws -> StudioSocket {
        let s = try StudioSocket(port: port)
        try s.authenticate(StudioDesktopTests.token)
        return s
    }

    func command(_ body: GlanceControl.JSONValue) throws -> GlanceControl.JSONValue {
        let reply = try HTTPClient(host: "127.0.0.1", port: port, timeout: 10)
            .send("POST", "/v1/studio/command", headers: ["Authorization": "Bearer \(StudioDesktopTests.token)", "Content-Type": "application/json"], body: body.data)
        return try GlanceControl.JSONValue.parse(reply.body)
    }

    var studio: Studio { engine.studio! }

    static func png(_ width: Int, _ height: Int, _ color: UInt32) -> String {
        PNG.encode(Bitmap(width: width, height: height, pixels: [UInt32](repeating: color, count: width * height))).base64EncodedString()
    }

    // MARK: The API over the socket

    func testTheSocketCarriesAPICallsWithTheEnginesOwnToken() throws {
        let s = try socket()
        let boards = s.call(["op": "api", "method": "GET", "path": "/v1/boards"])
        XCTAssertEqual(boards["ok"]?.bool, true, "\(boards)")
        XCTAssertEqual(boards["status"]?.int, 200)
        let list = boards["body"]?.array ?? boards["body"]?["boards"]?.array ?? []
        XCTAssertTrue(list.contains { $0["id"]?.string == board }, "\(boards)")

        let card = s.call(["op": "api", "method": "POST", "path": "/v1/notify", "body": ["title": "Hello", "body": "From the desktop"]])
        XCTAssertEqual(card["ok"]?.bool, true, "\(card)")

        let missing = s.call(["op": "api", "method": "GET", "path": "/v1/boards/nope/video"])
        XCTAssertEqual(missing["ok"]?.bool, false)
        XCTAssertEqual(missing["status"]?.int, 404, "\(missing)")
        XCTAssertNotNil(missing["error"]?.string)
    }

    func testOnlyAPIPathsGoThrough() throws {
        let s = try socket()
        for path in ["/studio/", "/v1/studio/state", "/v1/../studio/state", "v1/boards"] {
            let reply = s.call(["op": "api", "method": "GET", "path": .string(path)])
            XCTAssertEqual(reply["ok"]?.bool, false, path)
            XCTAssertEqual(reply["error"]?.string, "path must be a /v1/ API path", path)
        }
        XCTAssertEqual(s.call(["op": "api", "method": "TRACE", "path": "/v1/boards"])["ok"]?.bool, false)
        // Over HTTP the caller has the API itself.
        let http = try command(["op": "api", "method": "GET", "path": "/v1/boards"])
        XCTAssertEqual(http["ok"]?.bool, false)
        XCTAssertEqual(http["error"]?.string, "api is for the studio socket; call the API directly")
    }

    func testTheCallerKeepsItsOwnAddress() throws {
        // From this machine Wi-Fi setup is accepted (and fails on a virtual
        // board); from the LAN it is refused as the HTTP API refuses it.
        let body: GlanceControl.JSONValue = ["board": .string(board), "ssid": "Home", "password": "secret"]
        let local = studio.perform(["op": "api", "method": "POST", "path": "/v1/wireless/setup", "body": body], remote: "127.0.0.1")
        XCTAssertNotEqual(local["status"]?.int, 403, "\(local)")
        let lan = studio.perform(["op": "api", "method": "POST", "path": "/v1/wireless/setup", "body": body], remote: "192.168.1.20")
        XCTAssertEqual(lan["status"]?.int, 403, "\(lan)")
        let unknown = studio.perform(["op": "api", "method": "POST", "path": "/v1/wireless/setup", "body": body], remote: "")
        XCTAssertEqual(unknown["status"]?.int, 403, "an address nobody knows is not this machine")
    }

    func testBinaryBodiesAndAnswers() throws {
        let s = try socket()
        let pixels = Data([UInt8](repeating: 200, count: 4 * 4 * 4)).base64EncodedString()
        let frame = s.call(["op": "api", "method": "POST", "path": .string("/v1/boards/\(board)/video/frame"),
                            "query": ["w": 4, "h": 4, "format": "rgba", "focus": 1], "body64": .string(pixels)])
        XCTAssertEqual(frame["ok"]?.bool, true, "\(frame)")
        XCTAssertTrue(eventually { self.engine.board(self.board)?.page == AgentCanvasScreen.screenID })
        let shot = s.call(["op": "api", "method": "GET", "path": .string("/v1/boards/\(board)/screenshot"), "query": ["from": "board"]])
        XCTAssertEqual(shot["ok"]?.bool, true, "\(shot)")
        XCTAssertEqual(shot["contentType"]?.string, "image/png")
        let png = Data(base64Encoded: shot["base64"]?.string ?? "") ?? Data()
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    func testSlowCommandsDoNotHoldUpTheSocket() throws {
        let s = try socket()
        // The self-test runs off the read loop; a ping sent after it is answered.
        s.post(["op": "doctor", "id": 900])
        s.post(["op": "ping"])
        XCTAssertNotNil(s.nextJSON(type: "pong"))
        XCTAssertNotNil(s.nextJSON(type: "reply", timeout: 20))
    }

    // MARK: Hooks

    func testAHookIsPreviewedThenInstalledThenRemoved() throws {
        let plan = try command(["op": "hookPlan", "agent": "claude"])
        XCTAssertEqual(plan["ok"]?.bool, true, "\(plan)")
        let change = plan["changes"]?.array?.first
        XCTAssertEqual(change?["created"]?.bool, true)
        XCTAssertTrue(change?["path"]?.string?.replacingOccurrences(of: "\\", with: "/").hasSuffix(".claude/settings.json") == true, "\(plan)")
        XCTAssertTrue(change?["diff"]?.string?.contains("+") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/settings.json").path), "a plan writes nothing")

        let applied = try command(["op": "hookApply", "agent": "claude", "stamp": plan["stamp"]!])
        XCTAssertEqual(applied["ok"]?.bool, true, "\(applied)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/settings.json").path))
        let entry = studio.reportingState().array?.first { $0["kind"]?.string == "claude" }
        XCTAssertEqual(entry?["state"]?.string, "reporting")
        XCTAssertEqual(entry?["current"]?.bool, true)
        XCTAssertTrue(entry?["target"]?.string?.replacingOccurrences(of: "\\", with: "/").hasSuffix(".claude/settings.json") == true)

        XCTAssertEqual(try command(["op": "hookPlan", "agent": "claude"])["changes"]?.array?.count, 0, "up to date")
        let remove = try command(["op": "hookPlan", "agent": "claude", "remove": true])
        XCTAssertEqual(remove["changes"]?.array?.count, 1)
        // The file changes after the preview: the preview no longer holds.
        let settings = home.appendingPathComponent(".claude/settings.json")
        let text = try String(contentsOf: settings, encoding: .utf8)
        try text.replacingOccurrences(of: "{", with: "{\n  \"theme\": \"dark\",", options: [], range: text.range(of: "{")).write(to: settings, atomically: true, encoding: .utf8)
        let stale = try command(["op": "hookApply", "agent": "claude", "remove": true, "stamp": remove["stamp"]!])
        XCTAssertEqual(stale["ok"]?.bool, false)
        XCTAssertEqual(stale["error"]?.string, "the settings changed since this preview; look at the change again")
        let again = try command(["op": "hookPlan", "agent": "claude", "remove": true])
        XCTAssertEqual(try command(["op": "hookApply", "agent": "claude", "remove": true, "stamp": again["stamp"]!])["ok"]?.bool, true)
        let after = try String(contentsOf: settings, encoding: .utf8)
        XCTAssertTrue(after.contains("\"theme\": \"dark\""), "the user's own settings stay")
        XCTAssertFalse(after.contains("glancectl"))
        XCTAssertEqual(studio.reportingState().array?.first { $0["kind"]?.string == "claude" }?["state"]?.string, "silent")
        XCTAssertEqual(try command(["op": "hookPlan", "agent": "opencode"])["ok"]?.bool, false)
    }

    // MARK: Pictures and the mirror

    func testAPictureGoesToTheCanvasInColourOrHolo() throws {
        engine.setPages(board, ["clock", "agent-canvas"])
        XCTAssertTrue(eventually { self.engine.board(self.board)?.pages.first?.id == "clock" })
        engine.showPage(board, page: "clock")
        let colour = try command(["op": "picture", "board": .string(board), "look": "colour", "data": .string(Self.png(64, 48, 0xFF0000FF))])
        XCTAssertEqual(colour["ok"]?.bool, true, "\(colour)")
        XCTAssertTrue(eventually { self.engine.board(self.board)?.page == AgentCanvasScreen.screenID })
        XCTAssertTrue(eventually {
            guard let f = self.engine.frame(of: self.board) else { return false }
            return f.pixels[f.width * 120 + 160] >> 8 == 0xFF0000
        }, "the picture fills the screen in its own colours: \(String(engine.frame(of: board)?.pixels[320 * 120 + 160] ?? 0, radix: 16))")

        let holo = try command(["op": "picture", "board": .string(board), "look": "holo", "data": .string(Self.png(64, 48, 0xFF0000FF))])
        XCTAssertEqual(holo["ok"]?.bool, true, "\(holo)")
        XCTAssertTrue(eventually {
            guard let f = self.engine.frame(of: self.board) else { return false }
            return f.pixels[f.width * 120 + 160] >> 8 != 0xFF0000
        }, "holo is drawn in the theme's colours")

        XCTAssertEqual(try command(["op": "picture", "board": .string(board), "data": "bm90IGEgcGljdHVyZQ=="])["ok"]?.bool, false)
        XCTAssertEqual(try command(["op": "picture", "board": "nope", "data": .string(Self.png(4, 4, 0xFF))])["ok"]?.bool, false)
    }

    func testTheMirrorPageShowsFramesWhileABoardShowsIt() throws {
        XCTAssertTrue(engine.availablePages.contains { $0.id == DesktopMirror.pageID })
        let first = try command(["op": "mirrorFrame", "data": .string(Self.png(32, 24, 0x00FF00FF))])
        XCTAssertEqual(first["ok"]?.bool, true, "\(first)")
        XCTAssertEqual(first["wanted"]?.bool, false, "no board shows the page")

        engine.setPages(board, ["clock", DesktopMirror.pageID])
        XCTAssertTrue(eventually { self.engine.board(self.board)?.pages.contains { $0.id == DesktopMirror.pageID } == true })
        XCTAssertTrue(engine.showPage(board, page: DesktopMirror.pageID))
        XCTAssertEqual(try command(["op": "mirror", "look": "colour", "fps": 6])["ok"]?.bool, true)
        let frame = try command(["op": "mirrorFrame", "data": .string(Self.png(32, 24, 0x00FF00FF))])
        XCTAssertEqual(frame["wanted"]?.bool, true)
        XCTAssertTrue(eventually {
            guard let f = self.engine.frame(of: self.board) else { return false }
            return f.pixels[f.width * 120 + 160] >> 8 == 0x00FF00
        }, "\(String(engine.frame(of: board)?.pixels[320 * 120 + 160] ?? 0, radix: 16)) \(engine.board(board)?.page ?? "")")
        let state = studio.mirrorState()
        XCTAssertEqual(state["look"]?.string, "colour")
        XCTAssertEqual(state["fps"]?.int, 6)
        XCTAssertEqual(state["live"]?.bool, true)
        XCTAssertEqual(state["boards"]?.array, [.string(board)])

        // A tap on the board switches the look.
        engine.tap(board, at: Point(160, 120))
        XCTAssertTrue(eventually { self.engine.mirror.look == .holo })
        XCTAssertEqual(try command(["op": "mirror", "fps": 40])["ok"]?.bool, false)
        XCTAssertEqual(try command(["op": "mirror", "look": "sepia"])["ok"]?.bool, false)
    }

    func testAMirrorFrameGoesStale() {
        let mirror = DesktopMirror()
        let bitmap = Bitmap(width: Display.width, height: Display.height)
        mirror.push(bitmap, at: Date().addingTimeInterval(-10))
        XCTAssertNil(mirror.latest())
        XCTAssertFalse(mirror.isLive)
        mirror.push(bitmap)
        XCTAssertTrue(mirror.latest() === bitmap)
        mirror.fps = 0
        XCTAssertEqual(mirror.fps, 1)
    }

    func testTheHostAppsOwnMirrorWins() {
        var o = testOptions(dir.appendingPathComponent("other"))
        o.extraPages = [ScreenFactory(DesktopMirror.pageID, name: "Host mirror", summary: "") { _ in DesktopMirrorScreen(feed: DesktopMirror()) }]
        let other = GlanceEngine(options: o)
        XCTAssertEqual(other.availablePages.filter { $0.id == DesktopMirror.pageID }.map(\.name), ["Host mirror"])
    }

    // MARK: Settings

    func testFoldersAndDefaultPages() throws {
        let widgets = dir.appendingPathComponent("my widgets")
        XCTAssertEqual(try command(["op": "folders", "widgets": .string(widgets.path), "media": "~/Pictures"])["ok"]?.bool, true)
        XCTAssertTrue(eventually { self.engine.configuration.widgetFolder == widgets.path })
        XCTAssertEqual(engine.configuration.mediaFolder, "~/Pictures")
        XCTAssertEqual(studio.foldersState()["config"]?.string, engine.configURL.path)
        XCTAssertEqual(try command(["op": "folders", "media": .null])["ok"]?.bool, true)
        XCTAssertTrue(eventually { self.engine.configuration.mediaFolder == nil })
        XCTAssertEqual(try command(["op": "folders", "widgets": "relative/path"])["ok"]?.bool, false)
        let file = dir.appendingPathComponent("a-file")
        try Data().write(to: file)
        XCTAssertEqual(try command(["op": "folders", "media": .string(file.path)])["error"]?.string, "\(file.path) is a file, not a folder")

        XCTAssertEqual(try command(["op": "defaultPages", "pages": ["clock", "cockpit"]])["ok"]?.bool, true)
        XCTAssertTrue(eventually { self.engine.configuration.defaultPages == ["clock", "cockpit"] })
        XCTAssertEqual(try command(["op": "defaultPages", "pages": ["no-such-page"]])["ok"]?.bool, false)
        XCTAssertEqual(try command(["op": "defaultPages", "pages": []])["ok"]?.bool, false)
    }

    func testTheControlPortCanChange() {
        XCTAssertEqual(studio.perform(["op": "control", "port": 80])["ok"]?.bool, false)
        XCTAssertEqual(studio.perform(["op": "control", "port": 47999])["ok"]?.bool, true)
        XCTAssertTrue(eventually { self.engine.configuration.control.port == 47999 })
        XCTAssertEqual(studio.perform(["op": "control"])["ok"]?.bool, false)
    }

    func testPairingNeedsAnAddressAndACode() throws {
        XCTAssertEqual(try command(["op": "pair", "url": "studio.local", "code": "123456"])["error"]?.string, "the address is like http://studio.local:4096")
        XCTAssertEqual(try command(["op": "pair", "url": "http://studio.local:4096"])["error"]?.string, "missing code")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("cockpit/hosts.json").path))
    }

    // MARK: Widgets and tools

    func testWidgetExamplesAreCopiedOnce() throws {
        let source = dir.appendingPathComponent("bundle/Widgets")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("examples/shots"), withIntermediateDirectories: true)
        try "export const helper = 1\n".write(to: source.appendingPathComponent("glance.ts"), atomically: true, encoding: .utf8)
        try "import { run } from \"../glance.ts\"\n".write(to: source.appendingPathComponent("examples/clock.ts"), atomically: true, encoding: .utf8)
        try "print('{}')\n".write(to: source.appendingPathComponent("examples/disks.py"), atomically: true, encoding: .utf8)
        XCTAssertEqual(WidgetExampleCopier.source(environment: ["GLANCE_WIDGETS": source.path])?.path, source.path)
        XCTAssertNil(WidgetExampleCopier.source(environment: ["GLANCE_WIDGETS": dir.path]))

        let folder = dir.appendingPathComponent("widgets-here")
        let first = try WidgetExampleCopier.install(from: source, to: folder)
        XCTAssertEqual(first.installed, ["clock.ts", "disks.py"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("clock.ts"), encoding: .utf8), "import { run } from \"./glance.ts\"\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("glance.ts").path))
        let second = try WidgetExampleCopier.install(from: source, to: folder)
        XCTAssertEqual(second.installed, [])
        XCTAssertEqual(second.skipped, ["clock.ts", "disks.py"])

        let info = try command(["op": "widgetsInfo"])
        XCTAssertEqual(info["folder"]?.string, engine.widgetManager.folder.path)
        XCTAssertNotNil(info["sandbox"]?.string)
        XCTAssertEqual(info["refusal"], .null)
        // Every runtime Glance would look for is listed, found or not.
        XCTAssertEqual(info["runtimes"]?.array?.compactMap { $0["name"]?.string }, InterpreterFinder.javaScriptRuntimes + ["python3"])
    }

    func testTheToolsAreLinkedIntoAFolder() throws {
        #if os(Windows)
        // Windows has no folder to link into: the app's own folder goes on PATH.
        CommandLineTools.bundleFolder = dir.appendingPathComponent("app")
        let info = try command(["op": "toolsInfo"])
        XCTAssertEqual(info["link"]?.bool, false)
        XCTAssertEqual(info["folders"]?.array?.count, 0)
        let refused = try command(["op": "toolsLink", "folder": .string(dir.path)])
        XCTAssertEqual(refused["ok"]?.bool, false)
        XCTAssertTrue(refused["error"]?.string?.contains("to PATH instead") == true, "\(refused)")
        #else
        let bundle = dir.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        for name in CommandLineTools.names {
            let url = bundle.appendingPathComponent(name)
            try "#!/bin/sh\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let bin = home.appendingPathComponent(".local/bin")
        CommandLineTools.bundleFolder = bundle
        CommandLineTools.environment = ["HOME": home.path, "PATH": bin.path + ":/usr/bin"]
        var info = try command(["op": "toolsInfo"])
        XCTAssertEqual(info["tools"]?.array?.map { $0["onPath"] ?? .null }, [.null, .null])
        XCTAssertEqual(info["folders"]?.array?.first?["path"]?.string, "~/.local/bin")
        XCTAssertEqual(info["folders"]?.array?.first?["onPath"]?.bool, true)

        info = try command(["op": "toolsLink", "folder": "~/.local/bin"])
        XCTAssertEqual(info["ok"]?.bool, true, "\(info)")
        XCTAssertEqual(info["tools"]?.array?.map { $0["same"]?.bool ?? false }, [true, true])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: bin.appendingPathComponent("glancectl").path),
                       bundle.appendingPathComponent("glancectl").path)

        let other = dir.appendingPathComponent("other-bin")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try "mine".write(to: other.appendingPathComponent("glanced"), atomically: true, encoding: .utf8)
        let refused = try command(["op": "toolsLink", "folder": .string(other.path)])
        XCTAssertEqual(refused["ok"]?.bool, false)
        XCTAssertTrue(refused["error"]?.string?.contains("already exists and is not a link") == true, "\(refused)")
        XCTAssertEqual(try String(contentsOf: other.appendingPathComponent("glanced"), encoding: .utf8), "mine")
        #endif
    }

    // MARK: Self-test

    func testTheSelfTestDescribesThisEngine() throws {
        let reply = try command(["op": "doctor"])
        XCTAssertEqual(reply["ok"]?.bool, true)
        let lines = reply["lines"]?.array ?? []
        func line(_ area: String) -> [GlanceControl.JSONValue] { lines.filter { $0["area"]?.string == area } }
        XCTAssertEqual(line("control").first?["level"]?.string, "ok")
        XCTAssertTrue(line("board").contains { $0["text"]?.string?.hasPrefix("Desk (virtual)") == true }, "\(lines)")
        XCTAssertFalse(line("config").isEmpty)
        XCTAssertFalse(line("system").isEmpty)
        XCTAssertTrue(lines.allSatisfy { ["ok", "info", "warn", "FAIL"].contains($0["level"]?.string ?? "") })
    }
}
