import Foundation
import GlanceCockpit
import GlanceCore
import GlanceProtocol

/// Where a board's link stands.
public enum BoardStatus: Equatable, Sendable {
    /// Port open (or virtual board created), waiting for the board's INFO.
    case connecting
    /// Handshake done; frames flow.
    case live
    /// Known board, not attached right now. Its pages keep running and the
    /// mirror keeps updating; it picks up where it was when it comes back.
    case unplugged
    /// Its port is being flashed; `progress` is 0...1.
    case flashing(progress: Double)
    /// The port could not be opened (busy, permissions). Retried while present.
    case failed(String)

    /// Short uppercase label for UIs.
    public var label: String {
        switch self {
        case .connecting: return "CONNECTING"
        case .live: return "LIVE"
        case .unplugged: return "UNPLUGGED"
        case .flashing(let p): return "FLASHING \(Int(p * 100))%"
        case .failed: return "ERROR"
        }
    }
}

/// What a board is attached through.
public enum BoardKind: Equatable, Sendable {
    /// A USB serial port; `path` is the last one it was seen on.
    case serial(path: String)
    /// A software board inside the engine.
    case virtual
    /// A board on Wi-Fi (docs/wireless.md); `address` is where it connected from.
    case wireless(address: String)
}

/// Link counters, for diagnostics.
public struct LinkStatistics: Equatable, Sendable {
    public var framesSent = 0
    public var bytesSent = 0
    public var fullFrames = 0
    public var acks = 0
    public var timeouts = 0
    public var handshakes = 0
    /// Packets from the board that failed framing or CRC.
    public var receiveErrors = 0
    /// Packets the board reported as dropped.
    public var boardErrors = 0
    /// Frames per second sent over the last few seconds.
    public var framesPerSecond = 0.0
    /// Bytes per second sent over the last few seconds.
    public var bytesPerSecond = 0.0
    /// Frames per second the link could carry for frames like the recent
    /// ones (measured delivery rate over frame size); nil until measured.
    public var capacityFPS: Double?
    /// Serial line rate in use (921600 unless a faster line was agreed).
    public var lineRate = 921_600
    /// Faster-line switches that held, and attempts that fell back.
    public var speedSwitches = 0
    public var speedFallbacks = 0
    /// Page slides the board's panel scrolled itself (firmware 0.5+), and
    /// the steps they took together.
    public var slides = 0
    public var slideSteps = 0
    /// Bytes sent as JPEG, of `bytesSent`'s DRAW data.
    public var jpegBytes = 0
    public init() {}
}

/// Board firmware and hardware, from its INFO.
public struct FirmwareInfo: Equatable, Sendable {
    /// e.g. "0.1.0".
    public var version: String
    /// "ILI9341", "ST7789", "virtual" or "unknown".
    public var panel: String
    /// "XPT2046", "CST820", "none", "virtual" or "unknown".
    public var touch: String
    /// `aa:bb:cc:dd:ee:ff`.
    public var uid: String
    public var uptime: TimeInterval
    public var freeHeap: Int
    /// The board the firmware is built for (INFO's board byte); nil for an
    /// id this host does not know.
    public var boardModel: BoardModel? = .esp32_2432S024
    /// `ESP32-2432S028 (2.8")`, or `board 7` for an unknown id.
    public var board: String = BoardModel.esp32_2432S024.displayName
}

/// A board as a UI shows it. A value: take a fresh one after `.boards` changes.
public struct BoardSnapshot: Equatable, Sendable, Identifiable {
    /// Unique id (12 hex digits from the board's MAC), or `port:<path>` for a
    /// port that has not identified itself yet.
    public var id: String
    public var name: String
    public var kind: BoardKind
    public var status: BoardStatus
    public var firmware: FirmwareInfo?
    public var link: LinkStatistics
    /// Id of the page on screen.
    public var page: String?
    /// The pages of the deck, in order.
    public var pages: [PageInfo]
    public var settings: BoardSettings
    /// Theme in effect (the board's own or the global one).
    public var themeName: String
    /// Backlight level sent to the board, 0...255.
    public var backlight: Int
    /// Latest raw light-sensor reading.
    public var light: Int?
    /// Number of "needs you" items shown on the marker.
    public var attention: Int
    /// False for a port that has not answered yet (it has no deck).
    public var identified: Bool
}

