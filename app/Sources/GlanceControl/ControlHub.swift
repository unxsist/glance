import Foundation
import GlanceCore

/// A board as the control API describes it.
public struct BoardInfo: Sendable, Equatable {
    /// Stable id used in API paths, e.g. a serial number or "sim-1".
    public var id: String
    /// Human name, e.g. "Left of keyboard".
    public var name: String
    /// False while the board is unplugged; its deck still exists and can be
    /// drawn on, and will show the content when it comes back.
    public var connected: Bool

    public init(id: String, name: String, connected: Bool = true) {
        self.id = id
        self.name = name
        self.connected = connected
    }
}

/// How the control layer reaches the rest of the app. The Mac app implements
/// this over its real boards; `InMemoryHub` implements it over virtual ones.
///
/// All methods are called from control-server threads, never the main
/// thread. Implementations decide where the work runs: the Mac app should
/// hop onto whatever thread owns its decks (for example with
/// `DispatchQueue.main.sync`) inside `withDeck` and `currentFrame`.
public protocol ControlHub: AnyObject {
    /// The boards that can be driven, in a stable order. The first is the
    /// default when a request names no board.
    func boards() -> [BoardInfo]

    /// Runs `body` with exclusive access to a board's deck, serialised with
    /// the render loop and touch handling. Returns nil for an unknown board.
    /// `body` is short and never blocks.
    func withDeck<T>(_ board: String, _ body: (Deck) throws -> T) rethrows -> T?

    /// The deck's content changed outside a touch; draw and send a new frame soon.
    func requestRedraw(_ board: String)

    /// The 320x240 frame the board shows now (or would show if connected).
    func currentFrame(_ board: String) -> Bitmap?

    /// Seconds on the clock the decks render with (`RenderContext.time`).
    /// Used to timestamp injected touches and page transitions.
    var time: Double { get }

    /// How many agent questions are waiting on a board. The app can fold this
    /// into `Deck.attention` so the "needs you" marker shows on every page.
    func pendingQuestionsChanged(_ board: String, count: Int)
}

extension ControlHub {
    public func pendingQuestionsChanged(_ board: String, count: Int) {}
}

/// Optional extras a hub can offer; the defaults say "not available".
public protocol ControlHubLink: ControlHub {
    /// What the board's panel holds now, as received over the link (JPEG
    /// artefacts included); nil when that is not known (a real board).
    func boardPixels(_ board: String) -> Bitmap?
    /// Frames per second the board's link could carry for frames like the
    /// recent ones; nil when not measured or not connected.
    func linkFramesPerSecond(_ board: String) -> Double?
}

/// Virtual boards held in memory: one `Deck` each, rendered on demand. Used by
/// tests, by `glancectl serve --sim`, and by the app's demo mode.
public final class InMemoryHub: ControlHub {
    private struct Board {
        var info: BoardInfo
        var deck: Deck
        /// Count from the control layer, so the marker is the agents' alone here.
        var pending = 0
    }

    private var boardList: [Board]
    private let lock = NSRecursiveLock()
    private let start = Date()
    /// Fixed clock for reproducible renders; nil uses real time.
    public var fixedTime: Double?
    /// Fixed wall clock for reproducible renders; nil uses real time.
    public var fixedDate: Date?
    /// Every requested redraw, for tests.
    public private(set) var redraws = 0

    /// - Parameters:
    ///   - boards: ids and names of the virtual boards.
    ///   - screens: builds the extra pages each board starts with.
    public init(boards: [BoardInfo], theme: Theme = .neon, screens: (BoardInfo) -> [Screen] = { _ in [] }) {
        boardList = boards.map { Board(info: $0, deck: Deck(screens: screens($0), theme: theme)) }
        for board in boardList {
            let deck = board.deck
            // Tapping the "needs you" marker jumps to the agent feed.
            deck.onAttentionTap = { [weak deck] in deck?.show(AgentFeedScreen.screenID) }
        }
    }

    /// `count` boards named "sim-1", "sim-2", ...
    public convenience init(simulated count: Int, theme: Theme = .neon) {
        self.init(boards: (1...max(1, count)).map { BoardInfo(id: "sim-\($0)", name: "Simulated board \($0)") }, theme: theme)
    }

    public var time: Double { fixedTime ?? Date().timeIntervalSince(start) }

    public func boards() -> [BoardInfo] {
        lock.lock()
        defer { lock.unlock() }
        return boardList.map(\.info)
    }

    public func withDeck<T>(_ board: String, _ body: (Deck) throws -> T) rethrows -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard let b = boardList.first(where: { $0.info.id == board }) else { return nil }
        return try body(b.deck)
    }

    public func requestRedraw(_ board: String) {
        lock.lock()
        redraws += 1
        boardList.first { $0.info.id == board }?.deck.invalidate()
        lock.unlock()
    }

    public func currentFrame(_ board: String) -> Bitmap? {
        lock.lock()
        defer { lock.unlock() }
        guard let b = boardList.first(where: { $0.info.id == board }) else { return nil }
        let canvas = Canvas(width: Display.width, height: Display.height)
        let t = time
        b.deck.render(into: canvas, time: t, date: fixedDate ?? Date())
        return canvas.bitmap
    }

    public func pendingQuestionsChanged(_ board: String, count: Int) {
        lock.lock()
        if let i = boardList.firstIndex(where: { $0.info.id == board }) {
            boardList[i].pending = count
            boardList[i].deck.attention = count
        }
        lock.unlock()
    }

    /// Feeds raw touch events to a board, as a real board's touch reports would.
    public func touch(_ board: String, _ events: [TouchEvent]) {
        _ = withDeck(board) { deck in
            for e in events { deck.handle(e) }
        }
    }
}
