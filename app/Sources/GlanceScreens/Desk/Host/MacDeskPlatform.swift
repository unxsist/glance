import Foundation

/// macOS: `open` for URLs, files and apps, AppleScript through `osascript`
/// for keys and volume. Typed text and key names travel as `argv` to the
/// script, never spliced into its source.
///
/// Keys need the Accessibility permission for whatever runs Glance (System
/// Settings > Privacy & Security > Accessibility); the first one asks.
///
/// It is plain Foundation, so it builds and its commands are unit-tested on
/// Linux too; `currentDeskPlatform()` picks it only on macOS.
public struct MacDeskPlatform: DeskPlatform {
    public let name = "macos"

    public init() {}

    static let osascript = "/usr/bin/osascript"

    public func open(_ target: String) -> Result<HostCommand, DeskError> {
        let expanded = target.hasPrefix("~") ? (target as NSString).expandingTildeInPath : target
        return .success(HostCommand("/usr/bin/open", [expanded]))
    }

    public func app(_ name: String) -> Result<HostCommand, DeskError> {
        switch name.lowercased() {
        case "terminal": return .success(HostCommand("/usr/bin/open", ["-a", "Terminal"]))
        case "browser": return .success(HostCommand("/usr/bin/open", ["https://"]))
        default: return .success(HostCommand("/usr/bin/open", ["-a", name]))
        }
    }

    public func keystroke(_ chord: KeyChord) -> Result<HostCommand, DeskError> {
        let using = chord.modifiers.isEmpty ? "" : " using {" + chord.modifiers.map(MacDeskPlatform.modifier).joined(separator: ", ") + "}"
        if let code = MacDeskPlatform.keyCodes[chord.key] {
            return .success(script(["tell application \"System Events\" to key code \(code)\(using)"]))
        }
        guard chord.key.count == 1 else { return .failure(DeskError("unknown key \(chord.key)")) }
        return .success(script(["on run argv", "tell application \"System Events\" to keystroke (item 1 of argv)\(using)", "end run"], [chord.key]))
    }

    public func type(_ text: String) -> Result<HostCommand, DeskError> {
        .success(script(["on run argv", "tell application \"System Events\" to keystroke (item 1 of argv)", "end run"], [text]))
    }

    public func media(_ key: MediaKey) -> Result<HostCommand, DeskError> {
        switch key {
        case .volumeUp: return .success(script(["set volume output volume ((output volume of (get volume settings)) + 6)", "set volume output muted false"]))
        case .volumeDown: return .success(script(["set volume output volume ((output volume of (get volume settings)) - 6)"]))
        case .mute: return .success(script(["set volume output muted (not (output muted of (get volume settings)))"]))
        case .micMute:
            // macOS has no input mute: input volume 0 is mute, and the level
            // to come back to is kept in a defaults key.
            return .success(script([
                "set s to get volume settings",
                "if input volume of s > 0 then",
                "do shell script \"defaults write com.unxsist.glance deck.micLevel -int \" & (input volume of s)",
                "set volume input volume 0",
                "else",
                "try",
                "set v to (do shell script \"defaults read com.unxsist.glance deck.micLevel\") as integer",
                "on error",
                "set v to 75",
                "end try",
                "set volume input volume v",
                "end if",
            ]))
        case .brightnessUp, .brightnessDown:
            // The keyboard's brightness keys (the display's own, so only
            // displays macOS can dim).
            return .success(script(["tell application \"System Events\" to key code \(key == .brightnessUp ? 144 : 145)"]))
        default:
            return .failure(DeskError("no player to send \(key.rawValue) to"))
        }
    }

    public func probeCommand(_ probe: DeskProbe) -> HostCommand? {
        if probe.isValue { return ValueProbes.mac(probe) }
        return probe == .playing ? nil : script(["get volume settings"])
    }

    /// `output volume:50, input volume:75, alert volume:100, output muted:false`
    public func readProbe(_ probe: DeskProbe, _ result: HostResult) -> ProbeReading? {
        if probe.isValue { return ValueProbes.read(result) }
        guard result.succeeded else { return nil }
        var fields: [String: String] = [:]
        for part in result.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",") {
            let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { fields[kv[0]] = kv[1] }
        }
        switch probe {
        case .muted, .volume:
            guard let volume = fields["output volume"] else { return nil }
            let muted = fields["output muted"] == "true"
            return probe == .muted ? ProbeReading(lit: muted, value: muted ? "MUTED" : "\(volume)%")
                : ProbeReading(lit: !muted, value: muted ? "MUTED" : "\(volume)%")
        case .micMuted:
            guard let input = fields["input volume"].flatMap({ Int($0) }) else { return nil }
            return ProbeReading(lit: input == 0, value: input == 0 ? "MUTED" : "\(input)%")
        default:
            return nil
        }
    }

    private func script(_ lines: [String], _ argv: [String] = []) -> HostCommand {
        var args: [String] = []
        for line in lines { args += ["-e", line] }
        if !argv.isEmpty { args += ["--"] + argv }
        return HostCommand(MacDeskPlatform.osascript, args)
    }

    static func modifier(_ m: KeyChord.Modifier) -> String {
        switch m {
        case .ctrl: return "control down"
        case .shift: return "shift down"
        case .alt: return "option down"
        case .cmd: return "command down"
        }
    }

    /// Virtual key codes for keys that have no character.
    static let keyCodes: [String: Int] = [
        "enter": 36, "tab": 48, "space": 49, "backspace": 51, "esc": 53, "delete": 117,
        "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111,
    ]
}
