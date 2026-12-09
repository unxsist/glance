import Foundation
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// `glancectl hook`, `glancectl hooks` and `glancectl agent`: the agent
/// hook entry point, the installer and the generic reporting commands.
public enum AgentCLI {
    public static let usage = """
        Agent sessions (Claude Code, Codex, OpenCode, anything else) in the cockpit:

          hooks install claude|codex|opencode [--dry-run] [--yes] [--settings FILE] [--codex-home DIR]
                                     [--opencode-config DIR] [--command PATH] [--no-trust]
                                     add Glance's hooks to the agent's config (shows the change first);
                                     for OpenCode: one plugin file in its plugins folder
          hooks uninstall claude|codex|opencode [--dry-run] [--yes] [--settings FILE] [--codex-home DIR]
                                     [--opencode-config DIR]
          hooks status [--settings F] [--codex-home D] [--opencode-config D]   where hooks are installed
          hook claude|codex|opencode the hook itself: the agent (for OpenCode, Glance's plugin) runs it
                                     with the event on stdin

          agent report --agent NAME --session ID [--event E] [--title T] [--directory D] [--model M]
                       [--activity TEXT] [--message TEXT] [--prompt TEXT] [--error TEXT] [--cost USD]
                       [--pid N] [--ttl S] [--json FILE|-]
                                     report a session's state (events: start prompt tool toolDone
                                     waiting done failed interrupted end update)
          agent permission --agent NAME --session ID --action WHAT [--detail D] [--title T] [--timeout S]
                                     ask on the board; prints allow|deny; exit 0 allow, 3 deny,
                                     2 no answer, 4 Glance unreachable
          agent list                 sessions reported this way
          agent remove NAME ID       drop one

          statusline install|remove|status   Claude Code's plan limits for the limits page: `glancectl statusline help`

        Environment for hooks: GLANCE_HOOK_WAIT=S (seconds a request waits on the board; 0 = never),
        GLANCE_HOOK_DISABLE=1 (do nothing), GLANCE_HOOK_LOG=FILE (one line per call, with timing).
        """

    /// Runs `command` (`hook`, `hooks` or `agent`) with the remaining arguments.
    public static func main(command: String, arguments: [String], host: String?, token: String?) -> Int32 {
        var args = arguments
        let connect: () throws -> ControlClient = { try ControlClient.resolve(host: host, token: token) }
        switch command {
        case "hook":
            return hook(args.first ?? "", connect: connect)
        case "hooks":
            let sub = args.isEmpty ? "help" : args.removeFirst()
            return hooks(sub, &args)
        case "agent":
            let sub = args.isEmpty ? "help" : args.removeFirst()
            return agent(sub, &args, connect: connect)
        case "statusline":
            return statusline(&args, connect: connect)
        default:
            print(usage)
            return 1
        }
    }

    // MARK: hook

