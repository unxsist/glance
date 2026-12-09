import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceScreens

/// The studio commands the desktop app (desktop/) uses for what the Mac app
/// does in process. Each one replies with data of its own:
///
/// - `api {method, path, query?, body?, body64?}`: one control API call
///   (`/v1/...`), answered as the HTTP API answers it, with the same token
///   and the same rules for where the caller is (Wi-Fi setup and making
///   pages only from this machine). The desktop app's web view does no
///   networking of its own; this is how it reaches the API. Only over the
///   socket: an HTTP client calls the API directly. Replies `{ok, status,
///   body}` (JSON) or `{ok, status, contentType, base64}`.
/// - `hookPlan {agent, remove?}`: the exact edit to the agent's settings,
///   `{changes: [{path, created, deleted, diff}], stamp}`; `hookApply
///   {agent, remove?, stamp?}` makes it (refused when the files changed
///   since the plan with that stamp).
/// - `widgetsInfo`: folder, runtimes, sandbox, examples; `widgetExamples`
///   copies the bundled examples into the widget folder; `widgetsRescan`.
/// - `picture {board, look: colour|holo, data}`: a picture (PNG or JPEG,
///   base64) on the board's canvas page, as the Mac app shows a dropped one.
/// - `mirrorFrame {data}`: the newest frame for the screen mirror page
///   (replies `{wanted}`: whether a board shows the page); `mirror {look?,
///   fps?}`. The state has `mirror`.
/// - `folders {widgets?, media?}`, `defaultPages {pages}`, `control {lan?,
///   port?}` (StudioApp.swift).
/// - `pair {url, code, name?}`: pairs another machine's OpenCode.
/// - `doctor`: the self-test, `{lines: [{level, area, text}]}`.
/// - `toolsInfo`, `toolsLink {folder}`: `glancectl` and `glanced` on PATH.
extension Studio {
    /// Commands that may take a while; the socket runs them off its read
    /// loop so touches keep flowing.
    static let slowOps: Set<String> = ["api", "picture", "hookPlan", "hookApply", "widgetExamples", "widgetsInfo",
                                       "widgetsRescan", "pair", "doctor", "toolsInfo", "toolsLink", "mirrorFrame"]

