import Foundation
#if os(Windows)
import GlanceCore
#endif
import GlanceControl

/// The coding agents that can write a page: the user's own Claude Code or
/// Codex CLI, run headless with their normal login.
public enum MakeAgentKind: String, CaseIterable, Sendable {
    case claude, codex

    public var displayName: String { self == .claude ? "Claude Code" : "Codex" }
    public var executableName: String { rawValue }
}

/// What the page maker asks one agent run to do.
public struct MakeAgentRequest: Sendable {
    /// The job folder: the agent's working directory and the only place it writes.
    public var directory: URL
    public var prompt: String
    /// A session to continue (a retry after a failed check, or a refinement).
    public var resume: String?
    /// Nil leaves the choice to the user's own default for that CLI.
    public var model: String?
    /// Claude Code stops itself past this (client-side estimate).
    public var budgetUSD: Double?
    public var maxTurns: Int = 60

    public init(directory: URL, prompt: String, resume: String? = nil, model: String? = nil, budgetUSD: Double? = nil) {
        self.directory = directory
        self.prompt = prompt
        self.resume = resume
        self.model = model
        self.budgetUSD = budgetUSD
    }
}

/// Something the agent did, parsed from its event stream.
public enum MakeAgentEvent: Equatable, Sendable {
    case session(String)
    case model(String)
    /// It read a file (or searched): the path or pattern.
    case read(String)
    /// It wrote or edited a file.
    case wrote(String)
    /// It ran a command (as given, without the shell wrapper).
    case ran(String)
    /// A command finished: its exit code and the first lines of output.
    case ranResult(command: String, exitCode: Int?, output: String)
    /// Its own words: plans, findings, the final summary.
    case message(String)
    /// A tool call that its permissions refused.
    case denied(String)
    /// Tokens so far (Codex reports these per turn).
    case tokens(input: Int, output: Int)
}

/// How one run ended.
public struct MakeAgentOutcome: Equatable, Sendable {
    public var exitCode: Int32?
    /// The CLI says it failed (an API error, a budget or turn limit).
    public var isError = false
    /// A plain reason when it failed: the CLI's own message where it gave one.
    public var error: String?
    public var costUSD: Double?
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var turns: Int?
    public var session: String?
    /// The agent's last message.
    public var summary: String?

    public init() {}
}

/// The command line for a headless run and how to read its output, for each
/// CLI. Pure functions, so they are tested without running anything.
///
/// Confinement (docs/make.md, "What the agent may do"):
///
/// - **Claude Code** runs `--restricted`: the user's, project and local
///   settings files are not loaded (so their allow rules, hooks and MCP
///   servers do not apply; managed policy still does), the file tools may
///   touch only the job folder, and Bash is kept but only two commands are
///   allowed: `./try` and `./preview`, both of which run what they are given
///   in a sandbox that cannot write outside the job folder. Everything else
///   is refused without asking (`dontAsk`). The user's default model from
///   their settings is passed explicitly, since restricted mode skips it.
/// - **Codex** runs `exec` in its `workspace-write` sandbox rooted at the job
///   folder (writes nowhere else; network on, for trying APIs), with
///   approvals off so nothing waits for a person. Its config (model,
///   provider, execpolicy rules) is otherwise the user's own.
/// - Both get `GLANCE_HOOK_DISABLE=1`, so Glance's own cockpit hooks stand
///   aside instead of asking the board for permission.
public enum MakeAgentCLI {
    public static func arguments(_ kind: MakeAgentKind, _ request: MakeAgentRequest, defaultModel: String? = nil) -> [String] {
        let model = request.model ?? defaultModel
        switch kind {
        case .claude:
            var args = ["-p", request.prompt, "--output-format", "stream-json", "--verbose",
                        "--restricted", "--tools", "Read,Write,Edit,Glob,Grep,Bash",
                        "--allowedTools", "Read,Write,Edit,Glob,Grep,Bash(./try *),Bash(./preview),Bash(./preview *)",
                        "--disallowedTools", MakeBrief.toolNames.map { "Edit(./\($0))" }.joined(separator: ","),
                        "--permission-mode", "dontAsk", "--strict-mcp-config", "--disable-slash-commands",
                        "--max-turns", String(request.maxTurns)]
            if let model, !model.isEmpty { args += ["--model", model] }
            if let budget = request.budgetUSD, budget > 0 { args += ["--max-budget-usd", String(format: "%.2f", budget)] }
            if let resume = request.resume { args += ["--resume", resume] }
            return args
        case .codex:
            var args = ["exec"]
            if request.resume != nil { args.append("resume") }
            args += ["--json", "--skip-git-repo-check"]
            // `exec resume` has no --sandbox or -C; the config keys work for both.
            if request.resume == nil { args += ["-C", request.directory.path] }
            args += ["-c", "sandbox_mode=\"workspace-write\"", "-c", "sandbox_workspace_write.network_access=true",
                     "-c", "approval_policy=\"never\""]
            if let model, !model.isEmpty { args += ["-m", model] }
            if let resume = request.resume { args.append(resume) }
            args.append(request.prompt)
            return args
        }
    }

