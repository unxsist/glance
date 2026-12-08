import Foundation

/// Claude Code hooks (checked against Claude Code 2.1.337).
///
/// Every event is reported; only `PermissionRequest` waits for the board.
/// Claude Code shows its own permission dialog while that hook runs and
/// takes whichever answer comes first, so waiting never holds the terminal
/// up. `AskUserQuestion` also arrives as a `PermissionRequest`; the board's
/// answer goes back as `updatedInput.answers`.
public struct ClaudeHook: HookAdapter {
    public let kind = "claude"
    /// Seconds the board offers a request in an interactive session.
    public var attendedWait: Double = 600
    /// Headless `claude -p` without a permission host denies anything that
    /// needs a prompt; there is no terminal racing the board, so a long wait
    /// would stall a script. 0: report, do not offer.
    public var unattendedWait: Double = 0
    /// How much of the transcript's end is read for title, model and usage.
    public var transcriptTail = 256 * 1024

    public init() {}

    /// Entry points of headless runs with nobody to race the board.
    static let headless: Set<String> = ["sdk-cli", "sdk-py", "sdk-ts", "mcp"]

    /// How long to offer a request on the board for this session.
    public func waitSeconds(_ environment: [String: String]) -> Double {
        if let text = environment["GLANCE_HOOK_WAIT"], let seconds = Double(text) { return max(0, min(seconds, 3600)) }
        let attended = environment["CLAUDE_CODE_SESSION_ATTENDED"] == "1"
        let entry = environment["CLAUDE_CODE_ENTRYPOINT"] ?? "cli"
        if attended || !ClaudeHook.headless.contains(entry) { return attendedWait }
        return unattendedWait
    }

    public func plan(_ p: JSONValue, environment env: [String: String]) -> HookPlan? {
        guard let session = p["session_id"]?.string, !session.isEmpty, let event = p["hook_event_name"]?.string else { return nil }
        var fields: [(String, JSONValue?)] = [
            ("agent", .string(kind)), ("session", .string(session)), ("at", Report.now()),
            ("directory", Report.string(env["CLAUDE_PROJECT_DIR"] ?? p["cwd"]?.string)),
            ("machine", .string(HookSupport.machine)),
            ("pid", Report.number(env["CLAUDE_PID"].flatMap(Double.init) ?? HookSupport.ancestor(named: ["claude"]).map(Double.init))),
            ("t3Thread", HookSupport.t3Thread(env)),
        ]
        func tool() -> JSONValue? {
            guard let name = p["tool_name"]?.string else { return nil }
            return Report.object([
                ("name", .string(name)), ("id", Report.string(p["tool_use_id"]?.string)),
                ("input", p["tool_input"].map { HookSupport.trimmed($0) }),
                ("error", Report.string(p["error"]?.string ?? p["tool_response"]?.string)),
            ])
        }
        let transcript = p["transcript_path"]?.string
        var wait = 0.0

        switch event {
        case "SessionStart":
            fields.append(("event", "start"))
            fields.append(("model", Report.string(p["model"]?.string)))
            fields.append(("title", Report.string(p["session_title"]?.string)))
            fields += transcriptFields(transcript)
        case "UserPromptSubmit":
            fields.append(("event", "prompt"))
            fields.append(("prompt", Report.string(p["prompt"]?.string.map { String($0.prefix(400)) })))
            fields.append(("title", Report.string(p["session_title"]?.string)))
        case "PreToolUse":
            // Subagent tool calls show on the parent session as its activity.
            fields.append(("event", "tool"))
            fields.append(("tool", tool()))
        case "PostToolUse", "PostToolUseFailure":
            fields.append(("event", event == "PostToolUse" ? "toolDone" : "toolFailed"))
            fields.append(("tool", tool()))
            fields += transcriptFields(transcript, bytes: 64 * 1024, titles: false)
        case "PermissionRequest":
            let name = p["tool_name"]?.string ?? "tool"
            let input = p["tool_input"].map { HookSupport.trimmed($0) }
            wait = waitSeconds(env)
            if wait <= 0 && env["CLAUDE_CODE_SESSION_ATTENDED"] != "1" {
                // Headless and nobody to ask: Claude Code settles it itself.
                return nil
            }
            if name == "AskUserQuestion", let questions = p["tool_input"]?["questions"]?.array, !questions.isEmpty {
                fields.append(("event", "question"))
                fields.append(("question", Report.object([("questions", .array(questions.map { HookSupport.trimmed($0, limit: 300) }))])))
            } else {
                fields.append(("event", "permission"))
                let rules = (p["permission_suggestions"]?.array ?? []).flatMap { ClaudeHook.ruleTexts($0) }
                fields.append(("permission", Report.object([
                    ("action", .string(name)), ("input", input),
                    ("always", rules.isEmpty ? nil : .array(rules.map { .string($0) })),
                    ("detail", Report.string(ClaudeHook.detail(name, p["tool_input"]))),
                ])))
            }
            if wait <= 0 {
                // Board approvals turned off: say that it waits in the terminal.
                fields.append(("wait", .bool(false)))
            }
        case "Notification":
            switch p["notification_type"]?.string {
            case "permission_prompt", "elicitation_dialog", "elicitation_url_dialog":
                fields.append(("event", "waiting"))
                fields.append(("waitingFor", Report.string(p["message"]?.string)))
            default:
                fields.append(("event", "update"))
            }
        case "Stop":
            fields.append(("event", "done"))
            fields.append(("message", Report.string(p["last_assistant_message"]?.string.map { String($0.suffix(1200)) })))
            fields += transcriptFields(transcript)
        case "StopFailure":
            fields.append(("event", "failed"))
            fields.append(("error", Report.string(p["last_assistant_message"]?.string ?? p["error"]?.string)))
        case "SessionEnd":
            fields.append(("event", "end"))
            // Claude Code writes the session's dollar total (cost-state)
            // to the transcript only when it ends.
            fields += transcriptFields(transcript, bytes: 64 * 1024, titles: false)
        case "PreCompact":
            fields.append(("event", "compacting"))
        case "PermissionDenied":
            fields.append(("event", "toolFailed"))
            fields.append(("tool", tool()))
            fields.append(("error", "denied by auto mode"))
        case "SubagentStart", "SubagentStop", "PostToolBatch", "PostCompact":
            fields.append(("event", "update"))
        default:
            return nil
        }
        return HookPlan(report: Report.object(fields), wait: wait)
    }