    /// Runs a desktop command; nil when `op` is not one. `remote` is the
    /// socket client's address, nil over plain HTTP.
    func performDesktop(_ op: String, _ json: StudioJSON, remote: String?) throws -> StudioJSON? {
        guard let engine else { return nil }
        switch op {
        case "api":
            guard let remote else { throw StudioError("api is for the studio socket; call the API directly") }
            return try api(json, remote: remote, engine: engine)
        case "hookPlan":
            let (installer, remove) = try hookInstaller(json)
            let changes = try planned(installer, remove: remove)
            return ok([("changes", .array(changes.map { c in
                .object([("path", .string(Studio.shownPath(c.path))), ("created", .bool(c.before == nil && !c.delete)),
                         ("deleted", .bool(c.delete)), ("diff", .string(HookInstaller.diff(c.before, c.after)))])
            })), ("stamp", .string(Studio.stamp(changes)))])
        case "hookApply":
            let (installer, remove) = try hookInstaller(json)
            let changes = try planned(installer, remove: remove)
            if let stamp = json["stamp"]?.string, stamp != Studio.stamp(changes) {
                throw StudioError("the settings changed since this preview; look at the change again")
            }
            do { try HookInstaller.apply(changes) } catch { throw StudioError("\(error)") }
            checkHooks()
            return ok([("changed", StudioJSON(changes.count))])
        case "widgetsInfo":
            return ok(widgetsInfo(engine))
        case "widgetExamples":
            if let refusal = Studio.widgetRefusal { throw StudioError(refusal) }
            guard let source = WidgetExampleCopier.source() else { throw StudioError("this build has no widget examples") }
            let result: WidgetExampleCopier.Result
            do { result = try WidgetExampleCopier.install(from: source, to: engine.widgetManager.folder) } catch {
                throw StudioError("cannot copy the examples: \(error)")
            }
            engine.widgetManager.scanNow()
            broadcastState(force: false)
            return ok([("installed", .array(result.installed.map { .string($0) })), ("skipped", .array(result.skipped.map { .string($0) }))])
        case "widgetsRescan":
            engine.widgetManager.scanNow()
            broadcastState(force: false)
            return ok([])
        case "picture":
            let id = try knownBoard(json, engine)
            guard let data = json["data"]?.string.flatMap({ Data(base64Encoded: $0) }) else { throw StudioError("data must be a base64 PNG or JPEG") }
            let look = json["look"]?.string ?? "colour"
            guard look == "colour" || look == "holo" else { throw StudioError("look is colour or holo") }
            try showPicture(data, board: id, holo: look == "holo", engine: engine)
            return ok([("board", .string(id))])
        case "mirrorFrame":
            guard let data = json["data"]?.string.flatMap({ Data(base64Encoded: $0) }), let image = Studio.decodePicture(data) else {
                throw StudioError("data must be a base64 PNG or JPEG")
            }
            let frame = image.width == Display.width && image.height == Display.height ? image : Studio.filled(image, Display.width, Display.height)
            engine.mirror.push(frame)
            return ok([("wanted", .bool(engine.mirrorWanted))])
        case "mirror":
            if let look = json["look"]?.string {
                guard let l = DesktopMirror.Look(rawValue: look) else { throw StudioError("look is holo or colour") }
                engine.mirror.look = l
            }
            if let fps = json["fps"]?.int {
                guard (1...10).contains(fps) else { throw StudioError("fps is 1 to 10") }
                engine.mirror.fps = fps
            }
            engine.redrawBoards(showing: DesktopMirror.pageID)
            broadcastState(force: false)
            return ok([])
        case "folders":
            try setFolders(json, engine)
            broadcastState(force: false)
            return ok([])
        case "defaultPages":
            guard let list = json["pages"]?.array?.compactMap(\.string), !list.isEmpty else { throw StudioError("pages must be a non-empty list") }
            let known = Set(engine.availablePages.map(\.id))
            if let bad = list.first(where: { !known.contains($0) }) { throw StudioError("unknown page \(bad)") }
            engine.updateConfiguration { $0.defaultPages = list }
            return ok([])
        case "pair":
            return try pair(json)
        case "doctor":
            let lines = EngineDoctor(engine: engine, studio: self).run()
            return ok([("lines", .array(lines.map { l in
                .object([("level", .string(l.level.rawValue)), ("area", .string(l.area)), ("text", .string(l.text))])
            }))])
        case "toolsInfo":
            return ok(CommandLineTools.info())
        case "toolsLink":
            guard let folder = json["folder"]?.string, !folder.isEmpty else { throw StudioError("missing folder") }
            do { try CommandLineTools.link(into: folder) } catch let e as StudioError { throw e } catch { throw StudioError("\(error)") }
            return ok(CommandLineTools.info())
        default:
            return nil
        }
    }

    private func ok(_ pairs: [(String, StudioJSON?)]) -> StudioJSON {
        .object([("ok", true)] + pairs)
    }

    private func knownBoard(_ json: StudioJSON, _ engine: GlanceEngine) throws -> String {
        guard let id = json["board"]?.string else { throw StudioError("missing board") }
        guard engine.board(id)?.identified == true else { throw StudioError("unknown board \(id)") }
        return id
    }

    // MARK: - API

