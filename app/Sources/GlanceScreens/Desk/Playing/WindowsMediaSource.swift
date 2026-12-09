import Foundation
import GlanceCore
#if os(Windows)
import CGlanceWin
import GlanceControl
import WinSDK
#endif

/// What Windows' media controls say about one app (one
/// `GlobalSystemMediaTransportControlsSession`), as plain values. The
/// reading is Windows-only; turning it into a `NowPlayingInfo` is not, so
/// it is tested everywhere.
public struct WindowsMediaRecord: Equatable, Sendable {
    /// The app's AppUserModelID: `Spotify.exe`, `MSEdge`,
    /// `Microsoft.ZuneMusic_8wekyb3d8bbwe!Microsoft.ZuneMusic`.
    public var app: String
    public var title = ""
    public var artist = ""
    public var album = ""
    /// 0 closed, 1 opened, 2 changing, 3 stopped, 4 playing, 5 paused.
    public var status = 0
    /// 0 when the app does not say.
    public var rate = 0.0
    /// 100 ns ticks.
    public var start: Int64 = 0, end: Int64 = 0, position: Int64 = 0
    /// When `position` was sampled, as a FILETIME (0 when unknown).
    public var updated: Int64 = 0
    public var canPlay = false, canPause = false, canToggle = false, canStop = false
    public var canNext = false, canPrevious = false, canSeek = false
    public var hasThumbnail = false

    public init(app: String) { self.app = app }
}

/// Windows' media controls: every app that shows in the volume overlay's
/// media panel (Spotify, Media Player, browsers, VLC, ...).
public enum WindowsMedia {
    /// The player id of the `occurrence`th session of an app (an app such
    /// as a browser can have several): the AppUserModelID, with `#n` from
    /// the second on.
    public static func playerID(app: String, occurrence: Int) -> String {
        occurrence == 0 ? app : "\(app)#\(occurrence)"
    }

    /// The app and occurrence back from a player id.
    public static func session(of playerID: String) -> (app: String, occurrence: Int) {
        if let hash = playerID.lastIndex(of: "#"), let n = Int(playerID[playerID.index(after: hash)...]), n > 0 {
            return (String(playerID[..<hash]), n)
        }
        return (playerID, 0)
    }

    /// A name for the page from an AppUserModelID.
    public static func appName(_ id: String) -> String {
        let lower = id.lowercased()
        let known: [(String, String)] = [
            ("spotify", "Spotify"), ("zunemusic", "Media Player"), ("zunevideo", "Movies & TV"), ("msedge", "Edge"),
            ("chrome", "Chrome"), ("firefox", "Firefox"), ("308046b0af4a39cb", "Firefox"), ("vlc", "VLC"),
            ("brave", "Brave"), ("opera", "Opera"), ("vivaldi", "Vivaldi"), ("arc", "Arc"), ("foobar2000", "foobar2000"),
            ("musicbee", "MusicBee"), ("itunes", "iTunes"), ("applemusic", "Apple Music"), ("tidal", "TIDAL"),
            ("deezer", "Deezer"), ("amazonmusic", "Amazon Music"), ("plex", "Plex"), ("mpv", "mpv"), ("winamp", "Winamp"),
        ]
        // Packaged apps: `Publisher.App_hash!Entry`; desktop apps: an
        // executable name or path.
        var core = lower
        if let bang = core.firstIndex(of: "!") { core = String(core[..<bang]) }
        if let underscore = core.firstIndex(of: "_") { core = String(core[..<underscore]) }
        for (needle, name) in known where core.contains(needle) || lower.hasSuffix("\\\(needle).exe") { return name }
        var name = id
        if let bang = name.lastIndex(of: "!") { name = String(name[name.index(after: bang)...]) }
        if let slash = name.lastIndex(where: { $0 == "\\" || $0 == "/" }) { name = String(name[name.index(after: slash)...]) }
        if name.lowercased().hasSuffix(".exe") { name = String(name.dropLast(4)) }
        if let dot = name.lastIndex(of: "."), !name.hasSuffix(".") { name = String(name[name.index(after: dot)...]) }
        return name.isEmpty ? id : name
    }

