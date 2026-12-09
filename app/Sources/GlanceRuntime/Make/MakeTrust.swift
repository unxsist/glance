import Foundation
import GlanceControl

/// What a generated widget will do once it runs as a page, read from its
/// source: the programs it starts, the hosts it talks to, the files it
/// touches, the environment it reads, how often it runs, and anything that
/// deserves a second look (deleting, pushing, sending data, reading keys).
/// It is shown before the page is approved, and again when a change is.
///
/// This is a careful reading, not a proof: a script can hide what it does.
/// That is why the agent may only write into its own folder, the draft runs
/// in a sandbox while it is checked, and the person approving sees the
/// source as well as this summary.
public struct MakeTrustSummary: Equatable, Sendable {
    public struct Flag: Equatable, Sendable {
        public var danger: Bool
        public var text: String
    }

    public var programs: [String] = []
    public var hosts: [String] = []
    public var reads: [String] = []
    public var writes: [String] = []
    public var environment: [String] = []
    public var flags: [Flag] = []
    /// "every 60 s" or "keeps running".
    public var schedule: String = ""
    public var language: String = ""
    public var lines = 0
    /// SHA-256 of the exact source that will be installed (hex).
    public var sha256: String = ""

    /// Something marked dangerous: approval needs an explicit "I've read this".
    public var needsCare: Bool { flags.contains { $0.danger } }

    /// Short lines for a board or a terminal: "RUNS gh", "TALKS TO api.github.com".
    public var summaryLines: [String] {
        var out: [String] = []
        out.append(schedule.isEmpty ? "RUNS AS A PAGE" : schedule.uppercased())
        out.append(programs.isEmpty ? "RUNS NO OTHER PROGRAMS" : "RUNS " + programs.joined(separator: ", "))
        out.append(hosts.isEmpty ? "NO NETWORK" : "TALKS TO " + hosts.joined(separator: ", "))
        if !reads.isEmpty { out.append("READS " + reads.joined(separator: ", ")) }
        out.append(writes.isEmpty ? "WRITES ONLY ITS OWN STATE" : "WRITES " + writes.joined(separator: ", "))
        if !environment.isEmpty { out.append("USES $" + environment.joined(separator: ", $")) }
        for f in flags { out.append((f.danger ? "CAREFUL: " : "NOTE: ") + f.text) }
        return out
    }

    public var json: JSONValue {
        .object([
            ("programs", .array(programs.map { .string($0) })), ("hosts", .array(hosts.map { .string($0) })),
            ("reads", .array(reads.map { .string($0) })), ("writes", .array(writes.map { .string($0) })),
            ("environment", .array(environment.map { .string($0) })),
            ("flags", .array(flags.map { .object([("danger", .bool($0.danger)), ("text", .string($0.text))]) })),
            ("schedule", .string(schedule)), ("language", .string(language)), ("lines", JSONValue(lines)),
            ("sha256", .string(sha256)), ("needsCare", .bool(needsCare)), ("summary", .array(summaryLines.map { .string($0) })),
        ])
    }
}

