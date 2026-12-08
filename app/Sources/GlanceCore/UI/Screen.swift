import Foundation

/// A raw touch report from a board (or a mouse click on a virtual board).
public struct TouchEvent: Equatable, Sendable {
    public enum Phase: UInt8, Sendable {
        case down = 0, move = 1, up = 2
    }

    public var phase: Phase
    public var point: Point
    /// Seconds, on the same clock as `RenderContext.time`.
    public var time: Double

    public init(_ phase: Phase, _ point: Point, time: Double) {
        self.phase = phase
        self.point = point
        self.time = time
    }
}

public enum Direction: Sendable {
    case left, right, up, down
}

public enum Gesture: Equatable, Sendable {
    case tap(Point)
    /// Finger held still for `GestureRecognizer.longPressTime`.
    case longPress(Point)
    /// The direction the finger moved.
    case swipe(Direction, from: Point)
}

/// One page of a board. Implementations hold their own state and data sources.
public protocol Screen: AnyObject {
    /// Stable identifier, e.g. `"cockpit"`.
    var id: String { get }
    /// Short name for the page indicator, e.g. `"AGENTS"`.
    var title: String { get }
    /// How often the screen wants redrawing while visible. 0 means only when
    /// something else requests it (a state change, a touch).
    var framesPerSecond: Int { get }

    /// Draws the whole screen. Called with a canvas the size of the display;
    /// the screen must paint every pixel (start with a background).
    func draw(_ canvas: Canvas, _ context: RenderContext)

    /// Called for touches the deck did not use itself. Return true if the
    /// gesture did something, so the deck knows to redraw.
    func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool

    /// Raw press feedback: the point currently held down, or nil. Lets
    /// buttons draw a pressed state before the tap completes.
    func setPressed(_ point: Point?)
}

extension Screen {
    public var framesPerSecond: Int { 0 }
    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool { false }
    public func setPressed(_ point: Point?) {}
}

/// Turns raw touch reports into taps, long presses and swipes. Tuned for a
/// small resistive panel: generous tap slop, short swipe distance.
public struct GestureRecognizer: Sendable {
    public static let tapSlop = 12
    public static let swipeDistance = 36
    public static let longPressTime = 0.55

    private var start: TouchEvent?
    private var last: Point?
    private var longPressFired = false

    public init() {}

    /// The point being held down, if any.
    public var pressed: Point? { longPressFired ? nil : last }

    /// Feeds one event; returns a gesture when one completes.
    public mutating func feed(_ event: TouchEvent) -> Gesture? {
        switch event.phase {
        case .down:
            start = event
            last = event.point
            longPressFired = false
            return nil
        case .move:
            guard let start else { return nil }
            last = event.point
            return checkLongPress(start, now: event.time)
        case .up:
            guard let start else { return nil }
            let end = last ?? event.point
            self.start = nil
            last = nil
            if longPressFired { return nil }
            let dx = end.x - start.point.x, dy = end.y - start.point.y
            if abs(dx) >= GestureRecognizer.swipeDistance, abs(dx) > abs(dy) {
                return .swipe(dx < 0 ? .left : .right, from: start.point)
            }
            if abs(dy) >= GestureRecognizer.swipeDistance, abs(dy) >= abs(dx) {
                return .swipe(dy < 0 ? .up : .down, from: start.point)
            }
            if abs(dx) <= GestureRecognizer.tapSlop, abs(dy) <= GestureRecognizer.tapSlop {
                return .tap(start.point)
            }
            return nil
        }
    }

    /// Call on every tick so a long press fires while the finger is still down.
    public mutating func tick(now: Double) -> Gesture? {
        guard let start else { return nil }
        return checkLongPress(start, now: now)
    }

    private mutating func checkLongPress(_ start: TouchEvent, now: Double) -> Gesture? {
        guard !longPressFired, now - start.time >= GestureRecognizer.longPressTime, let last else { return nil }
        guard abs(last.x - start.point.x) <= GestureRecognizer.tapSlop,
              abs(last.y - start.point.y) <= GestureRecognizer.tapSlop else { return nil }
        longPressFired = true
        return .longPress(start.point)
    }
}

/// The pages of one board: owns the screens, the current page, swipe
/// navigation with a slide transition, and the overlays every page shares
/// (page dots and the "agents need you" marker).
public final class Deck {
    public private(set) var screens: [Screen]
    public private(set) var index = 0
    public var theme: Theme
    public var assets: Assets

    /// Number of agents waiting for the user. Shown as a pulsing marker in the
    /// top-right corner of every page; tapping it calls `onAttentionTap`.
    public var attention = 0
    public var onAttentionTap: (() -> Void)?
    /// A horizontal swipe past the first or last page (which changes
    /// nothing on its own). Return true when it was used (a wall of boards
    /// moves to its next page this way); false lets the page have it.
    public var onEdgeSwipe: ((Direction) -> Bool)?
    /// A page change that slides sideways is about to start. Return true to
    /// take the slide over (a board whose panel scrolls the new page in by
    /// itself): the deck then draws the new page at once, with no
    /// transition of its own.
    public var onSlide: ((Direction) -> Bool)?
    /// Draw the page dots and the "needs you" marker (a wall draws its own).
    public var showsOverlays = true