    /// Claude Code kills a waiting PermissionRequest hook when the user
    /// presses Esc (the turn stops, and no Stop hook follows), so the run is
    /// over. A terminal answer does not kill it; that ends in PostToolUse or
    /// Stop instead.
    public func killedWhileWaiting(_ payload: JSONValue) -> JSONValue? {
        guard let session = payload["session_id"]?.string, !session.isEmpty else { return nil }
        return Report.object([
            ("agent", .string(kind)), ("session", .string(session)), ("at", Report.now()),
            ("event", "interrupted"), ("message", "Interrupted in the terminal"),
        ])
    }

    public func render(_ decision: HookDecision, payload: JSONValue) -> String? {
        var d: [String: JSONValue]
        switch decision {
        case .allow:
            d = ["behavior": "allow"]
        case .always:
            d = ["behavior": "allow"]
            // Only the allow rules Claude Code suggested, which the board
            // showed ("ALWAYS ALLOWS: ..."): never its other suggestions,
            // such as adding directories or switching permission mode.
            let rules = (payload["permission_suggestions"]?.array ?? []).filter { !ClaudeHook.ruleTexts($0).isEmpty }
            if !rules.isEmpty { d["updatedPermissions"] = .array(rules) }
        case .deny(let message):
            d = ["behavior": "deny", "message": .string(message ?? "The user denied this on Glance.")]
        case .answered(let answers):
            guard payload["tool_name"]?.string == "AskUserQuestion", case .object(var input)? = payload["tool_input"] else { return nil }
            var map: [String: JSONValue] = [:]
            for (question, labels) in answers where !labels.isEmpty { map[question] = .string(labels.joined(separator: ", ")) }
            guard !map.isEmpty else { return nil }
            input["answers"] = .object(map)
            d = ["behavior": "allow", "updatedInput": .object(input)]
        }
        let out: JSONValue = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": .object(d)]]
        return out.serialized()
    }