public enum MakeTrust {
    /// Reads a widget's source. `fileName` gives the language.
    public static func analyze(source: String, fileName: String) -> MakeTrustSummary {
        var s = MakeTrustSummary()
        let ext = (fileName as NSString).pathExtension.lowercased()
        s.language = ["ts": "TypeScript", "mts": "TypeScript", "js": "JavaScript", "mjs": "JavaScript", "py": "Python", "sh": "shell"][ext] ?? ext
        s.lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
        s.sha256 = MakeTrust.sha256(source)
        let spec = WidgetSpec.parse(source)
        if let interval = spec.interval {
            s.schedule = "every \(interval >= 120 && interval.truncatingRemainder(dividingBy: 60) == 0 ? "\(Int(interval / 60)) min" : "\(Int(interval)) s")"
        } else {
            s.schedule = "keeps running"
        }
        let code = stripComments(source, ext: ext)

        var programs: [String] = []
        func program(_ p: String) {
            let name = (p.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? p)
            let base = (name as NSString).lastPathComponent
            // A program name, not a piece of a sed or awk expression ("'", ",", "print").
            guard !base.isEmpty, base.count < 40, !programs.contains(base),
                  base.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "._+-".unicodeScalars.contains($0) }),
                  base.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return }
            programs.append(base)
        }
        // JavaScript and TypeScript: the helper's run(), child_process.
        for m in matches(#"\brun\(\s*["'`]([^"'`]+)["'`]"#, code) { program(m) }
        for m in matches(#"\b(?:execFileSync|execFile|spawnSync|spawn)\(\s*["'`]([^"'`]+)["'`]"#, code) { program(m) }
        for m in matches(#"\b(?:execSync|exec)\(\s*["'`]([^"'`]+)["'`]"#, code) { program(m) }
        for m in matches(#"Deno\.Command\(\s*["'`]([^"'`]+)["'`]"#, code) { program(m) }
        // Python: subprocess with a list or a string, os.system, os.popen.
        for m in matches(#"subprocess\.\w+\(\s*\[\s*["']([^"']+)["']"#, code) { program(m) }
        for m in matches(#"subprocess\.\w+\(\s*["']([^"']+)["']"#, code) { program(m) }
        for m in matches(#"os\.(?:system|popen)\(\s*f?["']([^"']+)["']"#, code) { program(m) }
        // Shell: the first word of each command.
        if ext == "sh" {
            let builtins: Set<String> = ["echo", "printf", "if", "then", "else", "elif", "fi", "for", "do", "done", "while", "case", "esac",
                                         "set", "local", "export", "read", "return", "exit", "test", "[", "[[", "true", "false", "shift", "cd",
                                         "trap", "wait", "sleep", "break", "continue", "eval", "exec", "source", ".", "{", "}", "function", "in"]
            var heredoc: String?
            for raw in code.split(whereSeparator: \.isNewline) {
                // A here-document's body is data, up to its end word, but
                // the commands substituted in it run.
                if let end = heredoc {
                    if raw.trimmingCharacters(in: .whitespaces) == end { heredoc = nil }
                    for m in matches(#"\$\(\s*([A-Za-z0-9_./-]+)"#, String(raw)) { program(m) }
                    continue
                }
                if let word = matches(#"<<-?\s*['"]?([A-Za-z_][A-Za-z0-9_]*)"#, String(raw)).first { heredoc = word }
                // Single-quoted text is data (sed and awk programs), never a command here.
                let line = raw.replacingOccurrences(of: #"'[^']*'"#, with: "''", options: .regularExpression)
                for part in line.split(whereSeparator: { $0 == "|" || $0 == ";" || $0 == "&" }) {
                    var t = part.trimmingCharacters(in: .whitespaces)
                    if let r = t.range(of: "$(") { t = String(t[r.upperBound...]) }
                    guard let first = t.split(separator: " ").first.map(String.init),
                          first.first.map({ $0.isLetter || $0 == "/" || $0 == "." }) == true,
                          !first.contains("="), !builtins.contains(first) else { continue }
                    program(first)
                }
            }
        }
        s.programs = programs

        var hosts: [String] = []
        for m in matches(#"https?://([A-Za-z0-9.\-]+(?::\d+)?)"#, code) where !hosts.contains(m.lowercased()) { hosts.append(m.lowercased()) }
        // gh talks to GitHub, curl and wget to whatever follows them.
        if programs.contains("gh"), !hosts.contains("api.github.com") { hosts.append("api.github.com (through gh)") }
        s.hosts = hosts

        var reads: [String] = [], writes: [String] = []
        for m in matches(#"(?:readFileSync|readFile|open|Path)\(\s*f?["'`]((?:~|/|\$\{?HOME)[^"'`]*)["'`]"#, code) where !reads.contains(m) { reads.append(m) }
        for m in matches(#"(?:writeFileSync|writeFile|appendFileSync|appendFile|mkdirSync|rmSync|unlinkSync|renameSync|copyFileSync)\(\s*["'`]?([^,)"'`]+)"#, code) {
            let target = m.trimmingCharacters(in: .whitespaces)
            if target.contains("GLANCE_STATE_DIR") || target.hasPrefix("state") { continue }
            if !writes.contains(target) { writes.append(target) }
        }
        for m in matches(#"open\(\s*f?["']([^"']+)["']\s*,\s*["'][wa]"#, code) where !writes.contains(m) { writes.append(m) }
        if ext == "sh" {
            for m in matches(#"[^2&]>>?\s*([^\s;&|]+)"#, code) where m != "/dev/null" && !m.hasPrefix("&") && !writes.contains(m) { writes.append(m) }
        }
        s.reads = reads
        s.writes = writes

        var env: [String] = []
        for m in matches(#"(?:process\.env|Deno\.env\.get\(|os\.environ(?:\.get)?\(?|os\.getenv\(|env)\s*\.?\[?\s*["'`]?([A-Z][A-Z0-9_]{2,})"#, code)
            where !m.hasPrefix("GLANCE_") && !["HOME", "PATH", "USER", "LANG", "TZ"].contains(m) && !env.contains(m) {
            env.append(m)
        }
        if ext == "sh" {
            for m in matches(#"\$\{?([A-Z][A-Z0-9_]{2,})"#, code) where !m.hasPrefix("GLANCE_") && !["HOME", "PATH", "USER", "PWD"].contains(m) && !env.contains(m) { env.append(m) }
        }
        s.environment = env

        var flags: [MakeTrustSummary.Flag] = []
        func flag(_ danger: Bool, _ pattern: String, _ text: String) {
            if !matches(pattern, code, group: 0).isEmpty, !flags.contains(where: { $0.text == text }) {
                flags.append(.init(danger: danger, text: text))
            }
        }
        flag(true, #"\brm\s+-[a-zA-Z]*[rf]|rmSync|unlinkSync|shutil\.rmtree|os\.remove|os\.unlink|fs\.rm\b"#, "deletes files")
        flag(true, #"\bsudo\b|\bdoas\b"#, "asks for administrator rights")
        flag(true, #"(?:curl|wget)[^\n|]*\|\s*(?:ba|z)?sh"#, "downloads and runs a script")
        flag(true, #"\beval\(|new Function\(|\bexec\(compile"#, "runs code it builds at run time")
        flag(true, #"\.ssh/|id_rsa|id_ed25519|\.aws/credentials|\.netrc|\.npmrc|keychain|find-generic-password|secret-tool|["'/\s]\.env\b"#, "reads keys or credentials")
        flag(true, #"method\s*[:=]\s*["'`](?:POST|PUT|PATCH|DELETE)|requests\.(?:post|put|patch|delete)|-X\s*(?:POST|PUT|PATCH|DELETE)|--method\s+(?:POST|PUT|PATCH|DELETE)"#, "sends data or changes something on a server")
        flag(true, #"git["'`, \[]+(?:push|commit|reset|checkout|merge|rebase)|gh["'`, \[]+(?:pr|issue|repo|release)["'`, \[]+(?:create|merge|close|delete|edit|comment)"#, "changes a repository")
        flag(true, #"\bkill\b|killall|pkill|shutdown|reboot|systemctl["'`, \[]+(?:stop|restart|disable)"#, "stops processes or the machine")
        flag(true, #"(?:docker|kubectl)["'`, \[]+(?:rm|delete|stop|kill|apply|exec)"#, "changes containers or a cluster")
        if !writes.isEmpty { flags.append(.init(danger: true, text: "writes outside its own state folder")) }
        flag(false, #"\bexecSync\(|shell\s*[:=]\s*(?:true|True)|os\.system\("#, "runs commands through a shell")
        s.flags = flags
        return s
    }

    static func matches(_ pattern: String, _ text: String, group: Int = 1) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let g = m.numberOfRanges > group ? group : 0
            let r = m.range(at: g)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    /// Removes line comments, so a comment mentioning `rm -rf` or a URL in
    /// documentation does not count. Strings stay (commands live there).
    static func stripComments(_ source: String, ext: String) -> String {
        let marker = ["py", "sh"].contains(ext) ? "#" : "//"
        return source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line -> String in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(marker) || t.hasPrefix("/*") || t.hasPrefix("*") { return "" }
            return String(line)
        }.joined(separator: "\n")
    }

    public static func sha256(_ text: String) -> String {
        SHA256.digest(Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
