import Foundation

/// Turns a tool call's arguments into a few words for a tiny screen:
/// `shell` + `{"command":"npm test"}` becomes `npm test`.
public enum ToolSummary {
    /// Keys worth showing, most telling first, for tools without a rule.
    static let preferredKeys = [
        "command", "description", "path", "filePath", "file_path", "file", "pattern", "query", "url", "prompt", "name", "text",
    ]

    public static func summarize(tool: String, input: JSONValue?, directory: String? = nil, max: Int = 80) -> String {
        guard let input else { return "" }
        func string(_ key: String) -> String? {
            guard let value = input[key] else { return nil }
            let text = value.compactText
            return text.isEmpty ? nil : text
        }
        func path(_ key: String) -> String? { string(key).map { relative($0, to: directory) } }

        var summary: String?
        switch tool {
        case "shell", "bash":
            summary = string("command").map(firstLine) ?? string("description")
        case "read", "write", "edit", "multiedit", "notebookedit", "list", "ls":
            summary = path("path") ?? path("filePath") ?? path("file_path") ?? path("notebook_path") ?? path("file")
        case "patch", "apply_patch":
            summary = path("path") ?? patchFiles(string("patch") ?? string("patchText") ?? string("command") ?? string("input"))
        case "grep":
            let pattern = string("pattern")
            let scope = path("path") ?? string("include")
            summary = [pattern, scope.map { "in \($0)" }].compactMap { $0 }.joined(separator: " ")
        case "glob":
            summary = string("pattern")
        case "webfetch", "fetch":
            summary = string("url").map(shortURL)
        case "websearch":
            summary = string("query")
        case "subagent", "task", "agent", "spawn_agent":
            let agent = string("agent") ?? string("subagent_type")
            let description = string("description")
            summary = [agent, description].compactMap { $0 }.joined(separator: " · ")
        case "question":
            if let first = input["questions"]?.array?.first {
                summary = first["header"]?.string ?? first["question"]?.string
            }
        case "todowrite", "todo":
            if let todos = input["todos"]?.array { summary = "\(todos.count) items" }
        case "skill":
            summary = string("name") ?? string("id")
        default:
            break
        }
        if summary == nil || summary!.isEmpty {
            if case .string(let text) = input {
                summary = text
            } else {
                summary = preferredKeys.lazy.compactMap { string($0) }.first
                    ?? input.object?.sorted(by: { $0.key < $1.key }).lazy.compactMap { $0.value.string }.first
            }
        }
        return shorten(firstLine(summary ?? ""), max: max)
    }

    /// `name: summary`.
    public static func line(tool: String, input: JSONValue?, directory: String? = nil) -> String {
        let summary = summarize(tool: tool, input: input, directory: directory)
        return summary.isEmpty ? tool : "\(tool): \(summary)"
    }

    /// Path relative to the project when it is inside it.
    static func relative(_ path: String, to directory: String?) -> String {
        guard let directory, !directory.isEmpty else { return path }
        let base = directory.hasSuffix("/") ? directory : directory + "/"
        if path.hasPrefix(base) { return String(path.dropFirst(base.count)) }
        if path == directory { return "." }
        return path
    }

    static func firstLine(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let newline = trimmed.firstIndex(where: \.isNewline) else { return trimmed }
        return String(trimmed[..<newline]) + " …"
    }

    static func shortURL(_ text: String) -> String {
        guard let url = URL(string: text), let host = url.host else { return text }
        return host + url.path
    }

    static func patchFiles(_ patch: String?) -> String? {
        guard let patch else { return nil }
        let files = patch.split(separator: "\n").compactMap { line -> String? in
            for prefix in ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "+++ b/"] where line.hasPrefix(prefix) {
                return String(line.dropFirst(prefix.count))
            }
            return nil
        }
        guard let first = files.first else { return nil }
        return files.count == 1 ? first : "\(first) +\(files.count - 1)"
    }

    /// Cuts to `max` characters with an ellipsis.
    public static func shorten(_ text: String, max: Int) -> String {
        guard text.count > max, max > 1 else { return text }
        return String(text.prefix(max - 1)) + "…"
    }
}
