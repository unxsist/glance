import Foundation
import GlanceCore
import GlanceScreens

/// Engine-queue state of the wall: its deck of wall pages, what each member
/// board is doing for it, the step-keeping and an arrangement in progress.
final class WallState {
    var settings: WallSettings?
    var geometry: WallGeometry?
    /// The geometry the pages are laid out on: the boards taking part now
    /// (a board lent out or missing leaves a hole), else `geometry`.
    var active: WallGeometry?
    /// Flip state the geometry was built with.
    var builtFlips: Set<String> = []
    let deck = Deck(screens: [])
    var screenCache: [String: Screen] = [:]
    var split: WallSplitScreen?
    var video: WallVideoScreen?
    /// The page to go back to when wall video stops.
    var videoReturn: String?
    var members: [String: Member] = [:]
    var sync = WallSync()
    var arranging: ArrangeSession?
    /// Board names shown big on every board until then (identify).
    var identifyUntil = -Double.infinity
    var alert: Alert?
    var lastAttention = 0
    /// A request arrived while no board was free: the next board to free up shows it.
    var requestWaiting = false
    /// The wall page to come back to when enough boards are back.
    var resumePage: String?
    /// The wall deck is sliding between pages until then.
    var transitionUntil = -Double.infinity
    var lastFrameTime = -Double.infinity
    var lastHeldTick = 0.0
    /// The wall's last composite picture of what each member shows.
    var frame: Bitmap?
    /// The config's wall has been read.
    var loaded = false
    /// Boards the wall drew on the last tick.
    var drawing: Set<String> = []
    /// The alignment card is in the deck (after arranging, or asked for).
    var showAlign = false
    /// Attention count drawn on the last wall frame.
    var attentionShown = -1
    /// The finger now down started on the wall's "needs you" marker.
    var markerTouch = false
    /// Per board while arranging or identifying: its page and a deck for it.
    var arrangeScreens: [String: (deck: Deck, screen: ArrangeBoardScreen)] = [:]

    struct Alert {
        var start: Double
        /// Canvas x where the light starts (the board with the prompt).
        var originX: Int
        static let duration = 1.6
    }

    /// What a member board is lent out for.
    enum Borrow: Equatable {
        /// Showing the detail of a session tapped on `origin`'s overview.
        case companion(origin: String)
        /// Showing a permission request or question.
        case prompt
    }

    struct Member {
        /// The link whose ACKs are being counted.
        var hookedLink: ObjectIdentifier?
        var lastTouch = -Double.infinity
        var borrow: Borrow?
        /// Page to go back to when the borrow ends.
        var previousPage: String?
        /// When the borrow started (a prompt is not released before it showed).
        var borrowedAt = 0.0
    }

    /// Tapping the boards in order to say where each one sits.
    struct ArrangeSession {
        var candidates: [String]
        var order: [String] = []
        var columns: Int?
        var startedAt: Double
        var lastActivity: Double
        /// Settings that are kept (pages, pins) when the new order lands.
        var base: WallSettings?
    }

    var isActive: Bool { settings != nil && geometry != nil }
}
