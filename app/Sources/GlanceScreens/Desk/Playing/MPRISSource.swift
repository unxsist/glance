import Foundation

/// Linux: every MPRIS player on the session bus (Spotify, Firefox,
/// Chromium, mpv, VLC, Rhythmbox, ...), read with `busctl --json`.
///
/// Only names already on the bus are queried (`ListNames`, never
/// `ListActivatableNames`), so polling cannot start a player. A poll is
/// one `ListNames` plus one `GetAll` per player; the page polls only while
/// it is on screen.
public struct MPRISSource: NowPlayingSource {
    let runner: HostRunner
    private let identities = IdentityCache()
    static let prefix = "org.mpris.MediaPlayer2."
    static let path = "/org/mpris/MediaPlayer2"
    static let playerInterface = "org.mpris.MediaPlayer2.Player"

    public init(runner: HostRunner = HostProcess()) {
        self.runner = runner
    }

    static func busctl(_ args: [String]) -> HostCommand {
        HostCommand("busctl", ["--user", "--json=short"] + args)
    }

    public func players() async -> [NowPlayingInfo] {
        let list = await runner.run(
            MPRISSource.busctl(["call", "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ListNames"]), timeout: 2)
        guard list.succeeded else { return [] }
        let names = MPRISSource.parseNames(list.output).filter { $0.hasPrefix(MPRISSource.prefix) }
        let now = Date()
        return await withTaskGroup(of: NowPlayingInfo?.self) { group in
            for name in names {
                group.addTask {
                    let r = await runner.run(
                        MPRISSource.busctl(["call", name, MPRISSource.path, "org.freedesktop.DBus.Properties", "GetAll", "s", MPRISSource.playerInterface]),
                        timeout: 2)
                    guard r.succeeded else { return nil }
                    let identity = await self.identity(of: name)
                    return MPRISSource.parsePlayer(r.output, busName: name, identity: identity, at: now)
                }
            }
            var out: [NowPlayingInfo] = []
            for await info in group { if let info { out.append(info) } }
            return out
        }
    }

    /// The player's own name (`Spotify`, `Mozilla Firefox`), asked once per bus name.
    private func identity(of name: String) async -> String {
        if let known = identities.get(name) { return known }
        let r = await runner.run(
            MPRISSource.busctl(["call", name, MPRISSource.path, "org.freedesktop.DBus.Properties", "Get", "ss", "org.mpris.MediaPlayer2", "Identity"]),
            timeout: 2)
        let parsed = r.succeeded ? MPRISSource.parseVariantString(r.output) : nil
        let identity = parsed.flatMap { $0.isEmpty ? nil : $0 } ?? MPRISSource.fallbackName(name)
        identities.set(name, identity)
        return identity
    }

    public func send(_ control: MediaControl, to player: NowPlayingInfo) async throws {
        let command = MPRISSource.command(control, for: player)
        let r = await runner.run(command, timeout: 3)
        if !r.succeeded { throw DeskError(r.failureReason) }
    }

    /// The `busctl` call for a control.
    static func command(_ control: MediaControl, for player: NowPlayingInfo) -> HostCommand {
        func call(_ method: String, _ signature: String? = nil, _ args: [String] = []) -> HostCommand {
            var a = ["call", player.playerID, path, playerInterface, method]
            if let signature { a += [signature] + args }
            return busctl(a)
        }
        switch control {
        case .playPause: return call("PlayPause")
        case .play: return call("Play")
        case .pause: return call("Pause")
        case .next: return call("Next")
        case .previous: return call("Previous")
        case .stop: return call("Stop")
        case .seek(let target):
            let micros = Int64((max(0, target) * 1_000_000).rounded())
            if let track = player.trackID, track.hasPrefix("/") {
                return call("SetPosition", "ox", [track, String(micros)])
            }
            // No track id: a relative seek from where it is now.
            let now = Int64(((player.position(at: Date()) ?? 0) * 1_000_000).rounded())
            return call("Seek", "x", [String(micros - now)])
        case .volume(let v):
            let level = String(format: "%.3f", max(0, min(1, v)))
            return busctl(["set-property", player.playerID, path, playerInterface, "Volume", "d", level])
        }
    }

