import Foundation

/// Linux: `xdg-open`, desktop entries, `wtype` (Wayland) or `xdotool` (X11)
/// for keys, and PipeWire's `wpctl` (or PulseAudio's `pactl`) for volume.
public struct LinuxDeskPlatform: DeskPlatform {
    public let name = "linux"
    /// Whether a program is installed (injected by tests).
    var has: @Sendable (String) -> Bool
    var environment: [String: String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
        has = { HostSearchPath.find($0) != nil }
    }

    init(environment: [String: String], installed: Set<String>) {
        self.environment = environment
        has = { installed.contains($0) }
    }

    private var wayland: Bool { !(environment["WAYLAND_DISPLAY"] ?? "").isEmpty }
    private var x11: Bool { !(environment["DISPLAY"] ?? "").isEmpty }

    public func open(_ target: String) -> Result<HostCommand, DeskError> {
        if has("xdg-open") { return .success(HostCommand("xdg-open", [expand(target)], detached: true)) }
        if has("gio") { return .success(HostCommand("gio", ["open", expand(target)], detached: true)) }
        return .failure(DeskError("needs xdg-open"))
    }

    public func app(_ name: String) -> Result<HostCommand, DeskError> {
        switch name.lowercased() {
        case "terminal":
            if has("xdg-terminal-exec") { return .success(HostCommand("xdg-terminal-exec", detached: true)) }
            if let t = environment["TERMINAL"], !t.isEmpty, has(t) { return .success(HostCommand(t, detached: true)) }
            for t in ["x-terminal-emulator", "ghostty", "alacritty", "kitty", "foot", "wezterm", "gnome-terminal", "konsole", "xterm"] where has(t) {
                return .success(HostCommand(t, detached: true))
            }
            return .failure(DeskError("no terminal found"))
        case "browser":
            return open("https://")
        default:
            // A desktop entry first (`firefox`, `org.gnome.Nautilus`), so the
            // app starts as the launcher would start it; else the program.
            if has("gtk-launch"), desktopEntryExists(name) { return .success(HostCommand("gtk-launch", [name], detached: true)) }
            if has(name) { return .success(HostCommand(name, detached: true)) }
            return .failure(DeskError("no app called \(name)"))
        }
    }