    /// Environment additions for the run.
    public static func environment(_ kind: MakeAgentKind) -> [String: String] {
        var env = ["GLANCE_HOOK_DISABLE": "1", "NO_COLOR": "1"]
        if kind == .claude { env["CLAUDE_CODE_DISABLE_TERMINAL_TITLE"] = "1" }
        return env
    }

    /// The user's own default model for Claude Code from their settings file
    /// (`$CLAUDE_CONFIG_DIR` or `~/.claude`), which `--restricted` would
    /// otherwise skip. Read only; never written. `ANTHROPIC_MODEL` in the
    /// environment needs nothing: the CLI reads it itself.
    public static func claudeUserModel(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let m = environment["ANTHROPIC_MODEL"], !m.isEmpty { return nil }
        let home = environment["HOME"] ?? NSHomeDirectory()
        let dir = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.claude"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: dir + "/settings.json")),
              let json = try? JSONValue.parse(data), let model = json["model"]?.string, !model.isEmpty else { return nil }
        return model
    }

    // MARK: Reading the stream

    /// Parses one line of the CLI's JSON output into events and, for the
    /// line that ends the run, the outcome.
    public static func parse(_ kind: MakeAgentKind, line: String) -> (events: [MakeAgentEvent], outcome: MakeAgentOutcome?) {
        guard let data = line.data(using: .utf8), let json = try? JSONValue.parse(data) else { return ([], nil) }
        switch kind {
        case .claude: return parseClaude(json)
        case .codex: return parseCodex(json)
        }
    }

    static func parseClaude(_ json: JSONValue) -> ([MakeAgentEvent], MakeAgentOutcome?) {
        var events: [MakeAgentEvent] = []
        switch json["type"]?.string {
        case "system":
            switch json["subtype"]?.string {
            case "init":
                if let s = json["session_id"]?.string { events.append(.session(s)) }
                if let m = json["model"]?.string { events.append(.model(m)) }
            case "permission_denied":
                let tool = json["tool_name"]?.string ?? "a tool"
                events.append(.denied(tool + ": " + firstLine(json["message"]?.string ?? "refused")))
            default:
                break
            }
        case "assistant":
            for block in json["message"]?["content"]?.array ?? [] {
                switch block["type"]?.string {
                case "text":
                    if let t = block["text"]?.string, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { events.append(.message(t)) }
                case "tool_use":
                    let input = block["input"]
                    switch block["name"]?.string {
                    case "Read": events.append(.read(input?["file_path"]?.string ?? "?"))
                    case "Glob", "Grep": events.append(.read(input?["pattern"]?.string ?? "?"))
                    case "Write", "Edit", "MultiEdit", "NotebookEdit": events.append(.wrote(input?["file_path"]?.string ?? input?["notebook_path"]?.string ?? "?"))
                    case "Bash": events.append(.ran(input?["command"]?.string ?? "?"))
                    case let name?: events.append(.ran(name))
                    default: break
                    }
                default:
                    break
                }
            }
        case "result":
            var o = MakeAgentOutcome()
            o.costUSD = json["total_cost_usd"]?.double
            o.turns = json["num_turns"]?.double.map { Int($0) }
            o.session = json["session_id"]?.string
            o.isError = json["is_error"]?.bool ?? (json["subtype"]?.string != "success")
            o.summary = json["result"]?.string
            if let usage = json["usage"] {
                o.inputTokens = usage["input_tokens"]?.double.map { Int($0) }
                o.outputTokens = usage["output_tokens"]?.double.map { Int($0) }
            }
            if o.isError {
                switch json["subtype"]?.string {
                case "error_max_budget_usd": o.error = "it reached the cost limit for one attempt"
                case "error_max_turns": o.error = "it ran out of turns before finishing"
                case "error_during_execution": o.error = "Claude Code stopped with an error" + (o.summary.map { ": " + firstLine($0) } ?? "")
                default: o.error = o.summary.map(firstLine) ?? "Claude Code reported an error"
                }
            }
            return (events, o)
        default:
            break
        }
        return (events, nil)
    }

