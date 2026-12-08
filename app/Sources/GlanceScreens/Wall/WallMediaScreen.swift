import Foundation
import GlanceCore

/// The media folder across the wall: pictures and videos cover the whole
/// wall (cropped to its shape, bezels included, so they line up), each new
/// one scanning in from the top as on the single-board page. Stills stay 15
/// seconds, animations and videos play at least 10 (videos of 10 s or more
/// play once). Tap for the next one, swipe down for the one before.
/// Pictures are marked as photos, so they travel to each board as JPEG.
public final class WallMediaScreen: WallScreen {
    public let id = "wall-media"
    public let title = "MEDIA"

    private let library: MediaLibrary
    private var geometry: WallGeometry?
    public var stillDuration = 15.0
    public var minimumPlay = 10.0

    private var index = 0
    private var current: Item?
    private var previous: Bitmap?
    private var shownAt = 0.0
    private var lastTime = 0.0
    private var advanceRequested = 0
    private var failures: Set<URL> = []

    enum Content {
        case frames([Bitmap], [Double])
        case video(VideoPlayer)
    }

    struct Item {
        var url: URL
        var content: Content
        var name: String
    }

    public init(directory: URL?) {
        library = MediaLibrary(directory: directory)
    }

    public func arrange(_ geometry: WallGeometry) {
        guard geometry != self.geometry else { return }
        self.geometry = geometry
        if let url = current?.url { current = nil; previous = nil; load(url) }
    }

    public var framesPerSecond: Int {
        guard let current else { return 1 }
        switch current.content {
        case .video(let v): return Int(v.fps.rounded())
        case .frames(let f, _): return f.count > 1 || previous != nil ? 10 : 1
        }
    }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        switch gesture {
        case .tap, .swipe(.up, _): advanceRequested = 1
        case .swipe(.down, _): advanceRequested = -1
        default: return false
        }
        return true
    }

    /// Stops a playing video (the page was removed).
    public func stop() {
        if case .video(let v)? = current?.content { v.stop() }
        current = nil
    }

    private var size: (w: Int, h: Int) { (geometry?.width ?? Display.width, geometry?.height ?? Display.height) }

    private func load(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        let (w, h) = size
        if VideoReader.extensions.contains(ext) {
            guard let player = VideoPlayer(url: url, placement: .fill, maxFPS: 12, width: w, height: h) else { failures.insert(url); return }
            current = Item(url: url, content: .video(player), name: url.deletingPathExtension().lastPathComponent)
            return
        }
        guard let decoded = try? MediaLoader.decode(url), !decoded.frames.isEmpty else { failures.insert(url); return }
        let frames = decoded.frames.map { WallMediaScreen.cover($0, w: w, h: h) }
        current = Item(url: url, content: .frames(frames, decoded.delays), name: url.deletingPathExtension().lastPathComponent)
    }

    /// Scales and crops `image` to fill w x h (smooth when shrinking,
    /// nearest neighbour when growing, as `Bitmap.scaled` does).
    static func cover(_ image: Bitmap, w: Int, h: Int) -> Bitmap {
        let scale = max(Double(w) / Double(image.width), Double(h) / Double(image.height))
        let sw = max(w, Int((Double(image.width) * scale).rounded())), sh = max(h, Int((Double(image.height) * scale).rounded()))
        // Pixel art (drawn 1.5 times its size or more) stays blocky; photographs are smoothed.
        let pixelArt = scale >= 1.5 && image.width * image.height <= 256 * 256
        let scaled = pixelArt ? image.scaled(width: sw, height: sh) : WallPicture.resampled(image, width: sw, height: sh)
        return WallGeometry.crop(scaled, Rect((sw - w) / 2, (sh - h) / 2, w, h))
    }

    private func duration(_ item: Item) -> Double {
        switch item.content {
        case .video(let v): return v.info.duration >= minimumPlay ? v.info.duration : max(minimumPlay, v.info.duration)
        case .frames(let f, let d): return f.count > 1 ? max(minimumPlay, d.reduce(0, +)) : stillDuration
        }
    }

    private func step(_ by: Int, at time: Double) {
        let files = library.files.filter { !failures.contains($0) }
        guard !files.isEmpty else { current = nil; return }
        if let item = current { previous = picture(item, at: time) }
        if case .video(let v)? = current?.content { v.stop() }
        index = ((index + by) % files.count + files.count) % files.count
        current = nil
        load(files[index])
        shownAt = time
    }

    private func picture(_ item: Item, at time: Double) -> Bitmap? {
        let t = time - shownAt
        switch item.content {
        case .video(let v): return v.frame(at: t)
        case .frames(let frames, let delays):
            guard frames.count > 1 else { return frames.first }
            let total = max(0.01, delays.reduce(0, +))
            var at = t.truncatingRemainder(dividingBy: total)
            for (f, d) in zip(frames, delays) {
                if at < d { return f }
                at -= d
            }
            return frames.last
        }
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let t = context.time
        if t < lastTime { shownAt = t }
        lastTime = t
        _ = library.refresh(at: t)
        if current == nil || advanceRequested != 0 {
            step(current == nil ? 0 : advanceRequested, at: t)
            advanceRequested = 0
        } else if let item = current, t - shownAt >= duration(item) {
            step(1, at: t)
        }
        canvas.clear(.black)
        guard let item = current, let image = picture(item, at: t) else {
            empty(canvas, context)
            return
        }
        // New pictures scan in from the top over the old one in a second.
        let reveal = min(1, (t - shownAt) / 1.0)
        let edge = Int(Double(canvas.height) * reveal)
        if let previous, reveal < 1 {
            canvas.draw(previous, at: .init(0, 0))
            canvas.withClip(Rect(0, 0, canvas.width, edge)) { canvas.draw(image, at: .init(0, 0)) }
            canvas.fill(Rect(0, edge - 2, canvas.width, 2), context.theme.accent)
        } else {
            canvas.draw(image, at: .init(0, 0))
            previous = nil
        }
        canvas.markPhoto(canvas.bounds)
        caption(canvas, context, item)
    }

    private func caption(_ canvas: Canvas, _ context: RenderContext, _ item: Item) {
        guard let g = geometry, let last = g.boards.last.flatMap({ g.screens[$0] }) else { return }
        let fonts = context.fonts, theme = context.theme
        let files = library.files.count
        let text = item.name.uppercased() + "  \(index + 1)/\(max(1, files))"
        let w = min(last.w - 16, fonts.tiny.width(of: text) + 16)
        let chip = Rect(last.maxX - w - 8, last.maxY - 22, w, 14)
        canvas.fillChamfered(chip, cut: 3, theme.background.alpha(220))
        canvas.text(text, at: Point(chip.x + 8, chip.y + 3), font: fonts.tiny, theme.text, maxWidth: chip.w - 12)
        canvas.markExact(chip)
    }

    private func empty(_ canvas: Canvas, _ context: RenderContext) {
        guard let g = geometry else { return }
        WallKit.background(canvas, context, g)
        let fonts = context.fonts, theme = context.theme
        if let r = g.boards.first.flatMap({ g.screens[$0] }) {
            canvas.text("NO MEDIA", at: Point(r.midX, r.y + 90), font: fonts.titleLarge, theme.textDim, align: .center)
            canvas.paragraph("Put pictures and videos in the media folder.", in: Rect(r.x + 40, r.y + 120, r.w - 80, 40),
                             font: fonts.labelSmall, theme.textDim, align: .center)
        }
    }
}
