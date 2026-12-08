import Foundation

/// Keeps the boards of a wall in step. Each board has its own link and
/// acknowledges frames at its own pace, so left alone a fast board would
/// run ahead of a slow one and a line crossing between them would tear.
///
/// The rule: the wall renders frame N+1 only when every board that got a
/// part of frame N has drawn it (acknowledged it, or had nothing new to
/// show). No board is ever more than one wall frame ahead of another, and
/// the wall runs at the pace of its slowest link.
///
/// That leaves the skew inside one frame: a board whose part is small or
/// whose link is fast finishes drawing before the others. In `aligned`
/// mode each board's part is handed over later by how much sooner it
/// usually finishes (from the measured time between hand-over and ACK), so
/// all of them finish at about the same moment.
///
/// Pure bookkeeping on a clock in seconds; the engine feeds it.
public struct WallSync: Sendable {
    public struct Stats: Equatable, Sendable {
        /// Wall frames completed (every board acknowledged).
        public var frames = 0
        /// Frames given up on because a board did not answer in time.
        public var stragglers = 0
        /// Wall frames per second over the recent window.
        public var framesPerSecond = 0.0
        /// Spread between the first and last board finishing one frame, in
        /// milliseconds, over the recent window: median, 95th percentile
        /// and worst.
        public var skewMedian = 0.0
        public var skew95 = 0.0
        public var skewMax = 0.0
        /// Most wall frames any two boards have been apart (by construction
        /// at most 1).
        public var framesApart = 0
        /// Typical time from hand-over to ACK per board, in milliseconds.
        public var latency: [String: Double] = [:]
        public init() {}
    }

    struct Pending: Sendable {
        var due: Double
        var released: Double?
        var acked: Double?
        /// Handed over but nothing changed for this board: counts as drawn.
        var unchanged = false
    }

    /// Seconds a board may take before the wall moves on without it.
    public var stragglerTimeout = 1.0
    /// Longest a board's hand-over is held back in aligned mode.
    public var maxHold = 0.25

    public private(set) var frame = 0
    private(set) var pending: [String: Pending] = [:]
    private(set) var startedAt = -Double.infinity
    private var latency: [String: Double] = [:]
    private var skews: [Double] = []
    private var completions: [Double] = []
    public private(set) var stats = Stats()
    /// Last wall frame each board drew.
    private var shown: [String: Int] = [:]

    public init() {}

    /// Whether the next frame may be rendered: everyone handed the current
    /// one has drawn it, or the slowest gave up waiting.
    public func ready(at now: Double) -> Bool {
        if pending.isEmpty { return true }
        if now - startedAt >= stragglerTimeout { return true }
        return pending.values.allSatisfy { $0.acked != nil || $0.unchanged }
    }

    /// Board ids handed the current frame that have not drawn it yet.
    public var waitingFor: [String] {
        pending.filter { $0.value.acked == nil && !$0.value.unchanged }.map(\.key).sorted()
    }

    /// Starts wall frame N+1 for `boards`; returns how long to hold back
    /// each board's part (all zero unless `aligned`).
    public mutating func begin(at now: Double, boards: [String], aligned: Bool) -> [String: Double] {
        finishFrame(at: now)
        frame += 1
        startedAt = now
        var holds: [String: Double] = [:]
        let known = boards.compactMap { latency[$0] }
        let slowest = known.max() ?? 0
        for id in boards {
            var hold = 0.0
            if aligned, known.count == boards.count, let l = latency[id] {
                hold = min(maxHold, max(0, slowest - l))
            }
            holds[id] = hold
            pending[id] = Pending(due: now + hold)
        }
        return holds
    }

    /// The board's part was handed to its link (`changed` false: it was
    /// the same as before, so the board has nothing to draw).
    public mutating func released(_ board: String, at now: Double, changed: Bool) {
        guard var p = pending[board], p.released == nil else { return }
        p.released = now
        p.unchanged = !changed
        pending[board] = p
        if !changed { shown[board] = frame }
    }

    /// The board acknowledged a frame. Counted only for a part handed over
    /// and not yet acknowledged.
    public mutating func acknowledged(_ board: String, at now: Double) {
        guard var p = pending[board], let released = p.released, p.acked == nil, !p.unchanged else { return }
        p.acked = now
        pending[board] = p
        shown[board] = frame
        noteApart()
        let l = now - released
        latency[board] = latency[board].map { $0 * 0.7 + l * 0.3 } ?? l
    }

    /// The board took its part but its link found nothing to send (the
    /// encoder saw no change): it shows the frame, without an ACK.
    public mutating func markDrawn(_ board: String) {
        guard var p = pending[board], p.released != nil, p.acked == nil else { return }
        p.unchanged = true
        pending[board] = p
        shown[board] = frame
    }

    private mutating func noteApart() {
        if let hi = shown.values.max(), let lo = shown.values.min() { stats.framesApart = max(stats.framesApart, hi - lo) }
    }

    /// A board left (unplugged, borrowed): stop waiting for it.
    public mutating func drop(_ board: String) {
        pending[board] = nil
        shown[board] = nil
    }

    private mutating func finishFrame(at now: Double) {
        guard !pending.isEmpty else { return }
        let acks = pending.values.compactMap(\.acked)
        let late = pending.values.contains { $0.acked == nil && !$0.unchanged }
        if late { stats.stragglers += 1 }
        if acks.count >= 2, !late {
            skews.append((acks.max()! - acks.min()!) * 1000)
            if skews.count > 120 { skews.removeFirst(skews.count - 120) }
        }
        if !late {
            stats.frames += 1
            completions.append(now)
            completions.removeAll { now - $0 > 5 }
        }
        noteApart()
        pending.removeAll()
        refreshStats(now)
    }

    private mutating func refreshStats(_ now: Double) {
        if completions.count >= 2, let first = completions.first, now > first {
            stats.framesPerSecond = Double(completions.count - 1) / (now - first)
        }
        let sorted = skews.sorted()
        if !sorted.isEmpty {
            stats.skewMedian = sorted[sorted.count / 2]
            stats.skew95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
            stats.skewMax = sorted.last!
        }
        stats.latency = latency.mapValues { ($0 * 10_000).rounded() / 10 }
    }

    /// Forget the measurements (after the arrangement changes).
    public mutating func reset() {
        self = WallSync()
    }
}
