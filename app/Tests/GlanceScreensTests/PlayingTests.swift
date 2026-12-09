import Foundation
import GlanceCore
import XCTest

@testable import GlanceScreens

// Recorded from mpv 0.40 with mpv-mpris (`busctl --user --json=short`), the
// cover's base64 cut short and the file path shortened.
private let mpvGetAll = #"""
{"type":"a{sv}","data":[{"PlaybackStatus":{"type":"s","data":"Playing"},"LoopStatus":{"type":"s","data":"None"},"Rate":{"type":"d","data":1.000000000000000000000e+00},"Shuffle":{"type":"b","data":false},"Metadata":{"type":"a{sv}","data":{"xesam:album":{"type":"s","data":"Serial Link Sessions"},"xesam:artist":{"type":"as","data":["Glance Test Band"]},"mpris:trackid":{"type":"o","data":"/mpv/mpris/Track/0"},"xesam:title":{"type":"s","data":"Neon Rain"},"xesam:url":{"type":"s","data":"file:///music/track1.mp3"},"mpris:length":{"type":"x","data":240000000},"mpris:artUrl":{"type":"s","data":"data:image/jpeg;base64,/9j/4AAQSkZJRgAB"}}},"Volume":{"type":"d","data":1.000000000000000000000e+00},"Position":{"type":"x","data":397159},"MinimumRate":{"type":"d","data":1.000000000000000020817e-02},"MaximumRate":{"type":"d","data":1.000000000000000000000e+02},"CanGoNext":{"type":"b","data":false},"CanGoPrevious":{"type":"b","data":false},"CanPlay":{"type":"b","data":true},"CanPause":{"type":"b","data":true},"CanSeek":{"type":"b","data":true},"CanControl":{"type":"b","data":true}}]}
"""#

private let listNames = #"""
{"type":"as","data":[["org.freedesktop.DBus",":1.0",":1.8937","org.mpris.MediaPlayer2.mpv.instance-PGGqsxKy","org.freedesktop.Notifications","org.mpris.MediaPlayer2.firefox.instance_1_37"]]}
"""#

// A browser tab with no length and a stream.
private let firefoxGetAll = #"""
{"type":"a{sv}","data":[{"PlaybackStatus":{"type":"s","data":"Paused"},"Metadata":{"type":"a{sv}","data":{"xesam:title":{"type":"s","data":"Lo-fi beats"},"xesam:artist":{"type":"as","data":["Radio", "24/7"]},"mpris:length":{"type":"x","data":0}}},"CanGoNext":{"type":"b","data":true},"CanSeek":{"type":"b","data":true}}]}
"""#

final class MPRISTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_796_646_480)

    func testParsesARealMpvReply() throws {
        let p = try XCTUnwrap(MPRISSource.parsePlayer(mpvGetAll, busName: "org.mpris.MediaPlayer2.mpv.instance-PGGqsxKy", identity: "mpv", at: t0))
        XCTAssertEqual(p.playerName, "mpv")
        XCTAssertEqual(p.state, .playing)
        XCTAssertEqual(p.title, "Neon Rain")
        XCTAssertEqual(p.artist, "Glance Test Band")
        XCTAssertEqual(p.album, "Serial Link Sessions")
        XCTAssertEqual(p.duration, 240)
        XCTAssertEqual(p.position ?? 0, 0.397159, accuracy: 1e-6)
        XCTAssertEqual(p.volume, 1)
        XCTAssertEqual(p.trackID, "/mpv/mpris/Track/0")
        XCTAssertEqual(p.artworkURL, "data:image/jpeg;base64,/9j/4AAQSkZJRgAB")
        XCTAssertFalse(p.canGoNext)
        XCTAssertTrue(p.canSeek)
        XCTAssertEqual(p.position(at: t0.addingTimeInterval(10)) ?? 0, 10.397159, accuracy: 1e-6, "moves on while playing")
        XCTAssertEqual(p.position(at: t0.addingTimeInterval(1000)), 240, "never past the end")
    }

    func testMissingFieldsAndStreams() throws {
        let p = try XCTUnwrap(MPRISSource.parsePlayer(firefoxGetAll, busName: "org.mpris.MediaPlayer2.firefox.instance_1_37", identity: nil, at: t0))
        XCTAssertEqual(p.playerName, "firefox")
        XCTAssertEqual(p.state, .paused)
        XCTAssertEqual(p.artist, "Radio, 24/7")
        XCTAssertNil(p.duration, "length 0 is a stream")
        XCTAssertFalse(p.canSeek, "cannot seek without a length")
        XCTAssertNil(p.volume)
        XCTAssertNil(p.position)
        XCTAssertNil(MPRISSource.parsePlayer("not json", busName: "x", identity: nil, at: t0))
        let untitled = #"{"type":"a{sv}","data":[{"PlaybackStatus":{"type":"s","data":"Stopped"},"Metadata":{"type":"a{sv}","data":{"xesam:url":{"type":"s","data":"file:///m/My%20Song.flac"}}}}]}"#
        XCTAssertEqual(MPRISSource.parsePlayer(untitled, busName: "x", identity: nil, at: t0)?.title, "My Song")
    }

    func testOnlyRunningPlayersAreListed() {
        let names = MPRISSource.parseNames(listNames).filter { $0.hasPrefix("org.mpris.MediaPlayer2.") }
        XCTAssertEqual(names, ["org.mpris.MediaPlayer2.mpv.instance-PGGqsxKy", "org.mpris.MediaPlayer2.firefox.instance_1_37"])
        XCTAssertEqual(MPRISSource.parseVariantString(#"{"type":"v","data":[{"type":"s","data":"mpv"}]}"#), "mpv")
    }

    func testPollingUsesOnlyNonActivatingCalls() async {
        let runner = FakeRunner { c in
            if c.arguments.contains("ListNames") { return HostResult(status: 0, output: listNames) }
            if c.arguments.contains("GetAll") {
                return HostResult(status: 0, output: c.arguments.contains { $0.contains("mpv") } ? mpvGetAll : firefoxGetAll)
            }
            if c.arguments.contains("Identity") { return HostResult(status: 0, output: #"{"type":"v","data":[{"type":"s","data":"Mozilla Firefox"}]}"#) }
            return HostResult(status: 1)
        }
        let source = MPRISSource(runner: runner)
        let players = await source.players()
        XCTAssertEqual(Set(players.map(\.playerName)), ["Mozilla Firefox"])
        XCTAssertEqual(players.count, 2)
        _ = await source.players()
        let calls = runner.commands
        XCTAssertTrue(calls.allSatisfy { $0.executable == "busctl" && $0.arguments.starts(with: ["--user", "--json=short"]) })
        XCTAssertFalse(calls.contains { $0.arguments.contains("ListActivatableNames") }, "never lists (or starts) players that are not running")
        XCTAssertEqual(calls.filter { $0.arguments.contains("Identity") }.count, 2, "identity asked once per player")
        XCTAssertEqual(NowPlayingFormat.pick(players, preferred: nil)?.title, "Neon Rain", "playing beats paused")
    }

    func testControlCommands() {
        let p = MPRISSource.parsePlayer(mpvGetAll, busName: "org.mpris.MediaPlayer2.mpv.x", identity: "mpv", at: Date())!
        let head = ["--user", "--json=short", "call", "org.mpris.MediaPlayer2.mpv.x", "/org/mpris/MediaPlayer2", "org.mpris.MediaPlayer2.Player"]
        XCTAssertEqual(MPRISSource.command(.playPause, for: p).arguments, head + ["PlayPause"])
        XCTAssertEqual(MPRISSource.command(.next, for: p).arguments, head + ["Next"])
        XCTAssertEqual(MPRISSource.command(.previous, for: p).arguments, head + ["Previous"])
        XCTAssertEqual(MPRISSource.command(.seek(to: 61.5), for: p).arguments, head + ["SetPosition", "ox", "/mpv/mpris/Track/0", "61500000"])
        XCTAssertEqual(
            MPRISSource.command(.volume(1.4), for: p).arguments,
            ["--user", "--json=short", "set-property", "org.mpris.MediaPlayer2.mpv.x", "/org/mpris/MediaPlayer2", "org.mpris.MediaPlayer2.Player", "Volume", "d", "1.000"])
        var noTrack = p
        noTrack.trackID = nil
        noTrack.state = .paused
        noTrack.position = 10
        XCTAssertEqual(MPRISSource.command(.seek(to: 4), for: noTrack).arguments, head + ["Seek", "x", "-6000000"], "relative seek without a track id")
    }
}

final class AppleScriptSourceTests: XCTestCase {
    let sep = "\u{1F}"

    func testParsesSpotifyAndMusicLines() throws {
        let spotify = ["spotify", "playing", "Song", "Band", "Album", "215,5", "12,25", "https://i.scdn.co/image/ab67", "64", "spotify:track:1"].joined(separator: sep)
        let s = try XCTUnwrap(AppleScriptSource.parse(spotify, at: Date()))
        XCTAssertEqual(s.playerName, "Spotify")
        XCTAssertEqual(s.state, .playing)
        XCTAssertEqual(s.duration, 215.5, "decimal comma from the locale")
        XCTAssertEqual(s.position, 12.25)
        XCTAssertEqual(s.volume, 0.64)
        XCTAssertEqual(s.artworkURL, "https://i.scdn.co/image/ab67")
        XCTAssertEqual(s.trackID, "spotify:track:1")

        let music = ["music", "paused", "Track", "Artist", "Record", "300.0", "0.0", "missing value", "100", "ABC"].joined(separator: sep)
        let m = try XCTUnwrap(AppleScriptSource.parse(music + "\n", at: Date()))
        XCTAssertEqual(m.playerName, "Music")
        XCTAssertEqual(m.state, .paused)
        XCTAssertNil(m.artworkURL)

        XCTAssertEqual(AppleScriptSource.parse("music\(sep)stopped", at: Date())?.state, .stopped)
        XCTAssertNil(AppleScriptSource.parse("vlc\(sep)playing", at: Date()))
    }

    func testControlScripts() {
        let spotify = NowPlayingInfo(playerID: "spotify", playerName: "Spotify", state: .playing)
        let music = NowPlayingInfo(playerID: "music", playerName: "Music", state: .playing)
        XCTAssertEqual(AppleScriptSource.command(.playPause, for: spotify), HostCommand("/usr/bin/osascript", ["-e", "tell application \"Spotify\" to playpause"]))
        XCTAssertEqual(AppleScriptSource.command(.next, for: music).arguments.last, "tell application \"Music\" to next track")
        XCTAssertEqual(AppleScriptSource.command(.seek(to: 61.6), for: music).arguments.last, "tell application \"Music\" to set player position to 62")
        XCTAssertEqual(AppleScriptSource.command(.volume(0.5), for: spotify).arguments.last, "tell application \"Spotify\" to set sound volume to 50")
    }

    func testDoesNotStartAPlayerThatIsNotRunning() async {
        let runner = FakeRunner { _ in HostResult(status: 1) }
        let players = await AppleScriptSource(runner: runner).players()
        XCTAssertTrue(players.isEmpty)
        XCTAssertTrue(runner.commands.allSatisfy { $0.executable.hasSuffix("pgrep") }, "only pgrep runs: \(runner.commands)")
    }

    /// AppleScript reserves short words such as `st`, `nd`, `rd`, `th`, `it`,
    /// `me` and `my`: none may be a variable in the scripts.
    func testScriptsUseNoReservedWordsAsVariables() {
        let reserved: Set<String> = ["st", "nd", "rd", "th", "it", "me", "my", "its", "id", "at", "of", "in", "on", "to", "the", "a", "an"]
        for id in ["spotify", "music"] {
            let lines = stride(from: 1, to: AppleScriptSource.pollScript(id).count, by: 2).map { AppleScriptSource.pollScript(id)[$0] }
            for line in lines where line.hasPrefix("set ") {
                let name = String(line.dropFirst(4).prefix { $0 != " " })
                XCTAssertFalse(reserved.contains(name), "\(name) in: \(line)")
            }
        }
    }

    #if os(macOS)
    /// The Music script compiles on a Mac (Music is always installed; Spotify
    /// is not, and its script differs only in three property names).
    func testTheMusicScriptCompiles() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("glance-poll-\(UUID().uuidString).scpt")
        defer { try? FileManager.default.removeItem(at: out) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        p.arguments = ["-o", out.path] + AppleScriptSource.pollScript("music")
        let err = Pipe()
        p.standardError = err
        try p.run()
        let deadline = Date().addingTimeInterval(30)
        while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if p.isRunning { p.terminate(); throw XCTSkip("osacompile did not finish") }
        let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(p.terminationStatus, 0, text)
    }
    #endif

    /// macOS refusing the Apple event is said on the page, not swallowed.
    func testARefusalIsExplained() async {
        let refused = "36:54: execution error: Not authorized to send Apple events to Spotify. (-1743)"
        let runner = FakeRunner { c in
            if c.executable.hasSuffix("pgrep") { return HostResult(status: c.arguments.last == "Music" ? 1 : 0) }
            return HostResult(status: 1, error: refused)
        }
        let source = AppleScriptSource(runner: runner)
        let players = await source.players()
        XCTAssertTrue(players.isEmpty)
        let problem = await source.problem()
        XCTAssertTrue(problem?.contains("Automation") == true && problem?.contains("Spotify") == true, problem ?? "nil")

        let monitor = NowPlayingMonitor(source: source, runner: FakeRunner())
        await monitor.poll()
        XCTAssertEqual(monitor.snapshot(now: Date()).problem, problem)
    }

    /// Once Spotify answers, the message goes; and it goes when Spotify quits.
    func testTheExplanationClears() async {
        final class Mode: @unchecked Sendable { var value = 0 }
        let mode = Mode()
        let sep = AppleScriptSource.separator
        let runner = FakeRunner { c in
            if c.executable.hasSuffix("pgrep") { return HostResult(status: c.arguments.last == "Music" || mode.value == 2 ? 1 : 0) }
            return mode.value == 0 ? HostResult(status: 1, error: "(-1743)") : HostResult(status: 0, output: "spotify\(sep)playing\(sep)Song\(sep)Artist\(sep)Album\(sep)200\(sep)3\(sep)\(sep)50\(sep)id")
        }
        let source = AppleScriptSource(runner: runner)
        _ = await source.players()
        let first = await source.problem()
        XCTAssertNotNil(first)
        mode.value = 1
        let players = await source.players()
        XCTAssertEqual(players.first?.title, "Song")
        let second = await source.problem()
        XCTAssertNil(second)
        mode.value = 0
        _ = await source.players()
        mode.value = 2
        _ = await source.players()
        let third = await source.problem()
        XCTAssertNil(third, "a player that quit has no problem")
    }
}

/// Windows' media controls, as the C side reports them. The mapping runs
/// on every system; reading real sessions only on Windows.
final class WindowsMediaTests: XCTestCase {
    func testAppNamesFromAppUserModelIDs() {
        XCTAssertEqual(WindowsMedia.appName("Spotify.exe"), "Spotify")
        XCTAssertEqual(WindowsMedia.appName("SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify"), "Spotify")
        XCTAssertEqual(WindowsMedia.appName("Microsoft.ZuneMusic_8wekyb3d8bbwe!Microsoft.ZuneMusic"), "Media Player")
        XCTAssertEqual(WindowsMedia.appName("MSEdge"), "Edge")
        XCTAssertEqual(WindowsMedia.appName("Chrome"), "Chrome")
        XCTAssertEqual(WindowsMedia.appName("308046B0AF4A39CB"), "Firefox")
        XCTAssertEqual(WindowsMedia.appName("{6D809377-6AF0-444B-8957-A3773F02200E}\\VideoLAN\\VLC\\vlc.exe"), "VLC")
        XCTAssertEqual(WindowsMedia.appName("C:\\Tools\\Strawberry\\strawberry.exe"), "strawberry")
        XCTAssertEqual(WindowsMedia.appName("Contoso.Player_abc123!App"), "App")
    }

    func testPlayerIDsKeepSeveralSessionsOfOneApp() {
        XCTAssertEqual(WindowsMedia.playerID(app: "MSEdge", occurrence: 0), "MSEdge")
        XCTAssertEqual(WindowsMedia.playerID(app: "MSEdge", occurrence: 2), "MSEdge#2")
        XCTAssertEqual(WindowsMedia.session(of: "MSEdge#2").app, "MSEdge")
        XCTAssertEqual(WindowsMedia.session(of: "MSEdge#2").occurrence, 2)
        XCTAssertEqual(WindowsMedia.session(of: "Spotify.exe").occurrence, 0)
        XCTAssertEqual(WindowsMedia.session(of: "odd#name").app, "odd#name")
    }

    func testASessionBecomesThePagesPlayer() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var r = WindowsMediaRecord(app: "Spotify.exe")
        r.title = "Neon Rain"
        r.artist = "Glance Test Band"
        r.album = "Serial Link Sessions"
        r.status = 4
        r.end = 240 * 10_000_000
        r.position = 30 * 10_000_000
        // Sampled two seconds ago, as a FILETIME.
        r.updated = Int64((now.timeIntervalSince1970 - 2 + 11_644_473_600) * 10_000_000)
        r.canToggle = true
        r.canNext = true
        r.canSeek = true
        let info = WindowsMedia.info(r, occurrence: 0, artworkURL: "file:///C:/cover.jpg", now: now)
        XCTAssertEqual(info.playerName, "Spotify")
        XCTAssertEqual(info.state, .playing)
        XCTAssertEqual(info.duration, 240)
        XCTAssertEqual(info.position(at: now) ?? 0, 32, accuracy: 0.01, "moves on from when it was sampled")
        XCTAssertTrue(info.canPlay && info.canPause && info.canGoNext && info.canSeek)
        XCTAssertFalse(info.canGoPrevious)
        XCTAssertNil(info.volume, "Windows has no per-app volume here; the page shows the system's")
        XCTAssertEqual(info.artworkURL, "file:///C:/cover.jpg")

        r.status = 5
        r.updated = 0
        let paused = WindowsMedia.info(r, occurrence: 1, artworkURL: nil, now: now)
        XCTAssertEqual(paused.state, .paused)
        XCTAssertEqual(paused.playerID, "Spotify.exe#1")
        XCTAssertEqual(paused.position(at: now.addingTimeInterval(60)), 30, "a paused position stays")

        // A live stream: no end, no position; a sample from the future is now.
        var stream = WindowsMediaRecord(app: "MSEdge")
        stream.status = 4
        stream.updated = Int64((now.timeIntervalSince1970 + 3600 + 11_644_473_600) * 10_000_000)
        stream.canSeek = true
        let live = WindowsMedia.info(stream, occurrence: 0, artworkURL: nil, now: now)
        XCTAssertNil(live.duration)
        XCTAssertNil(live.position)
        XCTAssertFalse(live.canSeek, "nothing to seek in")
        XCTAssertEqual(live.sampledAt, now)
        XCTAssertFalse(live.canControl)

        XCTAssertEqual(WindowsMedia.info(WindowsMediaRecord(app: "x"), occurrence: 0, artworkURL: nil).state, .stopped)
    }

    func testCoverFilesAreNamedByWhatTheyAre() {
        XCTAssertEqual(WindowsMedia.imageExtension([0x89, 0x50, 0x4E, 0x47, 0x0D]), "png")
        XCTAssertEqual(WindowsMedia.imageExtension([0xFF, 0xD8, 0xFF, 0xE0]), "jpg")
        XCTAssertNil(WindowsMedia.imageExtension([0x3C, 0x73, 0x76, 0x67]), "not an image the page can show")
    }

    func testThePageSaysWhatToPlayOnEachSystem() {
        XCTAssertTrue(NowPlayingScreen.hint(platform: "windows").contains("media controls"))
        XCTAssertTrue(NowPlayingScreen.hint(platform: "macos").contains("Music"))
        XCTAssertTrue(NowPlayingScreen.hint(platform: "linux").contains("MPRIS"))
    }
}

final class NowPlayingFormatTests: XCTestCase {
    func testTime() {
        XCTAssertEqual(NowPlayingFormat.time(0), "0:00")
        XCTAssertEqual(NowPlayingFormat.time(7.9), "0:07")
        XCTAssertEqual(NowPlayingFormat.time(225), "3:45")
        XCTAssertEqual(NowPlayingFormat.time(723), "12:03")
        XCTAssertEqual(NowPlayingFormat.time(3723), "1:02:03")
        XCTAssertEqual(NowPlayingFormat.time(-5), "0:00")
        XCTAssertEqual(NowPlayingFormat.remaining(12.4, of: 225.9), "-3:33")
        XCTAssertEqual(NowPlayingFormat.remaining(300, of: 200), "-0:00")
    }

    func testPick() {
        func p(_ id: String, _ s: PlaybackState, _ title: String = "x") -> NowPlayingInfo { NowPlayingInfo(playerID: id, playerName: id, state: s, title: title) }
        XCTAssertEqual(NowPlayingFormat.pick([p("a", .paused), p("b", .playing)], preferred: "a")?.playerID, "b")
        XCTAssertEqual(NowPlayingFormat.pick([p("a", .paused), p("b", .paused)], preferred: "b")?.playerID, "b", "ties keep the one shown")
        XCTAssertEqual(NowPlayingFormat.pick([p("a", .playing, ""), p("b", .paused)], preferred: nil)?.playerID, "a")
        XCTAssertEqual(NowPlayingFormat.pick([p("a", .stopped, ""), p("b", .paused)], preferred: "a")?.playerID, "b")
        XCTAssertNil(NowPlayingFormat.pick([], preferred: nil))
    }
}

final class ArtworkTests: XCTestCase {
    func testDecodesPPMFromDjpeg() throws {
        var ppm = Data("P6\n# from djpeg\n2 1\n255\n".utf8)
        ppm.append(contentsOf: [255, 0, 0, 0, 0, 255])
        let image = try XCTUnwrap(Artwork.ppmImage(ppm))
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.pixels, [0xFF00_00FF, 0x0000_FFFF])
        var pgm = Data("P5 1 1 255\n".utf8)
        pgm.append(128)
        XCTAssertEqual(Artwork.ppmImage(pgm)?.pixels, [0x8080_80FF])
        XCTAssertNil(Artwork.ppmImage(Data("P6\n2 2\n255\n".utf8)), "too short")
        XCTAssertNil(Artwork.ppmImage(Data("P3\n1 1\n255\n0 0 0".utf8)))
    }

    func testSniffAndLooks() {
        XCTAssertEqual(Artwork.sniff(Data([0xFF, 0xD8, 0xFF, 0xE0])), .jpeg)
        XCTAssertEqual(Artwork.sniff(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])), .png)
        XCTAssertNil(Artwork.sniff(Data("hello".utf8)))
        var pixels = [UInt32](repeating: 0, count: 64 * 32)
        for i in pixels.indices { let v = UInt32(i % 64 * 4); pixels[i] = v << 24 | v << 16 | v << 8 | 0xFF }
        let square = Artwork.square(Bitmap(width: 64, height: 32, pixels: pixels), side: 128)
        XCTAssertEqual(square.width, 128)
        XCTAssertEqual(square.height, 128)
        let duo = Artwork.duotone(square, theme: .neon)
        XCTAssertLessThanOrEqual(Set(duo.pixels).count, 12, "a few flat colours (five bands, and their scanline shades)")
    }

    func testLoadsADataURL() async throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!
        let image = await Artwork.load("data:image/png;base64," + png.base64EncodedString(), runner: FakeRunner())
        XCTAssertEqual(image?.width, Artwork.size, "scaled to the art size")
    }
}

final class NowPlayingScreenTests: XCTestCase {
    private let context = RenderContext(time: 1)

    func testControlsReachThePlayer() async throws {
        let info = NowPlayingInfo(
            playerID: "org.mpris.MediaPlayer2.mpv", playerName: "mpv", state: .playing, title: "Neon Rain", artist: "Band",
            duration: 200, position: 10, volume: 0.5, trackID: "/t/0")
        let source = FakeSource([info])
        let monitor = NowPlayingMonitor(source: source, runner: FakeRunner())
        _ = monitor.snapshot()
        for _ in 0..<100 where monitor.snapshot().current == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let screen = NowPlayingScreen(monitor: monitor, services: nil, settings: MemoryPageSettings())
        screen.draw(Canvas(width: Display.width, height: Display.height), context)

        _ = screen.handle(.tap(Point(105, 207)), context)  // play/pause
        _ = screen.handle(.tap(Point(178, 207)), context)  // next
        _ = screen.handle(.tap(Point(6 + 3 + 151, 166)), context)  // the middle of the seek bar
        _ = screen.handle(.swipe(.up, from: Point(160, 120)), context)
        for _ in 0..<100 where source.sent.count < 4 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(source.sent.count, 4, "\(source.sent)")
        XCTAssertEqual(source.sent[0], .playPause)
        XCTAssertEqual(source.sent[1], .next)
        guard case .seek(let t) = source.sent[2] else { return XCTFail("\(source.sent[2])") }
        XCTAssertEqual(t, 100, accuracy: 2)
        guard case .volume(let v) = source.sent[3] else { return XCTFail("\(source.sent[3])") }
        XCTAssertEqual(v, 0.55, accuracy: 0.001)

        XCTAssertTrue(screen.handle(.longPress(Point(60, 80)), context), "long press on the art switches the look")
    }

    func testNothingPlayingDrawsAndDoesNotCrashOnTaps() {
        let screen = NowPlayingScreen(monitor: NowPlayingMonitor(fixed: .init()), services: nil, settings: MemoryPageSettings())
        screen.draw(Canvas(width: Display.width, height: Display.height), context)
        _ = screen.handle(.tap(Point(105, 207)), context)
        _ = screen.handle(.tap(Point(160, 166)), context)
        XCTAssertEqual(screen.framesPerSecond <= 1, true)
    }
}
