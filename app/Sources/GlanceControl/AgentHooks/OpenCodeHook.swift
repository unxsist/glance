import Foundation

/// OpenCode sessions reported by Glance's OpenCode plugin (checked against
/// OpenCode 2.4.5).
///
/// OpenCode has no command hooks. Instead a plugin (`OpenCodePlugin`) runs
/// inside the OpenCode server, listens to its event stream and starts
/// `glancectl hook opencode` for each event worth reporting, with the event
/// on stdin. For a permission request or a question it keeps that process
/// running, and does what it prints: OpenCode's own dialog stays up
/// meanwhile and takes whichever answer comes first, so waiting never holds
/// the terminal up.
///
/// The payload is `{hook_event_name, event, tool?, session?, server?}`:
/// `event` is OpenCode's own event envelope, `tool` the name of the tool a
/// tool event belongs to (OpenCode names it only when the call starts),
/// `session` what OpenCode knows about a session first seen mid-way, and
/// `server` the pid and version of the OpenCode server.
public struct OpenCodeHook: HookAdapter {
    public let kind = "opencode"
    /// Seconds the board offers a request: as long as OpenCode's own dialog
    /// is likely to be up.
    public var wait: Double = 600

    public init() {}

    public func waitSeconds(_ environment: [String: String]) -> Double {
        if let text = environment["GLANCE_HOOK_WAIT"], let seconds = Double(text) { return max(0, min(seconds, 3600)) }
        return wait
    }

    /// The title OpenCode gives a session before it has named it.
    static let placeholderTitle = "New session"
    /// The longest permission detail a board is asked to decide on.
    static let detailLimit = 2000

