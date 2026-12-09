import Foundation
#if os(Windows)
import GlanceCore
#endif

/// Facts about this machine that tell the agent where real data can come
/// from: which runtimes and tools are installed, which are signed in, the
/// OS, the time zone. Probing takes a second or two and is cached.
public struct MachineFacts: Equatable, Sendable {
    public var os: String
    public var timeZone: String
    public var locale: String
    /// Tool name to a one-line description ("2.103.3, signed in as alice").
    public var tools: [(String, String)]
    public var runtimes: [(String, String)]
    /// Folders where people keep code, if they exist.
    public var codeFolders: [String]

    public static func == (a: MachineFacts, b: MachineFacts) -> Bool {
        a.os == b.os && a.timeZone == b.timeZone && a.tools.map(\.0) == b.tools.map(\.0) && a.runtimes.map(\.0) == b.runtimes.map(\.0)
    }

    public init(os: String, timeZone: String, locale: String, tools: [(String, String)], runtimes: [(String, String)], codeFolders: [String]) {
        self.os = os
        self.timeZone = timeZone
        self.locale = locale
        self.tools = tools
        self.runtimes = runtimes
        self.codeFolders = codeFolders
    }

    /// Tools worth knowing about for desk pages.
    static let interesting = ["gh", "git", "glab", "curl", "jq", "docker", "podman", "kubectl", "aws", "gcloud", "az", "fly", "vercel",
                              "heroku", "terraform", "systemctl", "journalctl", "sensors", "nvidia-smi", "upower", "acpi", "playerctl",
                              "osascript", "pmset", "ioreg", "brew", "ffmpeg", "sqlite3", "psql", "redis-cli", "ping", "dig", "uptime",
                              "opencode", "claude", "codex", "glancectl"] + platformTools

    #if os(Windows)
    static let platformTools = ["pwsh", "powershell", "winget", "wsl", "bash"]
    #else
    static let platformTools: [String] = []
    #endif

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (Date, MachineFacts)?

