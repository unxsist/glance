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

    public init(helper: String? = nil) {
        self.helper = helper ?? WindowsDeskPlatform.ownExecutable()
        has = { HostSearchPath.find($0) != nil }
    }

    init(helper: String, installed: Set<String>) {
        self.helper = helper
        has = { installed.contains($0) }
    }

    static func ownExecutable() -> String {
        Bundle.main.executableURL?.path ?? CommandLine.arguments.first ?? "glanced"
    }

    func input(_ arguments: [String], detached: Bool = false) -> HostCommand {
        HostCommand(helper, ["desk-input"] + arguments, detached: detached)
    }

    public func open(_ target: String) -> Result<HostCommand, DeskError> {
        let expanded = target.hasPrefix("~") ? (target as NSString).expandingTildeInPath : target
        return .success(input(["open", expanded]))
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

    public func media(_ key: MediaKey) -> Result<HostCommand, DeskError> {
        guard WindowsDeskPlatform.mediaKey(key) != nil else { return .failure(DeskError("\(key.rawValue) has no key on Windows")) }
        return .success(input(["media", key.rawValue]))
    }

    public func probeCommand(_ probe: DeskProbe) -> HostCommand? { nil }

    public func readProbe(_ probe: DeskProbe, _ result: HostResult) -> ProbeReading? { nil }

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
        case .micMute: return nil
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
