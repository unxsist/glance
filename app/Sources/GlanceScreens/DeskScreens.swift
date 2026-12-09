import Foundation
import GlanceCockpit
import GlanceCore

// The deck and now-playing pages register here. The screens live in `Desk/`.

extension ScreenCatalog {
    static let deskScreens: [ScreenFactory] = [
        ScreenFactory("deck", name: "Deck",
                      summary: "Programmable keys: commands, apps, keys, webhooks, pages and agents, lit by live state (deck.json)") { env in
            DeckScreen(environment: env)
        },
        ScreenFactory("playing", name: "Now playing",
                      summary: "What is playing (Spotify, Music, any MPRIS player): cover, time, seek, volume, transport keys") { _ in
            NowPlayingScreen(settings: ExtrasServices.settings)
        },
    ]
    static let deskDefaultPages: [String] = ["deck", "playing"]
}

extension ScreensGallery {
    static let deskGallery: [Gallery.Entry] = DeskSamples.entries + DeskSamples.homeEntries
}

/// Sample data for the deck and now-playing gallery pages. Nothing here
/// runs a command: the runner answers every command with success.
enum DeskSamples {
    /// The simulator's wall clock (see glance-sim).
    static let simStart = Date(timeIntervalSince1970: 1_796_646_480)

    struct NoopRunner: HostRunner {
        func run(_ command: HostCommand, timeout: TimeInterval) async -> HostResult { HostResult(status: 0) }
    }

    struct NoopHTTP: DeckHTTPClient {
        func send(_ request: DeckHTTP, timeout: TimeInterval) async -> (status: Int?, body: String, error: String?) { (200, "", nil) }
    }

    static func services(nowPlaying: NowPlayingMonitor = NowPlayingMonitor(fixed: .init()), approvals: Set<String> = []) -> DeskServices {
        DeskServices(
            platform: LinuxDeskPlatform(environment: ["WAYLAND_DISPLAY": "wayland-1"], installed: ["wpctl", "xdg-open", "wtype"]),
            runner: NoopRunner(), http: NoopHTTP(), nowPlaying: nowPlaying, deckFile: nil,
            approvals: DeckApprovals(file: nil, approved: approvals))
    }

    // MARK: Deck

