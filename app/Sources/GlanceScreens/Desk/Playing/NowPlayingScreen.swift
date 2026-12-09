import Foundation
import GlanceCore

/// How the cover is drawn.
public enum ArtworkLook: Int, CaseIterable, Sendable {
    /// Banded in the theme's colours: cheap on today's link.
    case duotone = 0
    /// The real picture (best once the link carries JPEG).
    case color = 1
}

/// What is playing, as a piece of hi-fi: the cover in a machined window,
/// title, artist and album, a display window with the time, a seek bar, a
/// volume knob, and transport keys. With nothing playing it stands by with
/// the clock in its display.
///
/// Tap the seek bar to jump, swipe up or down for volume, hold the cover to
/// switch between duotone and full colour (remembered), tap the title strip
/// to show another running player.
public final class NowPlayingScreen: Screen {
    public let id = "playing"
    public let title = "PLAYING"

    /// What to play, said the way each system lists its players.
    static func hint(platform: String?) -> String {
        switch platform {
        case "macos": return "Play something in Music or Spotify."
        case "windows": return "Play something in any app with media controls: Spotify, a browser, Media Player, VLC."
        default: return "Play something in any MPRIS player: Spotify, a browser, mpv, VLC."
        }
    }

    let monitor: NowPlayingMonitor
    let services: DeskServices?
    let settings: PageSettings
    public private(set) var look: ArtworkLook
    private var pressed: Point?
    private var hits: [String: Rect] = [:]
    private var banner: (text: String, tone: HUD.Tone, icon: String, until: Double?)?
    private var time = 0.0
    private var prepared: (key: String, image: Bitmap)?
    private let controls = ControlQueue()
    /// The system volume when the player has none of its own.
    private var systemVolume: Double?
    private var systemVolumeAt = -Double.infinity
    let date: () -> Date

    static let lookKey = "playing.look"
    /// The look on first use. Full colour: a board whose firmware decodes JPEG
    /// gets the cover cheaply, an older one still fits it in one repaint.
    public nonisolated(unsafe) static var defaultLook: ArtworkLook = .color

    public init(monitor: NowPlayingMonitor, services: DeskServices?, settings: PageSettings, date: @escaping () -> Date = Date.init) {
        self.monitor = monitor
        self.services = services
        self.settings = settings
        self.date = date
        look = settings.integer(NowPlayingScreen.lookKey).flatMap(ArtworkLook.init(rawValue:)) ?? NowPlayingScreen.defaultLook
    }

    public convenience init(services: DeskServices = .shared, settings: PageSettings) {
        self.init(monitor: services.nowPlaying, services: services, settings: settings)
    }

    public var framesPerSecond: Int {
        if controls.isBusy || banner != nil { return 6 }
        return monitor.snapshot(now: date()).current?.state == .playing ? 1 : 1
    }

    public func setPressed(_ point: Point?) { pressed = point }

    // MARK: Layout

    static let artRect = Rect(6, 27, 124, 124)
    static let seekRect = Rect(6, 160, 308, 12)
    static let seekHit = Rect(0, 152, 320, 28)
    static let keyTop = 182
    static let keyHeight = 50

    static let keys: [(id: String, x: Int, w: Int)] = [
        ("previous", 4, 58), ("play", 66, 80), ("next", 150, 58), ("down", 212, 50), ("up", 266, 50),
    ]

    // MARK: Drawing

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        time = context.time
        controls.drain { text in self.banner = (text, .danger, "failed", nil) }
        let snap = monitor.snapshot(now: date())
        let info = snap.current
        let theme = context.theme
        let fonts = context.fonts
        HUD.background(canvas, context)
        let others = snap.players.count
        let trailing = info.map { others > 1 ? "\($0.playerName.uppercased()) \(index(of: $0, in: snap) + 1)/\(others)" : $0.playerName.uppercased() }
        HUD.header(canvas, context, title: "Now playing", trailing: trailing)
        hits = [:]

        let now = context.date
        let playing = info?.state == .playing
        let hasTrack = info?.hasTrack ?? false
        let tone: HUD.Tone = playing ? .accent : (hasTrack ? .warn : .dim)

