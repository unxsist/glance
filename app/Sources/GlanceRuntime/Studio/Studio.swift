import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceScreens
import GlanceSerial

typealias StudioJSON = GlanceControl.JSONValue

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

/// The web studio: a browser UI for the engine, served by the control
/// server (see docs/web-studio.md).
///
/// - `GET /studio/` and its scripts, styles, fonts and art are public: they
///   hold no data, only what is needed to show the token prompt.
/// - `GET /studio/socket` is a WebSocket. Its first message must carry the
///   token; after that it streams state (JSON text) and frames (binary PNG,
///   only when a board's picture changed, as a crop when that is smaller)
///   and takes commands. The browser acknowledges each frame; at most
///   `StudioClient.maxInflight` are unacknowledged, so a slow client gets
///   the newest frame instead of a backlog.
/// - `GET /v1/studio/state` and `POST /v1/studio/command` are the same state
///   and commands over plain HTTP with the bearer token.
final class Studio: @unchecked Sendable {
    weak var engine: GlanceEngine?
    private let queue = DispatchQueue(label: "glance.studio")
    private var observation: EngineObservation?

    private let lock = NSLock()
    private var clients: [ObjectIdentifier: StudioClient] = [:]
    private var lastState: String?

    private let frameLock = NSLock()
    private var frameEntries: [String: StudioFrame] = [:]

    private let artLock = NSLock()
    private var artCache: [String: Data] = [:]

    /// The desktop app's part of the API (StudioApp.swift).
    let app = StudioApp()

    init(engine: GlanceEngine) {
        self.engine = engine
    }

    func start() {
        guard let engine, observation == nil else { return }
        observation = engine.observe(on: queue) { [weak self] changes in self?.engineChanged(changes) }
    }

    func stop() {
        observation?.cancel()
        observation = nil
        lock.lock()
        let all = Array(clients.values)
        clients.removeAll()
        lock.unlock()
        for c in all { c.socket.close(code: 1001, reason: "engine stopped") }
    }

