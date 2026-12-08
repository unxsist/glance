import Foundation

public enum PlaybackState: String, Equatable, Sendable {
    case playing, paused, stopped
}

/// What one media player is doing.
public struct NowPlayingInfo: Equatable, Sendable {
    /// Stable id: the MPRIS bus name, or `spotify` / `music` on macOS.
    public var playerID: String
    /// Shown on the page: `Spotify`, `mpv`, `Music`.
    public var playerName: String
    public var state: PlaybackState
    public var title: String
    public var artist: String
    public var album: String
    /// `file://`, `http(s)://` or `data:` URL of the cover.
    public var artworkURL: String?
    /// Nil for streams and when the player does not say.
    public var duration: TimeInterval?
    /// Position at `sampledAt`.
    public var position: TimeInterval?
    public var sampledAt: Date
    public var rate: Double
    /// Player volume 0...1, when the player has one.
    public var volume: Double?
    /// Identifies the track (MPRIS `mpris:trackid`), needed to seek.
    public var trackID: String?
    public var canControl: Bool
    public var canPlay: Bool
    public var canPause: Bool
    public var canGoNext: Bool
    public var canGoPrevious: Bool
    public var canSeek: Bool

    public init(
        playerID: String, playerName: String, state: PlaybackState, title: String = "", artist: String = "", album: String = "",
        artworkURL: String? = nil, duration: TimeInterval? = nil, position: TimeInterval? = nil, sampledAt: Date = Date(),
        rate: Double = 1, volume: Double? = nil, trackID: String? = nil, canControl: Bool = true, canPlay: Bool = true,
        canPause: Bool = true, canGoNext: Bool = true, canGoPrevious: Bool = true, canSeek: Bool = true
    ) {
        self.playerID = playerID
        self.playerName = playerName
        self.state = state
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.duration = duration
        self.position = position
        self.sampledAt = sampledAt
        self.rate = rate
        self.volume = volume
        self.trackID = trackID
        self.canControl = canControl
        self.canPlay = canPlay
        self.canPause = canPause
        self.canGoNext = canGoNext
        self.canGoPrevious = canGoPrevious
        self.canSeek = canSeek
    }

    /// The position now, moving on from the last sample while playing, and
    /// never past the end.
    public func position(at date: Date) -> TimeInterval? {
        guard var p = position else { return nil }
        if state == .playing { p += max(0, date.timeIntervalSince(sampledAt)) * rate }
        if let duration, duration > 0 { p = min(p, duration) }
        return max(0, p)
    }

    /// Whether anything worth showing is loaded.
    public var hasTrack: Bool { !title.isEmpty || !artist.isEmpty }

    /// The same track (for keeping the artwork across polls).
    public func sameTrack(as other: NowPlayingInfo) -> Bool {
        playerID == other.playerID && title == other.title && artist == other.artist && album == other.album && trackID == other.trackID
    }
}

/// A transport or volume command for a player.
public enum MediaControl: Equatable, Sendable {
    case playPause, play, pause, next, previous, stop
    case seek(to: TimeInterval)
    /// Player volume 0...1.
    case volume(Double)
}

/// Where now-playing information comes from: MPRIS on Linux, AppleScript
/// (Music, Spotify) on macOS. Implementations must never start a player
/// that is not already running.
public protocol NowPlayingSource: Sendable {
    /// Every running player, in no particular order.
    func players() async -> [NowPlayingInfo]
    func send(_ control: MediaControl, to player: NowPlayingInfo) async throws
    /// Why the last `players()` may be missing a player that runs (no
    /// permission, say), in words for the page; nil when all is well.
    func problem() async -> String?
}

extension NowPlayingSource {
    public func problem() async -> String? { nil }
}

/// Formatting for the page.
public enum NowPlayingFormat {
    /// `0:07`, `3:45`, `12:03`, `1:02:03`.
    public static func time(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// `-3:33`: what is left.
    public static func remaining(_ position: TimeInterval, of duration: TimeInterval) -> String {
        "-" + time(max(0, duration.rounded(.down) - position.rounded(.down)))
    }

    /// The player to show: playing first, then paused, then anything with a
    /// track; ties keep `preferred` (the one picked by hand or shown last).
    public static func pick(_ players: [NowPlayingInfo], preferred: String?) -> NowPlayingInfo? {
        func rank(_ p: NowPlayingInfo) -> Int {
            switch p.state {
            case .playing: return p.hasTrack ? 0 : 1
            case .paused: return p.hasTrack ? 2 : 3
            case .stopped: return p.hasTrack ? 4 : 5
            }
        }
        let sorted = players.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            if a.playerID == preferred { return true }
            if b.playerID == preferred { return false }
            return a.playerID < b.playerID
        }
        return sorted.first
    }
}
