import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceScreens
import XCTest

@testable import GlanceRuntime

/// The desktop app's part of the studio API (StudioApp.swift): the deck,
/// which agents report, firmware and global settings. Everything runs on
/// files in a temporary folder.
final class StudioAppTests: XCTestCase {
    static let token = "5747a2c0ffee0000000000000000000000000000000000000000000000000002"

    var dir: URL!
    var engine: GlanceEngine!
    var port: UInt16 = 0
    var saved: DeskServices!
    var approvals: DeckApprovals!

    override func setUp() {
        dir = temporaryDirectory("glance-studio-app")
        // Nothing of this computer's: no agent settings, no firmware, no deck.
        StudioApp.hookEnvironment = ["HOME": dir.appendingPathComponent("nobody").path]
        StudioApp.hookPrograms = []
        StudioApp.firmwareFolder = nil
        saved = DeskServices.shared
        approvals = DeckApprovals(file: nil)
        DeskServices.shared = DeskServices(platform: currentDeskPlatform(), runner: HostProcess(), nowPlaying: NowPlayingMonitor(fixed: .init()),
                                           deckFile: dir.appendingPathComponent("deck.json"), approvals: approvals)
        var o = testOptions(dir)
        o.controlServer = true
        o.controlPort = 0
        o.controlToken = StudioAppTests.token
        engine = GlanceEngine(options: o)
        engine.start()
        let url = engine.controlServerStatus.url ?? ""
        port = UInt16(url.split(separator: ":").last.flatMap { Int($0) } ?? 0)
        XCTAssertGreaterThan(port, 0)
    }

