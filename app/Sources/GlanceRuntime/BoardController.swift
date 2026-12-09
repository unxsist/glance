import Foundation
import GlanceCore
import GlanceProtocol
import GlanceSerial

/// One connection to a board: a transport (serial port or virtual board)
/// and the protocol session on it. A link exists before the board has said
/// who it is; once its INFO arrives it is attached to a `BoardController`.
/// Engine-queue confined.
final class BoardLink {
    enum Source {
        case serial(SerialDevice)
        case virtual(VirtualBoard)
        /// An authenticated Wi-Fi link (docs/wireless.md); the board's address.
        case wireless(SocketAddress)
    }

    let source: Source
    let transport: ByteTransport
    let session: BoardSession
    let openedAt: Double
    weak var board: BoardController?
    /// (time, frames, bytes) samples for rate statistics.
    var samples: [(Double, Int, Int)] = []

    init(source: Source, transport: ByteTransport, session: BoardSession, openedAt: Double) {
        self.source = source
        self.transport = transport
        self.session = session
        self.openedAt = openedAt
    }

    var portPath: String? {
        if case .serial(let d) = source { return d.path }
        return nil
    }

    var device: SerialDevice? {
        if case .serial(let d) = source { return d }
        return nil
    }

    var isClosed: Bool { session.state == .closed }

    /// Rates over the last few seconds, from `samples`.
    var rates: (fps: Double, bps: Double) {
        guard let first = samples.first, let last = samples.last, last.0 > first.0 else { return (0, 0) }
        let dt = last.0 - first.0
        return (Double(last.1 - first.1) / dt, Double(last.2 - first.2) / dt)
    }

    func sample(at time: Double) {
        samples.append((time, session.stats.framesSent, session.stats.bytesSent))
        if samples.count > 4 { samples.removeFirst(samples.count - 4) }
    }
}

/// A known board: its settings, deck and latest frame, whether or not it is
/// attached right now. Engine-queue confined.
final class BoardController {
    let id: String
    let order: Int
    let isVirtual: Bool
    var settings: BoardSettings
    let deck: Deck
    /// Screens built for this board, by page id, so a page keeps its state
    /// when the page list changes.
    var screenCache: [String: Screen] = [:]
    var link: BoardLink?
    /// The last port a real board was seen on.
    var lastPath: String?
    var virtualBoard: VirtualBoard?
    var info: GlanceProtocol.BoardInfo?
    /// When the session of a live board lost its place on the line and
    /// started over (a resync); nil once it is ready again.
    var resyncingSince: Double?

    var latestFrame: Bitmap?
    /// A sideways page change the board's panel will scroll itself: its
    /// direction, from the swipe until the new page has been rendered.
    var pendingSlide: Direction?
    /// While the panel scrolls a page in: what it shows now, for mirrors.
    var slideFrame: Bitmap?
    var frameVersion = 0
    var sentVersion = -1
    var light: Int?
    var backlight: UInt8 = 255
    /// What the board's LED was last told to show.
    var led: AttentionLED.Color = AttentionLED.off
    var smoothedAmbient: Double?
    var agentPending = 0
    var flashProgress: Double?
    var touchHeld = false
    var lastHeldTick = 0.0

    init(id: String, order: Int, isVirtual: Bool, settings: BoardSettings, theme: Theme) {
        self.id = id
        self.order = order
        self.isVirtual = isVirtual
        self.settings = settings
        self.deck = Deck(screens: [], theme: theme)
    }

    var status: BoardStatus {
        if let flashProgress { return .flashing(progress: flashProgress) }
        guard let link, !link.isClosed else { return .unplugged }
        return link.session.state == .ready ? .live : .connecting
    }

    /// Live, or live a moment ago and finding its place on the line again
    /// (a resync after a lost frame, normally well under a second) for less
    /// than `grace` seconds. Such a board is back before anybody has looked
    /// up, so it keeps what it shows and can take a request.
    func isThere(at t: Double, grace: Double) -> Bool {
        switch status {
        case .live: return true
        case .connecting: return resyncingSince.map { t - $0 < grace } ?? false
        default: return false
        }
    }

    var defaultName: String {
        if isVirtual { return "Virtual \(id.suffix(4).uppercased())" }
        return "Board \(id.suffix(4).uppercased())"
    }

    var name: String { settings.name ?? defaultName }

    /// Renders a frame if the deck wants one. Returns true when it did.
    func renderIfNeeded(time: Double, date: Date) -> Bool {
        if touchHeld, time - lastHeldTick >= 0.05 {
            // The gesture recognizer fires long presses from render ticks.
            lastHeldTick = time
            deck.invalidate()
        }
        guard deck.needsFrame(at: time) else { return false }
        render(time: time, date: date)
        return true
    }

