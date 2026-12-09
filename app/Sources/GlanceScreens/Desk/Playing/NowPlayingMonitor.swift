import Foundation
import GlanceCore

/// Keeps the newest now-playing state for the pages that show it. It
/// polls its source only while somebody asks (`snapshot` is called on
/// every frame of a visible page), every second while something plays and
/// every 2.5 s otherwise, and stops a few seconds after the last ask: a
/// board showing the clock costs nothing.
public final class NowPlayingMonitor: @unchecked Sendable {
    public struct Snapshot: Sendable {
        /// Every running player.
        public var players: [NowPlayingInfo] = []
        /// The one on screen.
        public var current: NowPlayingInfo?
        /// Its cover, square, full colour; nil while loading or when it has none.
        public var artwork: Bitmap?
        /// The cover URL `artwork` belongs to.
        public var artworkURL: String?
        /// Whether a poll has finished yet (so "nothing playing" is not shown
        /// for the half second before the first answer).
        public var ready = false
        /// The last control that failed, briefly.
        public var error: String?
        /// Why a running player cannot be read (see `NowPlayingSource.problem`).
        public var problem: String?

        public init(players: [NowPlayingInfo] = [], current: NowPlayingInfo? = nil, artwork: Bitmap? = nil, ready: Bool = true) {
            self.players = players
            self.current = current
            self.artwork = artwork
            artworkURL = current?.artworkURL
            self.ready = ready
        }
    }

    let source: NowPlayingSource?
    let runner: HostRunner
    private let lock = NSLock()
    private var state = Snapshot(ready: false)
    private var pinned: String?
    private var wantedUntil = Date.distantPast
    private var loop: Task<Void, Never>?
    private var wake: CheckedContinuation<Void, Never>?
    private var sleepGeneration = 0
    private var loadingArtwork: String?
    private var artworkCache: [String: Bitmap] = [:]
    private var failedArtwork: Set<String> = []

    /// How long polling continues after the last `snapshot`.
    static let linger: TimeInterval = 4
    static let playingInterval: TimeInterval = 1
    static let idleInterval: TimeInterval = 2.5

    public init(source: NowPlayingSource, runner: HostRunner = HostProcess()) {
        self.source = source
        self.runner = runner
    }

    /// A monitor that never polls and always answers `snapshot` (gallery, tests).
    public init(fixed: Snapshot) {
        source = nil
        runner = HostProcess()
        state = fixed
    }

    /// MPRIS on Linux, Music and Spotify on macOS, the media controls'
    /// sessions on Windows.
    public static func platform(runner: HostRunner = HostProcess()) -> NowPlayingMonitor {
        #if os(macOS)
        return NowPlayingMonitor(source: AppleScriptSource(runner: runner), runner: runner)
        #elseif os(Windows)
        return NowPlayingMonitor(source: WindowsMediaSource(), runner: runner)
        #else
        return NowPlayingMonitor(source: MPRISSource(runner: runner), runner: runner)
        #endif
    }

    /// The newest state. Asking keeps polling going.
    public func snapshot(now: Date = Date()) -> Snapshot {
        lock.locked {
            wantedUntil = now.addingTimeInterval(NowPlayingMonitor.linger)
            if loop == nil, source != nil { startLocked() }
            return state
        }
    }

    /// Shows the next running player instead of the automatic choice.
    public func showNextPlayer() {
        lock.locked {
            let ids = state.players.map(\.playerID).sorted()
            guard !ids.isEmpty else { return }
            let current = state.current?.playerID
            let next = ids[((current.flatMap { ids.firstIndex(of: $0) } ?? -1) + 1) % ids.count]
            pinned = next
            if let info = state.players.first(where: { $0.playerID == next }) { setCurrentLocked(info) }
        }
    }