    /// `Bash(npm test)` for each rule an "always" would add.
    static func ruleTexts(_ suggestion: JSONValue) -> [String] {
        guard suggestion["type"]?.string == "addRules", suggestion["behavior"]?.string == "allow" else { return [] }
        return (suggestion["rules"]?.array ?? []).compactMap { rule in
            guard let tool = rule["toolName"]?.string else { return nil }
            if let content = rule["ruleContent"]?.string, !content.isEmpty { return "\(tool)(\(content))" }
            return tool
        }
    }

    /// The thing to approve, in full where it matters (the whole command).
    static func detail(_ tool: String, _ input: JSONValue?) -> String? {
        guard let input else { return nil }
        switch tool {
        case "Bash", "PowerShell", "Monitor":
            return input["command"]?.string.map { String($0.prefix(500)) }
        case "Write", "Edit", "MultiEdit", "Read", "NotebookEdit":
            return input["file_path"]?.string ?? input["notebook_path"]?.string
        case "WebFetch":
            return input["url"]?.string
        case "WebSearch":
            return input["query"]?.string
        case "Agent", "Task":
            return [input["subagent_type"]?.string, input["description"]?.string].compactMap { $0 }.joined(separator: " · ")
        default:
            return nil
        }
    }

    /// Title, model, usage and spend from the end of the transcript.
    func transcriptFields(_ path: String?, bytes: Int? = nil, titles: Bool = true) -> [(String, JSONValue?)] {
        guard let path, !path.isEmpty else { return [] }
        let scan = ClaudeTranscript.scan(path, bytes: bytes ?? transcriptTail)
        var out: [(String, JSONValue?)] = []
        if titles { out.append(("title", Report.string(scan.title))) }
        out.append(("model", Report.string(scan.model)))
        if let cost = scan.cost { out.append(("cost", .number(cost))) }
        if !scan.usage.isEmpty {
            out.append(("usage", .array(scan.usage.map { u in
                Report.object([
                    ("id", .string(u.id)), ("input", .number(u.input)), ("output", .number(u.output)),
                    ("cacheRead", .number(u.cacheRead)), ("cacheWrite", .number(u.cacheWrite)),
                ])
            })))
        }
        return out
    }
}

/// What the end of a Claude Code transcript (`*.jsonl`) says.
public struct ClaudeTranscript: Equatable {
    public struct Usage: Equatable {
        public var id: String
        public var input: Double
        public var output: Double
        public var cacheRead: Double
        public var cacheWrite: Double
    }

    public var title: String?
    public var model: String?
    /// Only written when a session ends (`cost-state`).
    public var cost: Double?
    /// One entry per model message, in order.
    public var usage: [Usage] = []

    /// Reads the last `bytes` of the transcript. Lines are only parsed when
    /// a cheap substring check says they matter.
    public static func scan(_ path: String, bytes: Int) -> ClaudeTranscript {
        var result = ClaudeTranscript()
        var customTitle: String?
        var seen = Set<String>()
        for line in HookSupport.tailLines(path, bytes: bytes) {
            let isAssistant = line.contains("\"type\":\"assistant\"")
            let isTitle = line.contains("\"type\":\"ai-title\"") || line.contains("\"type\":\"custom-title\"")
            let isCost = line.contains("\"type\":\"cost-state\"")
            guard isAssistant || isTitle || isCost, let json = try? JSONValue.parse(String(line)) else { continue }
            switch json["type"]?.string {
            case "ai-title":
                if let t = json["aiTitle"]?.string, !t.isEmpty { result.title = t }
            case "custom-title":
                if let t = json["customTitle"]?.string ?? json["title"]?.string, !t.isEmpty { customTitle = t }
            case "cost-state":
                if let c = json["totalCostUSD"]?.double { result.cost = c }
            case "assistant":
                // Sidechains are subagents: their spend counts, their model does not.
                let message = json["message"]
                if json["isSidechain"]?.bool != true, let model = message?["model"]?.string, !model.hasPrefix("<") { result.model = model }
                guard let id = message?["id"]?.string, let usage = message?["usage"], !seen.contains(id) else { continue }
                seen.insert(id)
                result.usage.append(Usage(
                    id: id, input: usage["input_tokens"]?.double ?? 0, output: usage["output_tokens"]?.double ?? 0,
                    cacheRead: usage["cache_read_input_tokens"]?.double ?? 0, cacheWrite: usage["cache_creation_input_tokens"]?.double ?? 0))
            default:
                break
            }
        }
        if let customTitle { result.title = customTitle }
        return result
    }
}