        // Cover in its window.
        let art = NowPlayingScreen.artRect
        let opening = DeskKit.artOpening(context, art)
        canvas.fill(opening, theme.background)
        if hasTrack, let image = snap.artwork {
            let key = "\(snap.artworkURL ?? "")|\(theme.name)|\(look.rawValue)|\(playing)|\(opening.w)x\(opening.h)"
            if prepared?.key != key {
                let scaled = image.scaled(width: opening.w, height: opening.h)
                prepared = (key, look == .duotone ? Artwork.duotone(scaled, theme: theme, dimmed: !playing) : Artwork.color(scaled, theme: theme, dimmed: !playing))
            }
            if let p = prepared {
                canvas.draw(p.image, at: Point(opening.x, opening.y))
                // A full-colour cover is a photograph: the link may send it as JPEG.
                if look == .color { canvas.markPhoto(Rect(opening.x, opening.y, p.image.width, p.image.height)) }
            }
        } else {
            placeholder(canvas, context, opening, info: info, ready: snap.ready)
        }
        DeskKit.artBezel(canvas, context, art, tone: playing ? .accent : .dim)

        // Text column.
        let col = Rect(138, 27, 176, 84)
        var y = col.y + 1
        let stateText: String
        if !snap.ready { stateText = "tuning" } else if let info, hasTrack { stateText = info.state.rawValue } else { stateText = "standby" }
        HUD.badge(canvas, context, at: Point(col.x, y), text: stateText, tone: playing ? .ok : (hasTrack ? .warn : .dim))
        y += 16
        if let info, hasTrack {
            let titleLines = CockpitStyle.wrap(info.title.isEmpty ? "Untitled" : info.title, font: fonts.heading, width: col.w, maxLines: 2)
            for line in titleLines {
                canvas.text(line, at: Point(col.x, y), font: fonts.heading, theme.text, maxWidth: col.w)
                y += fonts.heading.lineHeight - 2
            }
            y += 2
            if !info.artist.isEmpty {
                canvas.text(info.artist, at: Point(col.x, y), font: fonts.label, tone == .dim ? theme.textDim : tone.color(theme), maxWidth: col.w)
                y += fonts.label.lineHeight
            }
            if !info.album.isEmpty, y + fonts.small.lineHeight <= 112 {
                canvas.text(info.album, at: Point(col.x, y), font: fonts.small, theme.textDim, maxWidth: col.w)
            }
        } else {
            canvas.text(snap.problem != nil ? "NO ACCESS" : snap.ready ? "NOTHING PLAYING" : "LISTENING", at: Point(col.x, y), font: fonts.heading, theme.text, maxWidth: col.w)
            y += fonts.heading.lineHeight + 2
            let hint = snap.problem ?? NowPlayingScreen.hint(platform: services?.platform.name)
            canvas.paragraph(hint, in: Rect(col.x, y, col.w, 40), font: fonts.small, theme.textDim, maxLines: 3)
        }

        // Display window: time, or the clock while standing by.
        let lcd = Rect(138, 113, 128, 38)
        let glass = DeskKit.lcd(canvas, context, lcd, tone: playing ? .accent : .dim)
        let position = info?.position(at: now)
        if let info, hasTrack, let position {
            let left = NowPlayingFormat.time(position)
            let right = info.duration.map { NowPlayingFormat.remaining(position, of: $0) } ?? "LIVE"
            let font = fonts.title
            let ty = glass.midY - font.lineHeight / 2
            XKit.digits(canvas, left, at: Point(glass.x + 2, ty), font: font, playing ? theme.accent : theme.warn, align: .left)
            XKit.digits(canvas, right, at: Point(glass.maxX - 1, ty + 1), font: fonts.labelBold, theme.textDim, align: .right)
        } else {
            let clock = Self.clockFormatter.string(from: context.date)
            XKit.digits(canvas, clock, at: Point(glass.midX, glass.midY - fonts.title.lineHeight / 2), font: fonts.title, theme.textDim, align: .center)
        }

        // Volume knob.
        let volume = info?.volume ?? systemVolume
        DeskKit.knob(canvas, context, center: Point(291, 132), radius: 17, level: volume, tone: playing ? .accent2 : .dim)
        refreshSystemVolume(info)

        // Seek bar.
        drawSeek(canvas, context, info: info, position: position, tone: playing ? .accent : .dim)

