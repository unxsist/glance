import Foundation
import GlanceProtocol

extension LinkStatistics {
    /// The JPEG and line-speed parts, from the session.
    mutating func addLinkDetails(_ session: BoardSession) {
        capacityFPS = session.capacityFPS
        lineRate = session.lineRate
        speedSwitches = session.stats.speedSwitches
        speedFallbacks = session.stats.speedFallbacks
        jpegBytes = session.encoder.stats.jpegBytes
        slides = session.stats.slides
        slideSteps = session.stats.slideSteps
    }
}
import GlanceControl
import GlanceCore

/// Link facts for the control API: a virtual board's own pixels, and the
/// frame rate the link delivers (for `glancectl play` pacing).
extension EngineHub: ControlHubLink {
    func boardPixels(_ board: String) -> Bitmap? {
        engine?.virtualBoard(board)?.snapshot()
    }

    /// What the link could carry (`BoardSession.capacityFPS`).
    func linkFramesPerSecond(_ board: String) -> Double? {
        // Snapshots are not free; a video client asks every frame.
        let now = ProcessInfo.processInfo.systemUptime
        if let hit = LinkRateCache.shared.get(board, now: now) { return hit }
        guard let engine else { return nil }
        let snapshot = engine.boards.first { $0.id == board }
        let fps = snapshot.flatMap { $0.status == .live ? $0.link.capacityFPS : nil }
        LinkRateCache.shared.set(board, fps, now: now)
        return fps
    }
}

/// Link rates per board, kept half a second.
final class LinkRateCache: @unchecked Sendable {
    static let shared = LinkRateCache()
    private let lock = NSLock()
    private var entries: [String: (fps: Double?, at: Double)] = [:]

    func get(_ board: String, now: Double) -> Double?? {
        lock.withLock {
            guard let e = entries[board], now - e.at < 0.5 else { return nil }
            return .some(e.fps)
        }
    }

    func set(_ board: String, _ fps: Double?, now: Double) {
        lock.withLock { entries[board] = (fps, now) }
    }
}