/// A page a board can show.
public struct PageInfo: Equatable, Sendable, Identifiable {
    public enum Source: Equatable, Sendable {
        /// From `ScreenCatalog`.
        case catalog
        /// The agent feed or canvas of the control API.
        case agent
        /// A script in the widget folder.
        case widget
    }

    public var id: String
    /// Title for menus, e.g. "Agent cockpit".
    public var name: String
    public var summary: String
    public var source: Source

    public init(id: String, name: String, summary: String, source: Source) {
        self.id = id
        self.name = name
        self.summary = summary
        self.source = source
    }
}

/// A one-glance summary of the cockpit, for a menu bar item.
public struct CockpitSummary: Equatable, Sendable {
    public struct Host: Equatable, Sendable {
        public var id: String
        public var name: String
        /// e.g. "LIVE", "CONNECTING", "OFFLINE".
        public var connection: String
        public var isLive: Bool
    }

    public var hosts: [Host] = []
    public var sessions = 0
    public var running = 0
    /// Pending permissions and questions across all hosts.
    public var attention = 0
    /// Agent-API questions waiting on any board.
    public var agentQuestions = 0
    public var costPerHour = 0.0
    public init() {}

    init(_ state: CockpitState, agentQuestions: Int) {
        hosts = state.hosts.map {
            Host(id: $0.id, name: $0.name, connection: $0.connection.label, isLive: $0.connection == .live)
        }
        sessions = state.sessions.count
        running = state.sessions.values.filter { $0.status == .running || $0.status == .retrying }.count
        attention = state.attentionCount
        self.agentQuestions = agentQuestions
        costPerHour = state.costPerHourNow
    }
}

/// A widget script and how it is doing.
public struct WidgetSnapshot: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        /// Waiting for its first run.
        case starting
        /// The script is running.
        case running
        /// Finished; runs again at `next`.
        case waiting(next: Date)
        /// Failed; retried at `retry`.
        case failed(message: String, retry: Date)
    }

    /// The page id, `widget:<name>`.
    public var id: String
    public var name: String
    public var title: String
    public var path: String
    public var state: State
    /// Frames received since it was (re)loaded.
    public var frames: Int
    public var runs: Int
    public var lastStderr: [String]
}

/// What changed, delivered to observers in coalesced batches.
public enum EngineChange: Hashable, Sendable {
    /// A board appeared, went away, or changed status, name, page or settings.
    case boards
    /// A new frame was rendered for this board.
    case frame(String)
    case cockpit
    case widgets
    /// Global settings changed.
    case settings
    /// A flash job made progress or finished.
    case flash
    /// The control server started, stopped or failed.
    case control
}

/// Keeps an observation alive; call `cancel()` or drop it to stop.
public final class EngineObservation {
    private var onCancel: (() -> Void)?
    init(_ onCancel: @escaping () -> Void) { self.onCancel = onCancel }
    deinit { cancel() }
    public func cancel() {
        onCancel?()
        onCancel = nil
    }
}

/// A flash job's state.
public struct FlashStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case running
        case done(chip: String)
        case failed(String)
        case cancelled
    }

    public var port: String
    public var image: String
    public var phase: Phase
    /// e.g. "writing".
    public var stage: String
    public var fraction: Double
}

/// The control server's state.
public struct ControlStatus: Equatable, Sendable {
    public var running: Bool
    /// "http://127.0.0.1:47474".
    public var url: String?
    public var token: String?
    public var error: String?
}