        // Transport keys.
        for key in NowPlayingScreen.keys {
            let rect = Rect(key.x, NowPlayingScreen.keyTop, key.w, NowPlayingScreen.keyHeight)
            let enabled = enabled(key.id, info)
            let isPlay = key.id == "play"
            let down = enabled && (pressed.map(rect.contains) ?? false)
            let litPlay = isPlay && playing
            let state: DeskKit.CapState = down ? .pressed : (litPlay ? .lit : .idle)
            let keyTone: HUD.Tone = enabled ? (isPlay ? .accent : .accent) : .dim
            let face = DeskKit.keycap(canvas, context, rect, state: state, tone: keyTone)
            let icon: String
            switch key.id {
            case "previous": icon = "previous"
            case "next": icon = "next"
            case "play": icon = playing ? "pause" : "play"
            default: icon = key.id == "up" ? "volume" : "mute"
            }
            let iconTone: HUD.Tone = down ? .dim : (enabled ? keyTone : .dim)
            if key.id == "up" || key.id == "down" {
                HUD.icon(canvas, context, "volume", center: Point(face.midX - 6, face.midY), size: 16, tone: iconTone)
                canvas.text(key.id == "up" ? "+" : "-", at: Point(face.midX + 9, face.midY - fonts.heading.lineHeight / 2), font: fonts.heading,
                            down ? theme.background : (enabled ? theme.text : theme.textDim), align: .center)
            } else {
                HUD.icon(canvas, context, icon, center: Point(face.midX, face.midY), size: 24, tone: iconTone)
            }
            if enabled { hits[key.id] = rect }
        }

        if let b = banner {
            if b.until == nil { banner = (b.text, b.tone, b.icon, context.time + 3) }
            if let until = banner?.until, context.time > until { banner = nil } else {
                HUD.toast(canvas, context, Rect(6, 26, 308, 32), text: b.text, icon: b.icon, tone: b.tone)
            }
        }
    }

    private func index(of info: NowPlayingInfo, in snap: NowPlayingMonitor.Snapshot) -> Int {
        snap.players.map(\.playerID).sorted().firstIndex(of: info.playerID) ?? 0
    }

    static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private func placeholder(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, info: NowPlayingInfo?, ready: Bool) {
        let theme = context.theme
        // A dark glass with the holo scanline and a large glyph: no cover, or no player.
        canvas.fill(rect, theme.panel.mixed(with: theme.background, 0.5))
        var y = rect.y + 2
        while y < rect.maxY {
            canvas.fill(Rect(rect.x, y, rect.w, 1), theme.background.faded(0.6))
            y += 3
        }
        let playing = info?.state == .playing
        HUD.icon(canvas, context, "music", center: Point(rect.midX, rect.midY - 8), size: 48, tone: playing ? .accent2 : .dim)
        let text = info?.hasTrack == true ? "NO COVER" : (ready ? "NO SIGNAL" : "TUNING")
        canvas.text(text, at: Point(rect.midX, rect.midY + 24), font: context.fonts.tiny, playing ? theme.accent2 : theme.textDim, align: .center)
    }

    private func drawSeek(_ canvas: Canvas, _ context: RenderContext, info: NowPlayingInfo?, position: TimeInterval?, tone: HUD.Tone) {
        let theme = context.theme
        let rect = NowPlayingScreen.seekRect
        let inner = HUD.frame(canvas, context, "track", rect, tone: .dim) ?? rect.inset(1)
        var fraction = 0.0
        if let position, let duration = info?.duration, duration > 0 { fraction = min(1, position / duration) }
        let w = Int(Double(inner.w) * fraction)
        if w > 0 { canvas.fill(Rect(inner.x, inner.y, w, inner.h), tone.color(theme)) }
        if info?.duration != nil {
            // The playhead: a bright notch standing proud of the track.
            let x = inner.x + w
            canvas.fill(Rect(x - 1, rect.y - 3, 3, rect.h + 6), tone == .dim ? theme.textDim : theme.text)
            if info?.canSeek == true { hits["seek"] = NowPlayingScreen.seekHit }
        }
        // Quarter marks.
        for q in 1..<4 {
            canvas.fill(Rect(inner.x + inner.w * q / 4, rect.maxY + 1, 1, 2), theme.edge)
        }
    }

    private func enabled(_ id: String, _ info: NowPlayingInfo?) -> Bool {
        switch id {
        case "previous": return info?.canGoPrevious ?? false
        case "next": return info?.canGoNext ?? false
        case "play": return info.map { $0.canPlay || $0.canPause } ?? false
        default: return info?.volume != nil || services != nil
        }
    }

    /// With no player volume, show the system's (asked every 5 s while visible).
    private func refreshSystemVolume(_ info: NowPlayingInfo?) {
        guard info?.volume == nil, let services, time - systemVolumeAt > 5 || time < systemVolumeAt,
              let command = services.platform.probeCommand(.volume) else { return }
        systemVolumeAt = time
        let platform = services.platform, runner = services.runner
        controls.background { [weak self] in
            let r = await runner.run(command, timeout: 3)
            let reading = platform.readProbe(.volume, r)
            let level = reading?.value.flatMap { Double($0.replacingOccurrences(of: "%", with: "")) }.map { $0 / 100 }
            return { self?.systemVolume = reading?.lit == false ? 0 : level }
        }
    }

    // MARK: Input

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        time = context.time
        let info = monitor.snapshot(now: date()).current
        switch gesture {
        case .tap(let p):
            if p.y < 24 {
                monitor.showNextPlayer()
                return true
            }
            if let seek = hits["seek"], seek.contains(p), let info, let duration = info.duration {
                let inner = NowPlayingScreen.seekRect.inset(dx: 3, dy: 0)
                let f = max(0, min(1, Double(p.x - inner.x) / Double(max(1, inner.w))))
                send(.seek(to: f * duration))
                return true
            }
            guard let id = hits.first(where: { $0.key != "seek" && $0.value.contains(p) })?.key else { return false }
            switch id {
            case "previous": send(.previous)
            case "next": send(.next)
            case "play": send(.playPause)
            case "up": changeVolume(+1, info)
            case "down": changeVolume(-1, info)
            default: return false
            }
            return true
        case .swipe(.up, _):
            changeVolume(+1, info)
            return true
        case .swipe(.down, _):
            changeVolume(-1, info)
            return true
        case .longPress(let p) where NowPlayingScreen.artRect.contains(p):
            look = look == .duotone ? .color : .duotone
            settings.set(look.rawValue, for: NowPlayingScreen.lookKey)
            prepared = nil
            return true
        default:
            return false
        }
    }

    private func send(_ control: MediaControl) {
        let monitor = self.monitor
        controls.run { try await monitor.send(control) }
    }

    /// Player volume when the player has one, else the system mixer.
    private func changeVolume(_ direction: Int, _ info: NowPlayingInfo?) {
        if let v = info?.volume {
            send(.volume(max(0, min(1, v + 0.05 * Double(direction)))))
            return
        }
        guard let services else { return }
        let key: MediaKey = direction > 0 ? .volumeUp : .volumeDown
        guard case .success(let command) = services.platform.media(key) else { return }
        let runner = services.runner
        systemVolume = systemVolume.map { max(0, min(1, $0 + 0.05 * Double(direction))) }
        systemVolumeAt = time - 4.5  // read the real level back shortly
        controls.run {
            let r = await runner.run(command, timeout: 3)
            if !r.succeeded { throw DeskError(r.failureReason) }
        }
    }

    /// Gallery: a fixed look.
    func stage(look: ArtworkLook, systemVolume: Double? = nil) {
        self.look = look
        self.systemVolume = systemVolume
        systemVolumeAt = .infinity
    }
}

