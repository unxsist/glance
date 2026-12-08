import Foundation
import GlanceControl
import GlanceCore

/// Made pages on disk. A made page is an ordinary widget in the widget
/// folder (`<name>.ts`) whose first lines say what it was made from, plus a
/// history file `made/<name>.json` (and a picture `made/<name>.png`) in a
/// subfolder, which the widget manager ignores. Edit, share or commit them
/// like any widget; changing one through Glance reads the history back.
public enum MakeStore {
    /// One made page in the widget folder.
    public struct Made: Sendable {
        public var name: String
        public var file: URL
        public var source: String
        /// The agent's manifest as JSON text, if the history kept one.
        public var manifest: String?
        /// Every request, oldest first: what it was made from, then each change.
        public var requests: [String]
        public var history: JSONValue
        public var updated: Date

        public var json: JSONValue {
            .object([("name", .string(name)), ("page", .string(WidgetHost.pageID(name))), ("file", .string(file.lastPathComponent)),
                     ("requests", .array(requests.map { .string($0) })), ("updated", .number(updated.timeIntervalSince1970.rounded())),
                     ("title", history["title"]), ("summary", history["summary"]), ("agent", history["agent"]), ("model", history["model"]),
                     ("history", history["history"])])
        }
    }

    static let extensions = ["ts", "js", "mjs", "py", "sh"]