    var clientCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return clients.count
    }

    // MARK: - Engine changes

    private func engineChanged(_ changes: Set<EngineChange>) {
        lock.lock()
        let targets = Array(clients.values)
        lock.unlock()
        guard !targets.isEmpty else { return }
        var boards: [String] = []
        var other = false
        for change in changes {
            if case .frame(let id) = change { boards.append(id) } else { other = true }
        }
        if !boards.isEmpty {
            for c in targets { c.markDirty(boards) }
        }
        if other { broadcastState(force: false) }
    }

    /// Sends the state to every client if it changed (or always with `force`).
    func broadcastState(force: Bool) {
        let text = stateMessage()
        lock.lock()
        let changed = force || text != lastState
        lastState = text
        let targets = Array(clients.values)
        lock.unlock()
        guard changed else { return }
        for c in targets { c.setState(text) }
    }

    private func stateMessage() -> String {
        StudioJSON.object([("type", "state"), ("state", state())]).serialized()
    }

    // MARK: - Routes

    /// Studio routes; nil for anything else (the control API handles it).
    func route(_ request: HTTPRequest, authorized: Bool) -> HTTPResponse? {
        let path = request.path
        if request.method == "GET" || request.method == "HEAD" {
            if path == "/" || path == "/studio" { return redirect("/studio/") }
            if path == "/studio/" || path == "/studio/index.html" { return page(StudioWeb.html, "text/html; charset=utf-8", request) }
            if path == "/studio/app.js" { return page(StudioWeb.js, "text/javascript; charset=utf-8", request) }
            if path == "/studio/app.css" { return page(StudioWeb.css, "text/css; charset=utf-8", request) }
            if path == "/studio/socket" { return socket(request) }
            if path.hasPrefix("/studio/") { return asset(String(path.dropFirst("/studio/".count)), request) }
        }
        guard path.hasPrefix("/v1/studio/") else { return nil }
        guard authorized else {
            var r = HTTPResponse.error(401, "missing or wrong bearer token")
            r.headers.append(("WWW-Authenticate", "Bearer realm=\"glance\""))
            return r
        }
        switch (request.method, path) {
        case ("GET", "/v1/studio/state"):
            return .json(state())
        case ("POST", "/v1/studio/command"):
            guard let json = try? StudioJSON.parse(request.body) else { return .error(400, "body must be a JSON command") }
            let reply = perform(json)
            return .json(reply, status: reply["ok"]?.bool == true ? 200 : 400)
        default:
            return .error(404, "unknown studio path \(path)")
        }
    }

    private func redirect(_ to: String) -> HTTPResponse {
        HTTPResponse(status: 302, headers: [("Location", to), ("Cache-Control", "no-store")])
    }

    /// Headers on every studio page: nothing from elsewhere may load, the
    /// page may not be framed (clickjacking the ALLOW button), and the token
    /// never leaks through a Referer.
    private func securityHeaders(_ request: HTTPRequest) -> [(String, String)] {
        let host = request.headers["host"].map { $0.filter { !$0.isWhitespace && $0 != ";" && $0 != "'" } } ?? ""
        let connect = host.isEmpty ? "'self'" : "'self' ws://\(host) wss://\(host)"
        return [
            ("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; media-src blob:; font-src 'self'; connect-src \(connect); manifest-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"),
            ("X-Frame-Options", "DENY"),
            ("X-Content-Type-Options", "nosniff"),
            ("Referrer-Policy", "no-referrer"),
            ("Cross-Origin-Opener-Policy", "same-origin"),
            ("Cross-Origin-Resource-Policy", "same-origin"),
        ]
    }

    private func page(_ text: String, _ type: String, _ request: HTTPRequest) -> HTTPResponse {
        HTTPResponse(status: 200, headers: [("Content-Type", type), ("Cache-Control", "no-cache")] + securityHeaders(request), body: Data(text.utf8))
    }

    private func asset(_ path: String, _ request: HTTPRequest) -> HTTPResponse {
        let cache = [("Cache-Control", "public, max-age=86400")] + securityHeaders(request)
        if path.hasPrefix("art/") || path.hasPrefix("asset/") {
            guard let png = art(path, query: request.query) else { return .error(404, "no art \(path)") }
            return HTTPResponse(status: 200, headers: [("Content-Type", "image/png")] + cache, body: png)
        }
        guard let file = StudioEmbedded.file(path), let data = embedded(path, file.base64) else {
            return .error(404, "no studio file \(path)")
        }
        return HTTPResponse(status: 200, headers: [("Content-Type", file.type)] + cache, body: data)
    }

    private var decoded: [String: Data] = [:]

    private func embedded(_ path: String, _ base64: String) -> Data? {
        artLock.lock()
        defer { artLock.unlock() }
        if let d = decoded[path] { return d }
        let d = Data(base64Encoded: base64, options: .ignoreUnknownCharacters)
        decoded[path] = d
        return d
    }

    /// Painted art re-coloured for a theme, as the boards do it:
    /// `art/<name>.png` (embedded hi-res greyscale) or `asset/<name>.png`
    /// (the board assets: icons, portraits), with `theme`, `tone` (a theme
    /// role, or `none` for the raw image) and `ramp` (`neon` or `glyph`).
    private func art(_ path: String, query: [String: String]) -> Data? {
        let theme = GlanceConfig.theme(named: query["theme"] ?? engine?.configuration.theme)
        let tone = query["tone"] ?? "accent"
        let rampKind = query["ramp"] ?? "neon"
        // These URLs need no token (an <img> on any web page can request
        // them), so only known values may make a cache entry; otherwise
        // made-up query strings grow the cache without bound.
        guard tone == "none" || Studio.color(tone, theme) != nil, rampKind == "neon" || rampKind == "glyph" else { return nil }
        let key = "\(path)|\(theme.name)|\(tone)|\(rampKind)"
        artLock.lock()
        if let hit = artCache[key] {
            artLock.unlock()
            return hit
        }
        artLock.unlock()
        guard path.hasSuffix(".png") else { return nil }
        let name = String(path.dropLast(4))
        let source: Bitmap
        if name.hasPrefix("art/") {
            guard let file = StudioEmbedded.file(name + ".png"), let data = embedded(name + ".png", file.base64),
                  let bitmap = try? Bitmap(png: data) else { return nil }
            source = bitmap
        } else {
            let assetName = String(name.dropFirst("asset/".count))
            guard assetName.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), Assets.shared.hasImage(assetName) else { return nil }
            source = Assets.shared.image(assetName)
        }
        var out = source
        if tone != "none", let color = Studio.color(tone, theme) {
            out = source.colorized(rampKind == "glyph" ? Ramp.glyph(color, theme: theme) : Ramp.neon(color, theme: theme))
        }
        let png = PNG.encode(out)
        artLock.lock()
        artCache[key] = png
        artLock.unlock()
        return png
    }

    static func color(_ role: String, _ theme: Theme) -> Color? {
        switch role {
        case "accent": return theme.accent
        case "accent2": return theme.accent2
        case "ok": return theme.ok
        case "warn": return theme.warn
        case "danger": return theme.danger
        case "dim": return theme.textDim
        case "text": return theme.text
        case "edge": return theme.edge
        case "panel": return theme.panel
        default: return nil
        }
    }

    // MARK: - WebSocket

    private func socket(_ request: HTTPRequest) -> HTTPResponse {
        // A page on another site may open a WebSocket to localhost (browsers
        // do not apply CORS to it). The token stops it anyway; refusing a
        // foreign Origin stops it before it can even try.
        if let origin = request.headers["origin"], !Studio.sameOrigin(origin, host: request.headers["host"]) {
            return .error(403, "cross-origin WebSocket refused")
        }
        switch WebSocket.handshake(request) {
        case .reject(let response):
            return response
        case .accept(var response):
            response.upgrade = { [weak self] connection in self?.serve(connection) }
            return response
        }
    }

    static func sameOrigin(_ origin: String, host: String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        for scheme in ["http://", "https://"] where origin.lowercased().hasPrefix(scheme) {
            return origin.dropFirst(scheme.count).lowercased() == host.lowercased()
        }
        return false
    }

    private func serve(_ connection: HTTPConnection) {
        let socket = WebSocket(connection: connection)
        guard let engine else { socket.close(code: 1011); return }
        guard case .message(.text(let text)) = socket.receive(timeout: 10),
              let json = try? StudioJSON.parse(text), json["op"]?.string == "auth",
              let given = json["token"]?.string,
              let token = engine.controlServerStatus.token,
              ControlServer.constantTimeEqual(given, token) else {
            socket.send(text: #"{"type":"auth","ok":false,"error":"wrong or missing token"}"#)
            socket.close(code: 4401, reason: "unauthorized")
            return
        }
        let client = StudioClient(studio: self, socket: socket, remote: connection.remote)
        lock.lock()
        clients[ObjectIdentifier(client)] = client
        lock.unlock()
        client.enqueue(StudioJSON.object([("type", "auth"), ("ok", true), ("hello", hello())]).serialized())
        client.setState(stateMessage())
        client.markDirty(engine.boards.map(\.id))

        var lastHeard = Date()
        loop: while true {
            switch socket.receive(timeout: 15) {
            case .message(.text(let text)):
                lastHeard = Date()
                guard let json = try? StudioJSON.parse(text) else {
                    client.enqueue(#"{"type":"reply","ok":false,"error":"not JSON"}"#)
                    continue
                }
                handle(json, from: client)
            case .message(.binary):
                lastHeard = Date()
            case .timeout:
                // The page pings every 10 s; a phone that went to sleep is dropped.
                if Date().timeIntervalSince(lastHeard) > 45 { socket.close(code: 1001, reason: "idle"); break loop }
            case .closed:
                break loop
            }
        }
        lock.lock()
        clients[ObjectIdentifier(client)] = nil
        lock.unlock()
    }

    private func handle(_ json: StudioJSON, from client: StudioClient) {
        switch json["op"]?.string {
        case "ack":
            client.acknowledged()
        case "ping":
            client.enqueue(#"{"type":"pong"}"#)
        case "resync":
            if let board = json["board"]?.string { client.resync(board) }
        case let op? where Studio.slowOps.contains(op):
            // API calls, pictures and the self-test can take a while; the
            // reply carries the id, so it may come after later ones.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                self.reply(self.perform(json, remote: client.remote), to: json, client)
            }
        default:
            reply(perform(json, remote: client.remote), to: json, client)
        }
    }

    private func reply(_ result: StudioJSON, to json: StudioJSON, _ client: StudioClient) {
        var reply = result
        if case .object(var o) = reply {
            o["type"] = "reply"
            if let id = json["id"] { o["id"] = id }
            reply = .object(o)
        }
        // Moves come at pointer rate; only failures are worth an answer.
        if json["op"]?.string == "touch", reply["ok"]?.bool == true, json["id"] == nil { return }
        client.enqueue(reply.serialized())
    }

    // MARK: - Frames

    /// The newest frame of a board as a versioned entry. A render that
    /// produced the same pixels keeps the old version, so nothing is sent.
    func frame(_ boardID: String) -> StudioFrame? {
        guard let bitmap = engine?.frame(of: boardID) else { return nil }
        frameLock.lock()
        defer { frameLock.unlock() }
        let old = frameEntries[boardID]
        if let old {
            if old.source === bitmap { return old }
            if old.bitmap.width == bitmap.width, old.bitmap.height == bitmap.height, old.bitmap.pixels == bitmap.pixels {
                old.source = bitmap
                return old
            }
        }
        let entry = StudioFrame(board: boardID, version: (old?.version ?? 0) + 1, bitmap: bitmap, previous: old?.bitmap)
        frameEntries[boardID] = entry
        return entry
    }

    // MARK: - State

    /// Things that do not change while the engine runs.
    func hello() -> StudioJSON {
        let b = StudioEmbedded.bezel
        return .object([
            ("version", .string(Studio.version)),
            ("display", .object([("width", StudioJSON(Display.width)), ("height", StudioJSON(Display.height))])),
            ("bezel", .object([("width", StudioJSON(b.width)), ("height", StudioJSON(b.height)), ("x", StudioJSON(b.screenX)),
                               ("y", StudioJSON(b.screenY)), ("w", StudioJSON(b.screenWidth)), ("h", StudioJSON(b.screenHeight))])),
            ("themes", .array(Theme.all.map { t in
                func hex(_ c: Color) -> StudioJSON { .string(String(format: "#%02x%02x%02x", c.r, c.g, c.b)) }
                return .object([("id", .string(t.name.lowercased())), ("name", .string(t.name)), ("background", hex(t.background)),
                                ("panel", hex(t.panel)), ("edge", hex(t.edge)), ("text", hex(t.text)), ("dim", hex(t.textDim)),
                                ("accent", hex(t.accent)), ("accent2", hex(t.accent2)), ("ok", hex(t.ok)), ("warn", hex(t.warn)),
                                ("danger", hex(t.danger))])
            })),
            ("gestures", .object([("swipe", StudioJSON(GestureRecognizer.swipeDistance)), ("longPress", .number(GestureRecognizer.longPressTime))])),
        ])
    }

    /// The VERSION file at build time is not available here; the protocol
    /// version is what matters to a client.
    static let version = "1"

    func state() -> StudioJSON {
        guard let engine else { return .null }
        let config = engine.configuration
        let boards = engine.boards
        let control = engine.controlServerStatus
        let cockpit = engine.cockpit.state
        let summary = engine.cockpitSummary
        let now = engine.cockpit.now

        func page(_ p: PageInfo) -> StudioJSON {
            let source: String
            switch p.source {
            case .catalog: source = "catalog"
            case .agent: source = "agent"
            case .widget: source = "widget"
            }
            return .object([("id", .string(p.id)), ("name", .string(p.name)), ("summary", .string(p.summary)), ("source", .string(source))])
        }

        let boardList: [StudioJSON] = boards.map { b in
            var kind = "virtual", path: String?
            if case .serial(let p) = b.kind { kind = "serial"; path = p }
            // `kind` keeps its two values for older clients; this says how the board is attached.
            var transport = "virtual", address: String?
            switch b.kind {
            case .serial: transport = "usb"
            case .wireless(let a): transport = "wifi"; address = a
            case .virtual: break
            }
            var status = "connecting", error: String?
            switch b.status {
            case .connecting: status = "connecting"
            case .live: status = "live"
            case .unplugged: status = "unplugged"
            case .flashing: status = "flashing"
            case .failed(let m): status = "failed"; error = m
            }
            let s = b.settings
            return .object([
                ("id", .string(b.id)), ("name", .string(b.name)), ("kind", .string(kind)), ("path", StudioJSON(path)),
                ("transport", .string(transport)), ("address", StudioJSON(address)),
                ("status", .string(status)), ("statusLabel", .string(b.status.label)), ("error", StudioJSON(error)),
                ("page", StudioJSON(b.page)), ("pages", .array(b.pages.map(page))),
                ("customPages", .bool(s.pages != nil)), ("theme", StudioJSON(s.theme)), ("themeName", .string(b.themeName)),
                ("brightness", .number(s.brightness)), ("flipped", .bool(s.flipped ?? false)), ("autoDim", .bool(s.autoDim)),
                ("nightDim", .bool(s.nightDim)), ("attentionLED", .bool(s.attentionLED)), ("awayDim", .bool(s.awayDim)), ("backlight", StudioJSON(b.backlight)), ("light", b.light.map { StudioJSON($0) }),
                ("attention", StudioJSON(b.attention)), ("identified", .bool(b.identified)),
                ("firmware", b.firmware.map { f in
                    .object([("version", .string(f.version)), ("panel", .string(f.panel)), ("touch", .string(f.touch)), ("uid", .string(f.uid)),
                             ("model", .string(f.boardModel?.model ?? f.board)), ("modelId", StudioJSON(f.boardModel?.slug)), ("screen", StudioJSON(f.boardModel?.screenSize))])
                }),
                ("link", .object([("fps", .number((b.link.framesPerSecond * 10).rounded() / 10)), ("bps", .number(b.link.bytesPerSecond.rounded())),
                                  ("frames", StudioJSON(b.link.framesSent)), ("bytes", StudioJSON(b.link.bytesSent)),
                                  ("timeouts", StudioJSON(b.link.timeouts)), ("errors", StudioJSON(b.link.receiveErrors + b.link.boardErrors))])),
            ])
        }

        let sessions: [StudioJSON] = cockpit.rootSessions.prefix(40).map { root in
            let s = cockpit.rollup(root)
            let waiting: [StudioJSON] = s.permissions.map { Studio.waitingJSON($0, now: now) }
                + s.questions.map { Studio.waitingJSON($0, now: now) }
            let children = cockpit.children(of: root.ref).count
            return .object([
                ("host", .string(s.host)), ("id", .string(s.ref.id)), ("title", .string(s.displayTitle)),
                ("project", .string(s.projectName)), ("agent", StudioJSON(s.agent)), ("kind", .string(s.kind.rawValue)),
                ("kindName", .string(s.kind.displayName)), ("status", .string(s.status.rawValue)),
                ("statusLabel", .string(s.status.label)), ("activity", .string(s.activityLine)),
                ("cost", .number((s.cost * 100).rounded() / 100)), ("avatar", StudioJSON(HUD.avatarIndex(for: s.ref.description) + 1)),
                ("run", s.runDuration(at: now).map { .number($0.rounded()) }), ("waiting", .array(waiting)),
                ("children", StudioJSON(children)),
                ("hostName", StudioJSON(cockpit.host(s.host)?.name)), ("machine", StudioJSON(s.machine)),
            ])
        }

        let widgets: [StudioJSON] = engine.widgets.map { w in
            var state = "running", message: String?, at: Date?
            switch w.state {
            case .starting: state = "starting"
            case .running: state = "running"
            case .waiting(let next): state = "waiting"; at = next
            case .failed(let m, let retry): state = "failed"; message = m; at = retry
            }
            return .object([("id", .string(w.id)), ("name", .string(w.name)), ("title", .string(w.title)), ("path", .string(w.path)),
                            ("state", .string(state)), ("message", StudioJSON(message)),
                            ("in", at.map { .number(max(0, $0.timeIntervalSinceNow).rounded()) }),
                            ("frames", StudioJSON(w.frames)), ("runs", StudioJSON(w.runs)),
                            ("stderr", .array(w.lastStderr.suffix(6).map { .string($0) }))])
        }

        let ports: [StudioJSON] = engine.serialPorts.map { d in
            .object([("path", .string(d.path)), ("bridge", .string(d.bridge.displayName)), ("usb", StudioJSON(d.usb?.vidPid)),
                     ("product", StudioJSON(d.usb?.product)), ("likely", .bool(d.isLikelyBoard))])
        }

        return .object([
            ("theme", .string(config.theme)),
            ("boards", .array(boardList)),
            ("wall", engine.wall.map(WallRoutes.json) ?? .null),
            ("pages", .array(engine.availablePages.map(page))),
            ("defaultPages", .array((config.defaultPages ?? ScreenCatalog.defaultPageIDs).map { .string($0) })),
            ("cockpit", .object([
                ("sessions", StudioJSON(summary.sessions)), ("running", StudioJSON(summary.running)),
                ("attention", StudioJSON(summary.attention)), ("agentQuestions", StudioJSON(summary.agentQuestions)),
                ("costPerHour", .number((summary.costPerHour * 100).rounded() / 100)),
                ("hosts", .array(cockpit.hosts.map { h in
                    .object([("id", .string(h.id)), ("name", .string(h.name)), ("connection", .string(h.connection.label)),
                             ("live", .bool(h.connection.isLive)), ("detail", StudioJSON(h.connection.detail)), ("url", StudioJSON(h.url))])
                })),
                ("list", .array(sessions)),
                ("reporting", reportingState()),
            ])),
            ("widgets", .array(widgets)),
            ("ports", .array(ports)),
            ("serial", .bool(engine.options.serial)),
            ("control", .object([("running", .bool(control.running)), ("url", StudioJSON(control.url)), ("error", StudioJSON(control.error)),
                                 ("lan", .bool(config.control.lan)), ("port", StudioJSON(Int(config.control.port))),
                                 ("addresses", .array(engine.studioURLs(token: false).map { .string($0.absoluteString) }))])),
            ("night", .object([("start", StudioJSON(config.night.start)), ("end", StudioJSON(config.night.end)), ("level", .number(config.night.level))])),
        ] + appState())
    }

    // MARK: - Commands

    /// Runs one command: `{"op": ..., "board": id, ...}`. Replies
    /// `{"ok": true, ...}` or `{"ok": false, "error": ...}`. `remote` is the
    /// socket client's address; nil over plain HTTP.
    func perform(_ json: StudioJSON, remote: String? = nil) -> StudioJSON {
        guard let engine else { return Studio.failure("engine stopped") }
        guard let op = json["op"]?.string else { return Studio.failure("missing op") }
        let themeIDs = Theme.all.map { $0.name.lowercased() }

        func board() throws -> String {
            guard let id = json["board"]?.string else { throw StudioError("missing board") }
            guard engine.board(id)?.identified == true else { throw StudioError("unknown board \(id)") }
            return id
        }
        func point() throws -> Point {
            guard let x = json["x"]?.double, let y = json["y"]?.double, x.isFinite, y.isFinite else { throw StudioError("missing x or y") }
            return Point(Int(max(0, min(Double(Display.width - 1), x.rounded()))), Int(max(0, min(Double(Display.height - 1), y.rounded()))))
        }
        func flag() throws -> Bool {
            guard let on = json["on"]?.bool else { throw StudioError("missing on") }
            return on
        }

        do {
            switch op {
            case "touch":
                let id = try board()
                let phase: TouchEvent.Phase
                switch json["phase"]?.string {
                case "down": phase = .down
                case "move": phase = .move
                case "up": phase = .up
                default: throw StudioError("phase must be down, move or up")
                }
                engine.touch(id, phase, at: try point())
            case "tap":
                engine.tap(try board(), at: try point())
            case "swipe":
                let id = try board()
                guard let d = json["direction"]?.string, let dir = Direction(name: d) else { throw StudioError("direction must be left, right, up or down") }
                engine.swipe(id, dir)
            case "button":
                engine.pressButton(try board(), long: json["long"]?.bool ?? false)
            case "page":
                let id = try board()
                guard let page = json["page"]?.string else { throw StudioError("missing page") }
                guard engine.showPage(id, page: page) else { throw StudioError("board has no page \(page)") }
            case "attention":
                guard engine.openAttention(try board()) else { throw StudioError("nothing needs you") }
            case "session":
                let id = try board()
                guard let host = json["host"]?.string, let session = json["session"]?.string else { throw StudioError("missing host or session") }
                guard engine.showSession(id, host: host, session: session) else { throw StudioError("no cockpit page or no such session") }
            case "permission":
                try answerPermission(json, engine: engine)
            case "rename":
                let id = try board()
                guard let name = json["name"]?.string else { throw StudioError("missing name") }
                engine.rename(id, to: String(name.prefix(40)))
            case "pages":
                let id = try board()
                guard let list = json["pages"]?.array?.compactMap(\.string), !list.isEmpty else { throw StudioError("pages must be a non-empty list") }
                let known = Set(engine.availablePages.map(\.id))
                if let bad = list.first(where: { !known.contains($0) }) { throw StudioError("unknown page \(bad)") }
                engine.setPages(id, list)
            case "resetPages":
                engine.resetPages(try board())
            case "theme":
                let id = try board()
                let theme = json["theme"]?.string
                if let theme, !themeIDs.contains(theme) { throw StudioError("theme must be one of \(themeIDs.joined(separator: ", ")) or null") }
                engine.setTheme(id, theme)
            case "globalTheme":
                guard let theme = json["theme"]?.string, themeIDs.contains(theme) else { throw StudioError("theme must be one of \(themeIDs.joined(separator: ", "))") }
                engine.updateConfiguration { $0.theme = theme }
            case "brightness":
                let id = try board()
                guard let v = json["value"]?.double, v.isFinite else { throw StudioError("missing value") }
                engine.setBrightness(id, max(0, min(1, v)))
            case "flipped":
                engine.setFlipped(try board(), try flag())
            case "autoDim":
                engine.setAutoDim(try board(), try flag())
            case "nightDim":
                engine.setNightDim(try board(), try flag())
            case "attentionLED":
                engine.setAttentionLED(try board(), try flag())
            case "awayDim":
                engine.setAwayDim(try board(), try flag())
            case "addBoard":
                let name = json["name"]?.string.map { String($0.prefix(40)) }
                let id = engine.addVirtualBoard(name: name?.isEmpty == true ? nil : name)
                return .object([("ok", true), ("board", .string(id))])
            case "removeBoard":
                let id = try board()
                guard engine.board(id)?.kind == .virtual else { throw StudioError("only virtual boards can be removed") }
                engine.removeVirtualBoard(id)
            default:
                if let reply = try performDesktop(op, json, remote: remote) { return reply }
                guard try performDeck(op, json) || performHooks(op, json) || performFlash(op, json) || performSettings(op, json) else {
                    throw StudioError("unknown op \(op)")
                }
            }
            return .object([("ok", true)])
        } catch let e as StudioError {
            return Studio.failure(e.message)
        } catch {
            return Studio.failure("\(error)")
        }
    }

    static func failure(_ message: String) -> StudioJSON { .object([("ok", false), ("error", .string(message))]) }
}

struct StudioError: Error {
    var message: String
    init(_ message: String) { self.message = message }
}

extension Direction {
    init?(name: String) {
        switch name {
        case "left": self = .left
        case "right": self = .right
        case "up": self = .up
        case "down": self = .down
        default: return nil
        }
    }
}

/// One board frame at one version, with its PNG encodings made on demand
/// and shared by every client.
final class StudioFrame: @unchecked Sendable {
    let board: String
    let version: Int
    let bitmap: Bitmap
    /// The engine bitmap last seen with these pixels (identity check).
    var source: Bitmap
    private let previous: Bitmap?
    private let lock = NSLock()
    private var full: [UInt8]?
    private var delta: [UInt8]??

    init(board: String, version: Int, bitmap: Bitmap, previous: Bitmap?) {
        self.board = board
        self.version = version
        self.bitmap = bitmap
        self.source = bitmap
        self.previous = previous
    }

    /// The binary message for a client that has version `have`: a crop of
    /// what changed when it has the previous version and that is smaller,
    /// else the whole frame.
    ///
    /// Layout: `0x01`, id length, id (ASCII), version (u32), base version
    /// (u32, 0 for a whole frame), x, y, w, h (u16 each, big-endian), PNG.
    func message(have: Int?) -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        if have == version - 1, let previous {
            if delta == nil { delta = .some(makeDelta(previous)) }
            if let d = delta!, !d.isEmpty { return d }
        }
        if full == nil {
            full = header(base: 0, Rect(0, 0, bitmap.width, bitmap.height)) + [UInt8](PNG.encode(bitmap, compression: .fast))
        }
        return full!
    }

    private func makeDelta(_ previous: Bitmap) -> [UInt8]? {
        guard let r = StudioFrame.changedRect(previous, bitmap), r.w * r.h * 2 < bitmap.width * bitmap.height else { return nil }
        return header(base: version - 1, r) + [UInt8](PNG.encode(bitmap.cropped(r), compression: .fast))
    }

    private func header(base: Int, _ r: Rect) -> [UInt8] {
        let id = Array(board.utf8.prefix(255))
        var h: [UInt8] = [1, UInt8(id.count)] + id
        for v in [UInt32(truncatingIfNeeded: version), UInt32(truncatingIfNeeded: base)] {
            h += [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        for v in [r.x, r.y, r.w, r.h] { h += [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        return h
    }

    /// The bounding box of the pixels that differ; nil when none do or
    /// the sizes differ.
    static func changedRect(_ a: Bitmap, _ b: Bitmap) -> Rect? {
        guard a.width == b.width, a.height == b.height else { return nil }
        let w = a.width, h = a.height
        var minX = w, maxX = -1, minY = h, maxY = -1
        a.pixels.withUnsafeBufferPointer { pa in
            b.pixels.withUnsafeBufferPointer { pb in
                for y in 0..<h {
                    let row = y * w
                    var x = 0
                    while x < w, pa[row + x] == pb[row + x] { x += 1 }
                    guard x < w else { continue }
                    var x2 = w - 1
                    while pa[row + x2] == pb[row + x2] { x2 -= 1 }
                    minX = min(minX, x)
                    maxX = max(maxX, x2)
                    if minY == h { minY = y }
                    maxY = y
                }
            }
        }
        guard maxY >= 0 else { return nil }
        return Rect(minX, minY, maxX - minX + 1, maxY - minY + 1)
    }
}

/// One browser connection: what it has been sent, and a queue that sends
/// the newest state and frames without building a backlog.
final class StudioClient: @unchecked Sendable {
    /// Frames sent but not yet acknowledged by the page.
    static let maxInflight = 2

    let socket: WebSocket
    /// The peer's address, as the HTTP server saw it.
    let remote: String
    private weak var studio: Studio?
    private let queue = DispatchQueue(label: "glance.studio.client")
    private let lock = NSLock()
    private var texts: [String] = []
    private var pendingState: String?
    private var dirty: [String] = []
    private var versions: [String: Int] = [:]
    private var inflight = 0
    private var scheduled = false

    init(studio: Studio, socket: WebSocket, remote: String) {
        self.studio = studio
        self.socket = socket
        self.remote = remote
    }

    func enqueue(_ text: String) {
        lock.lock()
        texts.append(text)
        lock.unlock()
        kick()
    }

    /// Only the newest state matters; an unsent older one is replaced.
    func setState(_ text: String) {
        lock.lock()
        pendingState = text
        lock.unlock()
        kick()
    }

    func markDirty(_ boards: [String]) {
        lock.lock()
        for b in boards where !dirty.contains(b) { dirty.append(b) }
        lock.unlock()
        kick()
    }

    func acknowledged() {
        lock.lock()
        inflight = max(0, inflight - 1)
        lock.unlock()
        kick()
    }

    /// The page lost track of a board's picture: send it whole.
    func resync(_ board: String) {
        lock.lock()
        versions[board] = nil
        lock.unlock()
        markDirty([board])
    }

    private func kick() {
        lock.lock()
        let start = !scheduled
        scheduled = true
        lock.unlock()
        if start { queue.async { [self] in pump() } }
    }

    private func pump() {
        while true {
            lock.lock()
            let outTexts = texts
            texts.removeAll()
            let state = pendingState
            pendingState = nil
            var board: String?
            if inflight < StudioClient.maxInflight, !dirty.isEmpty { board = dirty.removeFirst() }
            if outTexts.isEmpty, state == nil, board == nil {
                scheduled = false
                lock.unlock()
                return
            }
            let have = board.flatMap { versions[$0] }
            lock.unlock()

            for t in outTexts where !socket.send(text: t) { return }
            if let state, !socket.send(text: state) { return }
            guard let board, let entry = studio?.frame(board), entry.version != have else { continue }
            let message = entry.message(have: have)
            lock.lock()
            versions[board] = entry.version
            inflight += 1
            lock.unlock()
            if !socket.send(binary: message) { return }
        }
    }
}

// MARK: - Links

extension GlanceEngine {
    /// Studio addresses with the token in the fragment (the part after `#`
    /// never reaches a server or a log): this machine first, then each LAN
    /// address when the control API listens on the LAN. Empty when the
    /// control server is not running or the studio is off.
    public func studioURLs(token includeToken: Bool = true) -> [URL] {
        let status = controlServerStatus
        guard options.studio, status.running, let base = status.url, let port = URL(string: base)?.port else { return [] }
        let fragment = includeToken ? (status.token.map { "#token=\($0)" } ?? "") : ""
        var hosts = ["127.0.0.1"]
        if configuration.control.lan { hosts += StudioNetwork.lanAddresses() }
        return hosts.compactMap { URL(string: "http://\($0):\(port)/studio/\(fragment)") }
    }

    /// The studio on this machine, with the token: what an "Open studio"
    /// menu item opens. Nil when the control server is not running.
    public var studioURL: URL? { studioURLs().first }

    /// IPv4 addresses of this machine's network interfaces (no loopback,
    /// no container bridges): where a phone on the LAN can reach it.
    public static func lanAddresses() -> [String] { StudioNetwork.lanAddresses() }
}

enum StudioNetwork {
    /// IPv4 addresses of the up, non-loopback interfaces.
    static func lanAddresses() -> [String] {
        #if os(Windows)
        return windowsLANAddresses()
        #else
        var result: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var node: UnsafeMutablePointer<ifaddrs>? = first
        while let n = node {
            node = n.pointee.ifa_next
            let flags = Int32(n.pointee.ifa_flags)
            guard let addr = n.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET),
                  flags & Int32(IFF_UP) != 0, flags & Int32(IFF_LOOPBACK) == 0 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                var a = sin.pointee.sin_addr
                _ = inet_ntop(AF_INET, &a, &buffer, socklen_t(INET_ADDRSTRLEN))
            }
            let ip = String(cString: buffer)
            let name = String(cString: n.pointee.ifa_name)
            // Container and VM bridges are rarely what a phone can reach.
            if name.hasPrefix("docker") || name.hasPrefix("br-") || name.hasPrefix("veth") || name.hasPrefix("virbr") { continue }
            if !result.contains(ip) { result.append(ip) }
        }
        return result
        #endif
    }

    #if os(Windows)
    /// The adapters that are up, not loopback and not Hyper-V or WSL
    /// switches (`vEthernet (...)`), with their IPv4 addresses.
    static func windowsLANAddresses() -> [String] {
        var size: ULONG = 16 * 1024
        var result: [String] = []
        for _ in 0..<3 {
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
            defer { buffer.deallocate() }
            let first = buffer.assumingMemoryBound(to: IP_ADAPTER_ADDRESSES_LH.self)
            let flags = ULONG(GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER)
            let status = GetAdaptersAddresses(ULONG(AF_INET), flags, nil, first, &size)
            if status == ERROR_BUFFER_OVERFLOW { continue }
            guard status == NO_ERROR else { return [] }
            var adapter: UnsafeMutablePointer<IP_ADAPTER_ADDRESSES_LH>? = first
            while let a = adapter {
                adapter = a.pointee.Next
                let name = a.pointee.FriendlyName.map { String(decodingCString: $0, as: UTF16.self) } ?? ""
                guard a.pointee.OperStatus == IfOperStatusUp, a.pointee.IfType != IF_TYPE_SOFTWARE_LOOPBACK,
                      !name.hasPrefix("vEthernet") else { continue }
                var unicast = a.pointee.FirstUnicastAddress
                while let u = unicast {
                    unicast = u.pointee.Next
                    guard let sa = u.pointee.Address.lpSockaddr, sa.pointee.sa_family == ADDRESS_FAMILY(AF_INET) else { continue }
                    let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.S_un.S_addr) }
                    let text = "\(ip >> 24).\(ip >> 16 & 0xFF).\(ip >> 8 & 0xFF).\(ip & 0xFF)"
                    // 169.254/16: no DHCP answer, nothing can reach it.
                    if ip >> 16 == 0xA9FE { continue }
                    if !result.contains(text) { result.append(text) }
                }
            }
            return result
        }
        return result
    }
    #endif
}