    public func plan(_ p: JSONValue, environment env: [String: String]) -> HookPlan? {
        guard let name = p["hook_event_name"]?.string else { return nil }
        let event = p["event"]
        let data = event?["data"]
        let info = p["session"]
        let form = data?["form"]
        guard let session = data?["sessionID"]?.string ?? form?["sessionID"]?.string ?? info?["id"]?.string, !session.isEmpty else { return nil }

        let created = event?["created"]?.double.map { ($0 / 1000 * 1000).rounded() / 1000 }
        let directory = data?["location"]?["directory"]?.string ?? info?["location"]?["directory"]?.string ?? event?["location"]?["directory"]?.string
        var fields: [(String, JSONValue?)] = [
            ("agent", .string(kind)), ("session", .string(session)),
            ("at", created.map { .number($0) } ?? Report.now()),
            ("directory", Report.string(directory)), ("machine", .string(HookSupport.machine)),
            ("pid", Report.number(p["server"]?["pid"]?.double)),
        ]
        func title(_ text: String?) -> JSONValue? {
            guard let text, text != OpenCodeHook.placeholderTitle else { return nil }
            return .string(text)
        }
        func model(_ value: JSONValue?) -> JSONValue? {
            guard let id = value?["id"]?.string, !id.isEmpty else { return nil }
            guard let provider = value?["providerID"]?.string, !provider.isEmpty else { return .string(id) }
            return .string(provider + "/" + id)
        }
        func usage(_ from: JSONValue?) {
            guard let from else { return }
            if let cost = from["cost"]?.double { fields.append(("cost", .number(cost))) }
            guard let tokens = from["tokens"], tokens.object != nil else { return }
            fields.append(("tokens", Report.object([
                ("input", Report.number(tokens["input"]?.double)), ("output", Report.number(tokens["output"]?.double)),
                ("reasoning", Report.number(tokens["reasoning"]?.double)),
                ("cacheRead", Report.number(tokens["cache"]?["read"]?.double)), ("cacheWrite", Report.number(tokens["cache"]?["write"]?.double)),
                ("cumulative", .bool(true)),
            ])))
        }
        func tool(error: String? = nil) -> JSONValue? {
            Report.object([
                ("name", .string(p["tool"]?.string ?? "tool")), ("id", Report.string(data?["id"]?.string)),
                ("input", data?["input"].map { HookSupport.trimmed($0) }), ("error", Report.string(error)),
            ])
        }
        var wait = 0.0

        switch name {
        case "session.seen":
            // A session that was already there when the plugin first heard of it.
            fields.append(("event", "start"))
            fields.append(("title", title(info?["title"]?.string)))
            fields.append(("parent", Report.string(info?["parentID"]?.string)))
            usage(info)
        case "session.created":
            fields.append(("event", "start"))
            fields.append(("title", title(data?["title"]?.string)))
            fields.append(("parent", Report.string(data?["parentID"]?.string)))
            fields.append(("mode", Report.string(data?["agent"]?.string)))
            fields.append(("model", model(data?["model"])))
        case "session.renamed":
            fields.append(("event", "update"))
            fields.append(("title", title(data?["title"]?.string)))
        case "session.inbox.enqueued":
            guard data?["item"]?["type"]?.string ?? "user" == "user" else { return nil }
            fields.append(("event", "prompt"))
            fields.append(("prompt", Report.string(data?["item"]?["payload"]?["text"]?.string.map { String($0.prefix(400)) })))
        case "session.execution.started":
            fields.append(("event", "prompt"))
        case "session.step.started":
            fields.append(("event", "thinking"))
            fields.append(("mode", Report.string(data?["agent"]?.string)))
            fields.append(("model", model(data?["model"])))
        case "session.tool.called":
            fields.append(("event", "tool"))
            fields.append(("tool", tool()))
        case "session.tool.success":
            fields.append(("event", "toolDone"))
            fields.append(("tool", tool()))
        case "session.tool.failed":
            fields.append(("event", "toolFailed"))
            fields.append(("tool", tool(error: data?["error"]?["message"]?.string)))
        case "session.text.ended":
            guard let text = data?["text"]?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            fields.append(("event", "writing"))
            fields.append(("message", .string(String(text.suffix(1200)))))
        case "session.usage.updated":
            fields.append(("event", "update"))
            usage(data)
        case "session.retry.scheduled":
            fields.append(("event", "update"))
            let attempt = data?["attempt"]?.double.map { "retry #\(Int($0))" } ?? "retrying"
            fields.append(("activity", .string(data?["error"]?["message"]?.string.map { "\(attempt): \($0)" } ?? attempt)))
        case "session.compaction.started":
            fields.append(("event", "compacting"))
        case "session.execution.succeeded":
            fields.append(("event", "done"))
        case "session.execution.failed":
            fields.append(("event", "failed"))
            fields.append(("error", .string(data?["error"]?["message"]?.string ?? data?["error"]?["type"]?.string ?? "run failed")))
        case "session.execution.interrupted":
            fields.append(("event", "interrupted"))
        case "session.deleted", "session.archived":
            fields.append(("event", "end"))
        case "permission.asked":
            guard let request = data?["id"]?.string, !request.isEmpty else { return nil }
            let action = data?["action"]?.string ?? "tool"
            let resources = (data?["resources"]?.array ?? []).compactMap(\.string)
            let save = (data?["save"]?.array ?? []).compactMap(\.string)
            let detail = resources.isEmpty ? action : resources.joined(separator: "\n")
            // Never ask for a yes to something the board can only show part of.
            wait = detail.count > OpenCodeHook.detailLimit ? 0 : waitSeconds(env)
            fields.append(("event", "permission"))
            fields.append(("permission", Report.object([
                ("action", .string(action)),
                ("detail", .string(String(detail.prefix(OpenCodeHook.detailLimit)))),
                ("always", save.isEmpty ? nil : .array(save.map { .string($0) })),
                // The tool call it belongs to: its end takes the request off the board.
                ("key", .string(data?["source"]?["id"]?.string ?? request)),
            ])))
            if wait <= 0 { fields.append(("wait", .bool(false))) }
        case "form.created":
            guard let id = form?["id"]?.string, !id.isEmpty else { return nil }
            let questions = OpenCodeHook.questions(form)
            guard !questions.isEmpty else { return nil }
            // A field without choices needs typing, which a board cannot do.
            let choosable = questions.allSatisfy { !$0.options.isEmpty }
            wait = choosable ? waitSeconds(env) : 0
            fields.append(("event", "question"))
            fields.append(("question", Report.object([
                ("title", Report.string(form?["title"]?.string)),
                ("key", .string(form?["metadata"]?["tool"]?["id"]?.string ?? id)),
                ("questions", .array(questions.map { q in
                    Report.object([
                        ("question", .string(q.text)), ("header", Report.string(q.header)),
                        ("options", .array(q.options.map { Report.object([("label", .string($0.label)), ("description", Report.string($0.description))]) })),
                        ("multiSelect", q.multiple ? .bool(true) : nil),
                    ])
                })),
            ])))
            if wait <= 0 { fields.append(("wait", .bool(false))) }
        default:
            return nil
        }
        return HookPlan(report: Report.object(fields), wait: wait)
    }