    private var recognizer = GestureRecognizer()
    private var dirty = true
    private var lastDraw = -Double.infinity
    private var transition: (from: Int, direction: Direction, start: Double)?
    private static let transitionTime = 0.22
    /// Seconds from rendering a frame of a transition to that frame being
    /// on the screen (a board's line carries a whole screen in 60 to 160
    /// ms). The transition is drawn that far ahead, so each frame shows
    /// where the slide is when it lands, not where it was when the frame
    /// was made: the slide ends on time instead of a frame late, and its
    /// first frame is not spent on a few pixels of movement. At most
    /// `maximumLead`, which leaves room for a frame before the last.
    public var transitionLead = 0.0
    public static let maximumLead = 0.13
    static let attentionRect = Rect(Display.width - 44, 0, 44, 30)

    public init(screens: [Screen], theme: Theme = .neon, assets: Assets = .shared) {
        self.screens = screens
        self.theme = theme
        self.assets = assets
    }

    public var current: Screen? { screens.indices.contains(index) ? screens[index] : nil }

    public func setScreens(_ screens: [Screen]) {
        self.screens = screens
        index = min(index, max(0, screens.count - 1))
        dirty = true
    }

    /// Marks the deck as needing a redraw, e.g. after its data changed.
    public func invalidate() { dirty = true }

    /// Jumps to the screen with this id. Returns false if there is none.
    @discardableResult
    public func show(_ id: String, at time: Double? = nil) -> Bool {
        guard let target = screens.firstIndex(where: { $0.id == id }) else { return false }
        go(to: target, direction: target >= index ? .left : .right, time: time)
        return true
    }

    /// Jumps to the screen with this id, sliding in from `direction` (a
    /// wrap-around from the last page to the first still slides onwards).
    @discardableResult
    public func show(_ id: String, at time: Double?, sliding direction: Direction) -> Bool {
        guard let target = screens.firstIndex(where: { $0.id == id }) else { return false }
        go(to: target, direction: direction, time: time)
        return true
    }

    private func go(to target: Int, direction: Direction, time: Double?) {
        guard target != index, screens.indices.contains(target) else { return }
        if let time {
            let sideways = direction == .left || direction == .right
            if sideways, onSlide?(direction) == true {
                transition = nil
            } else {
                transition = (index, direction, time)
            }
        }
        index = target
        dirty = true
    }

    /// Feeds a touch. Returns true if anything changed.
    @discardableResult
    public func handle(_ event: TouchEvent) -> Bool {
        let gesture = recognizer.feed(event)
        current?.setPressed(recognizer.pressed)
        dirty = true
        guard let gesture else { return true }
        return dispatch(gesture, time: event.time)
    }

    private func dispatch(_ gesture: Gesture, time: Double) -> Bool {
        let context = RenderContext(time: time, theme: theme, assets: assets, attention: attention)
        switch gesture {
        case .swipe(.left, _) where index < screens.count - 1:
            go(to: index + 1, direction: .left, time: time)
        case .swipe(.right, _) where index > 0:
            go(to: index - 1, direction: .right, time: time)
        case .tap(let point) where attention > 0 && Deck.attentionRect.contains(point):
            onAttentionTap?()
        case .swipe(let d, _) where (d == .left || d == .right) && onEdgeSwipe?(d) == true:
            break
        default:
            _ = current?.handle(gesture, context)
        }
        dirty = true
        return true
    }

    /// Whether `render` would produce a new frame at `time`.
    public func needsFrame(at time: Double) -> Bool {
        if dirty || transition != nil { return true }
        if attention > 0, time - lastDraw >= 1.0 / 10 { return true }
        guard let fps = current?.framesPerSecond, fps > 0 else { return false }
        return time - lastDraw >= 1.0 / Double(fps)
    }

    /// Draws the current page (or a transition between two) plus overlays.
    public func render(into canvas: Canvas, time: Double, date: Date = Date()) {
        if let gesture = recognizer.tick(now: time) { _ = dispatch(gesture, time: time) }
        let context = RenderContext(time: time, date: date, theme: theme, assets: assets, attention: attention)

        let lead = max(0, min(Deck.maximumLead, transitionLead))
        if let t = transition, time + lead - t.start < Deck.transitionTime, screens.indices.contains(t.from) {
            // Ease-out slide: the old page leaves as the new one follows it in.
            let progress = max(0, time + lead - t.start) / Deck.transitionTime
            let eased = 1 - (1 - progress) * (1 - progress)
            let shift = Int(Double(canvas.width) * eased) * (t.direction == .left ? -1 : 1)
            let old = Canvas(width: canvas.width, height: canvas.height)
            screens[t.from].draw(old, context)
            let new = Canvas(width: canvas.width, height: canvas.height)
            current?.draw(new, context)
            canvas.draw(old.bitmap, at: Point(shift, 0))
            canvas.draw(new.bitmap, at: Point(shift + (t.direction == .left ? canvas.width : -canvas.width), 0))
        } else {
            transition = nil
            if let current {
                current.draw(canvas, context)
            } else {
                canvas.clear(theme.background)
            }
        }
        if showsOverlays { drawOverlays(canvas, context) }
        dirty = false
        lastDraw = time
    }

    private func drawOverlays(_ canvas: Canvas, _ context: RenderContext) {
        // Page dots, bottom centre.
        if screens.count > 1 {
            let spacing = 8
            var x = canvas.width / 2 - (screens.count - 1) * spacing / 2
            for i in screens.indices {
                let on = i == index
                canvas.fill(Rect(x - (on ? 3 : 1), canvas.height - 4, on ? 6 : 2, 2), on ? theme.accent : theme.textDim.faded(0.7))
                x += spacing
            }
        }
        // "Needs you" marker, top right, on every page.
        if attention > 0 {
            HUD.attentionMarker(canvas, context, count: attention)
        }
    }
}