    private func api(_ json: StudioJSON, remote: String, engine: GlanceEngine) throws -> StudioJSON {
        guard let method = json["method"]?.string?.uppercased(), ["GET", "POST", "PUT", "PATCH", "DELETE"].contains(method) else {
            throw StudioError("method is GET, POST, PUT, PATCH or DELETE")
        }
        guard let path = json["path"]?.string, path.hasPrefix("/v1/"), !path.hasPrefix("/v1/studio"), !path.contains("..") else {
            throw StudioError("path must be a /v1/ API path")
        }
        guard let token = engine.controlServerStatus.token else { throw StudioError("the control API is not running") }
        var query: [String: String] = [:]
        for (k, v) in json["query"]?.object ?? [:] {
            switch v {
            case .string(let s): query[k] = s
            case .null: continue
            case .number(let n): query[k] = n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
            case .bool(let b): query[k] = b ? "1" : "0"
            default: query[k] = v.serialized()
            }
        }
        var headers = ["authorization": "Bearer \(token)", "host": "127.0.0.1"]
        var body = Data()
        if let b64 = json["body64"]?.string {
            guard let data = Data(base64Encoded: b64) else { throw StudioError("body64 is not base64") }
            body = data
            headers["content-type"] = json["contentType"]?.string ?? "application/octet-stream"
        } else if let b = json["body"], b != .null {
            body = b.data
            headers["content-type"] = "application/json"
        }
        headers["content-length"] = String(body.count)
        // The socket client's own address: a phone on the LAN stays a phone
        // on the LAN, and gets what the API gives one.
        let request = HTTPRequest(method: method, path: path, query: query, headers: headers, body: body, remote: remote.isEmpty ? "0.0.0.0" : remote)
        guard let response = engine.controlResponse(request) else { throw StudioError("the control API is not running") }
        guard response.upgrade == nil else { throw StudioError("that path is not an API call") }
        let type = response.headers.first { $0.0.lowercased() == "content-type" }?.1 ?? ""
        var pairs: [(String, StudioJSON?)] = [("ok", .bool(response.status < 400)), ("status", StudioJSON(response.status))]
        if type.hasPrefix("application/json") || (type.isEmpty && response.body.first.map { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "[") } == true) {
            let parsed = (try? StudioJSON.parse(response.body)) ?? .string(String(decoding: response.body, as: UTF8.self))
            pairs.append(("body", parsed))
            if response.status >= 400 { pairs.append(("error", .string(parsed["error"]?.string ?? "HTTP \(response.status)"))) }
        } else {
            pairs.append(("contentType", .string(type)))
            pairs.append(("base64", .string(response.body.base64EncodedString())))
            if response.status >= 400 { pairs.append(("error", .string(String(decoding: response.body.prefix(400), as: UTF8.self)))) }
        }
        return .object(pairs)
    }

    // MARK: - Hooks

    private func hookInstaller(_ json: StudioJSON) throws -> (HookInstaller, Bool) {
        guard let name = json["agent"]?.string, let agent = HookInstaller.Agent(rawValue: name), agent != .opencode else {
            throw StudioError("agent is claude or codex")
        }
        let environment = StudioApp.hookEnvironment ?? ProcessInfo.processInfo.environment
        return (HookInstaller(agent: agent, executable: Studio.glancectl(), environment: environment), json["remove"]?.bool ?? false)
    }

    private func planned(_ installer: HookInstaller, remove: Bool) throws -> [HookInstaller.Change] {
        do { return try installer.plan(remove: remove).filter(\.changed) } catch { throw StudioError("\(error)") }
    }

    /// What a plan was made from, so an apply can tell the files changed.
    static func stamp(_ changes: [HookInstaller.Change]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for c in changes {
            for part in [c.path, c.before ?? "\u{0}", c.after, c.delete ? "d" : "k"] {
                for byte in part.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
                hash = (hash ^ 0xff) &* 0x100_0000_01b3
            }
        }
        return String(hash, radix: 16)
    }

    /// The home folder as `~`.
    static func shownPath(_ path: String, home given: String? = nil) -> String {
        let home = given ?? ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        guard !home.isEmpty, home != "/", path.hasPrefix(home + "/") || path.hasPrefix(home + "\\") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    // MARK: - Widgets

    /// Why this engine runs no widgets, or nil. Every engine runs them now
    /// (in its sandbox); the desktop app still shows the reason an engine
    /// gives, so it keeps working against one that refuses.
    static var widgetRefusal: String? { nil }

    private func widgetsInfo(_ engine: GlanceEngine) -> [(String, StudioJSON?)] {
        let finder = InterpreterFinder()
        // Every runtime Glance would use, found or not (path null), as the Mac app lists them.
        let runtimes: [StudioJSON] = (InterpreterFinder.javaScriptRuntimes + ["python3"]).map { name in
            .object([("name", .string(name)), ("path", finder.find(name).map { .string(Studio.shownPath($0.path)) } ?? .null)])
        }
        return [
            ("folder", .string(engine.widgetManager.folder.path)),
            ("runtimes", .array(runtimes)),
            ("runtime", StudioJSON(engine.configuration.widgetRuntime)),
            ("sandbox", .string(WidgetSandbox.detected.summary)),
            ("refusal", StudioJSON(Studio.widgetRefusal)),
            ("examples", .bool(WidgetExampleCopier.source() != nil)),
        ]
    }

    // MARK: - Pictures

    /// Shows a picture as the Mac app shows one dropped on a board: cropped
    /// to the screen, then in colour (a video frame, so it travels as JPEG
    /// where the board decodes it) or holo (posterised in the board's theme).
    private func showPicture(_ data: Data, board: String, holo: Bool, engine: GlanceEngine) throws {
        guard let image = Studio.decodePicture(data) else { throw StudioError("not a PNG or a baseline JPEG") }
        let screen = Studio.filled(image, Display.width, Display.height)
        _ = engine.control.handleMedia(HTTPRequest(method: "DELETE", path: "/v1/boards/\(board)/video"))
        if holo {
            let theme = GlanceConfig.theme(named: engine.board(board)?.settings.theme ?? engine.configuration.theme)
            let poster = Poster.holo(screen, theme: theme)
            do {
                _ = try engine.control.image(.object([("target", "canvas"), ("board", .string(board)), ("focus", true), ("fit", "cover"),
                                                      ("png", .string(PNG.encode(poster).base64EncodedString()))]))
            } catch let e as ControlError {
                throw StudioError(e.message)
            }
        } else {
            var bytes = [UInt8](repeating: 0, count: screen.width * screen.height * 4)
            for (i, p) in screen.pixels.enumerated() {
                bytes[i * 4] = UInt8(p >> 24 & 0xFF)
                bytes[i * 4 + 1] = UInt8(p >> 16 & 0xFF)
                bytes[i * 4 + 2] = UInt8(p >> 8 & 0xFF)
                bytes[i * 4 + 3] = 0xFF
            }
            let request = HTTPRequest(method: "POST", path: "/v1/boards/\(board)/video/frame",
                                      query: ["w": "\(screen.width)", "h": "\(screen.height)", "format": "rgba", "focus": "1"], body: Data(bytes))
            if let reply = engine.control.handleMedia(request), reply.status >= 300 {
                throw StudioError(String(decoding: reply.body, as: UTF8.self))
            }
        }
    }

    static func decodePicture(_ data: Data) -> Bitmap? {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return try? Bitmap(png: data) }
        if bytes.starts(with: [0xFF, 0xD8]) { return JPEGDecoder.decodeFile(bytes) }
        return nil
    }

    /// Scales to cover `width` x `height`, cropping the middle.
    static func filled(_ image: Bitmap, _ width: Int, _ height: Int) -> Bitmap {
        let scale = max(Double(width) / Double(image.width), Double(height) / Double(image.height))
        let cw = max(1, min(image.width, Int((Double(width) / scale).rounded())))
        let ch = max(1, min(image.height, Int((Double(height) / scale).rounded())))
        let crop = image.cropped(Rect((image.width - cw) / 2, (image.height - ch) / 2, cw, ch))
        return crop.width == width && crop.height == height ? crop : crop.scaled(width: width, height: height)
    }

    // MARK: - Settings

    private func setFolders(_ json: StudioJSON, _ engine: GlanceEngine) throws {
        func folder(_ key: String) throws -> String?? {
            guard let value = json[key] else { return .none }
            if value == .null { return .some(nil) }
            guard let path = value.string?.trimmingCharacters(in: .whitespaces) else { throw StudioError("\(key) is a folder path or null") }
            if path.isEmpty { return .some(nil) }
            // `~` by hand: Foundation on Windows leaves it as it is.
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let expanded = path == "~" ? home
                : (path.hasPrefix("~/") || path.hasPrefix("~\\")) ? home + "/" + path.dropFirst(2) : path
            // Windows: `C:\…` as people write it, `C:/…` as Foundation does, or a share.
            guard expanded.hasPrefix("/") || expanded.dropFirst().hasPrefix(":\\") || expanded.dropFirst().hasPrefix(":/")
                    || expanded.hasPrefix("\\\\") else {
                throw StudioError("\(key): give the whole path")
            }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), !isDir.boolValue {
                throw StudioError("\(path) is a file, not a folder")
            }
            return .some(path)
        }
        let widgets = try folder("widgets"), media = try folder("media")
        if case .some = widgets, Studio.widgetRefusal != nil { throw StudioError(Studio.widgetRefusal!) }
        engine.updateConfiguration { c in
            if case .some(let w) = widgets { c.widgetFolder = w }
            if case .some(let m) = media { c.mediaFolder = m }
        }
    }

    /// Paired hosts are written where the engine reads them
    /// (`CockpitConfig.standard()`); tests point it elsewhere.
    nonisolated(unsafe) static var cockpitConfig: CockpitConfig?

    private func pair(_ json: StudioJSON) throws -> StudioJSON {
        guard let url = json["url"]?.string?.trimmingCharacters(in: .whitespaces), !url.isEmpty else { throw StudioError("missing url") }
        guard let code = json["code"]?.string?.trimmingCharacters(in: .whitespaces), !code.isEmpty else { throw StudioError("missing code") }
        guard let base = URL(string: url), base.scheme == "http" || base.scheme == "https", base.host != nil else {
            throw StudioError("the address is like http://studio.local:4096")
        }
        let name = json["name"]?.string.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : String($0.prefix(40)) }
        let config = Studio.cockpitConfig ?? .standard()
        let box = PairBox()
        let done = DispatchSemaphore(value: 0)
        Task {
            do {
                let host = try await HostPairing.pair(url: url, code: code, name: name, config: config)
                box.set(.success(host.displayName))
            } catch {
                box.set(.failure(error))
            }
            done.signal()
        }
        guard done.wait(timeout: .now() + 20) == .success, let result = box.result else { throw StudioError("\(url) did not answer within 20 s") }
        switch result {
        case .success(let name):
            return ok([("host", .string(name)), ("file", .string(Studio.shownPath(config.hostsFile.path)))])
        case .failure(let error):
            throw StudioError("\(error)")
        }
    }

    /// `mirror` in the state.
    func mirrorState() -> StudioJSON {
        guard let engine else { return .null }
        let m = engine.mirror
        return .object([("look", .string(m.look.rawValue)), ("fps", StudioJSON(m.fps)), ("live", .bool(m.isLive)),
                        ("boards", .array(engine.boards.filter { $0.page == DesktopMirror.pageID }.map { .string($0.id) }))])
    }

    /// `folders` in the state: the config file and the folders it names.
    func foldersState() -> StudioJSON {
        guard let engine else { return .null }
        let c = engine.configuration
        return .object([("config", .string(engine.configURL.path)), ("widgets", .string(engine.widgetManager.folder.path)),
                        ("media", StudioJSON(c.mediaFolderURL?.path)), ("widgetsSet", .bool(c.widgetFolder != nil))])
    }
}

