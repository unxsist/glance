import Foundation
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Adds and removes Glance's hooks in an agent's own configuration.
///
/// It only ever touches entries that run `glancectl hook <agent>`: every
/// other key, hook and comment stays as it was (JSON keeps its key order and
/// number text; TOML is only appended to or has our own tables removed).
/// For OpenCode it is one plugin file of our own (`OpenCodePlugin`); nothing
/// of OpenCode's is edited. Installing twice changes nothing the second time.
public struct HookInstaller {
    public enum Agent: String, CaseIterable, Sendable {
        case claude, codex, opencode

        public var displayName: String {
            switch self {
            case .claude: return "Claude Code"
            case .codex: return "Codex"
            case .opencode: return "OpenCode"
            }
        }
    }

    /// One file and what it would become.
    public struct Change: Equatable {
        public var path: String
        /// Nil when the file does not exist yet.
        public var before: String?
        /// Nil when the file should be left alone (no change).
        public var after: String
        /// The file is wholly ours and goes away (instead of becoming `after`).
        public var delete = false
        /// Keep a copy of the previous version next to it. Off for a file
        /// that is wholly ours, where a copy would only be litter.
        public var backup = true
        public var changed: Bool {
            if delete { return before != nil }
            return before != after && !(before == nil && after.isEmpty)
        }

        public init(path: String, before: String?, after: String, delete: Bool = false, backup: Bool = true) {
            self.path = path
            self.before = before
            self.after = after
            self.delete = delete
            self.backup = backup
        }
    }

    public enum Failure: Error, CustomStringConvertible {
        case unreadable(String, String)
        case notAnObject(String)
        case conflict(String)

        public var description: String {
            switch self {
            case .unreadable(let path, let why): return "cannot read \(path): \(why)"
            case .notAnObject(let path): return "\(path) is not a JSON object; not touching it"
            case .conflict(let message): return message
            }
        }
    }

    public var agent: Agent
    /// The executable the hooks run (absolute path to `glancectl`).
    public var executable: String
    /// Claude Code: the settings file. Codex: its home folder. OpenCode: its
    /// config folder.
    public var target: String
    /// Codex: also record trust for our hooks in config.toml, so they run
    /// without Codex's "hooks need review" prompt.
    public var trust = true
    /// Seconds a board request is offered (Claude Code's hook timeout is set
    /// a minute above it).
    public var claudeWait = 600
    public var codexWait = 20

    public init(agent: Agent, executable: String, target: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.agent = agent
        self.executable = executable
        self.target = target ?? HookInstaller.defaultTarget(agent, environment: environment)
    }

    /// `~/.claude/settings.json` (or under `$CLAUDE_CONFIG_DIR`); Codex:
    /// `$CODEX_HOME` or `~/.codex`; OpenCode: `OpenCodePlugin.configDirectory`.
    public static func defaultTarget(_ agent: Agent, environment: [String: String]) -> String {
        #if os(Windows)
        // Each agent keeps its folder in the user profile on Windows too
        // (`%USERPROFILE%\.claude`, `%USERPROFILE%\.codex`).
        let home = WindowsFolders.profile(environment)
        switch agent {
        case .claude:
            let dir = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "\\.claude"
            return (dir as NSString).expandingTildeInPath + "\\settings.json"
        case .codex:
            let dir = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "\\.codex"
            return (dir as NSString).expandingTildeInPath
        case .opencode:
            return OpenCodePlugin.configDirectory(environment: environment)
        }
        #else
        let home = environment["HOME"] ?? NSHomeDirectory()
        switch agent {
        case .claude:
            let dir = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.claude"
            return (dir as NSString).expandingTildeInPath + "/settings.json"
        case .codex:
            let dir = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.codex"
            return (dir as NSString).expandingTildeInPath
        case .opencode:
            return OpenCodePlugin.configDirectory(environment: environment)
        }
        #endif
    }

    /// The file `hooks status` and the app name for this agent.
    public var place: String {
        switch agent {
        case .claude: return target
        case .codex: return codexHooksPath
        case .opencode: return openCodePluginPath
        }
    }

