import Foundation
#if os(Windows)
import GlanceCore
#endif

/// Adds and removes `glancectl statusline` as Claude Code's status line
/// (`statusLine` in its `settings.json`).
///
/// A status line the user already has keeps running: its command becomes
/// the `--chain` argument of ours, and every other key of the setting
/// (`padding`, `refreshInterval`, ...) stays as it was. Removing puts the
/// command back. Where only the command changes, only that one string in
/// the file is rewritten, so everything else keeps its bytes.
public struct StatusLineInstaller {
    /// The executable the status line runs (absolute path to `glancectl`).
    public var executable: String
    /// Claude Code's settings file.
    public var target: String

    public init(executable: String, target: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.executable = executable
        self.target = target ?? HookInstaller.defaultTarget(.claude, environment: environment)
    }

    /// What a `statusLine` setting is, seen from Glance.
    public enum State: Equatable {
        /// No status line is set.
        case none
        /// Ours, alone.
        case ours
        /// Ours, with the user's own command chained.
        case chained(String)
        /// Somebody else's command.
        case other(String)
    }

    /// The command for the setting: ours alone, or ours around `chain`.
    public func command(chain: String? = nil) -> String {
        #if os(Windows)
        // Claude Code runs it in Git Bash or PowerShell, which quote
        // differently. A path without quotes, with forward slashes, reads the
        // same in both (`plan` refuses one that cannot be written so), and
        // so does base64, which carries the user's own command whatever is
        // in it.
        let base = (Win32.commandWord(executable) ?? executable).replacingOccurrences(of: "\\", with: "/") + " statusline"
        guard let chain else { return base }
        return base + " --chain-base64 " + Data(chain.utf8).base64EncodedString()
        #else
        let base = HookInstaller.shellQuote(executable) + " statusline"
        guard let chain else { return base }
        return base + " --chain " + StatusLineInstaller.quote(chain)
        #endif
    }

    /// The state of the settings file as it is now.
    public func state() throws -> State {
        let (_, root) = try read()
        return try StatusLineInstaller.state(of: root, path: target)
    }

    /// Whether Glance's status line is installed.
    public func isInstalled() -> Bool {
        switch try? state() {
        case .ours?, .chained?: return true
        default: return false
        }
    }

    /// What `install` (or with `remove`, `remove`) would write.
    public func plan(remove: Bool = false) throws -> HookInstaller.Change {
        let (before, root) = try read()
        let state = try StatusLineInstaller.state(of: root, path: target)
        #if os(Windows)
        if !remove {
            guard Win32.commandWord(executable) != nil else {
                throw HookInstaller.Failure.conflict("\(executable): Claude Code runs the status line through Git Bash or PowerShell, and this path cannot be written so that both read it the same (it has spaces or symbols, and no short 8.3 name). Pass --command with a path of letters, digits and \\ / : . _ - only.")
            }
        }
        #endif
        var after = root
        switch (state, remove) {
        case (.none, true), (.other, true):
            return HookInstaller.Change(path: target, before: before, after: before ?? "")
        case (.none, false):
            after["statusLine"] = .object([("type", .string("command")), ("command", .string(command()))])
        case (.ours, false):
            after = StatusLineInstaller.setting(after, command: command())
        case (.chained(let original), false):
            after = StatusLineInstaller.setting(after, command: command(chain: original))
        case (.other(let original), false):
            after = StatusLineInstaller.setting(after, command: command(chain: original))
        case (.ours, true):
            after["statusLine"] = nil
        case (.chained(let original), true):
            after = StatusLineInstaller.setting(after, command: original)
        }
        guard after != root else { return HookInstaller.Change(path: target, before: before, after: before ?? "") }
        if case .object(let pairs) = after, pairs.isEmpty, before == nil { return HookInstaller.Change(path: target, before: nil, after: "") }
        // Only the command changed: rewrite that one string where it stands.
        if let before, let old = root["statusLine"]?["command"]?.string, let new = after["statusLine"]?["command"]?.string,
           let text = StatusLineInstaller.replacingLiteral(old, with: new, in: before), (try? OrderedJSON.parse(text)) == after {
            return HookInstaller.Change(path: target, before: before, after: text)
        }
        return HookInstaller.Change(path: target, before: before, after: after.pretty() + "\n")
    }