    override func tearDown() {
        engine.stop()
        engine = nil
        DeskServices.shared = saved
        StudioApp.hookEnvironment = nil
        StudioApp.hookPrograms = nil
        StudioApp.firmwareFolder = nil
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    func command(_ body: GlanceControl.JSONValue) throws -> GlanceControl.JSONValue {
        let reply = try HTTPClient(host: "127.0.0.1", port: port, timeout: 10)
            .send("POST", "/v1/studio/command", headers: ["Authorization": "Bearer \(StudioAppTests.token)", "Content-Type": "application/json"], body: body.data)
        return try GlanceControl.JSONValue.parse(reply.body)
    }

    func state() throws -> GlanceControl.JSONValue {
        let reply = try HTTPClient(host: "127.0.0.1", port: port, timeout: 10)
            .send("GET", "/v1/studio/state", headers: ["Authorization": "Bearer \(StudioAppTests.token)"], body: nil)
        return try GlanceControl.JSONValue.parse(reply.body)
    }

    var deckText: String { (try? String(contentsOf: dir.appendingPathComponent("deck.json"), encoding: .utf8)) ?? "" }

    // MARK: Deck

    func testWithoutAFileTheBuiltInDeckIsShownAndTheFirstEditWritesOne() throws {
        let deck = try state()["deck"]!
        XCTAssertEqual(deck["custom"]?.bool, false)
        XCTAssertEqual(try command(["op": "deckClear", "page": 0, "slot": 99])["ok"]?.bool, false)
        XCTAssertGreaterThan(deck["pages"]?.array?.count ?? 0, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("deck.json").path))

        let reply = try command(["op": "deckKey", "page": 0, "slot": 0, "key": ["label": "Build", "icon": "code", "tone": "ok", "kind": "run", "value": "make -j8"]])
        XCTAssertEqual(reply["ok"]?.bool, true, "\(reply)")
        XCTAssertTrue(deckText.contains(#""run": "make -j8""#), deckText)
        let key = try state()["deck"]?["pages"]?.array?[0]["keys"]?.array?[0]
        XCTAssertEqual(key?["label"]?.string, "Build")
        XCTAssertEqual(key?["tone"]?.string, "ok")
        // A key from the file that runs a command waits for one Allow.
        XCTAssertEqual(key?["waits"]?.bool, true)
        XCTAssertEqual(key?["runs"]?.string, "make -j8")
    }

    func testAllowCoversExactlyWhatWasShownAndAChangeAsksAgain() throws {
        try "{\"pages\": [{\"name\": \"Desk\", \"keys\": [{\"label\": \"Fan\", \"run\": \"curl -s http://fan.local/toggle\"}, {\"label\": \"Mute\", \"media\": \"mute\"}]}]}\n"
            .write(to: dir.appendingPathComponent("deck.json"), atomically: true, encoding: .utf8)
        _ = chmod(dir.appendingPathComponent("deck.json").path, 0o600)
        var keys = try state()["deck"]?["pages"]?.array?[0]["keys"]?.array
        XCTAssertEqual(keys?[0]["waits"]?.bool, true)
        XCTAssertEqual(keys?[1]["waits"]?.bool, false, "a media key runs nothing")
        XCTAssertEqual(try command(["op": "deckAllow", "page": 0, "slot": 1])["ok"]?.bool, false)

        XCTAssertEqual(try command(["op": "deckAllow", "page": 0, "slot": 0])["ok"]?.bool, true)
        keys = try state()["deck"]?["pages"]?.array?[0]["keys"]?.array
        XCTAssertEqual(keys?[0]["waits"]?.bool, false)
        XCTAssertEqual(keys?[0]["allowed"]?.bool, true)

        // The colour is not part of what was allowed; the command is.
        try command(["op": "deckKey", "page": 0, "slot": 0, "key": ["label": "Fan", "tone": "warn", "kind": "run", "value": "curl -s http://fan.local/toggle"]])
        XCTAssertEqual(try state()["deck"]?["pages"]?.array?[0]["keys"]?.array?[0]["allowed"]?.bool, true)
        try command(["op": "deckKey", "page": 0, "slot": 0, "key": ["label": "Fan", "tone": "warn", "kind": "run", "value": "curl -s http://fan.local/off"]])
        XCTAssertEqual(try state()["deck"]?["pages"]?.array?[0]["keys"]?.array?[0]["waits"]?.bool, true)
    }

    func testAFileOthersMayWriteRunsNothingAndCannotBeAllowed() throws {
        let file = dir.appendingPathComponent("deck.json")
        try #"{"pages": [{"name": "Desk", "keys": [{"label": "Fan", "run": "true"}]}]}"#.write(to: file, atomically: true, encoding: .utf8)
        #if os(Windows)
        try icacls(file.path, "/grant", "*S-1-1-0:(W)")  // Everyone may write it
        #else
        _ = chmod(file.path, 0o666)
        #endif
        XCTAssertNotNil(try state()["deck"]?["problem"]?.string)
        let reply = try command(["op": "deckAllow", "page": 0, "slot": 0])
        XCTAssertEqual(reply["ok"]?.bool, false)
        XCTAssertTrue(reply["error"]?.string?.contains("writable") == true, "\(reply)")
    }

    func testCheckSwapClearAndANewPageKeepTheRestOfTheFile() throws {
        try """
        {
          "note": "mine",
          "pages": [{"name": "Desk", "keys": [{"label": "Sync", "run": "syncthing", "hold": {"open": "http://localhost:8384"}}, {"label": "Mute", "media": "mute"}]}]
        }

        """.write(to: dir.appendingPathComponent("deck.json"), atomically: true, encoding: .utf8)
        try command(["op": "deckKey", "page": 0, "slot": 0, "key": ["label": "Sync", "kind": "run", "value": "syncthing", "check": "systemctl --user is-active syncthing"]])
        XCTAssertTrue(deckText.contains(#""state": "systemctl --user is-active syncthing""#), deckText)
        XCTAssertTrue(deckText.contains(#""hold""#) && deckText.contains(#""note": "mine""#), deckText)
        var key = try state()["deck"]?["pages"]?.array?[0]["keys"]?.array?[0]
        XCTAssertEqual(key?["check"]?.string, "systemctl --user is-active syncthing")
        XCTAssertTrue(key?["runs"]?.string?.contains("lit when: systemctl") == true, "\(String(describing: key))")
        // Absent leaves the check; null takes it away.
        try command(["op": "deckKey", "page": 0, "slot": 0, "key": ["label": "Sync!", "kind": "run", "value": "syncthing"]])
        XCTAssertTrue(deckText.contains(#""state""#))
        try command(["op": "deckKey", "page": 0, "slot": 0, "key": ["label": "Sync!", "kind": "run", "value": "syncthing", "check": .null]])
        XCTAssertFalse(deckText.contains(#""state""#), deckText)

        try command(["op": "deckSwap", "page": 0, "a": 0, "b": 1])
        key = try state()["deck"]?["pages"]?.array?[0]["keys"]?.array?[0]
        XCTAssertEqual(key?["label"]?.string, "Mute")
        try command(["op": "deckClear", "page": 0, "slot": 0])
        XCTAssertEqual(try state()["deck"]?["pages"]?.array?[0]["keys"]?.array?[0], .null)
        try command(["op": "deckAddPage", "name": "Studio"])
        XCTAssertEqual(try state()["deck"]?["pages"]?.array?.last?["name"]?.string, "Studio")
        XCTAssertEqual(try command(["op": "deckKey", "page": 9, "slot": 0, "key": ["label": "x"]])["ok"]?.bool, false)
        XCTAssertEqual(try command(["op": "deckKey", "page": 0, "slot": 0, "key": ["label": "x", "kind": "steps"]])["ok"]?.bool, false)
    }

    func testAnEngineOnAConfigOfItsOwnHandsOutNoDeck() throws {
        let elsewhere = temporaryDirectory("glance-studio-other")
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        DeskServices.shared = DeskServices(platform: currentDeskPlatform(), runner: HostProcess(), nowPlaying: NowPlayingMonitor(fixed: .init()),
                                           deckFile: elsewhere.appendingPathComponent("deck.json"), approvals: approvals)
        XCTAssertEqual(try state()["deck"], .null)
        let reply = try command(["op": "deckAddPage", "name": "Mine"])
        XCTAssertEqual(reply["ok"]?.bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("deck.json").path))
    }

    // MARK: Agents

    func testListsTheAgentsFoundAndInstallsTheHookOfOneThatIsSilent() throws {
        let home = dir.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        StudioApp.hookEnvironment = ["HOME": home.path]
        StudioApp.hookPrograms = [.claude, .opencode]
        let reporting = { try self.state()["cockpit"]?["reporting"]?.array ?? [] }
        XCTAssertEqual(try reporting().count, 0, "nothing is looked for until a client asks")
        XCTAssertEqual(try command(["op": "hookCheck"])["ok"]?.bool, true)
        XCTAssertTrue(eventually { ((try? reporting()) ?? []).count == 2 })
        XCTAssertEqual(try reporting().map { $0["kind"]?.string ?? "" }, ["claude", "opencode"], "codex is not on this computer")
        XCTAssertEqual(try reporting().map { $0["state"]?.string ?? "" }, ["silent", "self"])

        XCTAssertEqual(try command(["op": "hookInstall", "agent": "opencode"])["ok"]?.bool, false)
        XCTAssertEqual(try command(["op": "hookInstall", "agent": "claude"])["ok"]?.bool, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/settings.json").path))
        XCTAssertEqual(try reporting().first?["state"]?.string, "reporting")
    }

    func testT3CodeIsListedWithWhatStandsInItsWay() async throws {
        let home = dir.appendingPathComponent("t3-home")
        let config = dir.appendingPathComponent("t3-config")
        var options = T3Source.Options(configDirectory: config, environment: [:], home: home)
        options.processAlive = { _ in false }
        let source = T3Source(store: engine.cockpit, options: options)
        engine.agents.t3 = source
        let row = { try self.state()["cockpit"]?["reporting"]?.array?.first { $0["kind"]?.string == "t3" } }

        await source.pollOnce()
        XCTAssertNil(try row(), "no row while T3 Code has never run here")

        try FileManager.default.createDirectory(at: home.appendingPathComponent(".t3/userdata"), withIntermediateDirectories: true)
        await source.pollOnce()
        let stopped = try XCTUnwrap(try row())
        XCTAssertEqual(stopped["name"]?.string, "T3 Code")
        XCTAssertEqual(stopped["state"]?.string, "self", "there is nothing to install for it")
        XCTAssertEqual(stopped["detail"]?.string, "Not running. Its threads show up here while T3 Code runs")
        XCTAssertEqual(stopped["problem"]?.bool, false)

        try T3Config.setEnabled(false, in: config)
        await source.pollOnce()
        XCTAssertEqual(try row()?["detail"]?.string, "Turned off in t3.json")
    }

    // MARK: Flash and settings

    func testFirmwareChannelsComeFromTheBundledFolder() throws {
        XCTAssertEqual(try state()["firmware"]?["stable"], .null)
        XCTAssertEqual(try command(["op": "flash", "port": "/dev/ttyUSB9"])["ok"]?.bool, false)
        let folder = dir.appendingPathComponent("firmware")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("preview"), withIntermediateDirectories: true)
        try Data([0xE9]).write(to: folder.appendingPathComponent("glance-esp32-2432s024.bin"))
        try #"{"version": "0.4.0"}"#.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        StudioApp.firmwareFolder = folder
        XCTAssertEqual(try state()["firmware"]?["stable"]?["version"]?.string, "0.4.0")
        XCTAssertEqual(try state()["firmware"]?["stable"]?["models"]?["2432s024"]?["version"]?.string, "0.4.0")
        XCTAssertEqual(try state()["firmware"]?["stable"]?["models"]?["2432s028"], .null, "no 2.8\" image yet")
        XCTAssertEqual(try state()["firmware"]?["preview"], .null, "no preview image")
        XCTAssertEqual(try state()["firmware"]?["channels"]?.array?.map { $0.string ?? "" }, ["stable"], "one firmware, no choice")
        let preview = try command(["op": "flash", "port": "/dev/ttyUSB9", "channel": "preview"])
        XCTAssertEqual(preview["ok"]?.bool, false)
        XCTAssertEqual(preview["error"]?.string, "there is no preview firmware, only stable (0.4.0)", "\(preview)")
        XCTAssertEqual(try state()["firmware"]?["models"]?.array?.map { $0["id"]?.string ?? "" }, ["2432s024", "2432s028"])
        XCTAssertEqual(try state()["firmware"]?["models"]?.array?.last?["screen"]?.string, "2.8\"")

        // The 2.8" image in its own folder, and a preview channel with only that.
        for sub in ["2432s028", "preview/2432s028"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
            try Data([0xE9]).write(to: folder.appendingPathComponent("\(sub)/glance-esp32-2432s028.bin"))
            try #"{"version": "0.5.0"}"#.write(to: folder.appendingPathComponent("\(sub)/manifest.json"), atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(try state()["firmware"]?["stable"]?["models"]?["2432s028"]?["version"]?.string, "0.5.0")
        XCTAssertEqual(try state()["firmware"]?["preview"]?["version"], .null, "the preview has no 2.4\" image")
        XCTAssertEqual(try state()["firmware"]?["preview"]?["models"]?["2432s028"]?["version"]?.string, "0.5.0")
        XCTAssertEqual(try state()["firmware"]?["channels"]?.array?.map { $0.string ?? "" }, ["stable", "preview"])
        XCTAssertEqual(try state()["flash"]?.array?.count, 0)
        let reply = try command(["op": "flash", "port": "/dev/ttyUSB9", "channel": "stable"])
        XCTAssertTrue(reply["error"]?.string?.contains("nothing is plugged in") == true, "\(reply)")
        XCTAssertEqual(try command(["op": "flashCancel", "port": "/dev/ttyUSB9"])["ok"]?.bool, false)
    }

    func testNightHoursAndAccessFromOtherComputers() throws {
        XCTAssertEqual(try command(["op": "night", "start": 1380, "end": 360, "level": 0.1])["ok"]?.bool, true)
        XCTAssertTrue(eventually { (try? self.state()["night"]?["start"]?.int) == 1380 })
        XCTAssertEqual(try state()["night"]?["level"]?.double, 0.1)
        XCTAssertEqual(try command(["op": "night", "start": 1440])["ok"]?.bool, false)
        XCTAssertEqual(try command(["op": "night", "level": 2])["ok"]?.bool, false)
        XCTAssertEqual(try command(["op": "control"])["ok"]?.bool, false)
    }
}
