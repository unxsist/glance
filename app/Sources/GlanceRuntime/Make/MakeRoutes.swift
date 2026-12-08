import Foundation
import GlanceControl
import GlanceCore

/// The `/v1/make` API: make a page by describing it, follow the job, look
/// at the result, install or discard it. See `docs/make.md`.
///
/// Every call needs the bearer token. Starting a job (it spends the user's
/// agent account) and installing one (generated code then runs as the
/// user) are further limited to this machine unless `allowRemote` is set in
/// `make.json`; the board's own Install button is the other way to approve.
enum MakeRoutes {
    static func handle(_ request: HTTPRequest, authorized: Bool, maker: PageMaker, boards: @escaping () -> [BoardSnapshot]) -> HTTPResponse? {
        let path = request.path
        if request.method == "GET" || request.method == "HEAD" {
            if path == "/studio/extras.js" { return page(StudioMake.js, "text/javascript; charset=utf-8", request) }
            if path == "/studio/extras.css" { return page(StudioMake.css, "text/css; charset=utf-8", request) }
        }
        let s = request.segments
        guard s.count >= 2, s[0] == "v1", s[1] == "make" else { return nil }
        guard authorized else {
            var response = HTTPResponse.error(401, "missing or wrong bearer token")
            response.headers.append(("WWW-Authenticate", "Bearer realm=\"glance\""))
            return response
        }
        let rest = Array(s.dropFirst(2))
        let local = isLocal(request.remote)
        func mayAct() -> HTTPResponse? {
            local || maker.settings.allowRemote ? nil
                : .error(403, "Only this computer (or the board itself) may start or install generated pages. Set \"allowRemote\": true in make.json to allow the LAN.")
        }
        do {
            switch (request.method, rest.count) {
            case ("GET", 0):
                return .json(overview(maker, local: local))
            case ("POST", 0):
                if let denied = mayAct() { return denied }
                let body = (try? JSONValue.parse(request.body)) ?? .null
                guard let prompt = body["prompt"]?.string else { return .error(400, "body needs \"prompt\": the page you want, in a sentence") }
                var agent: MakeAgentKind?
                if let a = body["agent"]?.string, a != "auto" {
                    guard let kind = MakeAgentKind(rawValue: a) else { return .error(400, "agent must be auto, claude or codex") }
                    agent = kind
                }
                let known = boards().map(\.id)
                // No board named: every board shows the "being made" page.
                let targets = body["boards"]?.array?.compactMap(\.string) ?? body["board"]?.string.map { [$0] } ?? known.filter { !$0.hasPrefix("port:") }
                if let unknown = targets.first(where: { !known.contains($0) }) { return .error(404, "no board \(unknown)") }
                let model = body["model"]?.string.flatMap { $0.isEmpty ? nil : $0 }
                if let model, !model.allSatisfy({ $0.isLetter || $0.isNumber || "-._:/[]".contains($0) }) { return .error(400, "model name has odd characters") }
                let origin = (body["origin"]?.string ?? "api").prefix(40) + " " + (request.remote.isEmpty ? "local" : request.remote)
                let job = try maker.start(MakeRequest(prompt: prompt, refine: body["refine"]?.string, agent: agent, model: model,
                                                      boards: targets, origin: String(origin)))
                return .json(job.json(), status: 202)
            case ("GET", 1) where rest[0] == "settings":
                return .json(maker.settings.json)
            case ("PUT", 1) where rest[0] == "settings":
                guard local else { return .error(403, "Settings can only be changed from this computer.") }
                guard let body = try? JSONValue.parse(request.body), body.object != nil else { return .error(400, "body must be a JSON object") }
                try maker.updateSettings { s in
                    if let a = body["agent"]?.string, ["auto", "claude", "codex"].contains(a) { s.agent = a }
                    if let m = body["model"] { s.model = m.string.flatMap { $0.isEmpty ? nil : $0 } }
                    if let n = body["maxAttempts"]?.int { s.maxAttempts = max(1, min(6, n)) }
                    if let m = body["minutes"]?.double { s.minutes = max(2, min(60, m)) }
                    if let b = body["budgetUSD"]?.double { s.budgetUSD = max(0.1, min(50, b)) }
                    if let r = body["allowRemote"]?.bool { s.allowRemote = r }
                }
                return .json(maker.settings.json)
            case ("GET", 1) where rest[0] == "widgets":
                return .json(.object([("widgets", .array(maker.madeWidgets().map(\.json)))]))
            case ("GET", 2) where rest[0] == "widgets":
                guard let made = MakeStore.made(rest[1], in: maker.host.widgetFolder()) else { return .error(404, "no made page \(rest[1])") }
                var json = made.json
                if case .object(var o) = json { o["source"] = .string(made.source); json = .object(o) }
                return .json(json)
            case ("GET", 2) where rest[0] == "widgets-picture", ("GET", 3) where rest[0] == "widgets" && rest[2] == "picture":
                let name = rest[1]
                guard MakeStore.slug(name) == name, let data = try? Data(contentsOf: maker.host.widgetFolder().appendingPathComponent("made/\(name).png")) else {
                    return .error(404, "no picture for \(name)")
                }
                return png(data)
            case ("GET", 2) where rest[0] == "jobs":
                guard let job = maker.job(rest[1]) else { return .error(404, "no job \(rest[1])") }
                if let wait = request.query["wait"].flatMap(Double.init), wait > 0 {
                    let since = request.query["since"].flatMap(Int.init) ?? job.read { $0.version }
                    job.wait(since: since, timeout: min(wait, 60))
                }
                return .json(job.json(lines: request.query["lines"].flatMap(Int.init) ?? 60))
            case ("GET", 3) where rest[0] == "jobs" && rest[2] == "picture":
                let theme = request.query["theme"] ?? "neon"
                guard ["neon", "amber", "matrix"].contains(theme) else { return .error(400, "theme must be neon, amber or matrix") }
                guard let data = maker.picture(rest[1], theme: theme, draft: request.query["draft"] == "1") else { return .error(404, "no picture yet") }
                return png(data)
            case ("GET", 3) where rest[0] == "jobs" && rest[2] == "source":
                guard let job = maker.job(rest[1]) else { return .error(404, "no job \(rest[1])") }
                guard let source = maker.source(rest[1]) else { return .error(404, "no source yet") }
                return .json(.object([("file", .string(source.name)), ("text", .string(source.text)), ("final", .bool(job.read { $0.finalSource != nil })),
                                      ("trust", job.read { $0.trust?.json })]))
            case ("POST", 3) where rest[0] == "jobs":
                let id = rest[1]
                switch rest[2] {
                case "cancel":
                    try maker.cancel(id)
                case "discard":
                    try maker.discard(id)
                    return .json(.object([("id", .string(id)), ("status", .string("discarded"))]))
                case "approve", "install":
                    if let denied = mayAct() { return denied }
                    let body = (try? JSONValue.parse(request.body)) ?? .null
                    // The client says which version it showed; a newer one needs another look.
                    if let seen = body["sha256"]?.string, let trust = maker.job(id)?.read({ $0.trust }), seen != trust.sha256 {
                        return .error(409, "The page changed since you looked at it. Look again, then install.")
                    }
                    let who = (body["by"]?.string.map { String($0.prefix(40)) } ?? "api") + " " + (request.remote.isEmpty ? "local" : request.remote)
                    try maker.approve(id, by: who, acceptRisks: body["acceptRisks"]?.bool ?? false)
                default:
                    return .error(404, "unknown job action \(rest[2])")
                }
                guard let job = maker.job(id) else { return .error(404, "no job \(id)") }
                return .json(job.json())
            default:
                return .error(404, "unknown make endpoint \(request.method) \(path)")
            }
        } catch let error as MakeError {
            return .error(error.status, error.message)
        } catch {
            return .error(500, "\(error)")
        }
    }