    // MARK: Reading

    private func read() throws -> (String?, OrderedJSON) {
        let before = try HookInstaller.read(target)
        guard let before, !before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (before, .object([])) }
        let root: OrderedJSON
        do { root = try OrderedJSON.parse(before) } catch { throw HookInstaller.Failure.unreadable(target, "\(error)") }
        guard root.isObject else { throw HookInstaller.Failure.notAnObject(target) }
        return (before, root)
    }

    static func state(of root: OrderedJSON, path: String) throws -> State {
        guard let setting = root["statusLine"], setting != .null else { return .none }
        guard setting.isObject, setting["type"]?.string == "command", let command = setting["command"]?.string else {
            throw HookInstaller.Failure.conflict("\(path): \"statusLine\" is not a command status line; not touching it")
        }
        guard let words = words(command), words.count >= 2, (words[0] as NSString).lastPathComponent.hasPrefix("glancectl"), words[1] == "statusline" else {
            return .other(command)
        }
        if words.count == 2 { return .ours }
        guard words.count == 4, words[2] == "--chain" || words[2] == "--chain-base64" else {
            throw HookInstaller.Failure.conflict("\(path): cannot read the statusLine command (\(command)); edit it by hand")
        }
        if words[2] == "--chain-base64" {
            guard let own = Data(base64Encoded: words[3]).flatMap({ String(data: $0, encoding: .utf8) }) else {
                throw HookInstaller.Failure.conflict("\(path): cannot read the statusLine command (\(command)); edit it by hand")
            }
            return .chained(own)
        }
        return .chained(words[3])
    }

    private static func setting(_ root: OrderedJSON, command: String) -> OrderedJSON {
        var root = root
        var setting = root["statusLine"] ?? .object([])
        setting["command"] = .string(command)
        root["statusLine"] = setting
        return root
    }

    /// `text` with the one JSON string that spells `old` replaced by `new`;
    /// nil unless it occurs exactly once.
    static func replacingLiteral(_ old: String, with new: String, in text: String) -> String? {
        var from = "", to = ""
        OrderedJSON.escape(old, into: &from)
        OrderedJSON.escape(new, into: &to)
        let parts = text.components(separatedBy: from)
        guard parts.count == 2 else { return nil }
        return parts[0] + to + parts[1]
    }

    // MARK: Shell words

    /// One shell word that `sh` reads back as exactly `s`.
    static func quote(_ s: String) -> String {
        if !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-+".contains($0)) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Splits a command into words the way `sh` would, for commands made of
    /// plain words, single quotes and backslash escapes only. Nil for
    /// anything else (double quotes, `$`, pipes, a leading `~`, ...): not
    /// one of ours. A `~` inside a word is plain to `sh` and PowerShell alike,
    /// and Windows' short names have one (`C:/PROGRA~1/Glance/...`).
    static func words(_ command: String) -> [String]? {
        var out: [String] = []
        var current = ""
        var inWord = false
        var chars = Array(command)[...]
        while let c = chars.first {
            chars = chars.dropFirst()
            switch c {
            case " ", "\t":
                if inWord { out.append(current) }
                current = ""
                inWord = false
            case "'":
                guard let end = chars.firstIndex(of: "'") else { return nil }
                current += String(chars[chars.startIndex..<end])
                chars = chars[chars.index(after: end)...]
                inWord = true
            case "\\":
                guard let next = chars.first else { return nil }
                chars = chars.dropFirst()
                current.append(next)
                inWord = true
            case "~" where inWord:
                current.append(c)
            case "\"", "$", "`", "|", "&", ";", "<", ">", "(", ")", "\n", "*", "?", "~", "#", "!", "{", "}", "[", "]":
                return nil
            default:
                current.append(c)
                inWord = true
            }
        }
        if inWord { out.append(current) }
        return out
    }
}