    /// What the plugin should do, as one JSON object: `permission.reply`,
    /// `form.reply` or `form.cancel` with the ids from the payload. The
    /// plugin does nothing else, and nothing at all when stdout is empty.
    public func render(_ decision: HookDecision, payload p: JSONValue) -> String? {
        let data = p["event"]?["data"]
        switch p["hook_event_name"]?.string {
        case "permission.asked":
            guard let session = data?["sessionID"]?.string, let request = data?["id"]?.string else { return nil }
            let reply: String
            switch decision {
            case .allow: reply = "once"
            case .always:
                // Only when OpenCode offered patterns to save, as the board showed.
                guard data?["save"]?.array?.isEmpty == false else { return nil }
                reply = "always"
            case .deny: reply = "reject"
            case .answered: return nil
            }
            let out: JSONValue = ["op": "permission.reply", "sessionID": .string(session), "requestID": .string(request), "decision": .string(reply)]
            return out.serialized()
        case "form.created":
            let form = data?["form"]
            guard let session = form?["sessionID"]?.string, let id = form?["id"]?.string else { return nil }
            switch decision {
            case .answered(let answers):
                var answer: [String: JSONValue] = [:]
                for q in OpenCodeHook.questions(form) {
                    guard let labels = answers[q.text], !labels.isEmpty else { continue }
                    // The board answers with labels; OpenCode wants the options' values.
                    let values = labels.map { label in q.options.first { $0.label == label }?.value ?? label }
                    answer[q.key] = q.multiple ? .array(values.map { .string($0) }) : .string(values[0])
                }
                guard !answer.isEmpty else { return nil }
                let out: JSONValue = ["op": "form.reply", "sessionID": .string(session), "formID": .string(id), "answer": .object(answer)]
                return out.serialized()
            case .deny:
                let out: JSONValue = ["op": "form.cancel", "sessionID": .string(session), "formID": .string(id)]
                return out.serialized()
            case .allow, .always:
                return nil
            }
        default:
            return nil
        }
    }

    struct FormQuestion {
        var key: String
        /// The full question: also the key the board's answer comes back under.
        var text: String
        var header: String?
        var options: [(value: String, label: String, description: String?)]
        var multiple: Bool
    }

    /// The fields of an OpenCode form as board questions. Two fields with the
    /// same text would share an answer, so later ones get their key added.
    static func questions(_ form: JSONValue?) -> [FormQuestion] {
        var seen: Set<String> = []
        return (form?["fields"]?.array ?? []).compactMap { field in
            guard let key = field["key"]?.string, !key.isEmpty else { return nil }
            var text = field["description"]?.string ?? field["title"]?.string ?? key
            if !seen.insert(text).inserted {
                text += " (\(key))"
                seen.insert(text)
            }
            let options = (field["options"]?.array ?? []).compactMap { option -> (value: String, label: String, description: String?)? in
                guard let value = option["value"]?.string ?? option["label"]?.string else { return nil }
                return (value, option["label"]?.string ?? value, option["description"]?.string)
            }
            return FormQuestion(key: key, text: text, header: field["title"]?.string, options: options, multiple: field["type"]?.string == "multiselect")
        }
    }
}
