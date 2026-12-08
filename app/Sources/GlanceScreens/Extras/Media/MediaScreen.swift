import Foundation
import GlanceCore

/// A slideshow of the PNG, QOI, GIF and JPEG files in a folder. Tap or
/// swipe up for the next picture, swipe down for the previous one, hold to
/// switch between fit, fill and the posterised holo look. Animated GIFs
/// play, and so do video files when ffmpeg is installed (`VideoPlayer`):
/// playback pauses while the page is not shown.
public final class MediaScreen: Screen {
    public let id = "media"
    public let title = "MEDIA"

    public let library: MediaLibrary
    public private(set) var index = 0
    public private(set) var fit: MediaFit
    private let settings: PageSettings
    /// Seconds a still picture stays up.
    public var stillDuration: TimeInterval = 15
    static let fitKey = "media.fit"
    static let revealTime = 0.5
    static let captionTime = 3.0

    private var shownAt: Double?
    private var previous: Bitmap?  // last frame drawn, for the reveal wipe
    private var lastFrame: Bitmap?
    private var cache: [String: Result<PreparedMedia, Error>] = [:]
    private var cacheOrder: [String] = []
    private var pending: Set<String> = []
    private let lock = NSLock()
    /// Decode the next picture on a background queue (off in tests and the
    /// simulator, where determinism matters more than latency).
    public var prefetch = true
    private var now = 0.0

    public init(directory: URL?, settings: PageSettings) {
        library = MediaLibrary(directory: directory)
        self.settings = settings
        fit = settings.integer(MediaScreen.fitKey).flatMap(MediaFit.init(rawValue:)) ?? .fit
    }

    // Video: the player for the current file and its playback clock, which
    // only runs while the page is drawn.
    private var player: VideoPlayer?
    private var playerKey = ""
    private var playClock = 0.0
    private var lastDrawn: Double?

    public var framesPerSecond: Int {
        if let shownAt, now - shownAt < MediaScreen.revealTime + 0.1 { return 12 }
        if let player, currentFile.map(MediaScreen.isVideo) == true { return max(1, Int(player.fps.rounded())) }
        if let item = currentPrepared(), case .success(let media) = item, media.isAnimated { return 12 }
        return 1
    }

    public var currentFile: URL? { library.files.isEmpty ? nil : library.files[index % library.files.count] }