    func render(time: Double, date: Date) {
        let canvas = Canvas(width: Display.width, height: Display.height)
        deck.transitionLead = link?.session.largeFrameSeconds ?? 0
        deck.render(into: canvas, time: time, date: date)
        let shown = latestFrame
        latestFrame = canvas.bitmap
        frameVersion += 1
        guard let direction = pendingSlide else { return }
        pendingSlide = nil
        // The deck drew the new page without a transition: the session
        // slides to it. Frames rendered meanwhile wait until it is there.
        slideFrame = slideFrame ?? shown
        if link?.session.slide(to: canvas.bitmap, direction: direction) == true {
            sentVersion = frameVersion
        } else {
            slideFrame = nil
        }
    }

    /// What mirrors show: the slide in progress, else the latest frame.
    var shownFrame: Bitmap? { slideFrame ?? latestFrame }

    /// For the session: the newest frame not yet handed over, else nil.
    func takeUnsentFrame() -> Bitmap? {
        guard frameVersion != sentVersion, let frame = latestFrame else { return nil }
        sentVersion = frameVersion
        return frame
    }

    func nextPage(time: Double) {
        let count = deck.screens.count
        guard count > 1 else { return }
        let next = (deck.index + 1) % count
        deck.show(deck.screens[next].id, at: time)
    }
}

/// Backlight from settings, ambient light and the time of day.
enum Backlight {
    /// - Parameters:
    ///   - ambient: smoothed ambient light 0...1, nil when unknown.
    ///   - minuteOfDay: local minutes after midnight.
    ///   - presence: whether somebody is at the computer (for `awayDim`).
    ///   - waiting: something waits for an answer on this board; a board
    ///     that asks is not dimmed for being left alone.
    static func level(settings: BoardSettings, ambient: Double?, minuteOfDay: Int,
                      night: NightSettings, sensor: LightSensorSettings,
                      presence: HostPresence = .active, away: AwaySettings = AwaySettings(), waiting: Bool = false) -> UInt8 {
        var factor = 1.0
        if settings.autoDim, let ambient {
            factor = sensor.minimum + (1 - sensor.minimum) * ambient
        }
        if settings.nightDim, night.contains(minute: minuteOfDay) {
            factor = min(factor, night.level)
        }
        if settings.awayDim, presence != .active, !waiting {
            factor = presence == .locked && away.locked == .off ? 0 : min(factor, night.level)
        }
        let value = max(0, min(1, settings.brightness)) * factor
        if value <= 0 { return 0 }
        return UInt8(max(1, min(255, (value * 255).rounded())))
    }

    /// Exponential smoothing so a hand passing over the sensor does not
    /// flicker the screen. Readings come every 2 s.
    static func smooth(_ previous: Double?, _ sample: Double) -> Double {
        guard let previous else { return sample }
        return previous + (sample - previous) * 0.3
    }
}

/// The board's LED as a "needs you" light (`BoardSettings.attentionLED`).
enum AttentionLED {
    typealias Color = (r: UInt8, g: UInt8, b: UInt8)

    static let off: Color = (0, 0, 0)
    /// Dim on purpose: the LED is bright, bare, and in the corner of the eye
    /// all day. Not judged in a room or through a case yet.
    static let waiting: Color = (24, 9, 0)
    static let failed: Color = (56, 0, 0)
    /// How long a failure stays red.
    static let failureSeconds = 10.0

    /// - Parameters:
    ///   - waiting: a request or question is open for this board.
    ///   - sinceFailure: seconds since a run last failed, nil when none did.
    static func color(enabled: Bool, waiting: Bool, sinceFailure: Double?) -> Color {
        guard enabled else { return off }
        // The newer, rarer news first; the amber is still there afterwards.
        if let sinceFailure, sinceFailure >= 0, sinceFailure < failureSeconds { return failed }
        return waiting ? AttentionLED.waiting : off
    }
}

extension GlanceProtocol.BoardInfo {
    /// The board's unique id: its MAC as 12 hex digits.
    var boardID: String { uid.map { String(format: "%02x", $0) }.joined() }

    var firmware: FirmwareInfo {
        let panelName: String
        switch panelKind {
        case .ili9341?: panelName = "ILI9341"
        case .st7789?: panelName = "ST7789"
        case .virtual?: panelName = "virtual"
        default: panelName = "unknown"
        }
        let touchName: String
        switch touchKind {
        case .some(.none): touchName = "none"
        case .xpt2046?: touchName = "XPT2046"
        case .cst820?: touchName = "CST820"
        case .virtual?: touchName = "virtual"
        default: touchName = "unknown"
        }
        return FirmwareInfo(version: firmwareString, panel: panelName, touch: touchName, uid: uidString,
                            uptime: Double(uptimeMs) / 1000, freeHeap: Int(freeHeap),
                            boardModel: boardModel, board: boardModel?.displayName ?? "board \(board)")
    }
}
