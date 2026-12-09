import Foundation

/// Windows: everything goes through the engine's own `desk-input` command
/// (`WindowsInput`), which presses keys with `SendInput` and opens things
/// with `ShellExecute`, so nothing needs installing and nothing passes
/// through a shell.
public struct WindowsDeskPlatform: DeskPlatform {
    public let name = "windows"
    /// The program that has the `desk-input` command (the running engine).
    var helper: String
    /// Whether a program is on the search path (injected by tests).
    var has: @Sendable (String) -> Bool
    /// For `%VARIABLE%` in `open` targets.
    var environment: [String: String]

    public init(helper: String? = nil) {
        self.helper = helper ?? WindowsDeskPlatform.ownExecutable()
        has = { HostSearchPath.find($0) != nil }
        environment = ProcessInfo.processInfo.environment
    }

    init(helper: String, installed: Set<String>, environment: [String: String] = [:]) {
        self.helper = helper
        has = { installed.contains($0) }
        self.environment = environment
    }

    public static func ownExecutable() -> String {
        Bundle.main.executableURL?.path ?? CommandLine.arguments.first ?? "glanced"
    }

    func input(_ arguments: [String], detached: Bool = false) -> HostCommand {
        HostCommand(helper, ["desk-input"] + arguments, detached: detached)
    }

    public func open(_ target: String) -> Result<HostCommand, DeskError> {
        var expanded = target.hasPrefix("~") ? (target as NSString).expandingTildeInPath : target
        if !expanded.contains("://") { expanded = WindowsDeskPlatform.expandVariables(expanded, environment: environment) }
        return .success(input(["open", expanded]))
    }

    /// `%LOCALAPPDATA%\Glance` with the variables filled in, as Explorer and
    /// cmd.exe do; an unknown variable stays as written.
    public static func expandVariables(_ text: String, environment: [String: String]) -> String {
        guard text.contains("%") else { return text }
        var out = ""
        var rest = Substring(text)
        while let start = rest.firstIndex(of: "%") {
            out += rest[..<start]
            let after = rest.index(after: start)
            guard let end = rest[after...].firstIndex(of: "%") else {
                rest = rest[start...]
                break
            }
            let name = String(rest[after..<end])
            if !name.isEmpty, let value = environment.first(where: { $0.key.uppercased() == name.uppercased() })?.value {
                out += value
                rest = rest[rest.index(after: end)...]
            } else {
                // Not a variable: keep the first % and look again from the second.
                out += "%"
                rest = rest[after...]
            }
        }
        return out + rest
    }

    public func app(_ name: String) -> Result<HostCommand, DeskError> {
        switch name.lowercased() {
        case "terminal":
            if has("wt") { return .success(HostCommand("wt", detached: true)) }
            return .success(input(["start", "cmd.exe"]))
        case "browser":
            return open("https://")
        default:
            // A program on the path, else whatever Windows knows by that
            // name (App Paths: `chrome`, `spotify`, `notepad`).
            if has(name) { return .success(HostCommand(name, detached: true)) }
            return .success(input(["start", name]))
        }
    }

    public func keystroke(_ chord: KeyChord) -> Result<HostCommand, DeskError> {
        guard WindowsDeskPlatform.virtualKey(chord.key) != nil else { return .failure(DeskError("no key called \(chord.key) on Windows")) }
        return .success(input(["key", chord.description]))
    }

    public func type(_ text: String) -> Result<HostCommand, DeskError> {
        .success(input(["type", text]))
    }

    /// Media and volume keys are the keyboard's own (so Windows shows its
    /// volume overlay); the microphone and the display's brightness have
    /// no key and are set directly.
    public func media(_ key: MediaKey) -> Result<HostCommand, DeskError> {
        .success(input(["media", key.rawValue]))
    }

    public func probeCommand(_ probe: DeskProbe) -> HostCommand? {
        switch probe {
        case .muted, .volume: return input(["audio", "output"])
        case .micMuted: return input(["audio", "input"])
        case .playing: return nil
        case .load, .diskFree, .uptime, .ip: return input(["probe", probe.rawValue])
        }
    }