    /// Probes the machine (cached for ten minutes).
    public static func probe(finder: InterpreterFinder = InterpreterFinder()) -> MachineFacts {
        lock.lock()
        if let (at, facts) = cached, Date().timeIntervalSince(at) < 600 { lock.unlock(); return facts }
        lock.unlock()
        let env = ProcessInfo.processInfo.environment
        func version(_ url: URL, _ args: [String] = ["--version"]) -> String {
            let out = MakeProcess.output(url, args, timeout: 4, environment: env) ?? ""
            return out.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "installed"
        }
        var runtimes: [(String, String)] = []
        for name in ["bun", "node", "deno", "python3"] {
            guard let url = finder.find(name) else { continue }
            runtimes.append((name, version(url)))
        }
        var tools: [(String, String)] = []
        for name in interesting {
            guard let url = finder.find(name) else { continue }
            var line = url.path
            if name == "gh" {
                let status = MakeProcess.output(url, ["auth", "status"], timeout: 6, environment: env) ?? ""
                if let account = status.split(whereSeparator: \.isNewline).first(where: { $0.contains("Logged in to") }) {
                    line += ": " + account.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "✓ ", with: "")
                } else {
                    line += ": NOT signed in (gh auth status fails)"
                }
            } else if ["git", "docker", "kubectl", "jq", "curl"].contains(name) {
                line += " (" + version(url) + ")"
            }
            tools.append((name, line))
        }
        #if os(Windows)
        let home = WindowsFolders.profile(env)
        #else
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #endif
        let folders = ["code", "src", "Projects", "projects", "dev", "Developer", "git", "work", "repos"]
            .map { home + "/" + $0 }.filter { FileManager.default.fileExists(atPath: $0) }
        #if os(macOS)
        let os = "macOS " + ProcessInfo.processInfo.operatingSystemVersionString
        #elseif os(Windows)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        // Windows 11 still reports 10.0; its builds start at 22000.
        let os = "Windows \(v.majorVersion == 10 && v.patchVersion >= 22000 ? "11" : String(v.majorVersion)) (build \(v.patchVersion)); commands run in PowerShell or Git Bash, paths use backslashes"
        #else
        let os = "Linux " + ProcessInfo.processInfo.operatingSystemVersionString
        #endif
        let facts = MachineFacts(os: os, timeZone: TimeZone.current.identifier, locale: Locale.current.identifier,
                                 tools: tools, runtimes: runtimes, codeFolders: folders)
        lock.lock()
        cached = (Date(), facts)
        lock.unlock()
        return facts
    }

    var markdown: String {
        var lines = ["- Operating system: \(os)", "- Time zone: \(timeZone); locale \(locale)"]
        if runtimes.isEmpty {
            #if os(Windows)
            lines.append("- No JavaScript runtime or Python found. Shell widgets cannot run in the sandbox here: say in manifest.json that Node.js 22.6 or later, Bun or Python is needed.")
            #else
            lines.append("- No JavaScript runtime or Python found: write a shell script.")
            #endif
        } else {
            lines.append("- Runtimes: " + runtimes.map { "\($0.0) (\($0.1))" }.joined(separator: ", "))
            let js = runtimes.contains { ["bun", "deno"].contains($0.0) } || runtimes.contains { $0.0 == "node" && MachineFacts.nodeStripsTypes($0.1) }
            lines.append(js ? "- Write TypeScript with `glance.ts` (it runs with the first of bun, node, deno that is installed)."
                         : "- No runtime that runs TypeScript directly: write Python 3.")
        }
        #if os(Windows)
        lines.append("- Windows: `./try` runs Windows programs (PowerShell, cmd, curl.exe, node, gh, git). Git Bash's own programs (sh, ls, grep, sed) do not run in the sandbox; do not write the widget as a shell script.")
        #endif
        lines.append("- Tools on the PATH:")
        for (name, line) in tools { lines.append("  - `\(name)`: \(line)") }
        if !codeFolders.isEmpty { lines.append("- Code folders in the home directory: " + codeFolders.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    /// Node 22.6 and later strips TypeScript types.
    static func nodeStripsTypes(_ version: String) -> Bool {
        let digits = version.drop { !$0.isNumber }.split(separator: ".").compactMap { Int($0.prefix { $0.isNumber }) }
        guard let major = digits.first else { return false }
        return major > 22 || major == 22 && (digits.dropFirst().first ?? 0) >= 6
    }
}

/// The job folder the agent works in, and the words it is given.
public enum MakeBrief {
    /// What the agent is asked for.
    public struct Request: Sendable {
        public var text: String
        /// For a change to an existing page: what was asked before, oldest first.
        public var history: [String] = []
        /// The current source when changing a page (written as `widget.<ext>`).
        public var currentSource: String?
        public var currentFileName: String?
        public var currentManifest: String?

        public init(text: String, history: [String] = [], currentSource: String? = nil, currentFileName: String? = nil, currentManifest: String? = nil) {
            self.text = text
            self.history = history
            self.currentSource = currentSource
            self.currentFileName = currentFileName
            self.currentManifest = currentManifest
        }

        public var isChange: Bool { currentSource != nil }
    }

    /// The agent's tools in the job folder, which what they run may not
    /// change. On Windows each also comes as a `.cmd`, for agents whose
    /// shell is PowerShell or cmd; Git Bash runs the sh scripts.
    public static var toolNames: [String] {
        #if os(Windows)
        return ["try", "preview", "try.cmd", "preview.cmd"]
        #else
        return ["try", "preview"]
        #endif
    }

    /// Writes the job folder: `BRIEF.md`, `reference/`, `glance.ts`, the
    /// `try` and `preview` tools, and for a change the current widget.
    /// `glanced` is the binary that runs the tools.
    public static func prepare(_ dir: URL, request: Request, machine: MachineFacts, glanced: URL, hidden: [URL] = []) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("reference/examples"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("previews"), withIntermediateDirectories: true)
        func write(_ text: String, _ path: String, executable: Bool = false) throws {
            let url = dir.appendingPathComponent(path)
            try Data(text.utf8).write(to: url, options: .atomic)
            #if !os(Windows)
            if executable { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            #endif
        }
        try write(brief(request, machine: machine), "BRIEF.md")
        try write(MakeEmbedded.widgets, "reference/widgets.md")
        try write(MakeEmbedded.drawCommands, "reference/draw-commands.md")
        try write(MakeEmbedded.helper, "reference/glance.ts")
        try write(MakeEmbedded.helper, "glance.ts")
        for (name, source) in MakeEmbedded.examples { try write(source, "reference/examples/" + name) }
        let tool = shellQuote(shellPath(glanced))
        // Glance's own secrets stay out of reach of what the agent runs.
        let hide = hidden.map { " --hide " + shellQuote(shellPath($0)) }.joined()
        try write("""
            #!/bin/sh
            # Runs a command so you can see its real output. It may read anything and use
            # the network, but it can only write inside this folder. Example:
            #   ./try gh pr list --json number,title --limit 3
            exec \(tool) sandbox-run --dir "$(dirname "$0")" --timeout 30 --lines 120\(hide) -- "$@"

            """, "try", executable: true)
        try write("""
            #!/bin/sh
            # Runs your widget the way a Glance board does, in all three themes, taps it
            # once, and lists problems. Look at previews/neon.png, amber.png, matrix.png.
            cd "$(dirname "$0")" || exit 1
            file=${1:-$(ls widget.ts widget.mts widget.js widget.mjs widget.py widget.sh 2>/dev/null | head -n 1)}
            if [ -z "$file" ]; then echo "No widget file yet: write widget.ts (or widget.py, widget.sh) first."; exit 2; fi
            exec \(tool) widget-check "$file" --out previews --scale 2\(hide)

            """, "preview", executable: true)
        #if os(Windows)
        let exe = cmdQuote(windowsPath(glanced))
        let cmdHide = hidden.map { " --hide " + cmdQuote(windowsPath($0)) }.joined()
        try write("""
            @echo off
            rem Runs a command so you can see its real output. It may read anything and use
            rem the network, but it can only write inside this folder. Example:
            rem   .\\try gh pr list --json number,title --limit 3
            \(exe) sandbox-run --dir "%~dp0." --timeout 30 --lines 120\(cmdHide) -- %*

            """.replacingOccurrences(of: "\n", with: "\r\n"), "try.cmd")
        try write("""
            @echo off
            rem Runs your widget the way a Glance board does, in all three themes, taps it
            rem once, and lists problems. Look at previews\\neon.png, amber.png, matrix.png.
            setlocal
            cd /d "%~dp0" || exit /b 1
            set "file=%~1"
            if not defined file for %%f in (widget.ts widget.mts widget.js widget.mjs widget.py widget.sh) do if not defined file if exist %%f set "file=%%f"
            if not defined file (echo No widget file yet: write widget.ts ^(or widget.py^) first.& exit /b 2)
            \(exe) widget-check "%file%" --out previews --scale 2\(cmdHide)

            """.replacingOccurrences(of: "\n", with: "\r\n"), "preview.cmd")
        #endif
        if let source = request.currentSource {
            let ext = request.currentFileName.map { ($0 as NSString).pathExtension } ?? "ts"
            try write(source, "widget." + (ext.isEmpty ? "ts" : ext))
            if let manifest = request.currentManifest { try write(manifest, "manifest.json") }
        }
    }

    /// The whole brief: the document from docs/widget-brief.md, then this job.
    public static func brief(_ request: Request, machine: MachineFacts) -> String {
        var out = MakeEmbedded.brief
        out += "\n\n---\n\n# This job\n\n"
        if request.isChange {
            out += "## The change\n\nThe page in `widget.\((request.currentFileName.map { ($0 as NSString).pathExtension }) ?? "ts")` already works and is installed. Change it as asked, keep everything else as it is, and keep its `manifest.json` up to date (same `name`):\n\n"
            out += "> " + request.text.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n"
            if !request.history.isEmpty {
                out += "How the page came about (oldest first):\n\n" + request.history.map { "- " + $0 }.joined(separator: "\n") + "\n\n"
            }
        } else {
            out += "## The request\n\nThe user asked for this page:\n\n> " + request.text.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n"
            out += "Make the best page for it that real data on this machine allows. Where the request leaves things open, choose what a developer glancing at the screen would want.\n\n"
        }
        out += "## This machine\n\n" + machine.markdown + "\n\n"
        out += """
            ## Files here

            - `BRIEF.md`: this document.
            - `reference/widgets.md`: the full widget contract. `reference/draw-commands.md`: every draw command and field. `reference/glance.ts`: the helper's source.
            - `reference/examples/`: example widgets in the house style (they import `../glance.ts`; yours imports `./glance.ts`).
            - `glance.ts`: the helper, next to your widget. Import it as `./glance.ts`.
            - `./try COMMAND ...`: runs a command and shows its output (sandboxed: it cannot write outside this folder).
            - `./preview`: checks your widget and draws it to `previews/neon.png`, `previews/amber.png`, `previews/matrix.png`.

            Work only in this folder. Do not install anything. Write `widget.ts` (or `widget.py`, `widget.sh`) and `manifest.json`, run `./preview`, look at the pictures, fix, repeat, then stop. Finish with two or three sentences on what the page shows and where its data comes from.

            """
        return out
    }

    /// The first prompt: short, because the brief has the rest.
    public static func prompt(_ request: Request) -> String {
        let task = request.isChange
            ? "Change the Glance page in this folder (widget file and manifest.json are here): \"\(request.text)\"."
            : "Make a Glance page: \"\(request.text)\"."
        return task + " " + rules
    }

    /// How to work, repeated in every first prompt because small models skim.
    static let rules = """
        Read BRIEF.md in this folder first, all of it, and follow it.
        Shell commands: run exactly two kinds, each as one whole command with nothing before or after it: \
        `./try <command>` runs any read-only command and shows its output (examples: `./try git -C ~/code/app status --porcelain`, \
        `./try curl -s https://api.open-meteo.com/v1/forecast?latitude=52.4&longitude=4.9&current=temperature_2m`, `./try gh pr list --limit 3`), \
        and `./preview` runs your widget like a board and draws it. Anything else (cd, ls, cat, pipes, &&) is refused: \
        look at files with your Read, Glob and Grep tools instead. Use ./try to see the real data before you parse it.
        Write the widget as widget.ts (or widget.py / widget.sh) and manifest.json in this folder, nowhere else. \
        Run ./preview, open previews/neon.png, amber.png and matrix.png and look at them, fix what is wrong, and only then finish.
        """

    /// The prompt after Glance's own check found problems.
    public static func feedback(_ report: String, attempt: Int, of max: Int) -> String {
        """
        Glance checked your widget itself and it is not ready yet (attempt \(attempt) of \(max)):

        \(report)

        Fix every ERROR, and the warnings where they make sense. Then run ./preview again, open the pictures in previews/ and look at them, and update manifest.json. If the page cannot be made to work with real data, say so in manifest.json ("feasible": false, "reason": ...).
        """
    }

    /// A path for the sh scripts: forward slashes on Windows, where Git
    /// Bash runs them.
    static func shellPath(_ url: URL) -> String {
        #if os(Windows)
        return windowsPath(url).replacingOccurrences(of: "\\", with: "/")
        #else
        return url.path
        #endif
    }

    #if os(Windows)
    static func windowsPath(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }

    /// Double quotes for cmd; `%` doubled so a path is never expanded.
    static func cmdQuote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "%", with: "%%") + "\""
    }
    #endif

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
