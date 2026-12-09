import Foundation

/// A media or volume key, as the deck's `media` action names them.
public enum MediaKey: String, CaseIterable, Sendable {
    case playPause = "play-pause", play, pause, next, previous, stop
    case volumeUp = "volume-up", volumeDown = "volume-down", mute
    /// Toggles the default microphone's mute.
    case micMute = "mic-mute"

    /// Transport keys go to the now-playing player; the rest to the mixer.
    public var isTransport: Bool {
        switch self {
        case .playPause, .play, .pause, .next, .previous, .stop: return true
        default: return false
        }
    }
}

/// `ctrl+shift+m`, `cmd+space`, `f5`, `alt+tab`.
public struct KeyChord: Equatable, Sendable, CustomStringConvertible {
    public enum Modifier: String, CaseIterable, Sendable {
        case ctrl, shift, alt, cmd
    }

    public var modifiers: [Modifier]
    /// Lowercase key name: a single character, or `enter`, `esc`, `f5`, ...
    public var key: String

    public init(modifiers: [Modifier], key: String) {
        self.modifiers = modifiers
        self.key = key
    }

    /// Parses `ctrl+shift+m`. Accepts `control`, `option`, `opt`, `command`,
    /// `super`, `meta`, `win` as aliases. Nil when there is no key or a
    /// modifier is unknown.
    public init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        // "ctrl++" means ctrl and the plus key.
        var words = parts
        if text.hasSuffix("++") { words = Array(parts.dropLast(2)) + ["+"] }
        guard let last = words.last, !last.isEmpty else { return nil }
        var mods: [Modifier] = []
        for word in words.dropLast() {
            switch word {
            case "ctrl", "control", "ctl": mods.append(.ctrl)
            case "shift": mods.append(.shift)
            case "alt", "option", "opt": mods.append(.alt)
            case "cmd", "command", "super", "meta", "win", "logo": mods.append(.cmd)
            default: return nil
            }
        }
        modifiers = mods
        // X keysyms such as XF86AudioMute keep their case.
        let raw = text.split(separator: "+").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? last
        key = KeyChord.aliases[last] ?? (last.hasPrefix("xf86") ? raw : last)
    }

    static let aliases: [String: String] = [
        "return": "enter", "escape": "esc", "spacebar": "space", "del": "delete", "backspace": "backspace",
        "pgup": "pageup", "pgdn": "pagedown", "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right",
    ]

    public var description: String { (modifiers.map(\.rawValue) + [key]).joined(separator: "+") }
}

/// A question about the host the deck can light a key with, without the
/// user writing a command: whether output or the microphone is muted, the
/// output volume, whether something is playing.
public enum DeskProbe: String, CaseIterable, Sendable {
    case muted, micMuted = "mic-muted", volume, playing
}

/// What a probe found: lit or not, and an optional short value.
public struct ProbeReading: Equatable, Sendable {
    public var lit: Bool
    public var value: String?
    public init(lit: Bool, value: String? = nil) {
        self.lit = lit
        self.value = value
    }
}

public struct DeskError: Error, Equatable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// The operating-system specific half of the deck: how to open things,
/// start apps, press keys and change the volume. Each answer is a
/// `HostCommand` (an argument vector), so the platforms are plain data
/// transforms that tests check on any OS; `HostRunner` runs them.
public protocol DeskPlatform: Sendable {
    /// `linux`, `macos` or `windows`.
    var name: String { get }
    /// A URL, file or folder in its default app.
    func open(_ target: String) -> Result<HostCommand, DeskError>
    /// An application by name; `terminal` and `browser` are understood everywhere.
    func app(_ name: String) -> Result<HostCommand, DeskError>
    /// A key chord to the focused window.
    func keystroke(_ chord: KeyChord) -> Result<HostCommand, DeskError>
    /// Text typed into the focused window.
    func type(_ text: String) -> Result<HostCommand, DeskError>
    /// Mixer keys (volume, mute, microphone). Transport keys go to the
    /// now-playing player instead; this is their fallback.
    func media(_ key: MediaKey) -> Result<HostCommand, DeskError>
    /// The command answering a probe (nil: the deck answers it itself, or
    /// it is not supported here).
    func probeCommand(_ probe: DeskProbe) -> HostCommand?
    /// Reads that command's result.
    func readProbe(_ probe: DeskProbe, _ result: HostResult) -> ProbeReading?
}

extension DeskPlatform {
    /// The platform Glance is running on.
    public static var current: DeskPlatform { currentDeskPlatform() }
}

/// The platform Glance is running on.
public func currentDeskPlatform() -> DeskPlatform {
    #if os(macOS)
    return MacDeskPlatform()
    #elseif os(Windows)
    return WindowsDeskPlatform()
    #else
    return LinuxDeskPlatform()
    #endif
}
