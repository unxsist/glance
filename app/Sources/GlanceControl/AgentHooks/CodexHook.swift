import Foundation

/// Codex CLI hooks (checked against codex-cli 0.174.0).
///
/// Codex runs a `PermissionRequest` hook *before* it shows its own approval
/// prompt, and shows the prompt only when the hook gives no decision. So the
/// board gets a short window: tap within `wait` seconds, or the request
/// leaves the board and Codex asks in the terminal as usual. Codex hooks can
/// allow or deny, nothing more (no "always", no answers to questions).
public struct CodexHook: HookAdapter {
    public let kind = "codex"
    /// Seconds the board offers a request before Codex's own prompt.
    public var wait: Double = 20

    public init() {}

    public func waitSeconds(_ environment: [String: String]) -> Double {
        if let text = environment["GLANCE_HOOK_WAIT"], let seconds = Double(text) { return max(0, min(seconds, 600)) }
        return wait
    }

    public func plan(_ p: JSONValue, environment env: [String: String]) -> HookPlan? {
        guard let session = p["session_id"]?.string, !session.isEmpty, let event = p["hook_event_name"]?.string else { return nil }
        var fields: [(String, JSONValue?)] = [
            ("agent", .string(kind)), ("session", .string(session)), ("at", Report.now()),
            ("directory", Report.string(p["cwd"]?.string)), ("machine", .string(HookSupport.machine)),
            ("model", Report.string(p["model"]?.string)), ("t3Thread", HookSupport.t3Thread(env)),
        ]
        if event == "SessionStart" || event == "UserPromptSubmit" {
            // Hooks run through a login shell; find Codex itself.
            fields.append(("pid", Report.number(HookSupport.ancestor(named: ["codex"]).map(Double.init))))
        }
        func tool() -> JSONValue? {
            guard let name = p["tool_name"]?.string else { return nil }
            return Report.object([
                ("name", .string(name)), ("id", Report.string(p["tool_use_id"]?.string)),
                ("input", p["tool_input"].map { HookSupport.trimmed($0) }),
            ])
        }
        var wait = 0.0
        switch event {
        case "SessionStart":
            fields.append(("event", "start"))
        case "UserPromptSubmit":
            fields.append(("event", "prompt"))
            fields.append(("prompt", Report.string(p["prompt"]?.string.map { String($0.prefix(400)) })))
        case "PreToolUse":
            fields.append(("event", "tool"))
            fields.append(("tool", tool()))
        case "PostToolUse":
            fields.append(("event", "toolDone"))
            fields.append(("tool", tool()))
        case "PermissionRequest":
            let name = p["tool_name"]?.string ?? "tool"
            wait = waitSeconds(env)
            fields.append(("event", "permission"))
            fields.append(("permission", Report.object([
                ("action", .string(name)), ("input", p["tool_input"].map { HookSupport.trimmed($0) }),
                ("detail", Report.string(CodexHook.detail(name, p["tool_input"]))),
            ])))
            if wait <= 0 { fields.append(("wait", .bool(false))) }
        case "Stop":
            fields.append(("event", "done"))
            fields.append(("message", Report.string(p["last_assistant_message"]?.string.map { String($0.suffix(1200)) })))
        case "Interrupt":
            fields.append(("event", "interrupted"))
        case "SessionEnd":
            fields.append(("event", "end"))
        case "PreCompact":
            fields.append(("event", "compacting"))
        case "PostModelRequest":
            guard let usage = p["token_usage"], usage.object != nil else { return nil }
            let input = usage["input_tokens"]?.double ?? 0
            let cached = usage["cached_input_tokens"]?.double ?? 0
            fields.append(("event", "update"))
            fields.append(("tokens", Report.object([
                ("input", .number(max(0, input - cached))), ("output", .number(usage["output_tokens"]?.double ?? 0)),
                ("cacheRead", .number(cached)), ("cacheWrite", Report.number(usage["cache_write_input_tokens"]?.double)),
                ("messages", Report.string(p["response_id"]?.string ?? p["request_id"]?.string).map { .array([$0]) }),
            ])))
            if let error = p["error"]?.string, !error.isEmpty { fields.append(("error", .string(error))) }
        case "SubagentStart", "SubagentStop", "PostCompact", "PreModelRequest":
            fields.append(("event", "update"))
        default:
            return nil
        }
        return HookPlan(report: Report.object(fields), wait: wait)
    }

    public func render(_ decision: HookDecision, payload: JSONValue) -> String? {
        let d: JSONValue
        switch decision {
        case .allow, .always:
            // Codex has no "always" for hooks; never upgrade, never guess.
            if decision == .always { return nil }
            d = ["behavior": "allow"]
        case .deny(let message):
            d = ["behavior": "deny", "message": .string(message ?? "The user denied this on Glance.")]
        case .answered:
            return nil
        }
        let out: JSONValue = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": d]]
        return out.serialized()
    }

    static func detail(_ tool: String, _ input: JSONValue?) -> String? {
        guard let input else { return nil }
        switch tool {
        case "Bash", "exec_command", "write_stdin":
            return (input["command"]?.string ?? input["cmd"]?.string).map { String($0.prefix(500)) }
        case "apply_patch":
            guard let patch = input["command"]?.string ?? input["patch"]?.string else { return nil }
            let files = patch.split(separator: "\n").compactMap { line -> String? in
                for prefix in ["*** Update File: ", "*** Add File: ", "*** Delete File: "] where line.hasPrefix(prefix) {
                    return String(line.dropFirst(prefix.count))
                }
                return nil
            }
            return files.isEmpty ? nil : files.joined(separator: ", ")
        default:
            return nil
        }
    }
}
