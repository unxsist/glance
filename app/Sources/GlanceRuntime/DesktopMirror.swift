import Foundation
import GlanceCore
import GlanceScreens

/// The screen mirror page for an app that captures the screen itself and
/// sends the frames over the studio socket (the desktop app: the system's
/// own screen picker, then `mirrorFrame`). The Mac app has its own page
/// with the same id (ScreenCapture); when the host app adds one through
/// `Options.extraPages`, that one is used instead.
public final class DesktopMirror: @unchecked Sendable {
    public static let pageID = "screen-mirror"

    public enum Look: String, Sendable {
        case holo
        case colour
    }

    /// A frame older than this means nobody is sharing any more.
    static let stale = 3.0

    private let lock = NSLock()
    private var frame: Bitmap?
    private var received: Date?
    private var _look: Look = .holo
    private var _fps = 4

    public init() {}

    /// Holo (posterised in the board's theme) or colour.
    public var look: Look {
        get { lock.withLock { _look } }
        set { lock.withLock { _look = newValue } }
    }

    /// Frames per second the app sends and the page redraws at, 1 to 10.
    public var fps: Int {
        get { lock.withLock { _fps } }
        set { lock.withLock { _fps = max(1, min(10, newValue)) } }
    }

    /// Takes the newest frame (the display's size).
    public func push(_ bitmap: Bitmap, at date: Date = Date()) {
        lock.withLock {
            frame = bitmap
            received = date
        }
    }

    /// The newest frame, unless it is stale.
    public func latest(now: Date = Date()) -> Bitmap? {
        lock.withLock {
            guard let frame, let received, now.timeIntervalSince(received) < DesktopMirror.stale else { return nil }
            return frame
        }
    }

    public var isLive: Bool { latest() != nil }

    func factory() -> ScreenFactory {
        ScreenFactory(DesktopMirror.pageID, name: "Screen mirror",
                      summary: "A screen or window of this computer, live; tap to switch colour and holo") { [self] _ in
            DesktopMirrorScreen(feed: self)
        }
    }
}

extension GlanceEngine {
    /// Whether any board shows the mirror page now: the app sends frames
    /// only then.
    public var mirrorWanted: Bool {
        boards.contains { $0.page == DesktopMirror.pageID }
    }
}

/// Draws the newest frame, or what to do when there is none.
final class DesktopMirrorScreen: Screen {
    let id = DesktopMirror.pageID
    let title = "MIRROR"
    let feed: DesktopMirror
    private var cache: (source: Bitmap, theme: String, look: DesktopMirror.Look, out: Bitmap)?

    init(feed: DesktopMirror) {
        self.feed = feed
    }

    var framesPerSecond: Int {
        // Colour frames of a desktop are large; more than 4 a second only
        // queues stale ones on a serial line.
        feed.look == .holo ? feed.fps : min(feed.fps, 4)
    }

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        guard let bitmap = feed.latest() else {
            HUD.background(canvas, context)
            let area = HUD.header(canvas, context, title: "SCREEN MIRROR")
            let panel = Rect(12, area.y + 14, Display.width - 24, area.h - 30)
            let content = HUD.panel(canvas, context, panel, tone: .accent, highlighted: false)
            HUD.icon(canvas, context, "monitor", at: Point(content.x + 6, content.y + 6), size: 24, tone: .accent)
            canvas.text("SHARE A SCREEN", at: Point(content.x + 40, content.y + 9), font: context.fonts.labelBold,
                        context.theme.accent, maxWidth: content.w - 46)
            _ = canvas.paragraph("In the Glance app: Settings, Screen mirror, Share a screen. Pick a screen or a window; it shows here.",
                                 in: Rect(content.x + 6, content.y + 40, content.w - 12, content.h - 44),
                                 font: context.fonts.label, context.theme.text, lineSpacing: 2)
            return
        }
        let look = feed.look
        if let c = cache, c.source === bitmap, c.theme == context.theme.name, c.look == look {
            canvas.draw(c.out, at: Point(0, 0))
            return
        }
        let out = look == .holo ? Poster.holo(bitmap, theme: context.theme) : bitmap
        cache = (bitmap, context.theme.name, look, out)
        HUD.background(canvas, context)
        canvas.draw(out, at: Point((Display.width - out.width) / 2, (Display.height - out.height) / 2))
    }

    func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard case .tap = gesture else { return false }
        feed.look = feed.look == .holo ? .colour : .holo
        return true
    }
}
