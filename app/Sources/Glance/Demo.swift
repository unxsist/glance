import Foundation
import GlanceControl
import GlanceCore
import GlanceRuntime

/// Copies the bundled example widgets (`widgets/examples`) into a widget
/// folder. The examples import `../glance.ts`; in the user's folder the
/// helper sits next to them instead, so the import is rewritten.
enum WidgetExamples {
    struct Result {
        var installed: [String] = []
        var skipped: [String] = []
    }

    static func install(to folder: URL, overwrite: Bool = false) throws -> Result {
        guard let examples = AppPaths.widgetExamples else { throw CocoaError(.fileNoSuchFile) }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var result = Result()
        if let helper = AppPaths.widgetHelper {
            let target = folder.appendingPathComponent("glance.ts")
            if overwrite || !fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: target)
                try fm.copyItem(at: helper, to: target)
            }
        }
        for name in try fm.contentsOfDirectory(atPath: examples.path).sorted() {
            let source = examples.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: source.path, isDirectory: &isDir), !isDir.boolValue, !name.hasPrefix(".") else { continue }
            let target = folder.appendingPathComponent(name)
            if fm.fileExists(atPath: target.path), !overwrite {
                result.skipped.append(name)
                continue
            }
            var text = try String(contentsOf: source, encoding: .utf8)
            text = text.replacingOccurrences(of: "\"../glance.ts\"", with: "\"./glance.ts\"")
            try? fm.removeItem(at: target)
            try text.write(to: target, atomically: true, encoding: .utf8)
            let mode = (try? fm.attributesOfItem(atPath: source.path)[.posixPermissions]) as? NSNumber
            if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path) }
            result.installed.append(name)
        }
        return result
    }
}

/// `--demo`: what a new user would see after a week, without hardware or
/// agents. Sample agents, two virtual boards on different pages and themes,
/// a few agent cards, and the example widgets.
enum Demo {
    static func widgetFolder(in dir: URL) -> URL {
        let folder = dir.appendingPathComponent("widgets")
        _ = try? WidgetExamples.install(to: folder)
        return folder
    }

    static func prepare(_ engine: GlanceEngine) {
        var ids = engine.boards.filter { $0.kind == .virtual }.map(\.id)
        if ids.isEmpty {
            ids.append(engine.addVirtualBoard(name: "Desk"))
            ids.append(engine.addVirtualBoard(name: "Shelf"))
        }
        if ids.count > 1 {
            engine.setTheme(ids[1], "amber")
            engine.setPages(ids[1], ["clock", "radar", "pulse", "burn", "vitals", "matrix", ScreenMirror.pageID])
        }
        let boards = ids
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
            for (i, id) in boards.enumerated() { engine.showPage(id, page: i == 0 ? "cockpit" : "clock") }
            postCards(engine, board: boards.first)
        }
    }

    /// A few cards through the real control API, as an agent would.
    private static func postCards(_ engine: GlanceEngine, board: String?) {
        let status = engine.controlServerStatus
        guard status.running, let url = status.url.flatMap(URL.init(string:)), let port = url.port, let token = status.token else { return }
        let client = ControlClient(host: "127.0.0.1", port: UInt16(port), token: token, timeout: 3)
        func post(_ path: String, _ fields: [String: JSONValue]) {
            var body = fields
            if let board { body["board"] = .string(board) }
            do { _ = try client.call("POST", path, .object(body)) } catch { LogFile.shared.write("demo: \(path): \(error)") }
        }
        post("/v1/notify", [
            "title": .string("Deploy finished"), "body": .string("api-gateway v2.14 is live on prod-eu."),
            "tone": .string("ok"), "source": .string("ci"),
        ])
        post("/v1/progress", [
            "id": .string("migration"), "title": .string("Backfill orders"), "value": .number(0.62),
            "detail": .string("1.24M of 2M rows"),
        ])
    }
}