    /// Sends a control to the player on screen, then polls again at once.
    public func send(_ control: MediaControl) async throws {
        guard let source else { return }
        guard let player = lock.locked({ state.current }) else { throw DeskError("nothing is playing") }
        // Show the change before the player confirms it.
        lock.locked {
            guard var p = state.current else { return }
            switch control {
            case .playPause where p.canControl: p.position = p.position(at: Date()); p.sampledAt = Date(); p.state = p.state == .playing ? .paused : .playing
            case .play: p.position = p.position(at: Date()); p.sampledAt = Date(); p.state = .playing
            case .pause: p.position = p.position(at: Date()); p.sampledAt = Date(); p.state = .paused
            case .seek(let t): p.position = t; p.sampledAt = Date()
            case .volume(let v): p.volume = max(0, min(1, v))
            default: break
            }
            state.current = p
        }
        do {
            try await source.send(control, to: player)
        } catch {
            // The player may have quit and another taken its place since
            // the last poll (a restarted mpv gets a new bus name): look
            // again and try once more with whoever is current now.
            await poll()
            if let fresh = lock.locked({ state.current }), fresh.playerID != player.playerID,
               (try? await source.send(control, to: fresh)) != nil {
                lock.locked { pokeLocked() }
                return
            }
            lock.locked {
                state.error = "\(error)"
                pokeLocked()
            }
            throw error
        }
        lock.locked { pokeLocked() }
    }

    // MARK: Polling

    private func startLocked() {
        loop = Task.detached { [weak self] in
            while let self, self.stillWanted() {
                await self.poll()
                let playing = self.lock.locked { self.state.current?.state == .playing }
                await self.sleep(playing ? NowPlayingMonitor.playingInterval : NowPlayingMonitor.idleInterval)
            }
            self?.lock.locked { self?.loop = nil }
        }
    }

    private func stillWanted() -> Bool {
        lock.locked {
            if Date() < wantedUntil { return true }
            loop = nil
            return false
        }
    }

    private func sleep(_ seconds: TimeInterval) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let generation: Int = lock.locked {
                sleepGeneration += 1
                wake = c
                return sleepGeneration
            }
            // The loop holds `self` while it sleeps, so a nil self means this
            // sleep was already ended by a poke. A timer from an earlier
            // sleep must not cut a later one short either.
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self else { return }
                self.lock.locked { if self.sleepGeneration == generation { self.pokeLocked() } }
            }
        }
    }

    /// Ends the current sleep early.
    private func pokeLocked() {
        let c = wake
        wake = nil
        c?.resume()
    }

    /// One round: ask the source, pick a player, start loading its cover.
    func poll() async {
        guard let source else { return }
        let players = await source.players()
        let problem = await source.problem()
        lock.locked {
            state.players = players
            state.problem = problem
            state.ready = true
            if let pinned, !players.contains(where: { $0.playerID == pinned }) { self.pinned = nil }
            let chosen = pinned.flatMap { id in players.first { $0.playerID == id } }
                ?? NowPlayingFormat.pick(players, preferred: state.current?.playerID)
            if let chosen { setCurrentLocked(chosen) } else {
                state.current = nil
                state.artwork = nil
                state.artworkURL = nil
            }
        }
    }

    private func setCurrentLocked(_ info: NowPlayingInfo) {
        state.current = info
        guard let url = info.artworkURL else {
            state.artwork = nil
            state.artworkURL = nil
            return
        }
        guard url != state.artworkURL else { return }
        if let cached = artworkCache[url] {
            state.artwork = cached
            state.artworkURL = url
            return
        }
        state.artwork = nil
        if loadingArtwork == url || failedArtwork.contains(url) { return }
        loadingArtwork = url
        let runner = self.runner
        Task.detached { [weak self] in
            let image = await Artwork.load(url, runner: runner)
            guard let self else { return }
            self.lock.locked {
                self.loadingArtwork = nil
                if let image {
                    if self.artworkCache.count > 8 { self.artworkCache.removeAll() }
                    self.artworkCache[url] = image
                } else {
                    self.failedArtwork.insert(url)
                }
                if self.state.current?.artworkURL == url {
                    self.state.artwork = image
                    self.state.artworkURL = url
                }
            }
        }
    }
}