    static func overview(_ maker: PageMaker, local: Bool) -> JSONValue {
        let settings = maker.settings
        let agents = maker.agents
        let chosen = try? maker.chooseAgent(nil)
        return .object([
            ("agents", .array(agents.map { a in
                .object([("kind", .string(a.kind.rawValue)), ("name", .string(a.kind.displayName)), ("installed", .bool(a.installed)),
                         ("version", a.version.map { .string($0) }), ("path", a.path.map { .string($0) })])
            })),
            ("agent", chosen.map { .string($0.rawValue) }),
            ("defaultModel", chosen == .claude ? MakeAgentCLI.claudeUserModel().map { .string($0) } : nil),
            ("settings", settings.json),
            ("canStart", .bool(local || settings.allowRemote)),
            ("sandbox", .string(WidgetSandbox.detected.summary)),
            ("active", maker.active.map { .string($0.id) }),
            ("jobs", .array(maker.jobs.reversed().map { $0.json(lines: 12) })),
            ("widgets", .array(maker.madeWidgets().map(\.json))),
        ])
    }

    static func isLocal(_ remote: String) -> Bool {
        remote.isEmpty || remote.hasPrefix("127.") || remote == "::1" || remote.hasPrefix("::ffff:127.")
    }

    static func png(_ data: Data) -> HTTPResponse {
        HTTPResponse(status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")], body: data)
    }

    /// The studio's headers (see `Studio.securityHeaders`), for the make panel's files.
    static func page(_ text: String, _ type: String, _ request: HTTPRequest) -> HTTPResponse {
        let host = request.headers["host"].map { $0.filter { !$0.isWhitespace && $0 != ";" && $0 != "'" } } ?? ""
        let connect = host.isEmpty ? "'self'" : "'self' ws://\(host) wss://\(host)"
        return HTTPResponse(status: 200, headers: [
            ("Content-Type", type), ("Cache-Control", "no-cache"),
            ("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; font-src 'self'; media-src 'self' blob:; connect-src \(connect); manifest-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"),
            ("X-Frame-Options", "DENY"), ("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "no-referrer"),
            ("Cross-Origin-Opener-Policy", "same-origin"), ("Cross-Origin-Resource-Policy", "same-origin"),
        ], body: Data(text.utf8))
    }
}

extension GlanceEngine {
    /// The maker behind `engine.maker`: jobs under `$GLANCE_MAKE_DIR` or
    /// `$XDG_STATE_HOME/glance/make`, settings in `make.json` beside the config.
    func makePageMaker() -> PageMaker {
        let env = ProcessInfo.processInfo.environment
        let state = self.options.makeStateDirectory
            ?? env["GLANCE_MAKE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? PageMaker.defaultStateDirectory
        var options = PageMaker.Options(stateDirectory: state, settingsURL: configURL.deletingLastPathComponent().appendingPathComponent("make.json"))
        // What the draft and the agent's commands may not read: the control
        // token (with it they could approve their own page) and the config
        // with wireless keys and deck approvals. Folders too where that is safe.
        let secrets = [configURL] + (self.options.controlConfigURL.map { [$0] } ?? [])
        options.check.hidden = secrets + secrets.map { $0.deletingLastPathComponent() }
        // Demos and tests: another agent driver and agent list.
        if let driver = self.options.makeDriver { options.driver = driver }
        if let agents = self.options.makeAgents { options.agents = agents }
        var host = PageMaker.Host(widgetFolder: { [weak self] in self?.widgetManager.folder ?? URL(fileURLWithPath: "/nonexistent") })
        host.pagesChanged = { [weak self] in
            guard let self else { return }
            self.queue.async { self.widgetsChanged() }
        }
        host.showPage = { [weak self] board, page in
            guard let self else { return false }
            // After the deck rebuild queued just before.
            self.queue.async { _ = self.showPage(board, page: page) }
            return true
        }
        host.widgetInstalled = { [weak self] _ in self?.widgetManager.scanNow() }
        host.redraw = { [weak self] in
            guard let self else { return }
            for b in self.boards where b.page?.hasPrefix("make:") == true { self.requestRedraw(b.id) }
        }
        host.log = { [weak self] in self?.log($0) }
        return PageMaker(options: options, host: host)
    }

    /// The make API first, then `next`.
    func makeRoutes(then next: (@Sendable (HTTPRequest, Bool) -> HTTPResponse?)?) -> @Sendable (HTTPRequest, Bool) -> HTTPResponse? {
        let maker = self.maker
        return { [weak self] request, authorized in
            MakeRoutes.handle(request, authorized: authorized, maker: maker, boards: { self?.boards ?? [] }) ?? next?(request, authorized)
        }
    }

    /// "Being made" pages a board shows, after its own.
    func makePageIDs(_ boardID: String) -> [String] { maker.pageIDs(board: boardID) }

    func makeScreen(_ id: String, board: String) -> Screen? {
        let jobID = String(id.dropFirst("make:".count))
        guard maker.job(jobID) != nil else { return nil }
        return MakeScreen(maker: maker, jobID: jobID, boardID: board)
    }
}