/// Control calls off the drawing queue; failures come back as banners on
/// the next frame.
private final class ControlQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private var failures: [String] = []
    private var followUps: [() -> Void] = []

    var isBusy: Bool { lock.locked { running > 0 } }

    /// Controls run one after another, in the order they were tapped.
    private var tail: Task<Void, Never>?

    func run(_ work: @escaping @Sendable () async throws -> Void) {
        lock.locked {
            running += 1
            let previous = tail
            tail = Task.detached { [self] in
                await previous?.value
                await self.perform(work)
            }
        }
    }

    private func perform(_ work: @escaping @Sendable () async throws -> Void) async {
        var failure: String?
        do { try await work() } catch { failure = "\(error)" }
        lock.locked {
            running -= 1
            if let failure { failures.append(failure) }
        }
    }

    /// Runs `work` and applies the closure it returns on the drawing queue.
    func background(_ work: @escaping @Sendable () async -> (() -> Void)) {
        Task.detached { [self] in
            let apply = await work()
            lock.locked { followUps.append(apply) }
        }
    }

    func drain(_ failed: (String) -> Void) {
        let (f, u) = lock.locked { () -> ([String], [() -> Void]) in
            defer {
                failures.removeAll()
                followUps.removeAll()
            }
            return (failures, followUps)
        }
        for apply in u { apply() }
        if let last = f.last { failed(last) }
    }
}