    static func parseCodex(_ json: JSONValue) -> ([MakeAgentEvent], MakeAgentOutcome?) {
        var events: [MakeAgentEvent] = []
        switch json["type"]?.string {
        case "thread.started":
            if let id = json["thread_id"]?.string { events.append(.session(id)) }
        case "item.started", "item.completed":
            let item = json["item"]
            let done = json["type"]?.string == "item.completed"
            switch item?["type"]?.string {
            case "command_execution":
                let command = unwrapShell(item?["command"]?.string ?? "?")
                if done {
                    let code = item?["exit_code"]?.double.map { Int($0) }
                    events.append(.ranResult(command: command, exitCode: code, output: String((item?["aggregated_output"]?.string ?? "").prefix(400))))
                } else {
                    events.append(.ran(command))
                }
            case "file_change" where done:
                for change in item?["changes"]?.array ?? [] {
                    if let path = change["path"]?.string { events.append(.wrote(path)) }
                }
            case "agent_message" where done:
                if let t = item?["text"]?.string, !t.isEmpty { events.append(.message(t)) }
            case "mcp_tool_call" where !done, "web_search" where !done:
                events.append(.ran(item?["tool"]?.string ?? item?["query"]?.string ?? "tool"))
            case "error" where done:
                if let t = item?["message"]?.string { events.append(.message("error: " + t)) }
            default:
                break
            }
        case "turn.completed":
            if let usage = json["usage"] {
                let input = Int(usage["input_tokens"]?.double ?? 0)
                let output = Int((usage["output_tokens"]?.double ?? 0) + (usage["reasoning_output_tokens"]?.double ?? 0))
                events.append(.tokens(input: input, output: output))
            }
        case "turn.failed":
            var o = MakeAgentOutcome()
            o.isError = true
            o.error = json["error"]?["message"]?.string.map(firstLine) ?? "Codex reported an error"
            return (events, o)
        case "error":
            if let m = json["message"]?.string { events.append(.message("error: " + m)) }
        default:
            break
        }
        return (events, nil)
    }

    /// `/usr/bin/bash -lc './try gh pr list'` -> `./try gh pr list`.
    static func unwrapShell(_ command: String) -> String {
        for marker in [" -lc ", " -c "] {
            guard let r = command.range(of: marker) else { continue }
            let head = command[..<r.lowerBound]
            guard head.hasSuffix("sh") else { continue }
            var rest = String(command[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if rest.count >= 2, let q = rest.first, q == "'" || q == "\"", rest.last == q {
                rest = String(rest.dropFirst().dropLast())
                if q == "'" { rest = rest.replacingOccurrences(of: "'\\''", with: "'") }
            }
            return rest
        }
        return command
    }

    static func firstLine(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
        return line.count > 240 ? String(line.prefix(239)) + "…" : line
    }

    /// Turns a CLI's own failure text (stderr) into a plain sentence.
    public static func explain(_ kind: MakeAgentKind, stderr: [String], exitCode: Int32?) -> String {
        let text = stderr.joined(separator: "\n").lowercased()
        let name = kind.displayName
        if text.contains("not logged in") || text.contains("please run /login") || text.contains("invalid api key") || text.contains("401")
            || text.contains("login") && text.contains("required") || text.contains("not authenticated") {
            return "\(name) is not signed in. Run `\(kind.executableName)` once in a terminal and sign in, then try again."
        }
        if text.contains("rate limit") || text.contains("usage limit") || text.contains("429") || text.contains("quota") {
            return "\(name) hit a usage or rate limit. Try again later, or pick the other agent."
        }
        if text.contains("unknown option") || text.contains("unexpected argument") || text.contains("unrecognized") {
            return "This version of \(name) does not understand the options Glance uses; update it (\(kind.executableName) --version)."
        }
        if text.contains("model") && (text.contains("not found") || text.contains("not supported") || text.contains("does not exist") || text.contains("invalid")) {
            return "\(name) does not know the model that was asked for. Clear the model setting to use your default."
        }
        let last = stderr.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }).map { firstLine($0) }
        return "\(name) stopped" + (exitCode.map { " with status \($0)" } ?? "") + (last.map { ": " + $0 } ?? ".")
    }
}

/// An installed agent CLI.
public struct MakeAgentInfo: Equatable, Sendable {
    public var kind: MakeAgentKind
    public var path: String?
    public var version: String?
    public var installed: Bool { path != nil }

    public init(kind: MakeAgentKind, path: String? = nil, version: String? = nil) {
        self.kind = kind
        self.path = path
        self.version = version
    }

    /// Looks for `claude` and `codex` where widgets look for tools (so a GUI
    /// app finds them too) and asks each for its version.
    public static func detect(finder: InterpreterFinder = InterpreterFinder()) -> [MakeAgentInfo] {
        MakeAgentKind.allCases.map { kind in
            guard let url = finder.find(kind.executableName) else { return MakeAgentInfo(kind: kind) }
            let version = MakeProcess.output(url, ["--version"], timeout: 5)?
                .split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) }
            return MakeAgentInfo(kind: kind, path: url.path, version: version)
        }
    }
}

/// Small helper for running short commands and reading their output.
enum MakeProcess {
    static func output(_ executable: URL, _ arguments: [String], timeout: Double, environment: [String: String]? = nil,
                       directory: URL? = nil) -> String? {
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        if let environment { p.environment = environment }
        if let directory { p.currentDirectoryURL = directory }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let reader = Thread { box.data = pipe.fileHandleForReading.readDataToEndOfFile() }
        reader.start()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning, Date() < deadline { usleep(10_000) }
        if p.isRunning { p.terminate(); return nil }
        let until = Date().addingTimeInterval(1)
        while reader.isExecuting, Date() < until { usleep(5_000) }
        return String(decoding: box.data, as: UTF8.self)
    }
}