    // MARK: Gestures

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        switch gesture {
        case .tap, .swipe(.up, _):
            advance(by: 1, at: context.time)
        case .swipe(.down, _):
            advance(by: -1, at: context.time)
        case .longPress:
            fit = MediaFit(rawValue: (fit.rawValue + 1) % MediaFit.allCases.count)!
            settings.set(fit.rawValue, for: MediaScreen.fitKey)
            shownAt = context.time
        default:
            return false
        }
        return true
    }

    /// For previews: shows picture `index` in a given look.
    func preset(index: Int, fit: MediaFit) {
        self.index = index
        self.fit = fit
        prefetch = false
    }

    /// Moves `steps` pictures forward (or back), wrapping around.
    public func advance(by steps: Int, at time: Double) {
        let n = library.files.count
        guard n > 0 else { return }
        index = ((index + steps) % n + n) % n
        previous = lastFrame
        shownAt = time
        playClock = 0
        player?.stop()
        player = nil
    }

    static func isVideo(_ url: URL) -> Bool { VideoReader.extensions.contains(url.pathExtension.lowercased()) }

    // MARK: Loading

    private func key(_ url: URL, _ theme: Theme?) -> String {
        "\(url.path)|\(fit.rawValue)|\(fit == .holo ? theme?.name ?? "" : "")"
    }

    private var lastTheme: Theme?

    private func currentPrepared() -> Result<PreparedMedia, Error>? {
        guard let url = currentFile else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return cache[key(url, lastTheme)]
    }

    private func load(_ url: URL, theme: Theme) -> Result<PreparedMedia, Error> {
        let k = key(url, theme)
        lock.lock()
        if let hit = cache[k] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let result = MediaScreen.prepare(url, fit: fit, theme: theme)
        store(result, for: k)
        return result
    }

    private static func prepare(_ url: URL, fit: MediaFit, theme: Theme) -> Result<PreparedMedia, Error> {
        Result {
            let decoded = try MediaLoader.decode(url)
            return MediaLoader.prepare(frames: decoded.frames, delays: decoded.delays, name: url.lastPathComponent, fit: fit, theme: theme)
        }
    }

    private func store(_ result: Result<PreparedMedia, Error>, for k: String) {
        lock.lock()
        defer { lock.unlock() }
        cache[k] = result
        pending.remove(k)
        cacheOrder.removeAll { $0 == k }
        cacheOrder.append(k)
        while cacheOrder.count > 3 { cache.removeValue(forKey: cacheOrder.removeFirst()) }
    }

    private func prefetchNext(theme: Theme) {
        guard prefetch, library.files.count > 1 else { return }
        let url = library.files[(index + 1) % library.files.count]
        let k = key(url, theme)
        lock.lock()
        let needed = cache[k] == nil && !pending.contains(k)
        if needed { pending.insert(k) }
        lock.unlock()
        guard needed else { return }
        let fit = self.fit
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = MediaScreen.prepare(url, fit: fit, theme: theme)
            self?.store(result, for: k)
        }
    }

    // MARK: Drawing

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        now = context.time
        lastTheme = context.theme
        if library.refresh(at: context.time), index >= library.files.count { index = 0 }
        guard let url = currentFile else {
            drawEmpty(canvas, context)
            return
        }
        if shownAt == nil || context.time < shownAt! { shownAt = context.time }
        let shown = context.time - shownAt!
        let theme = context.theme
        let gap = lastDrawn.map { context.time - $0 } ?? 0
        lastDrawn = context.time
        if MediaScreen.isVideo(url) {
            // The clock stands still while the page is away.
            playClock += max(0, min(gap, 0.25))
            drawVideo(url, canvas, context, shown: shown)
            return
        }

        switch load(url, theme: theme) {
        case .failure:
            HUD.background(canvas, context)
            HUD.icon(canvas, context, "failed", center: Point(160, 96), size: 24, tone: .danger)
            canvas.text("CAN'T READ THIS FILE", at: Point(160, 116), font: context.fonts.labelBold, theme.danger, align: .center)
            canvas.text(url.lastPathComponent, at: Point(160, 136), font: context.fonts.small, theme.textDim, align: .center, maxWidth: 290)
            if shown > 4 { advance(by: 1, at: context.time) }
            return
        case .success(let media):
            canvas.clear(theme.background)
            if fit == .fit { HUD.backplate(canvas, context, idle: true, tone: .dim) }
            let frame = media.frame(at: shown)
            canvas.draw(frame, at: media.origin)
            // Photographs may reach a board as JPEG. The posterised holo look
            // and pixel art (a small picture blown up) stay exact.
            if fit != .holo, !media.isPixelArt { canvas.markPhoto(Rect(media.origin.x, media.origin.y, frame.width, frame.height)) }
            // Opaque pictures need no blending; a transparent GIF frame
            // shows the theme background behind it.

            // Reveal wipe: the new picture scans in over the old one.
            if shown < MediaScreen.revealTime, let previous {
                let y = Int(Double(canvas.height) * shown / MediaScreen.revealTime)
                canvas.withClip(Rect(0, y, canvas.width, canvas.height - y)) { canvas.draw(previous, at: Point(0, 0)) }
                canvas.fill(Rect(0, y, canvas.width, 2), theme.accent)
                canvas.fill(Rect(0, y + 2, canvas.width, 1), theme.accent.faded(0.4))
            }

            // Caption for a few seconds after a change.
            if shown < MediaScreen.captionTime {
                var text = "\(media.name.uppercased())  \(fit.label)"
                if media.slowdown > 1.05 { text += String(format: "  %.1fX SLOWER FOR LINK", media.slowdown) }
                caption(text, canvas, context)
            }

            // Keep a copy of the screen for the next reveal.
            lastFrame = canvas.bitmap.copy()

            let hold = media.isAnimated ? MediaScreen.animationHold(media.duration) : stillDuration
            if shown >= hold, library.files.count > 1 { advance(by: 1, at: context.time) }
            prefetchNext(theme: theme)
        }
    }

    /// Index, name and `text` in a small plate at the bottom left, kept
    /// sharp on the board.
    private func caption(_ text: String, _ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        let n = library.files.count
        let text = "\(index % n + 1)/\(n)  \(text)"
        let font = context.fonts.tiny
        let w = min(canvas.width - 12, font.width(of: text) + 10)
        let r = Rect(6, canvas.height - 22, w, 14)
        canvas.fillChamfered(r, cut: 3, theme.background.alpha(225), corners: [.topLeft, .bottomRight])
        canvas.strokeChamfered(r, cut: 3, theme.accent.faded(0.7), corners: [.topLeft, .bottomRight])
        canvas.text(text, at: Point(r.x + 5, r.y + 3), font: font, theme.text, maxWidth: r.w - 8)
        canvas.markExact(r)
    }

    private func drawVideo(_ url: URL, _ canvas: Canvas, _ context: RenderContext, shown: Double) {
        let theme = context.theme
        let key = "\(url.path)|\(fit == .fill ? 1 : 0)"
        if player == nil || playerKey != key {
            player?.stop()
            player = VideoPlayer(url: url, placement: fit == .fill ? .fill : .fit)
            playerKey = key
        }
        guard let player else {
            HUD.background(canvas, context)
            HUD.icon(canvas, context, "failed", center: Point(160, 96), size: 24, tone: .danger)
            let reason = VideoReader.ffmpegPath() == nil ? "VIDEO NEEDS FFMPEG" : "CAN'T READ THIS VIDEO"
            canvas.text(reason, at: Point(160, 116), font: context.fonts.labelBold, theme.danger, align: .center)
            canvas.text(url.lastPathComponent, at: Point(160, 136), font: context.fonts.small, theme.textDim, align: .center, maxWidth: 290)
            if shown > 4 { advance(by: 1, at: context.time) }
            return
        }
        canvas.clear(.black)
        if var frame = player.frame(at: playClock) {
            if fit == .holo { frame = Poster.holo(frame, theme: theme) }
            canvas.draw(frame, at: Point(0, 0))
            if fit != .holo { canvas.markPhoto(Rect(0, 0, frame.width, frame.height)) }
        } else {
            canvas.text("LOADING", at: Point(160, 116), font: context.fonts.labelBold, theme.textDim, align: .center)
        }
        if shown < MediaScreen.revealTime, let previous {
            let y = Int(Double(canvas.height) * shown / MediaScreen.revealTime)
            canvas.withClip(Rect(0, y, canvas.width, canvas.height - y)) { canvas.draw(previous, at: Point(0, 0)) }
            canvas.fill(Rect(0, y, canvas.width, 2), theme.accent)
        }
        if shown < MediaScreen.captionTime { caption("\(url.lastPathComponent.uppercased())  \(fit.label)", canvas, context) }
        lastFrame = canvas.bitmap.copy()
        // Long videos play once, short ones loop for at least 10 s.
        let d = player.info.duration
        let hold = d <= 0 ? 60 : (d >= 10 ? d : MediaScreen.animationHold(d))
        if playClock >= hold, library.files.count > 1 { advance(by: 1, at: context.time) }
    }

    /// Whole loops of an animation lasting at least 10 s (at most 30 s).
    static func animationHold(_ duration: TimeInterval) -> TimeInterval {
        guard duration > 0 else { return 10 }
        let loops = max(1, (10 / duration).rounded(.up))
        return min(30, max(duration, loops * duration))
    }

    private func drawEmpty(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        let fonts = context.fonts
        canvas.clear(theme.background)
        HUD.backplate(canvas, context, idle: true, tone: .dim)
        HUD.emblem(canvas, context, Rect(130, 26, 60, 60), tone: .dim)
        canvas.text("NO PICTURES YET", at: Point(160, 96), font: fonts.titleLarge, theme.accent, align: .center)
        canvas.text("Drop pictures, GIFs or videos in", at: Point(160, 126), font: fonts.small, theme.textDim, align: .center)
        let path = library.directory.map { MediaScreen.displayPath($0) } ?? "the media folder (Glance settings)"
        canvas.text(path, at: Point(160, 142), font: fonts.body, theme.text, align: .center, maxWidth: 296)
        canvas.text("They appear here within ten seconds.", at: Point(160, 164), font: fonts.small, theme.textDim, align: .center)
        canvas.text("TAP NEXT   SWIPE BACK   HOLD FIT/FILL/HOLO", at: Point(160, 204), font: fonts.tiny, theme.textDim.faded(0.8), align: .center)
    }

    /// A path with the home folder written as `~`.
    static func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