    /// The page's view of a session. `artworkURL` is the file its cover was saved to.
    public static func info(_ record: WindowsMediaRecord, occurrence: Int, artworkURL: String?, now: Date = Date()) -> NowPlayingInfo {
        let state: PlaybackState = record.status == 4 ? .playing : record.status == 5 ? .paused : .stopped
        let ticks = 10_000_000.0
        let duration: TimeInterval? = record.end > record.start ? Double(record.end - record.start) / ticks : nil
        var position: TimeInterval? = duration == nil && record.position == 0 ? nil : max(0, Double(record.position - record.start) / ticks)
        if let p = position, let duration { position = min(p, duration) }
        // FILETIME counts 100 ns from 1601; a sample from the future (clock
        // skew between apps) is taken as now.
        var sampled = now
        if record.updated > 0 {
            let date = Date(timeIntervalSince1970: Double(record.updated) / ticks - 11_644_473_600)
            if date < now { sampled = date }
        }
        // A paused or stopped position does not move, so its age does not matter.
        if state != .playing { sampled = now }
        return NowPlayingInfo(
            playerID: playerID(app: record.app, occurrence: occurrence), playerName: appName(record.app), state: state,
            title: record.title, artist: record.artist, album: record.album, artworkURL: artworkURL,
            duration: duration, position: position, sampledAt: sampled, rate: record.rate > 0 ? record.rate : 1, volume: nil,
            trackID: nil, canControl: record.canPlay || record.canPause || record.canToggle || record.canNext || record.canPrevious,
            canPlay: record.canPlay || record.canToggle, canPause: record.canPause || record.canToggle,
            canGoNext: record.canNext, canGoPrevious: record.canPrevious, canSeek: record.canSeek && duration != nil)
    }

    /// Identifies a track's cover: the same app, track and whether it has one.
    static func coverKey(_ record: WindowsMediaRecord, occurrence: Int) -> String {
        [playerID(app: record.app, occurrence: occurrence), record.title, record.artist, record.album].joined(separator: "\u{1F}")
    }

    /// The file extension for a cover's bytes, from its first bytes.
    public static func imageExtension(_ bytes: [UInt8]) -> String? {
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
        if bytes.starts(with: [0x42, 0x4D]) { return "bmp" }
        return nil
    }
}

#if os(Windows)
/// Windows: the media controls' sessions, read in-process through WinRT
/// (`CGlanceWin/media.c`). Reading a session never starts an app.
public final class WindowsMediaSource: NowPlayingSource, @unchecked Sendable {
    private let lock = NSLock()
    private var lastProblem: String?
    /// Covers saved for the tracks seen, by `WindowsMedia.coverKey`.
    private var covers: [String: Cover] = [:]
    private let folder: URL

    struct Cover {
        var url: String?
        var tries = 0
        var lastTry = Date.distantPast
    }

    public init(folder: URL? = nil) {
        self.folder = folder ?? WindowsFolders.cache().appendingPathComponent("now-playing", isDirectory: true)
    }

    public func players() async -> [NowPlayingInfo] {
        let (read, failure) = await Self.background { Self.readSessions() }
        guard let records = read else {
            lock.locked { lastProblem = "Windows' media controls did not answer (\(failure ?? "unknown"))." }
            return []
        }
        lock.locked { lastProblem = nil }
        var seen: [String: Int] = [:]
        var out: [NowPlayingInfo] = []
        let now = Date()
        for record in records where record.status != 0 {
            let occurrence = seen[record.app, default: 0]
            seen[record.app] = occurrence + 1
            let url = await cover(for: record, occurrence: occurrence)
            out.append(WindowsMedia.info(record, occurrence: occurrence, artworkURL: url, now: now))
        }
        return out
    }

    public func problem() async -> String? { lock.locked { lastProblem } }

    public func send(_ control: MediaControl, to player: NowPlayingInfo) async throws {
        let (app, occurrence) = WindowsMedia.session(of: player.playerID)
        let command: Int32
        var position: Int64 = 0
        switch control {
        case .playPause: command = Int32(GLANCE_MEDIA_TOGGLE)
        case .play: command = Int32(GLANCE_MEDIA_PLAY)
        case .pause: command = Int32(GLANCE_MEDIA_PAUSE)
        case .next: command = Int32(GLANCE_MEDIA_NEXT)
        case .previous: command = Int32(GLANCE_MEDIA_PREVIOUS)
        case .stop: command = Int32(GLANCE_MEDIA_STOP)
        case .seek(let t):
            command = Int32(GLANCE_MEDIA_SEEK)
            position = Int64((max(0, t) * 10_000_000).rounded())
        case .volume:
            throw DeskError("Windows does not let other apps set \(player.playerName)'s own volume")
        }
        let result = await Self.background { () -> Int32 in
            let wide = Array(app.utf16) + [0]
            return wide.withUnsafeBufferPointer { glance_media_control($0.baseAddress, Int32(occurrence), command, position, 3000) }
        }
        if result == 1 { return }
        // Some apps refuse a toggle but take play and pause.
        if result == 0, control == .playPause {
            return try await send(player.state == .playing ? .pause : .play, to: player)
        }
        if result == 0 { throw DeskError("\(player.playerName) did not take it") }
        throw DeskError("\(player.playerName): " + Win32.errorText(DWORD(bitPattern: result)))
    }

