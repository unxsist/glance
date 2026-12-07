import Foundation
import GlanceCore

/// The pomodoro timer's state machine, separate from drawing so it can be
/// tested with explicit clocks.
///
///     ready --tap--> running --tap--> paused --tap--> running
///     running --time up--> finished --tap--> ready (counts one session)
///     any --long press--> ready
public struct FocusTimer: Equatable {
    public enum Phase: Equatable {
        case ready
        case running(endsAt: Date)
        case paused(remaining: TimeInterval)
        case finished(at: Date)
    }

    /// Lengths a vertical swipe steps through, in minutes.
    public static let lengths: [Int] = [5, 10, 15, 20, 25, 30, 40, 45, 50, 60, 90]

    public private(set) var phase: Phase = .ready
    public private(set) var minutes: Int
    /// Sessions finished (and acknowledged) so far.
    public private(set) var completed = 0

    public init(minutes: Int = 25) {
        self.minutes = FocusTimer.lengths.contains(minutes) ? minutes : 25
    }

    public var length: TimeInterval { TimeInterval(minutes * 60) }

    /// Tap: start, pause, resume, or acknowledge a finished session.
    public mutating func tap(at now: Date) {
        update(at: now)
        switch phase {
        case .ready: phase = .running(endsAt: now.addingTimeInterval(length))
        case .running(let end): phase = .paused(remaining: max(0, end.timeIntervalSince(now)))
        case .paused(let remaining): phase = .running(endsAt: now.addingTimeInterval(remaining))
        case .finished:
            completed += 1
            phase = .ready
        }
    }

    /// Long press: back to ready, nothing counted.
    public mutating func reset() { phase = .ready }

    /// Swipe: the next longer (`steps` > 0) or shorter length. Only while
    /// ready, so a running session is never changed by a stray swipe.
    @discardableResult
    public mutating func adjust(_ steps: Int) -> Bool {
        guard phase == .ready, let i = FocusTimer.lengths.firstIndex(of: minutes) else { return false }
        let j = max(0, min(FocusTimer.lengths.count - 1, i + steps))
        guard j != i else { return false }
        minutes = FocusTimer.lengths[j]
        return true
    }

    /// Moves a running timer to finished once its time is up. Returns true
    /// on the transition.
    @discardableResult
    public mutating func update(at now: Date) -> Bool {
        if case .running(let end) = phase, now >= end {
            phase = .finished(at: end)
            return true
        }
        return false
    }

    /// Seconds left (0 when finished).
    public func remaining(at now: Date) -> TimeInterval {
        switch phase {
        case .ready: return length
        case .running(let end): return max(0, end.timeIntervalSince(now))
        case .paused(let r): return r
        case .finished: return 0
        }
    }

    /// Seconds since a finished session ended.
    public func overtime(at now: Date) -> TimeInterval {
        if case .finished(let at) = phase { return max(0, now.timeIntervalSince(at)) }
        return 0
    }

    /// Fraction of the session still to go, 1 at the start, 0 when done.
    public func fractionLeft(at now: Date) -> Double {
        length > 0 ? remaining(at: now) / length : 0
    }

    /// Restores a count saved earlier (e.g. today's sessions).
    public mutating func restore(completed: Int) { self.completed = max(0, completed) }
}

/// A pomodoro timer: a big countdown inside a ring. Tap to start or pause,
/// hold to reset, swipe up or down to change the length.
public final class FocusScreen: Screen {
    public let id = "focus"
    public let title = "FOCUS"
    public let framesPerSecond = 1

    public private(set) var timer: FocusTimer
    private let settings: PageSettings
    private var now: () -> Date
    static let lengthKey = "focus.minutes"
    static let countKey = "focus.count"
    static let dayKey = "focus.day"

    public init(settings: PageSettings, now: @escaping () -> Date = Date.init) {
        self.settings = settings
        self.now = now
        timer = FocusTimer(minutes: settings.integer(FocusScreen.lengthKey) ?? 25)
        if settings.integer(FocusScreen.dayKey) == FocusScreen.dayNumber(now()) {
            timer.restore(completed: settings.integer(FocusScreen.countKey) ?? 0)
        }
    }