    func desktopEntryExists(_ name: String) -> Bool {
        let home = environment["HOME"] ?? NSHomeDirectory()
        var dirs = [(environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 }) ?? "\(home)/.local/share"]
        dirs += (environment["XDG_DATA_DIRS"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local/share:/usr/share").split(separator: ":").map(String.init)
        let file = name.hasSuffix(".desktop") ? name : name + ".desktop"
        return dirs.contains { FileManager.default.fileExists(atPath: "\($0)/applications/\(file)") }
    }

    public func keystroke(_ chord: KeyChord) -> Result<HostCommand, DeskError> {
        if wayland, has("wtype") {
            let mods = chord.modifiers.map(LinuxDeskPlatform.wtypeModifier)
            var args: [String] = []
            for m in mods { args += ["-M", m] }
            args += ["-k", LinuxDeskPlatform.keysym(chord.key)]
            for m in mods.reversed() { args += ["-m", m] }
            return .success(HostCommand("wtype", args))
        }
        if x11, has("xdotool") {
            let combo = (chord.modifiers.map(LinuxDeskPlatform.xdotoolModifier) + [LinuxDeskPlatform.keysym(chord.key)]).joined(separator: "+")
            return .success(HostCommand("xdotool", ["key", "--clearmodifiers", combo]))
        }
        return .failure(DeskError(wayland ? "needs wtype" : x11 ? "needs xdotool" : "no desktop session"))
    }

    public func type(_ text: String) -> Result<HostCommand, DeskError> {
        if wayland, has("wtype") { return .success(HostCommand("wtype", ["--", text])) }
        if x11, has("xdotool") { return .success(HostCommand("xdotool", ["type", "--clearmodifiers", "--", text])) }
        return .failure(DeskError(wayland ? "needs wtype" : x11 ? "needs xdotool" : "no desktop session"))
    }

    public func media(_ key: MediaKey) -> Result<HostCommand, DeskError> {
        if key == .brightnessUp || key == .brightnessDown {
            guard has("brightnessctl") else { return .failure(DeskError("needs brightnessctl")) }
            return .success(HostCommand("brightnessctl", ["set", key == .brightnessUp ? "+10%" : "10%-"]))
        }
        if has("wpctl") {
            switch key {
            case .volumeUp: return .success(HostCommand("wpctl", ["set-volume", "-l", "1.0", "@DEFAULT_AUDIO_SINK@", "5%+"]))
            case .volumeDown: return .success(HostCommand("wpctl", ["set-volume", "@DEFAULT_AUDIO_SINK@", "5%-"]))
            case .mute: return .success(HostCommand("wpctl", ["set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"]))
            case .micMute: return .success(HostCommand("wpctl", ["set-mute", "@DEFAULT_AUDIO_SOURCE@", "toggle"]))
            default: break
            }
        } else if has("pactl") {
            switch key {
            case .volumeUp: return .success(HostCommand("pactl", ["set-sink-volume", "@DEFAULT_SINK@", "+5%"]))
            case .volumeDown: return .success(HostCommand("pactl", ["set-sink-volume", "@DEFAULT_SINK@", "-5%"]))
            case .mute: return .success(HostCommand("pactl", ["set-sink-mute", "@DEFAULT_SINK@", "toggle"]))
            case .micMute: return .success(HostCommand("pactl", ["set-source-mute", "@DEFAULT_SOURCE@", "toggle"]))
            default: break
            }
        }
        if key.isTransport {
            // No MPRIS player answered: the desktop's own media key.
            let sym: String
            switch key {
            case .play, .pause, .playPause: sym = "XF86AudioPlay"
            case .next: sym = "XF86AudioNext"
            case .previous: sym = "XF86AudioPrev"
            default: sym = "XF86AudioStop"
            }
            return keystroke(KeyChord(modifiers: [], key: sym))
        }
        return .failure(DeskError("needs wpctl or pactl"))
    }

    public func probeCommand(_ probe: DeskProbe) -> HostCommand? {
        switch probe {
        case .muted, .volume:
            if has("wpctl") { return HostCommand("wpctl", ["get-volume", "@DEFAULT_AUDIO_SINK@"]) }
            if has("pactl") { return HostCommand("pactl", [probe == .muted ? "get-sink-mute" : "get-sink-volume", "@DEFAULT_SINK@"]) }
            return nil
        case .micMuted:
            if has("wpctl") { return HostCommand("wpctl", ["get-volume", "@DEFAULT_AUDIO_SOURCE@"]) }
            if has("pactl") { return HostCommand("pactl", ["get-source-mute", "@DEFAULT_SOURCE@"]) }
            return nil
        case .playing:
            return nil
        case .load, .diskFree, .uptime, .ip:
            return ValueProbes.linux(probe)
        }
    }

    public func readProbe(_ probe: DeskProbe, _ result: HostResult) -> ProbeReading? {
        if probe.isValue { return ValueProbes.read(result) }
        guard result.succeeded else { return nil }
        let out = result.output
        if out.hasPrefix("Volume:") {
            // wpctl: "Volume: 0.45" or "Volume: 0.45 [MUTED]"
            let muted = out.contains("[MUTED]")
            let level = out.dropFirst(7).split(whereSeparator: { $0 == " " || $0.isNewline }).first.flatMap { Double($0) }
            let percent = level.map { "\(Int(($0 * 100).rounded()))%" }
            switch probe {
            case .muted, .micMuted: return ProbeReading(lit: muted, value: muted ? "MUTED" : percent)
            case .volume: return ProbeReading(lit: !muted, value: muted ? "MUTED" : percent)
            default: return nil
            }
        }
        if out.hasPrefix("Mute:") {
            let muted = out.contains("yes")
            return ProbeReading(lit: muted, value: muted ? "MUTED" : nil)
        }
        if probe == .volume, let pct = out.split(separator: "/").dropFirst().first?.trimmingCharacters(in: .whitespaces), pct.hasSuffix("%") {
            return ProbeReading(lit: true, value: pct)
        }
        return nil
    }

    static func wtypeModifier(_ m: KeyChord.Modifier) -> String {
        switch m {
        case .ctrl: return "ctrl"
        case .shift: return "shift"
        case .alt: return "alt"
        case .cmd: return "logo"
        }
    }

    static func xdotoolModifier(_ m: KeyChord.Modifier) -> String {
        switch m {
        case .ctrl: return "ctrl"
        case .shift: return "shift"
        case .alt: return "alt"
        case .cmd: return "super"
        }
    }

    /// The X keysym for a key name.
    static func keysym(_ key: String) -> String {
        let named: [String: String] = [
            "enter": "Return", "esc": "Escape", "space": "space", "tab": "Tab", "backspace": "BackSpace",
            "delete": "Delete", "up": "Up", "down": "Down", "left": "Left", "right": "Right", "home": "Home",
            "end": "End", "pageup": "Prior", "pagedown": "Next", "insert": "Insert", "print": "Print",
            "+": "plus", "-": "minus", "=": "equal", ",": "comma", ".": "period", "/": "slash", ";": "semicolon",
            "'": "apostrophe", "[": "bracketleft", "]": "bracketright", "\\": "backslash", "`": "grave",
        ]
        if let n = named[key] { return n }
        if key.count > 1, key.hasPrefix("f"), Int(key.dropFirst()) != nil { return key.uppercased() }
        return key
    }

    private func expand(_ target: String) -> String {
        target.hasPrefix("~") ? (target as NSString).expandingTildeInPath : target
    }
}