    // MARK: Planning

    /// What `install` (or with `remove`, `uninstall`) would write.
    public func plan(remove: Bool = false) throws -> [Change] {
        switch agent {
        case .claude: return [try claudeChange(remove: remove)]
        case .codex: return try codexChanges(remove: remove)
        case .opencode: return [try openCodeChange(remove: remove)]
        }
    }

    /// Whether our hooks are present (any of them).
    public func isInstalled() -> Bool {
        switch agent {
        case .claude:
            guard let text = try? String(contentsOfFile: target, encoding: .utf8), let json = try? OrderedJSON.parse(text) else { return false }
            return HookInstaller.count(json, isOurs: isOursClaude) > 0
        case .codex:
            guard let text = try? String(contentsOfFile: codexHooksPath, encoding: .utf8), let json = try? OrderedJSON.parse(text) else { return false }
            return HookInstaller.count(json, isOurs: isOursCodex) > 0
        case .opencode:
            guard let text = try? String(contentsOfFile: openCodePluginPath, encoding: .utf8) else { return false }
            return OpenCodePlugin.isOurs(text)
        }
    }

    // MARK: Claude Code

    /// Events, whether the hook runs in the background, and its timeout.
    static let claudeEvents: [(String, Bool, Int?)] = [
        ("SessionStart", true, nil), ("UserPromptSubmit", true, nil), ("PreToolUse", true, nil),
        ("PermissionRequest", false, nil), ("PostToolUse", true, nil), ("PostToolUseFailure", true, nil),
        ("Notification", true, nil), ("Stop", true, nil), ("StopFailure", true, nil), ("PreCompact", true, nil),
        ("SessionEnd", false, 2),
    ]

    func claudeHandler(_ event: String, async: Bool, timeout: Int?) -> OrderedJSON {
        var pairs: [(String, OrderedJSON)] = [
            ("type", .string("command")), ("command", .string(executable)),
            ("args", .array([.string("hook"), .string("claude")])),
        ]
        if async { pairs.append(("async", .bool(true))) }
        if event == "PermissionRequest" {
            pairs.append(("timeout", .number(String(claudeWait + 60))))
        } else if let timeout {
            pairs.append(("timeout", .number(String(timeout))))
        }
        return .object(pairs)
    }

    func isOursClaude(_ handler: OrderedJSON) -> Bool {
        guard handler["type"]?.string == "command", let command = handler["command"]?.string else { return false }
        if let args = handler["args"]?.array?.compactMap(\.string), args.count >= 2, args[0] == "hook", args[1] == "claude" {
            #if os(Windows)
            return HostPaths.lastComponent(command).lowercased().hasPrefix("glancectl")
            #else
            return (command as NSString).lastPathComponent.hasPrefix("glancectl")
            #endif
        }
        return command.contains("glancectl") && command.contains(" hook claude")
    }