    /// A developer's own deck, as a user would write it in deck.json.
    static let customJSON = #"""
    {
      "columns": 4, "rows": 3,
      "pages": [
        { "name": "Studio", "keys": [
          { "label": "Lamp", "icon": "lamp", "tone": "warn",
            "http": "http://homeassistant.local:8123/api/services/light/toggle", "method": "POST",
            "headers": { "Authorization": "Bearer ${file:~/.config/glance/ha-token}" }, "body": { "entity_id": "light.desk" },
            "state": { "http": "http://homeassistant.local:8123/api/states/light.desk",
                       "headers": { "Authorization": "Bearer ${file:~/.config/glance/ha-token}" }, "field": "state", "on": "^on$" } },
          { "label": "Build", "icon": "code", "run": "make -C ~/src/app", "timeout": 600,
            "state": { "run": "~/bin/last-build-status", "interval": 30 } },
          { "label": "Tests", "icon": "test", "run": "swift test", "cwd": "~/src/glance/app", "timeout": 900 },
          { "label": "Deploy", "icon": "deploy", "tone": "danger", "run": "./deploy.sh production", "cwd": "~/src/app", "confirm": true },
          { "label": "Fix CI", "icon": "agent", "tone": "accent2", "launch": "Fix CI" },
          { "label": "PRs", "icon": "git", "open": "https://github.com/pulls",
            "state": { "run": "gh pr list --json number --jq length", "show": true, "interval": 120 } },
          { "label": "Camera", "icon": "camera", "iconLit": "camera-off", "tone": "danger", "keys": "ctrl+shift+v" },
          { "label": "Standup", "icon": "calendar", "open": "https://meet.example.com/standup" },
          { "label": "Coffee", "icon": "coffee", "tone": "warn", "text": "brb, coffee" },
          { "label": "Fan", "icon": "fan", "http": "http://10.0.0.40/relay/0?turn=toggle",
            "state": { "http": "http://10.0.0.40/relay/0", "field": "ison", "on": "true" } },
          { "label": "Logs", "icon": "bug", "run": "journalctl --user -n 50 > /tmp/glance-logs.txt && xdg-open /tmp/glance-logs.txt" },
          { "label": "Focus", "icon": "timer", "tone": "ok", "steps": [
              { "keys": "ctrl+alt+d" }, { "page": "focus" } ] }
        ] }
      ]
    }
    """#

    static var customDocument: DeckDocument { (try? DeckParser.parse(Data(customJSON.utf8))) ?? DeckDocument(pages: []) }

    static let brokenJSON = #"""
    { "pages": [ { "name": "Home", "keys": [
      { "label": "Lamp", "icon": "lamp", "http": "homeassistant.local/api/services/light/toggle" },
      { "label": "Mute", "icon": "mute", "media": "mute", "state": "muted" },
      { "label": "Build", "icon": "code", "run": "make", "keys": "ctrl+b" },
      { "label": "Music", "icon": "music", "page": "playing" }
    ] } ] }
    """#

    /// A built-in deck screen with some keys in a state.
    static func defaultDeck(page: Int = 0, setup: (DeckScreen) -> Void = { _ in }) -> Screen {
        let screen = DeckScreen(services: services(), now: { simStart })
        screen.stage(page: page)
        let doc = screen.document
        func id(_ page: Int, _ slot: Int) -> String {
            DeckScreen.keyID(page: page, slot: slot, doc.pages[page].keys[slot]!)
        }
        // Playing, output at 45%, microphone muted.
        screen.runtime.preset(id(0, 1), DeckKeyStatus(reading: KeyReading(lit: true)))
        screen.runtime.preset(id(0, 6), DeckKeyStatus(reading: KeyReading(lit: false, value: "45%")))
        screen.runtime.preset(id(0, 7), DeckKeyStatus(reading: KeyReading(lit: true)))
        // System page values.
        if doc.pages.count > 1 {
            for (slot, value) in [(0, "0.42"), (1, "212G"), (2, "3d 4h"), (3, "192.168.1.20")] {
                screen.runtime.preset(id(1, slot), DeckKeyStatus(reading: KeyReading(lit: false, value: value)))
            }
        }
        setup(screen)
        return screen
    }

    static func customDeck(_ setup: (DeckScreen, (Int) -> String) -> Void = { _, _ in }) -> Screen {
        let doc = customDocument
        // Everything but the Fan key has been approved on this board.
        let approved = Set(doc.pages[0].keys.compactMap { $0 }.filter { $0.label != "Fan" }.map(\.fingerprint))
        let screen = DeckScreen(services: services(approvals: approved), fixed: doc, now: { simStart })
        screen.stage()
        func id(_ slot: Int) -> String { DeckScreen.keyID(page: 0, slot: slot, doc.pages[0].keys[slot]!) }
        screen.runtime.preset(id(0), DeckKeyStatus(reading: KeyReading(lit: true)))
        screen.runtime.preset(id(1), DeckKeyStatus(reading: KeyReading(lit: true, value: "PASS", tone: .ok)))
        screen.runtime.preset(id(5), DeckKeyStatus(reading: KeyReading(lit: false, value: "3")))
        setup(screen, id)
        return screen
    }

    // MARK: Now playing

    static let sampleArtDirectory: URL? = ExtrasServices.sampleMediaDirectory?.deletingLastPathComponent().appendingPathComponent("sample-art")

    static func cover(_ name: String) -> Bitmap? {
        guard let url = sampleArtDirectory?.appendingPathComponent(name), let data = try? Data(contentsOf: url),
              let image = try? Bitmap(png: data) else { return nil }
        return Artwork.square(image, side: Artwork.size)
    }

    static let track = NowPlayingInfo(
        playerID: "org.mpris.MediaPlayer2.spotify", playerName: "Spotify", state: .playing,
        title: "Midnight Compile", artist: "The Race Conditions", album: "Undefined Behaviour",
        artworkURL: "sample:cover-a", duration: 247, position: 83, sampledAt: simStart, volume: 0.62, trackID: "/sample/1")

    static func playing(_ info: NowPlayingInfo?, cover: String? = "cover-a.png", players: [NowPlayingInfo]? = nil, look: ArtworkLook = .duotone,
                        ready: Bool = true, systemVolume: Double? = nil) -> Screen {
        var snap = NowPlayingMonitor.Snapshot(players: players ?? (info.map { [$0] } ?? []), current: info, artwork: cover.flatMap(DeskSamples.cover), ready: ready)
        snap.artworkURL = info?.artworkURL
        let monitor = NowPlayingMonitor(fixed: snap)
        let screen = NowPlayingScreen(monitor: monitor, services: services(nowPlaying: monitor), settings: MemoryPageSettings(), date: { simStart })
        screen.stage(look: look, systemVolume: systemVolume)
        return screen
    }

    static var entries: [Gallery.Entry] {
        var paused = track
        paused.state = .paused
        paused.position = 151
        var long = track
        long.title = "A Very Long Track Title That Has To Wrap Onto Two Lines"
        long.artist = "Orchestra of the Infinite Scroll and Friends"
        long.album = "Live at the End of the Buffer (Deluxe Edition)"
        long.playerName = "Mozilla Firefox"
        var stream = track
        stream.title = "Lo-fi beats to compile to"
        stream.artist = "Radio Station 24/7"
        stream.album = ""
        stream.duration = nil
        stream.canSeek = false
        stream.canGoNext = false
        stream.canGoPrevious = false
        stream.volume = nil
        stream.artworkURL = nil
        stream.playerName = "mpv"
        var second = track
        second.playerID = "org.mpris.MediaPlayer2.mpv.instance1"
        second.playerName = "mpv"
        second.state = .paused
        var ambient = track
        ambient.title = "Teal Ring"
        ambient.artist = "Low Earth Orbit"
        ambient.album = "Still Water"
        ambient.artworkURL = "sample:cover-b"
        return [
            Gallery.Entry("deck", "Deck, built-in: media, volume, mic, apps, pages; state keys lit") { defaultDeck() },
            Gallery.Entry("deck-system", "Deck, built-in second page: live values and page jumps") { defaultDeck(page: 1) },
            Gallery.Entry("deck-pressed", "Deck, a key held down") {
                defaultDeck { $0.setPressed(Point(118, 60)) }
            },
            Gallery.Entry("deck-custom", "Deck from a user's deck.json: lamp via Home Assistant, build state, PR count, deploy") { customDeck() },
            Gallery.Entry("deck-running", "Deck, a long command running and one just done") {
                customDeck { screen, id in
                    screen.runtime.preset(id(2), DeckKeyStatus(phase: .running(since: simStart.addingTimeInterval(-12))))
                    screen.runtime.preset(id(4), DeckKeyStatus(phase: .done(at: simStart, message: "launched Fix CI")))
                }
            },
            Gallery.Entry("deck-failed", "Deck, a command failed: the key and a banner say why") {
                customDeck { screen, id in
                    screen.runtime.preset(id(3), DeckKeyStatus(phase: .failed(at: simStart, reason: "exit 1: kubectl: context prod not found")))
                }
            },
            Gallery.Entry("deck-approve", "Deck, first press of a new key from deck.json: what it runs, allow once") {
                customDeck { screen, _ in
                    let key = customDocument.pages[0].keys[9]!
                    screen.stage(sheet: .approve(key, id: "", action: key.action, side: 1))
                }
            },
            Gallery.Entry("deck-confirm", "Deck, a key marked confirm asks before it acts") {
                customDeck { screen, _ in
                    let key = customDocument.pages[0].keys[3]!
                    screen.stage(sheet: .confirm(key, id: "", action: key.action!, side: 1))
                }
            },
            Gallery.Entry("deck-hold", "Deck, a hold-to-run key was only tapped") {
                defaultDeck { $0.stage(banner: ("Long-press Lock to run it", .accent, "more")) }
            },
            Gallery.Entry("deck-broken", "Deck, deck.json with mistakes: broken keys and a problem tag") {
                let doc = (try? DeckParser.parse(Data(brokenJSON.utf8))) ?? DeckDocument(pages: [])
                let screen = DeckScreen(services: services(), fixed: doc, now: { simStart })
                screen.stage(banner: ("2 problem(s) in deck.json. Tap the title.", .warn, "needs-you"))
                return screen
            },
            Gallery.Entry("deck-problems", "Deck, the list of problems in deck.json") {
                let doc = (try? DeckParser.parse(Data(brokenJSON.utf8))) ?? DeckDocument(pages: [])
                let screen = DeckScreen(services: services(), fixed: doc, now: { simStart })
                screen.stage(sheet: .problems(doc.warnings))
                return screen
            },
            Gallery.Entry("deck-locked", "Deck, deck.json writable by others: code-running keys are locked") {
                let screen = DeckScreen(services: services(), fixed: customDocument, trustProblem: "deck file is writable by others (chmod go-w)", now: { simStart })
                screen.stage()
                return screen
            },
            Gallery.Entry("playing", "Now playing: cover in duotone, time, seek, volume, transport") { playing(track) },
            Gallery.Entry("playing-color", "Now playing, cover in full colour (for the JPEG link)") { playing(track, look: .color) },
            Gallery.Entry("playing-paused", "Now playing, paused") { playing(paused) },
            Gallery.Entry("playing-ambient", "Now playing, another cover") { playing(ambient, cover: "cover-b.png") },
            Gallery.Entry("playing-long", "Now playing, long title, artist and album") { playing(long, cover: "cover-c.png") },
            Gallery.Entry("playing-stream", "Now playing, a stream with no cover, length or skip") { playing(stream, cover: nil, systemVolume: 0.4) },
            Gallery.Entry("playing-players", "Now playing, two players running") { playing(track, players: [track, second]) },
            Gallery.Entry("playing-idle", "Now playing, nothing running: standby with the clock") { playing(nil, cover: nil, systemVolume: 0.45) },
            Gallery.Entry("playing-tuning", "Now playing, before the first answer") { playing(nil, cover: nil, ready: false) },
            Gallery.Entry("kit-icons-deck", "The deck and media icons, 24 and 16 px") { DeckIconsScreen() },
        ]
    }
}

/// The icons added for the deck, like `kit-icons`.
final class DeckIconsScreen: Screen {
    let id = "kit-icons-deck"
    let title = "ICONS"

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        HUD.background(canvas, context)
        let area = HUD.header(canvas, context, title: "Deck icons", trailing: "24 / 16 px")
        let columns = 6
        let cellW = area.w / columns, cellH = 34
        for (i, name) in DeskKit.iconNames.enumerated() {
            let x = area.x + (i % columns) * cellW + 4, y = area.y + 3 + (i / columns) * cellH
            let tone: HUD.Tone = i < 12 ? .accent : (i < 24 ? .accent2 : .ok)
            HUD.icon(canvas, context, name, at: Point(x, y), size: 24, tone: tone)
            HUD.icon(canvas, context, name, at: Point(x + 28, y + 8), size: 16, tone: tone)
            canvas.text(name.uppercased(), at: Point(x, y + 25), font: context.fonts.tiny, context.theme.textDim, maxWidth: cellW - 4)
        }
    }
}