    static func newID() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyMMdd-HHmmss"
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return f.string(from: Date()) + "-" + String((0..<4).map { _ in letters.randomElement()! })
    }

    /// Sorted, indented JSON for files people read.
    static func pretty(_ value: JSONValue) -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: value.data, options: [.fragmentsAllowed]),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return value.data }
        return data + Data("\n".utf8)
    }

    /// The agent's `manifest.json`, if it wrote a readable one.
    static func readManifest(_ dir: URL) -> JSONValue? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let json = try? JSONValue.parse(data), json.object != nil else { return nil }
        return json
    }

    /// `widget.ts` (or .js, .py, .sh) in a job folder.
    static func widgetFile(in dir: URL) -> URL? {
        for ext in extensions {
            let url = dir.appendingPathComponent("widget.\(ext)")
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 0 { return url }
        }
        return nil
    }

    /// A widget name from the agent's suggestion or the request: lowercase
    /// letters, digits and dashes, at most 32 characters.
    static func slug(_ text: String) -> String {
        var out = ""
        for ch in text.lowercased() {
            if ch.isASCII, ch.isLetter || ch.isNumber { out.append(ch) } else if !out.isEmpty, out.last != "-" { out.append("-") }
            if out.count >= 32 { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// The name a page will install under: the refined page's own name, else
    /// the agent's suggestion (or the first words of the request), made
    /// unique in the folder.
    static func chooseName(for job: MakeJob, folder: URL) -> String {
        if let refine = job.request.refine { return refine }
        let suggested = job.read { $0.manifest?["name"]?.string }.map(slug) ?? ""
        let fallback = slug(job.request.prompt.split(separator: " ").prefix(4).joined(separator: " "))
        var base = suggested.isEmpty ? fallback : suggested
        if base.isEmpty || base.first!.isNumber { base = "page" + (base.isEmpty ? "" : "-" + base) }
        var name = base
        var n = 2
        while taken(name, in: folder) {
            name = "\(base)-\(n)"
            n += 1
        }
        return name
    }

    static func taken(_ name: String, in folder: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.appendingPathComponent("made/\(name).json").path) { return true }
        return extensions.contains { fm.fileExists(atPath: folder.appendingPathComponent("\(name).\($0)").path) }
    }

    static func commentPrefix(_ fileName: String) -> String {
        fileName.hasSuffix(".py") || fileName.hasSuffix(".sh") ? "#" : "//"
    }

    /// The source with lines saying where it came from, just under the
    /// `glance:` header (any earlier such lines are replaced):
    ///
    ///     // made: "show my open pull requests"
    ///     // changed: "bigger text"
    ///     // made by Claude Code (haiku) with glance make, 2026-12-08. History: made/pull-requests.json
    static func withProvenance(_ source: String, fileName: String, job: MakeJob, name: String, earlier: [String]) -> String {
        let c = commentPrefix(fileName)
        var lines = source.components(separatedBy: "\n")
        lines.removeAll { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("\(c) made: ") || t.hasPrefix("\(c) changed: ") || t.hasPrefix("\(c) made by ") && t.contains("glance make")
        }
        let requests = earlier + [job.request.prompt]
        var add: [String] = []
        for (i, r) in requests.enumerated() {
            let oneLine = r.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'")
            add.append("\(c) \(i == 0 ? "made" : "changed"): \"\(oneLine)\"")
        }
        let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        add.append("\(c) made by \(job.agent.displayName)\(job.model.map { " (\($0))" } ?? "") with glance make, \(day). History: made/\(name).json")
        // After the shebang and the glance header, else at the top.
        var at = 0
        for (i, line) in lines.prefix(6).enumerated() where line.hasPrefix("#!") || line.range(of: #"^\s*(//|#)\s*glance:"#, options: .regularExpression) != nil {
            at = i + 1
        }
        lines.insert(contentsOf: add, at: at)
        return lines.joined(separator: "\n")
    }

    /// Writes an approved page into the widget folder with its history.
    /// Returns the widget's name.
    static func install(_ job: MakeJob, source: String, approvedBy: String, folder: URL) throws -> String {
        let fm = FileManager.default
        let (name, fileName, trust, manifest, attempt, cost) = job.read { ($0.plannedName, $0.widgetFileName, $0.trust, $0.manifest, $0.attempt, $0.costUSD) }
        guard let name, let fileName else { throw MakeError(409, "The page has no name yet.") }
        guard let trust, trust.sha256 == MakeTrust.sha256(source) else {
            throw MakeError(409, "The page changed after it was checked; it has to be checked again.")
        }
        let ext = (fileName as NSString).pathExtension
        try fm.createDirectory(at: folder.appendingPathComponent("made"), withIntermediateDirectories: true)
        let previous = made(name, in: folder)
        if job.request.refine == nil, previous != nil || taken(name, in: folder) {
            throw MakeError(409, "A page called \(name) appeared in the widget folder meanwhile. Discard this one and make it again.")
        }
        // A changed page may switch language; the old file goes.
        if let previous, previous.file.lastPathComponent != "\(name).\(ext)" { try? fm.removeItem(at: previous.file) }
        // The TypeScript helper, when the page uses it and the folder lacks it.
        if source.contains("./glance.ts") || source.contains("./glance.js") {
            let helper = folder.appendingPathComponent("glance.ts")
            if !fm.fileExists(atPath: helper.path) { try Data(MakeEmbedded.helper.utf8).write(to: helper) }
        }
        let file = folder.appendingPathComponent("\(name).\(ext)")
        let picture = job.directory.appendingPathComponent("final/neon.png")
        if fm.fileExists(atPath: picture.path) {
            let target = folder.appendingPathComponent("made/\(name).png")
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: picture, to: target)
        }
        let now = Date().timeIntervalSince1970.rounded()
        var entries = previous?.history["history"]?.array ?? []
        entries.append(.object([
            ("request", .string(job.request.prompt)), ("kind", .string(job.request.refine == nil ? "made" : "changed")),
            ("at", .number(now)), ("agent", .string(job.agent.rawValue)), ("model", job.model.map { .string($0) }),
            ("attempts", JSONValue(attempt)), ("seconds", .number(Date().timeIntervalSince(job.started).rounded())),
            ("costUSD", cost.map { .number(($0 * 10000).rounded() / 10000) }), ("approvedBy", .string(approvedBy)),
            ("origin", .string(job.request.origin)), ("sha256", .string(trust.sha256)),
        ]))
        let history: JSONValue = .object([
            ("name", .string(name)), ("file", .string(file.lastPathComponent)),
            ("title", manifest?["title"]), ("summary", manifest?["summary"]),
            ("agent", .string(job.agent.rawValue)), ("model", job.model.map { .string($0) }),
            ("created", previous?.history["created"] ?? .number(now)), ("updated", .number(now)),
            ("manifest", manifest), ("history", .array(entries)),
        ])
        try pretty(history).write(to: folder.appendingPathComponent("made/\(name).json"), options: .atomic)
        // The widget last, so the manager sees it with its history in place.
        try Data(source.utf8).write(to: file, options: .atomic)
        if ext == "sh" || ext == "py" { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        return name
    }

    /// A made page by name, or nil when there is no history for it or its
    /// widget file is gone.
    public static func made(_ name: String, in folder: URL) -> Made? {
        guard slug(name) == name, !name.isEmpty,
              let data = try? Data(contentsOf: folder.appendingPathComponent("made/\(name).json")),
              let history = try? JSONValue.parse(data) else { return nil }
        let recorded = history["file"]?.string.map { folder.appendingPathComponent(($0 as NSString).lastPathComponent) }
        let candidates = (recorded.map { [$0] } ?? []) + extensions.map { folder.appendingPathComponent("\(name).\($0)") }
        guard let file = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let source = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let requests = (history["history"]?.array ?? []).compactMap { $0["request"]?.string }
        let updated = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date(timeIntervalSince1970: history["updated"]?.double ?? 0)
        let manifest = history["manifest"].flatMap { $0.isNull ? nil : String(decoding: pretty($0), as: UTF8.self) }
        return Made(name: name, file: file, source: source, manifest: manifest, requests: requests, history: history, updated: updated)
    }

    /// Every made page in the folder, newest first.
    public static func list(in folder: URL) -> [Made] {
        let dir = folder.appendingPathComponent("made")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
        return names.compactMap { made($0, in: folder) }.sorted { $0.updated > $1.updated }
    }
}