    private func claudeChange(remove: Bool) throws -> Change {
        let before = try HookInstaller.read(target)
        var root = try before.map { text -> OrderedJSON in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return .object([]) }
            do { return try OrderedJSON.parse(text) } catch { throw Failure.unreadable(target, "\(error)") }
        } ?? .object([])
        guard root.isObject else { throw Failure.notAnObject(target) }
        var hooks = root["hooks"] ?? .object([])
        guard hooks.isObject else { throw Failure.conflict("\(target): \"hooks\" is not an object; not touching it") }
        hooks = HookInstaller.removing(hooks, isOurs: isOursClaude)
        if !remove {
            for (event, async, timeout) in HookInstaller.claudeEvents {
                var groups = hooks[event]?.array ?? []
                groups.append(.object([("hooks", .array([claudeHandler(event, async: async, timeout: timeout)]))]))
                hooks[event] = .array(groups)
            }
        }
        if case .object(let pairs) = hooks, pairs.isEmpty, root["hooks"] != nil || remove {
            root["hooks"] = nil
        } else {
            root["hooks"] = hooks
        }
        var after = root.pretty() + "\n"
        if let before, HookInstaller.sameContent(before, after) { after = before }
        if before == nil, remove { after = "" }
        return Change(path: target, before: before, after: before == nil && remove ? "" : after)
    }

    // MARK: Codex

    var codexHooksPath: String { (target as NSString).appendingPathComponent("hooks.json") }
    var codexConfigPath: String { (target as NSString).appendingPathComponent("config.toml") }

    /// Events, whether in the background, and timeout.
    static let codexEvents: [(String, String, Bool, Int?)] = [
        ("SessionStart", "session_start", true, nil), ("UserPromptSubmit", "user_prompt_submit", true, nil),
        ("PreToolUse", "pre_tool_use", true, nil), ("PermissionRequest", "permission_request", false, nil),
        ("PostToolUse", "post_tool_use", true, nil), ("Stop", "stop", true, nil), ("Interrupt", "interrupt", true, nil),
        ("PreCompact", "pre_compact", true, nil), ("PostModelRequest", "post_model_request", true, nil),
        ("SessionEnd", "session_end", false, 2),
    ]

    var codexCommand: String {
        #if os(Windows)
        // Codex runs a hook's command through cmd.exe or PowerShell,
        // depending on its version and settings; the line must parse the
        // same in both, which rules out quoting. `codexChanges` refuses a
        // path that cannot be written that way.
        return (Win32.commandWord(executable) ?? executable) + " hook codex"
        #else
        return HookInstaller.shellQuote(executable) + " hook codex"
        #endif
    }

    func codexHandler(_ event: String, async: Bool, timeout: Int?) -> OrderedJSON {
        var pairs: [(String, OrderedJSON)] = [("type", .string("command")), ("command", .string(codexCommand))]
        if event == "PermissionRequest" {
            pairs.append(("timeout", .number(String(codexWait + 10))))
            pairs.append(("statusMessage", .string("Waiting for Glance: tap the board, or answer here in \(codexWait) s")))
        } else if let timeout {
            pairs.append(("timeout", .number(String(timeout))))
        }
        if async { pairs.append(("async", .bool(true))) }
        return .object(pairs)
    }

    func isOursCodex(_ handler: OrderedJSON) -> Bool {
        guard handler["type"]?.string == "command", let command = handler["command"]?.string else { return false }
        return command.contains("glancectl") && command.hasSuffix(" hook codex")
    }

    private func codexChanges(remove: Bool) throws -> [Change] {
        #if os(Windows)
        if !remove, Win32.commandWord(executable) == nil {
            throw Failure.conflict("\(executable): Codex runs hooks through cmd.exe or PowerShell, and this path cannot be written so that both read it the same (it has spaces or symbols, and no short 8.3 name). Pass --command with a path of letters, digits and \\ / : . _ - only.")
        }
        #endif
        let hooksBefore = try HookInstaller.read(codexHooksPath)
        var root = try hooksBefore.map { text -> OrderedJSON in
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .object([]) }
            do { return try OrderedJSON.parse(text) } catch { throw Failure.unreadable(codexHooksPath, "\(error)") }
        } ?? .object([])
        guard root.isObject else { throw Failure.notAnObject(codexHooksPath) }
        var hooks = root["hooks"] ?? .object([])
        guard hooks.isObject else { throw Failure.conflict("\(codexHooksPath): \"hooks\" is not an object") }

        // Trust keys of our current entries, to drop with them.
        let oldKeys = HookInstaller.positions(hooks, isOurs: isOursCodex).compactMap { event, group, handler in
            HookInstaller.codexEvents.first { $0.0 == event }.map { "\(codexHooksPath):\($0.1):\(group):\(handler)" }
        }
        hooks = HookInstaller.removing(hooks, isOurs: isOursCodex)
        var trustEntries: [(String, String)] = []
        if !remove {
            for (event, key, async, timeout) in HookInstaller.codexEvents {
                var groups = hooks[event]?.array ?? []
                let handler = codexHandler(event, async: async, timeout: timeout)
                groups.append(.object([("hooks", .array([handler]))]))
                trustEntries.append(("\(codexHooksPath):\(key):\(groups.count - 1):0", HookInstaller.codexTrustHash(eventKey: key, handler: handler)))
                hooks[event] = .array(groups)
            }
        }
        if case .object(let pairs) = hooks, pairs.isEmpty {
            root["hooks"] = nil
        } else {
            root["hooks"] = hooks
        }
        var changes: [Change] = []
        let hooksAfter: String
        if case .object(let pairs) = root, pairs.isEmpty, remove {
            hooksAfter = hooksBefore == nil ? "" : "{}\n"
        } else {
            let text = root.pretty() + "\n"
            hooksAfter = hooksBefore.map { HookInstaller.sameContent($0, text) ? $0 : text } ?? text
        }
        changes.append(Change(path: codexHooksPath, before: hooksBefore, after: hooksAfter))

        let configBefore = try HookInstaller.read(codexConfigPath)
        var config = HookInstaller.removeTOMLTables(configBefore ?? "", keys: Set(oldKeys + trustEntries.map(\.0)))
        if trust, !remove, !trustEntries.isEmpty {
            if HookInstaller.hasInlineHookState(config) {
                throw Failure.conflict("\(codexConfigPath) sets hooks.state inline; add trust in Codex (/hooks) or pass --no-trust")
            }
            while !config.isEmpty && HookInstaller.lineEndsAtTheEnd(config) < 2 { config += "\n" }
            config += "# Glance (glancectl hooks install codex): trust for its hooks in hooks.json.\n"
            config += "# Remove with: glancectl hooks uninstall codex\n"
            for (n, (key, hash)) in trustEntries.enumerated() {
                if n > 0 { config += "\n" }
                config += "[hooks.state.\(HookInstaller.tomlQuote(key))]\ntrusted_hash = \"\(hash)\"\n"
            }
        }
        if configBefore != nil || !config.isEmpty {
            changes.append(Change(path: codexConfigPath, before: configBefore, after: config))
        }
        return changes
    }

    /// The hash Codex 0.174 stores as `trusted_hash`: SHA-256 of the compact,
    /// key-sorted JSON of `{event_name, hooks: [normalized handler]}` (no
    /// matcher), where the timeout is filled in (600 s by default).
    public static func codexTrustHash(eventKey: String, handler: OrderedJSON) -> String {
        var normalized = handler
        if normalized["timeout"] == nil {
            let fallback = ["session_end", "interrupt"].contains(eventKey) ? "1" : "600"
            normalized["timeout"] = .number(fallback)
        }
        if normalized["async"] == nil { normalized["async"] = .bool(false) }
        let identity = OrderedJSON.object([("event_name", .string(eventKey)), ("hooks", .array([normalized]))])
        return "sha256:" + SHA256.hex(identity.canonical())
    }

    // MARK: OpenCode

    var openCodePluginPath: String { OpenCodePlugin.path(in: target) }

    /// One file of our own in OpenCode's `plugins` folder. A file of that
    /// name that we did not write is never replaced or removed.
    private func openCodeChange(remove: Bool) throws -> Change {
        let path = openCodePluginPath
        let before = try HookInstaller.read(path)
        if let before, !OpenCodePlugin.isOurs(before) {
            if remove { return Change(path: path, before: before, after: before) }
            throw Failure.conflict("\(path) exists and was not written by Glance; not touching it")
        }
        if remove { return Change(path: path, before: before, after: "", delete: true, backup: false) }
        return Change(path: path, before: before, after: OpenCodePlugin.source(executable: executable), backup: false)
    }

    // MARK: Applying

    /// Writes every change atomically, keeping each file's permissions.
    /// A copy of a file that existed is kept next to it as `.glance-backup`
    /// (not for a file that is wholly ours).
    public static func apply(_ changes: [Change]) throws {
        for change in changes where change.changed {
            let url = URL(fileURLWithPath: change.path)
            let fm = FileManager.default
            #if os(Windows)
            // No POSIX modes: the files live in the user's profile, which
            // only the user can read.
            if change.delete {
                if let why = Win32.removeFile(change.path) { throw Failure.conflict("cannot remove \(change.path): \(why)") }
                continue
            }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let before = change.before, change.backup {
                try? Data(before.utf8).write(to: URL(fileURLWithPath: change.path + ".glance-backup"), options: .atomic)
            }
            let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).glance-\(Win32.currentProcess)")
            try Data(change.after.utf8).write(to: temp)
            if let why = Win32.replaceFile(temp.path, with: change.path) {
                _ = Win32.removeFile(temp.path)
                throw Failure.conflict("cannot replace \(change.path): \(why)")
            }
            #else
            if change.delete {
                guard unlink(change.path) == 0 || errno == ENOENT else {
                    throw Failure.conflict("cannot remove \(change.path): \(String(cString: strerror(errno)))")
                }
                continue
            }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var mode: Int = change.backup ? 0o600 : 0o644
            if let attrs = try? fm.attributesOfItem(atPath: change.path), let m = attrs[.posixPermissions] as? NSNumber { mode = m.intValue }
            if let before = change.before, change.backup {
                try? Data(before.utf8).write(to: URL(fileURLWithPath: change.path + ".glance-backup"), options: .atomic)
                _ = chmod(change.path + ".glance-backup", mode_t(mode))
            }
            let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).glance-\(getpid())")
            try Data(change.after.utf8).write(to: temp)
            _ = chmod(temp.path, mode_t(mode))
            guard rename(temp.path, change.path) == 0 else {
                unlink(temp.path)
                throw Failure.conflict("cannot replace \(change.path): \(String(cString: strerror(errno)))")
            }
            #endif
        }
    }

    /// A small line diff (`-` removed, `+` added, two lines of context).
    public static func diff(_ before: String?, _ after: String, context: Int = 2) -> String {
        let a = (before ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let b = after.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Longest common subsequence; files here are small.
        let n = a.count, m = b.count
        guard n * m < 4_000_000 else { return "(file too large to diff: \(n) -> \(m) lines)" }
        var lcs = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var ops: [(Character, String)] = []
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] { ops.append((" ", a[i])); i += 1; j += 1 }
            else if j < m, i == n || lcs[i][j + 1] >= lcs[i + 1][j] { ops.append(("+", b[j])); j += 1 }
            else { ops.append(("-", a[i])); i += 1 }
        }
        var keep = [Bool](repeating: false, count: ops.count)
        for (k, op) in ops.enumerated() where op.0 != " " {
            for c in max(0, k - context)...min(ops.count - 1, k + context) { keep[c] = true }
        }
        var out: [String] = []
        var skipped = false
        for (k, op) in ops.enumerated() {
            if keep[k] {
                out.append("\(op.0) \(op.1)")
                skipped = false
            } else if !skipped {
                out.append("  …")
                skipped = true
            }
        }
        return out.joined(separator: "\n")
    }

    // MARK: Helpers

    static func read(_ path: String) throws -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let data = FileManager.default.contents(atPath: path) else { throw Failure.unreadable(path, "permission denied") }
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.unreadable(path, "not UTF-8") }
        return text
    }

    /// Same JSON value: keep the user's formatting when nothing changed.
    static func sameContent(_ a: String, _ b: String) -> Bool {
        guard let x = try? OrderedJSON.parse(a), let y = try? OrderedJSON.parse(b) else { return a == b }
        return x == y
    }

    /// Removes our handlers, then groups and events left empty by that.
    static func removing(_ hooks: OrderedJSON, isOurs: (OrderedJSON) -> Bool) -> OrderedJSON {
        guard case .object(let events) = hooks else { return hooks }
        var out: [(String, OrderedJSON)] = []
        for (event, value) in events {
            guard case .array(let groups) = value else { out.append((event, value)); continue }
            var kept: [OrderedJSON] = []
            var touched = false
            for group in groups {
                guard let handlers = group["hooks"]?.array else { kept.append(group); continue }
                let remaining = handlers.filter { !isOurs($0) }
                if remaining.count == handlers.count { kept.append(group); continue }
                touched = true
                if remaining.isEmpty { continue }
                var g = group
                g["hooks"] = .array(remaining)
                kept.append(g)
            }
            if touched && kept.isEmpty { continue }
            out.append((event, .array(kept)))
        }
        return .object(out)
    }

    static func count(_ root: OrderedJSON, isOurs: (OrderedJSON) -> Bool) -> Int {
        positions(root["hooks"] ?? .object([]), isOurs: isOurs).count
    }

    /// (event, group index, handler index) of our handlers.
    static func positions(_ hooks: OrderedJSON, isOurs: (OrderedJSON) -> Bool) -> [(String, Int, Int)] {
        guard case .object(let events) = hooks else { return [] }
        var out: [(String, Int, Int)] = []
        for (event, value) in events {
            for (g, group) in (value.array ?? []).enumerated() {
                for (h, handler) in (group["hooks"]?.array ?? []).enumerated() where isOurs(handler) { out.append((event, g, h)) }
            }
        }
        return out
    }

    static func shellQuote(_ s: String) -> String {
        if s.allSatisfy({ $0.isLetter || $0.isNumber || "/._-+".contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func tomlQuote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Drops `[hooks.state."<key>"]` tables for `keys` (header to the next
    /// table) and our comment lines; everything else is kept byte for byte.
    static func removeTOMLTables(_ text: String, keys: Set<String>) -> String {
        guard !text.isEmpty else { return text }
        let headers = Set(keys.map { "[hooks.state.\(tomlQuote($0))]" })
        var out: [Substring] = []
        var skipping = false
        var dropped = false
        for line in rawLines(text) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[") {
                skipping = headers.contains(trimmed)
                if skipping { dropped = true; continue }
            }
            if skipping { continue }
            if trimmed.hasPrefix("# Glance (glancectl hooks install codex)") || trimmed == "# Remove with: glancectl hooks uninstall codex" {
                dropped = true
                continue
            }
            out.append(line)
        }
        guard dropped else { return text }
        var result = out.joined(separator: "\n")
        // The last Character is "\n" or "\r\n" (one Character) while there are two.
        while lineEndsAtTheEnd(result) > 1 { result.removeLast() }
        if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        if lineEndsAtTheEnd(result) == 0 { result += "\n" }
        return result
    }

    /// How many line ends, "\n" or "\r\n", `text` ends with in a row.
    /// `hasSuffix("\n")` compares Characters, so it is false after "\r\n".
    static func lineEndsAtTheEnd(_ text: String) -> Int {
        var count = 0
        var scalars = text.unicodeScalars.reversed().makeIterator()
        var next = scalars.next()
        while next == "\n" {
            count += 1
            next = scalars.next()
            if next == "\r" { next = scalars.next() }
        }
        return count
    }

    /// The lines of `text`, split at "\n" alone: a file with "\r\n" endings
    /// (Notepad's) keeps the "\r" in each line, so it is written back as it
    /// was. Splitting by Character would not split it at all, since "\r\n"
    /// is one Character.
    static func rawLines(_ text: String) -> [Substring] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { Substring($0) }
    }

    /// `hooks = {...}` or `hooks.state = ...` at the top level, or
    /// `state = ...` under `[hooks]`: a `[hooks.state."..."]` table appended
    /// after it would be a TOML error.
    static func hasInlineHookState(_ text: String) -> Bool {
        var table: String? = nil  // nil: top level
        for line in rawLines(text) where !line.isEmpty {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("[") { table = t; continue }
            guard let eq = t.firstIndex(of: "="), !t.hasPrefix("#") else { continue }
            let key = t[..<eq].trimmingCharacters(in: .whitespaces)
            if table == nil && (key == "hooks" || key.hasPrefix("hooks.state") || key.hasPrefix("hooks .state")) { return true }
            if table == "[hooks]" && (key == "state" || key.hasPrefix("state.") || key.hasPrefix("state ")) { return true }
        }
        return false
    }
}