    /// `Volume: 0.45` or `Volume: 0.45 [MUTED]` from `desk-input audio`;
    /// the value's line from `desk-input probe`.
    public func readProbe(_ probe: DeskProbe, _ result: HostResult) -> ProbeReading? {
        if probe.isValue { return ValueProbes.read(result) }
        guard result.succeeded, result.output.hasPrefix("Volume:") else { return nil }
        let muted = result.output.contains("[MUTED]")
        let level = result.output.dropFirst(7).split(whereSeparator: { $0 == " " || $0.isNewline }).first.flatMap { Double($0) }
        let percent = level.map { "\(Int(($0 * 100).rounded()))%" }
        switch probe {
        case .muted, .micMuted: return ProbeReading(lit: muted, value: muted ? "MUTED" : percent)
        case .volume: return ProbeReading(lit: !muted, value: muted ? "MUTED" : percent)
        default: return nil
        }
    }

    // MARK: Values

    /// Bytes as `df -h` shows them: `112G`, `9.5G`, `640M`.
    public static func bytesText(_ bytes: UInt64) -> String {
        var value = Double(bytes)
        var unit = "B"
        for next in ["K", "M", "G", "T", "P"] where value >= 1024 {
            value /= 1024
            unit = next
        }
        if unit == "B" { return "\(bytes)B" }
        return value < 10 ? String(format: "%.1f%@", value, unit) : "\(Int(value.rounded()))\(unit)"
    }

    /// `3d 4h`, or `5h 12m` within the first day.
    public static func uptimeText(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        let days = s / 86400, hours = s % 86400 / 3600
        return days > 0 ? "\(days)d \(hours)h" : "\(hours)h \(s % 3600 / 60)m"
    }

    // MARK: Virtual keys

    /// The Windows virtual-key code of a media or volume key.
    public static func mediaKey(_ key: MediaKey) -> UInt16? {
        switch key {
        case .playPause, .play, .pause: return 0xB3
        case .next: return 0xB0
        case .previous: return 0xB1
        case .stop: return 0xB2
        case .volumeUp: return 0xAF
        case .volumeDown: return 0xAE
        case .mute: return 0xAD
        case .micMute, .brightnessUp, .brightnessDown: return nil
        }
    }

    /// The virtual-key code of a modifier.
    public static func modifierKey(_ modifier: KeyChord.Modifier) -> UInt16 {
        switch modifier {
        case .ctrl: return 0x11
        case .shift: return 0x10
        case .alt: return 0x12
        case .cmd: return 0x5B
        }
    }

    /// The virtual-key code of a key name (`a`, `5`, `f5`, `enter`, `up`),
    /// nil for a key Windows has no fixed code for. Punctuation depends on
    /// the keyboard layout and is looked up when the key is pressed.
    public static func virtualKey(_ key: String) -> UInt16? {
        let named: [String: UInt16] = [
            "enter": 0x0D, "esc": 0x1B, "space": 0x20, "tab": 0x09, "backspace": 0x08, "delete": 0x2E,
            "insert": 0x2D, "home": 0x24, "end": 0x23, "pageup": 0x21, "pagedown": 0x22,
            "up": 0x26, "down": 0x28, "left": 0x25, "right": 0x27, "printscreen": 0x2C, "pause": 0x13,
            "capslock": 0x14, "menu": 0x5D,
            "volumeup": 0xAF, "volumedown": 0xAE, "mute": 0xAD, "playpause": 0xB3, "next": 0xB0, "previous": 0xB1,
        ]
        if let code = named[key] { return code }
        if key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...24).contains(n) { return UInt16(0x6F + n) }
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first else { return nil }
        if ("a"..."z").contains(scalar) { return UInt16(scalar.value - 0x61 + 0x41) }
        if ("0"..."9").contains(scalar) { return UInt16(scalar.value) }
        // Punctuation: a placeholder that `WindowsInput` resolves per layout.
        return scalar.isASCII ? 0 : nil
    }
}
