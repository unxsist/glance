import Foundation
import GlanceCore
import GlanceScreens

/// What a capture backend has for the mirror page right now.
enum MirrorFrame {
    /// 320x240, already scaled.
    case frame(Bitmap)
    case starting
    /// Screen recording is not allowed for this build of the app.
    case needsPermission
    case failed(String)
    /// No capture on this platform.
    case unavailable
}

/// Captures the chosen region. `latest()` is called from the engine queue on
/// every draw; the source starts capturing on demand and stops by itself
/// when no board has drawn the page for a few seconds.
protocol MirrorSource: AnyObject {
    func latest() -> MirrorFrame
}

/// The mirror page's settings, kept in UserDefaults.
struct MirrorSettings: Equatable {
    enum Look: String, CaseIterable {
        case holo
        case color
    }

    /// `CGDirectDisplayID` of the display; nil is the main display.
    var display: UInt32?
    /// The region as fractions of the display (x, y, width, height).
    var x = 0.0, y = 0.0, w = 1.0, h = 1.0
    var look: Look = .holo
    /// Captures per second. The link carries a colour frame of UI in about
    /// a third of a second (photos as JPEG in less), a posterised one in a
    /// fraction of that.
    var fps = 4

    private static let key = "glance.mirror"

    static func load(_ defaults: UserDefaults = .standard) -> MirrorSettings {
        var s = MirrorSettings()
        guard let d = defaults.dictionary(forKey: key) else { return s }
        s.display = (d["display"] as? NSNumber)?.uint32Value
        s.x = d["x"] as? Double ?? 0
        s.y = d["y"] as? Double ?? 0
        s.w = d["w"] as? Double ?? 1
        s.h = d["h"] as? Double ?? 1
        s.look = (d["look"] as? String).flatMap(Look.init(rawValue:)) ?? .holo
        s.fps = max(1, min(10, d["fps"] as? Int ?? 4))
        s.clamp()
        return s
    }

    func save(_ defaults: UserDefaults = .standard) {
        var d: [String: Any] = ["x": x, "y": y, "w": w, "h": h, "look": look.rawValue, "fps": fps]
        if let display { d["display"] = NSNumber(value: display) }
        defaults.set(d, forKey: MirrorSettings.key)
    }

    mutating func clamp() {
        w = max(0.05, min(1, w))
        h = max(0.05, min(1, h))
        x = max(0, min(1 - w, x))
        y = max(0, min(1 - h, y))
    }
}

/// The page id and catalog entry, and the shared state behind every board
/// that shows the page.
enum ScreenMirror {
    static let pageID = "screen-mirror"

    private static let lock = NSLock()
    private static var _source: MirrorSource?
    private static var _settings = MirrorSettings.load()

    /// Set by the Mac app at launch; nil elsewhere.
    static var source: MirrorSource? {
        get { lock.lock(); defer { lock.unlock() }; return _source }
        set { lock.lock(); _source = newValue; lock.unlock() }
    }

    static var settings: MirrorSettings {
        get { lock.lock(); defer { lock.unlock() }; return _settings }
        set {
            var s = newValue
            s.clamp()
            lock.lock()
            _settings = s
            lock.unlock()
            s.save()
            onSettingsChange?(s)
        }
    }

    /// The capture backend listens here to restart with a new region.
    static var onSettingsChange: ((MirrorSettings) -> Void)?

    static var factory: ScreenFactory {
        ScreenFactory(pageID, name: "Screen mirror", summary: "A region of the Mac's screen, live; tap to switch colour and holo") { _ in
            ScreenMirrorScreen()
        }
    }
}

/// Shows the captured region. Holo (the media page's posterised look in
/// the board's theme) stays the default even with JPEG: a capture carries
/// no photo hints, and most of a screen is UI, which is always sent exactly,
/// so a scrolling window runs at 6 frames/s in holo against 2.6 in colour
/// at 921600 baud (10 against 5.7 at 2 Mbaud; `glance-sim linkcost --scroll
/// IMAGE [--holo]`). Busy photographic areas of a colour capture are found
/// by the encoder and go as JPEG; smooth ones (dark gradients) stay exact.
/// Colour is there for text, diagrams and photos.
final class ScreenMirrorScreen: Screen {
    let id = ScreenMirror.pageID
    let title = "MIRROR"
    private var cache: (source: Bitmap, theme: String, look: MirrorSettings.Look, out: Bitmap)?

    var framesPerSecond: Int {
        let s = ScreenMirror.settings
        // Colour UI frames are 35 KB or so: about 3 a second at 921600 baud,
        // nearly 6 at 2 Mbaud. Asking for more only queues stale frames.
        return s.look == .holo ? s.fps : min(s.fps, 4)
    }

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        let state = ScreenMirror.source?.latest() ?? .unavailable
        switch state {
        case .frame(let bitmap):
            let look = ScreenMirror.settings.look
            if let c = cache, c.source === bitmap, c.theme == context.theme.name, c.look == look {
                canvas.draw(c.out, at: Point(0, 0))
                return
            }
            let out = look == .holo ? Poster.holo(bitmap, theme: context.theme) : bitmap
            cache = (bitmap, context.theme.name, look, out)
            HUD.background(canvas, context)
            canvas.draw(out, at: Point((Display.width - out.width) / 2, (Display.height - out.height) / 2))
        case .starting:
            message(canvas, context, icon: "sparkle", tone: .accent, title: "STARTING CAPTURE", body: "The first frame is on its way.")
        case .needsPermission:
            message(canvas, context, icon: "lock", tone: .warn, title: "ALLOW SCREEN RECORDING",
                    body: "System Settings > Privacy & Security > Screen Recording: turn on Glance. After an update, remove the old Glance entry and add it again.")
        case .failed(let why):
            message(canvas, context, icon: "failed", tone: .danger, title: "CAPTURE FAILED", body: why)
        case .unavailable:
            message(canvas, context, icon: "deny", tone: .dim, title: "MAC APP ONLY", body: "The screen mirror runs in the Glance app on macOS.")
        }
    }

    private func message(_ canvas: Canvas, _ context: RenderContext, icon: String, tone: HUD.Tone, title: String, body: String) {
        HUD.background(canvas, context)
        let area = HUD.header(canvas, context, title: "SCREEN MIRROR")
        let panel = Rect(12, area.y + 14, Display.width - 24, area.h - 30)
        let content = HUD.panel(canvas, context, panel, tone: tone, highlighted: tone == .warn)
        HUD.icon(canvas, context, icon, at: Point(content.x + 6, content.y + 6), size: 24, tone: tone)
        canvas.text(title, at: Point(content.x + 40, content.y + 9), font: context.fonts.labelBold, tone.color(context.theme), maxWidth: content.w - 46)
        _ = canvas.paragraph(body, in: Rect(content.x + 6, content.y + 40, content.w - 12, content.h - 44),
                             font: context.fonts.label, context.theme.text, lineSpacing: 2)
    }

    func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard case .tap = gesture else { return false }
        var s = ScreenMirror.settings
        s.look = s.look == .holo ? .color : .holo
        ScreenMirror.settings = s
        return true
    }
}