    // MARK: Parsing busctl --json=short

    /// `{"type":"as","data":[["org.freedesktop.DBus",":1.0",...]]}`
    public static func parseNames(_ json: String) -> [String] {
        guard let o = object(json), let data = o["data"] as? [Any], let names = data.first as? [String] else { return [] }
        return names
    }

    /// `{"type":"v","data":[{"type":"s","data":"mpv"}]}` (a `Get` reply).
    static func parseVariantString(_ json: String) -> String? {
        guard let o = object(json), let data = o["data"] as? [Any], let v = data.first as? [String: Any] else { return nil }
        return v["data"] as? String
    }

    /// One player from a `GetAll` reply on `org.mpris.MediaPlayer2.Player`.
    public static func parsePlayer(_ json: String, busName: String, identity: String?, at date: Date) -> NowPlayingInfo? {
        guard let o = object(json), let data = o["data"] as? [Any], let props = data.first as? [String: Any] else { return nil }
        func value(_ dict: [String: Any], _ key: String) -> Any? { (dict[key] as? [String: Any])?["data"] }
        func number(_ dict: [String: Any], _ key: String) -> Double? { (value(dict, key) as? NSNumber)?.doubleValue }
        func flag(_ key: String, _ fallback: Bool) -> Bool { (value(props, key) as? Bool) ?? (value(props, key) as? NSNumber)?.boolValue ?? fallback }

        let status = (value(props, "PlaybackStatus") as? String)?.lowercased() ?? "stopped"
        let state = PlaybackState(rawValue: status) ?? .stopped
        let meta = value(props, "Metadata") as? [String: Any] ?? [:]
        func text(_ key: String) -> String {
            let v = value(meta, key)
            if let s = v as? String { return s }
            if let list = v as? [String] { return list.joined(separator: ", ") }
            return ""
        }
        let length = number(meta, "mpris:length").map { $0 / 1_000_000 }
        let positionMicros = number(props, "Position")
        let art = text("mpris:artUrl")
        let track = value(meta, "mpris:trackid") as? String
        return NowPlayingInfo(
            playerID: busName,
            playerName: identity ?? fallbackName(busName),
            state: state,
            title: text("xesam:title").isEmpty ? titleFromURL(text("xesam:url")) : text("xesam:title"),
            artist: text("xesam:artist").isEmpty ? text("xesam:albumArtist") : text("xesam:artist"),
            album: text("xesam:album"),
            artworkURL: art.isEmpty ? nil : art,
            duration: (length ?? 0) > 0 ? length : nil,
            position: positionMicros.map { $0 / 1_000_000 },
            sampledAt: date,
            rate: number(props, "Rate") ?? 1,
            volume: number(props, "Volume"),
            trackID: track,
            canControl: flag("CanControl", true),
            canPlay: flag("CanPlay", true),
            canPause: flag("CanPause", true),
            canGoNext: flag("CanGoNext", false),
            canGoPrevious: flag("CanGoPrevious", false),
            canSeek: flag("CanSeek", false) && (length ?? 0) > 0)
    }

    /// `org.mpris.MediaPlayer2.chromium.instance123` -> `chromium`.
    static func fallbackName(_ busName: String) -> String {
        var rest = busName.hasPrefix(prefix) ? String(busName.dropFirst(prefix.count)) : busName
        if let dot = rest.firstIndex(of: ".") { rest = String(rest[..<dot]) }
        return rest
    }

    /// A file name when a player gives a URL but no title.
    static func titleFromURL(_ url: String) -> String {
        guard !url.isEmpty, let u = URL(string: url) else { return "" }
        let name = u.deletingPathExtension().lastPathComponent
        return name.removingPercentEncoding ?? name
    }

    private static func object(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

private final class IdentityCache: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String: String] = [:]

    func get(_ key: String) -> String? { lock.locked { names[key] } }
    func set(_ key: String, _ value: String) { lock.locked { names[key] = value } }
}