    /// Days since 1970 in the local time zone, so the count resets at midnight.
    static func dayNumber(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: date))) / 86_400)
    }

    /// For previews: puts the timer in a given state.
    func preset(_ timer: FocusTimer) { self.timer = timer }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        let date = context.date
        switch gesture {
        case .tap:
            let before = timer.completed
            timer.tap(at: date)
            if timer.completed != before {
                settings.set(timer.completed, for: FocusScreen.countKey)
                settings.set(FocusScreen.dayNumber(date), for: FocusScreen.dayKey)
            }
        case .longPress:
            timer.reset()
        case .swipe(.up, _):
            guard timer.adjust(1) else { return false }
            settings.set(timer.minutes, for: FocusScreen.lengthKey)
        case .swipe(.down, _):
            guard timer.adjust(-1) else { return false }
            settings.set(timer.minutes, for: FocusScreen.lengthKey)
        default:
            return false
        }
        return true
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        let fonts = context.fonts
        let date = context.date
        timer.update(at: date)
        canvas.clear(theme.background)
        HUD.backplate(canvas, context, idle: true, tone: .dim)

        let c = Point(160, 120)
        let radius = 106.0
        let left = timer.fractionLeft(at: date)
        let second = Int(date.timeIntervalSince1970) % 2 == 0

        let label: String, hint: String, tone: HUD.Tone
        let digits = XFormat.countdown(timer.remaining(at: date))
        var digitColor = theme.text
        switch timer.phase {
        case .ready:
            label = "READY"; hint = "TAP TO START   SWIPE TO SET"; tone = .accent
        case .running:
            label = "FOCUS"; hint = "TAP TO PAUSE   HOLD TO RESET"; tone = .accent2
        case .paused:
            label = "PAUSED"; hint = "TAP TO RESUME   HOLD TO RESET"; tone = .warn
            if !second { digitColor = theme.textDim }
        case .finished:
            label = "DONE"; tone = .ok
            hint = "+" + XFormat.countdown(timer.overtime(at: date)) + " OVER   TAP TO LOG IT"
            digitColor = theme.ok
        }
        let color = tone.color(theme)

        // Minute ticks for sessions up to an hour, five-minute ticks beyond.
        let tickCount = timer.minutes <= 60 ? timer.minutes : timer.minutes / 5
        XKit.ticks(canvas, center: c, radius: radius + 9, count: tickCount, length: 3, major: tickCount % 5 == 0 ? 5 : 0, majorLength: 5, theme.edge, majorColor: theme.textDim)
        canvas.ring(center: c, radius: radius, thickness: 8, startDegrees: 0, endDegrees: 360, theme.edge.faded(0.5))
        if case .finished = timer.phase {
            // Flashes once a second: one flat ring, cheap to resend.
            canvas.ring(center: c, radius: radius, thickness: 8, startDegrees: 0, endDegrees: 360, second ? color : color.faded(0.35))
        } else if left > 0.0005 {
            // The ring empties clockwise as time runs out.
            let start = (1 - left) * 360
            canvas.ring(center: c, radius: radius, thickness: 8, startDegrees: start, endDegrees: 360, color)
            canvas.fillCircle(center: XKit.polar(c, radius, degrees: start), radius: 6.5, color.mixed(with: .white, 0.5))
        }

        // State, countdown, hint.
        canvas.text(label, at: Point(c.x, 48), font: fonts.titleLarge, color, align: .center)
        let big = fonts.numeral
        let ink = XKit.digitInk(big)
        XKit.digits(canvas, digits, at: Point(c.x, c.y - ink.top - ink.height / 2), font: big, digitColor)
        canvas.text(hint, at: Point(c.x, 152), font: fonts.tiny, theme.textDim, align: .center)

        // Length and today's sessions.
        canvas.text("\(timer.minutes) MIN", at: Point(c.x, 168), font: fonts.labelBold, theme.textDim, align: .center)
        let pips = min(timer.completed, 8)
        let pipW = 10
        var x = c.x - (pips * pipW) / 2
        for _ in 0..<pips {
            canvas.fillChamfered(Rect(x + 1, 190, pipW - 3, 7), cut: 2, theme.ok, corners: [.topLeft, .bottomRight])
            x += pipW
        }
        if timer.completed > 0 {
            canvas.text("\(timer.completed) TODAY", at: Point(c.x, 200), font: fonts.tiny, theme.textDim, align: .center)
        }
    }
}