    /// Never fails visibly: prints a decision or nothing, always exits 0.
    static func hook(_ kind: String, connect: @escaping () throws -> ControlClient) -> Int32 {
        let started = Date()
        let env = ProcessInfo.processInfo.environment
        if env["GLANCE_HOOK_DISABLE"] == "1" { return 0 }
        let adapter: HookAdapter
        let longest: Double
        switch kind {
        case "claude":
            adapter = ClaudeHook()
            longest = ClaudeHook().waitSeconds(env)
        case "codex":
            adapter = CodexHook()
            longest = CodexHook().waitSeconds(env)
        case "opencode":
            adapter = OpenCodeHook()
            longest = OpenCodeHook().waitSeconds(env)
        default: return 0
        }
        // Hard stop: whatever happens, give the agent its process back.
        DispatchQueue.global().asyncAfter(deadline: .now() + longest + 15) { exit(0) }

        let runner = HookRunner(adapter: adapter, environment: env, connect: connect)
        #if os(Windows)
        // No signals: the console's stop events are the nearest thing.
        Win32.onConsoleStop { why in
            let withdrew = runner.abandon()
            log(env, started: started, kind: kind, event: nil, outcome: "\(why)" + (withdrew ? ", request withdrawn" : ""))
            exit(0)
        }
        let sources: [Any] = []
        #else
        var sources: [DispatchSourceSignal] = []
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler {
                let withdrew = runner.abandon()
                log(env, started: started, kind: kind, event: nil, outcome: "signal \(sig)" + (withdrew ? ", request withdrawn" : ""))
                exit(0)
            }
            source.resume()
            sources.append(source)
        }
        #endif
        let input = readStdin(limit: 8 << 20)
        let result = runner.run(input: input)
        if !result.stdout.isEmpty {
            FileHandle.standardOutput.write(Data((result.stdout + "\n").utf8))
        }
        let event = (try? JSONValue.parse(input))?["hook_event_name"]?.string ?? "?"
        log(env, started: started, kind: kind, event: event, outcome: result.outcome)
        _ = sources
        return 0
    }

    /// One line per hook call to `GLANCE_HOOK_LOG`, when set.
    private static func log(_ env: [String: String], started: Date, kind: String, event: String?, outcome: String) {
        if let path = env["GLANCE_HOOK_LOG"], !path.isEmpty {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let line = "\(ISO8601DateFormatter().string(from: started)) \(kind) \(event ?? "?") \(ms)ms \(outcome)\n"
            // O_APPEND: hooks fire in parallel, and one short write each
            // keeps their lines whole.
            #if os(Windows)
            Win32.append(Array(line.utf8), to: path)
            #else
            let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            if fd >= 0 {
                let bytes = Array(line.utf8)
                _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                close(fd)
            }
            #endif
        }
    }

    /// `/…`; on Windows also `C:\…`, `C:/…` and `\\server\…`.
    static func isAbsolutePath(_ path: String) -> Bool {
        #if os(Windows)
        let c = Array(path.unicodeScalars)
        if c.count >= 3, c[0].properties.isAlphabetic, c[1] == ":", c[2] == "\\" || c[2] == "/" { return true }
        return path.hasPrefix("\\\\")
        #else
        return path.hasPrefix("/")
        #endif
    }

    /// True when a person can answer a prompt on standard input.
    static var stdinIsTerminal: Bool {
        #if os(Windows)
        return Win32.stdinIsConsole
        #else
        return isatty(0) != 0
        #endif
    }

    static func readStdin(limit: Int) -> Data {
        var data = Data()
        let handle = FileHandle.standardInput
        while data.count < limit {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            data += chunk
        }
        return data
    }

    // MARK: hooks

    static func hooks(_ sub: String, _ args: inout [String]) -> Int32 {
        switch sub {
        case "install", "uninstall":
            let dry = take(&args, flag: "--dry-run")
            let yes = take(&args, flag: "--yes") || take(&args, flag: "-y")
            let noTrust = take(&args, flag: "--no-trust")
            let settings = take(&args, option: "--settings")
            let codexHome = take(&args, option: "--codex-home")
            let openCodeConfig = take(&args, option: "--opencode-config")
            let command = take(&args, option: "--command")
            guard let name = args.first, let agent = HookInstaller.Agent(rawValue: name.lowercased()) else {
                return fail("say which agent: hooks \(sub) claude|codex|opencode")
            }
            args.removeFirst()
            if let extra = args.first { return fail("unknown argument \(extra)") }
            let exe = command ?? currentExecutable()
            if sub == "install", !isAbsolutePath(exe) { return fail("cannot tell where glancectl is; pass --command /absolute/path/to/glancectl") }
            var installer = HookInstaller(agent: agent, executable: exe, target: target(agent, settings: settings, codexHome: codexHome, openCodeConfig: openCodeConfig))
            installer.trust = !noTrust
            let changes: [HookInstaller.Change]
            do {
                changes = try installer.plan(remove: sub == "uninstall")
            } catch {
                return fail("\(error)")
            }
            let pending = changes.filter(\.changed)
            if pending.isEmpty {
                print(sub == "install" ? "\(agent.displayName): Glance's hooks are already installed, nothing to change." : "\(agent.displayName): no Glance hooks found, nothing to change.")
                return 0
            }
            print(sub == "install" ? "Installing Glance's hooks for \(agent.displayName) changes:" : "Removing Glance's hooks for \(agent.displayName) changes:")
            for change in pending {
                print("\n--- \(change.path)\(change.before == nil ? " (new file)" : change.delete ? " (removed)" : "")")
                print(HookInstaller.diff(change.before, change.after))
            }
            print("")
            if dry {
                print("Dry run: nothing written.")
                return 0
            }
            if !yes {
                guard stdinIsTerminal else { return fail("not a terminal: pass --yes to apply, or --dry-run to only look", code: 2) }
                FileHandle.standardOutput.write(Data("Apply? [y/N] ".utf8))
                let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
                guard answer == "y" || answer == "yes" else {
                    print("Nothing written.")
                    return 1
                }
            }
            do {
                try HookInstaller.apply(pending)
            } catch {
                return fail("\(error)")
            }
            print(agent == .opencode ? "Done." : "Done. A copy of each file that existed is next to it as .glance-backup.")
            if sub == "install" {
                switch agent {
                case .claude:
                    print("Running Claude Code sessions pick the hooks up when they reload settings; new sessions have them at once.")
                case .codex:
                    print(noTrust ? "Codex will ask you to review the new hooks at its next start (or use /hooks)." : "New Codex sessions run the hooks; running ones keep their old hooks until restarted.")
                case .opencode:
                    print("OpenCode loads the plugin by itself, also into a server that is already running. If sessions do not show up, run: opencode service restart")
                }
            }
            return 0
        case "status":
            let settings = take(&args, option: "--settings")
            let codexHome = take(&args, option: "--codex-home")
            let openCodeConfig = take(&args, option: "--opencode-config")
            for agent in HookInstaller.Agent.allCases {
                let installer = HookInstaller(agent: agent, executable: currentExecutable(), target: target(agent, settings: settings, codexHome: codexHome, openCodeConfig: openCodeConfig))
                print("\(agent.displayName): \(installer.isInstalled() ? "installed" : "not installed") (\(installer.place))")
            }
            return 0
        default:
            print(usage)
            return sub == "help" ? 0 : 1
        }
    }

    /// The option that names where `agent` keeps its configuration.
    private static func target(_ agent: HookInstaller.Agent, settings: String?, codexHome: String?, openCodeConfig: String?) -> String? {
        switch agent {
        case .claude: return settings
        case .codex: return codexHome
        case .opencode: return openCodeConfig
        }
    }

    // MARK: agent

    static func agent(_ sub: String, _ args: inout [String], connect: @escaping () throws -> ControlClient) -> Int32 {
        switch sub {
        case "report":
            var report: [String: JSONValue] = [:]
            if let json = take(&args, option: "--json") {
                let data = json == "-" ? FileHandle.standardInput.readDataToEndOfFile() : (FileManager.default.contents(atPath: json) ?? Data())
                guard let parsed = try? JSONValue.parse(data), let object = parsed.object else { return fail("--json must be a JSON object") }
                report = object
            }
            let strings = ["agent", "session", "event", "title", "directory", "model", "activity", "message", "prompt", "error", "machine", "parent", "mode"]
            for key in strings {
                if let value = take(&args, option: "--" + key) { report[key] = .string(value) }
            }
            for key in ["cost", "pid", "ttl"] {
                if let value = take(&args, option: "--" + key) {
                    guard let number = Double(value) else { return fail("--\(key) needs a number") }
                    report[key] = .number(number)
                }
            }
            if report["machine"] == nil { report["machine"] = .string(HookSupport.machine) }
            if report["t3Thread"] == nil, let thread = HookSupport.t3Thread(ProcessInfo.processInfo.environment) { report["t3Thread"] = thread }
            if report["directory"] == nil { report["directory"] = .string(FileManager.default.currentDirectoryPath) }
            if let extra = args.first { return fail("unknown argument \(extra)") }
            guard report["agent"]?.string != nil, report["session"]?.string != nil else { return fail("--agent and --session are required") }
            do {
                let r = try connect().call("POST", "/v1/agents/report", .object(report), timeout: 5)
                print(r["session"]?.string ?? "ok")
                return 0
            } catch let error as ControlError {
                return fail(error.message, code: error.status == 503 ? 4 : 1)
            } catch {
                return fail("\(error)", code: 4)
            }
        case "permission":
            guard let agent = take(&args, option: "--agent"), let session = take(&args, option: "--session"), let action = take(&args, option: "--action") else {
                return fail("--agent, --session and --action are required")
            }
            let detail = take(&args, option: "--detail")
            let title = take(&args, option: "--title")
            let timeout = take(&args, option: "--timeout").flatMap(Double.init) ?? 120
            if let extra = args.first { return fail("unknown argument \(extra)") }
            let adapter = GenericPermission(agent: agent, session: session, action: action, detail: detail, title: title, wait: timeout)
            let runner = HookRunner(adapter: adapter, connect: connect)
            let result = runner.run(input: Data("{}".utf8))
            switch result.outcome {
            case "decided: allow":
                print("allow")
                return 0
            case "decided: deny":
                print("deny")
                return 3
            default:
                FileHandle.standardError.write(Data("glancectl: no answer (\(result.outcome))\n".utf8))
                return result.outcome.hasPrefix("engine unreachable") || result.outcome.hasPrefix("skipped") ? 4 : 2
            }
        case "list":
            do {
                let r = try connect().call("GET", "/v1/agents/sessions", timeout: 5)
                for s in r["sessions"]?.array ?? [] {
                    let fields = [s["agent"]?.string, s["session"]?.string, s["status"]?.string, s["project"]?.string, s["title"]?.string, s["activity"]?.string]
                    print(fields.map { $0 ?? "-" }.joined(separator: "\t"))
                }
                return 0
            } catch {
                return fail("\(error)", code: 4)
            }
        case "remove":
            guard args.count == 2 else { return fail("agent remove NAME SESSION") }
            do {
                _ = try connect().call("DELETE", "/v1/agents/sessions/\(ControlClient.escape(args[0]))/\(ControlClient.escape(args[1]))", timeout: 5)
                return 0
            } catch {
                return fail("\(error)")
            }
        default:
            print(usage)
            return sub == "help" ? 0 : 1
        }
    }

    /// `glancectl agent permission`: one generic request.
    struct GenericPermission: HookAdapter {
        var kind: String { agent }
        var agent: String
        var session: String
        var action: String
        var detail: String?
        var title: String?
        var wait: Double

        func plan(_ payload: JSONValue, environment: [String: String]) -> HookPlan? {
            let report = Report.object([
                ("agent", .string(agent)), ("session", .string(session)), ("event", "permission"), ("at", Report.now()),
                ("machine", .string(HookSupport.machine)),
                ("permission", Report.object([("action", .string(action)), ("detail", Report.string(detail)), ("title", Report.string(title))])),
            ])
            return HookPlan(report: report, wait: wait)
        }

        func render(_ decision: HookDecision, payload: JSONValue) -> String? {
            switch decision {
            case .allow, .always: return "allow"
            case .deny: return "deny"
            case .answered: return nil
            }
        }
    }

    // MARK: Helpers

    static func take(_ args: inout [String], flag: String) -> Bool {
        guard let i = args.firstIndex(of: flag) else { return false }
        args.remove(at: i)
        return true
    }

    static func take(_ args: inout [String], option: String) -> String? {
        guard let i = args.firstIndex(of: option), i + 1 < args.count else { return nil }
        let value = args[i + 1]
        args.removeSubrange(i...i + 1)
        return value
    }

    static func fail(_ message: String, code: Int32 = 1) -> Int32 {
        FileHandle.standardError.write(Data(("glancectl: " + message + "\n").utf8))
        return code
    }

    /// Absolute path of the running executable.
    public static func currentExecutable() -> String {
        #if os(Linux)
        if let path = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe") { return path }
        #endif
        if let path = Bundle.main.executablePath { return URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        return CommandLine.arguments.first ?? "glancectl"
    }
}
