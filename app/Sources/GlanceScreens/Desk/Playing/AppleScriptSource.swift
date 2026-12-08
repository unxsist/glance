import Foundation

/// macOS: Music and Spotify through their AppleScript dictionaries, via
/// `osascript`. This is the public route that still works on macOS 26 (the
/// system-wide MediaRemote framework is private and closed to other apps
/// since macOS 15.4). The first query asks the user once to let Glance
/// control each app (System Settings > Privacy & Security > Automation).
///
/// `pgrep` checks which of the apps runs before any script mentions it:
/// `tell application "Music"` would otherwise launch Music, and a script
/// naming an app that is not installed would not even compile.
///
/// Plain Foundation, so it builds and its parsing is tested on Linux;
/// `NowPlayingMonitor.platformSource()` uses it only on macOS. Never run on a Mac yet.
public struct AppleScriptSource: NowPlayingSource {
    let runner: HostRunner
    /// Where Music's artwork is written (it has no URL for it).
    let artworkFolder: URL

    public init(runner: HostRunner = HostProcess(), artworkFolder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("glance-artwork")) {
        self.runner = runner
        self.artworkFolder = artworkFolder
    }

    /// The apps it knows, by process name.
    static let apps: [(process: String, id: String)] = [("Spotify", "spotify"), ("Music", "music")]
    static let separator = "\u{1F}"

    public func players() async -> [NowPlayingInfo] {
        let running = await runner.run(HostCommand("/usr/bin/pgrep", ["-x", AppleScriptSource.apps.map(\.process).joined(separator: "|")]), timeout: 2)
        // pgrep prints pids only; ask again per app to know which matched.
        guard running.succeeded else { return [] }
        var out: [NowPlayingInfo] = []
        for app in AppleScriptSource.apps {
            let alive = await runner.run(HostCommand("/usr/bin/pgrep", ["-x", app.process]), timeout: 2)
            guard alive.succeeded else { continue }
            let r = await runner.run(HostCommand("/usr/bin/osascript", AppleScriptSource.pollScript(app.id)), timeout: 4)
            guard r.succeeded, var info = AppleScriptSource.parse(r.output, at: Date()) else { continue }
            if app.id == "music", info.hasTrack, let persistent = info.trackID {
                info.artworkURL = await musicArtwork(persistent)
            }
            out.append(info)
        }
        return out
    }

    /// Music keeps artwork as data: written to a file once per track.
    private func musicArtwork(_ persistentID: String) async -> String? {
        let safe = persistentID.filter { $0.isLetter || $0.isNumber }
        guard !safe.isEmpty else { return nil }
        let file = artworkFolder.appendingPathComponent("music-\(safe).img")
        if FileManager.default.fileExists(atPath: file.path) { return file.absoluteString }
        try? FileManager.default.createDirectory(at: artworkFolder, withIntermediateDirectories: true)
        let script = [
            "on run argv",
            "tell application \"Music\"",
            "if (count of artworks of current track) is 0 then return \"\"",
            "set d to raw data of artwork 1 of current track",
            "end tell",
            "set f to open for access (POSIX file (item 1 of argv)) with write permission",
            "set eof f to 0",
            "write d to f",
            "close access f",
            "return \"ok\"",
            "end run",
        ]
        let r = await runner.run(HostCommand("/usr/bin/osascript", script.flatMap { ["-e", $0] } + ["--", file.path]), timeout: 5)
        return r.succeeded && r.output.contains("ok") ? file.absoluteString : nil
    }

    public func send(_ control: MediaControl, to player: NowPlayingInfo) async throws {
        let r = await runner.run(AppleScriptSource.command(control, for: player), timeout: 4)
        if !r.succeeded { throw DeskError(r.failureReason) }
    }

    static func appName(_ id: String) -> String { id == "spotify" ? "Spotify" : "Music" }

    static func command(_ control: MediaControl, for player: NowPlayingInfo) -> HostCommand {
        let app = appName(player.playerID)
        let verb: String
        switch control {
        case .playPause: verb = "playpause"
        case .play: verb = "play"
        case .pause: verb = "pause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        case .stop: verb = app == "Music" ? "stop" : "pause"
        case .seek(let t): verb = "set player position to \(Int(max(0, t).rounded()))"
        case .volume(let v): verb = "set sound volume to \(Int((max(0, min(1, v)) * 100).rounded()))"
        }
        return HostCommand("/usr/bin/osascript", ["-e", "tell application \"\(app)\" to \(verb)"])
    }

    /// One line, fields split by U+001F: id, state, title, artist, album,
    /// duration (s), position (s), artwork URL, volume (0-100), track id,
    /// then whether next/previous/seek work (Spotify ads cannot be skipped).
    static func pollScript(_ id: String) -> [String] {
        let app = appName(id)
        // Spotify reports duration in milliseconds, Music in seconds.
        let duration = id == "spotify" ? "((duration of t) / 1000)" : "(duration of t)"
        let art = id == "spotify" ? "(artwork url of t)" : "\"\""
        let trackID = id == "spotify" ? "(id of t)" : "(persistent ID of t)"
        let lines = [
            "set sep to (ASCII character 31)",
            "tell application \"\(app)\"",
            "set st to (player state as text)",
            "if st is \"stopped\" then return \"\(id)\" & sep & st",
            "set t to current track",
            "return \"\(id)\" & sep & st & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & \(duration) & sep & player position & sep & \(art) & sep & sound volume & sep & \(trackID)",
            "end tell",
        ]
        return lines.flatMap { ["-e", $0] }
    }

    /// Reads one poll line. Numbers may use a decimal comma (the user's locale).
    public static func parse(_ line: String, at date: Date) -> NowPlayingInfo? {
        let f = line.trimmingCharacters(in: .newlines).components(separatedBy: separator)
        guard f.count >= 2, apps.contains(where: { $0.id == f[0] }) else { return nil }
        let id = f[0]
        func number(_ i: Int) -> Double? {
            guard f.count > i else { return nil }
            return Double(f[i].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        }
        func text(_ i: Int) -> String { f.count > i ? f[i] : "" }
        let state: PlaybackState
        switch f[1].lowercased() {
        case "playing": state = .playing
        case "paused": state = .paused
        default: state = .stopped
        }
        let art = text(7)
        let duration = number(5)
        return NowPlayingInfo(
            playerID: id, playerName: appName(id), state: state,
            title: text(2), artist: text(3), album: text(4),
            artworkURL: art.isEmpty || art == "missing value" ? nil : art,
            duration: (duration ?? 0) > 0 ? duration : nil,
            position: number(6), sampledAt: date, rate: 1,
            volume: number(8).map { $0 / 100 },
            trackID: text(9).isEmpty ? nil : text(9),
            canGoNext: true, canGoPrevious: true, canSeek: (duration ?? 0) > 0)
    }
}