private final class PairBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var result: Result<String, Error>?
    func set(_ r: Result<String, Error>) { lock.lock(); result = r; lock.unlock() }
}

/// Copies the bundled widget examples into a widget folder, as the Mac app's
/// "Install examples" does: each example (its `../glance.ts` import pointed
/// at the copy beside it) and the `glance.ts` helper. Files already there
/// are left alone.
enum WidgetExampleCopier {
    struct Result {
        var installed: [String] = []
        var skipped: [String] = []
    }

    /// The folder with `glance.ts` and `examples/`: `$GLANCE_WIDGETS` (the
    /// desktop app bundles it), else `widgets/` beside or above the engine
    /// (a checkout).
    static func source(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let fm = FileManager.default
        func usable(_ url: URL) -> Bool { fm.fileExists(atPath: url.appendingPathComponent("examples").path) }
        if let dir = environment["GLANCE_WIDGETS"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir)
            return usable(url) ? url : nil
        }
        guard var dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() else { return nil }
        for _ in 0..<6 {
            for candidate in [dir.appendingPathComponent("widgets"), dir.appendingPathComponent("Widgets")] where usable(candidate) {
                return candidate
            }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }

    static func install(from source: URL, to folder: URL) throws -> Result {
        let fm = FileManager.default
        let examples = source.appendingPathComponent("examples")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var result = Result()
        let helper = source.appendingPathComponent("glance.ts")
        let helperTarget = folder.appendingPathComponent("glance.ts")
        if fm.fileExists(atPath: helper.path), !fm.fileExists(atPath: helperTarget.path) {
            try fm.copyItem(at: helper, to: helperTarget)
        }
        for name in try fm.contentsOfDirectory(atPath: examples.path).sorted() {
            let file = examples.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: file.path, isDirectory: &isDir), !isDir.boolValue, !name.hasPrefix(".") else { continue }
            let target = folder.appendingPathComponent(name)
            if fm.fileExists(atPath: target.path) {
                result.skipped.append(name)
                continue
            }
            let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\"../glance.ts\"", with: "\"./glance.ts\"")
            try text.write(to: target, atomically: true, encoding: .utf8)
            if let mode = (try? fm.attributesOfItem(atPath: file.path)[.posixPermissions]) as? NSNumber {
                try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
            }
            result.installed.append(name)
        }
        return result
    }
}