    // MARK: Reading

    /// Every session, or why there are none.
    static func readSessions() -> ([WindowsMediaRecord]?, String?) {
        var buffer = [glance_media_session](repeating: glance_media_session(), count: 16)
        let n = buffer.withUnsafeMutableBufferPointer { glance_media_sessions($0.baseAddress, Int32($0.count), 3000) }
        if n < 0 { return (nil, Win32.errorText(DWORD(bitPattern: n))) }
        return (buffer.prefix(Int(n)).map(record), nil)
    }

    static func record(_ s: glance_media_session) -> WindowsMediaRecord {
        var r = WindowsMediaRecord(app: string(s.app))
        r.title = string(s.title)
        r.artist = string(s.artist)
        r.album = string(s.album)
        r.status = Int(s.status)
        r.rate = s.rate
        r.start = s.start
        r.end = s.end
        r.position = s.position
        r.updated = s.updated
        r.canPlay = s.can_play != 0
        r.canPause = s.can_pause != 0
        r.canToggle = s.can_toggle != 0
        r.canStop = s.can_stop != 0
        r.canNext = s.can_next != 0
        r.canPrevious = s.can_previous != 0
        r.canSeek = s.can_seek != 0
        r.hasThumbnail = s.has_thumbnail != 0
        return r
    }

    /// A fixed-size UTF-16 field of the C struct as a string.
    static func string<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let units = raw.bindMemory(to: UInt16.self)
            let end = units.firstIndex(of: 0) ?? units.count
            return String(decoding: units[0..<end], as: UTF16.self)
        }
    }

    // MARK: Covers

    /// The saved cover of this track, fetched once (and tried again a few
    /// times while the app has not attached it yet).
    private func cover(for record: WindowsMediaRecord, occurrence: Int) async -> String? {
        guard record.hasThumbnail else { return nil }
        let key = WindowsMedia.coverKey(record, occurrence: occurrence)
        let known = lock.locked { covers[key] }
        if let known {
            if known.url != nil || known.tries >= 3 || Date().timeIntervalSince(known.lastTry) < 3 { return known.url }
        }
        let folder = self.folder
        let fetched = await Self.background { () -> String? in
            let wide = Array(record.app.utf16) + [0]
            var bytes = [UInt8](repeating: 0, count: 1 << 20)
            var n = wide.withUnsafeBufferPointer { glance_media_thumbnail($0.baseAddress, Int32(occurrence), &bytes, Int32(bytes.count), 3000) }
            if n < 0, n >= -Int32(Artwork.maxBytes) {
                bytes = [UInt8](repeating: 0, count: Int(-n))
                n = wide.withUnsafeBufferPointer { glance_media_thumbnail($0.baseAddress, Int32(occurrence), &bytes, Int32(bytes.count), 3000) }
            }
            guard n > 0 else { return nil }
            return WindowsMediaSource.save(Array(bytes[0..<Int(n)]), in: folder)
        }
        let url = fetched
        lock.locked {
            if covers.count > 32 { covers.removeAll() }
            var entry = covers[key] ?? Cover()
            entry.url = url
            entry.tries += 1
            entry.lastTry = Date()
            covers[key] = entry
        }
        return url
    }

    /// Writes a cover under its hash (so a changed cover gets a new URL)
    /// and keeps the newest few. Returns its `file://` URL.
    static func save(_ bytes: [UInt8], in folder: URL) -> String? {
        guard let ext = WindowsMedia.imageExtension(bytes) else { return nil }
        let name = SHA256.digest(Data(bytes)).prefix(12).map { String(format: "%02x", $0) }.joined() + "." + ext
        let file = folder.appendingPathComponent(String(name))
        let fm = FileManager.default
        if !fm.fileExists(atPath: file.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? Data(bytes).write(to: file, options: .atomic)) != nil else { return nil }
            // Keep the eight newest.
            let all = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let dated = all.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            for (old, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(8) { try? fm.removeItem(at: old) }
        }
        return file.absoluteString
    }

    /// Runs a blocking call off Swift's cooperative threads.
    static func background<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}
#endif
