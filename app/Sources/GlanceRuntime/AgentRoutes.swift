import Foundation
import GlanceCockpit
import GlanceControl

typealias ControlJSON = GlanceControl.JSONValue

/// The `/v1/agents` API: how Claude Code and Codex hooks (`glancectl hook`)
/// and any other agent put their sessions into the cockpit. See
/// `docs/agents.md`.
enum AgentRoutes {
    static func handle(_ request: HTTPRequest, authorized: Bool, hub: AgentHub) -> HTTPResponse? {
        let s = request.segments
        guard s.count >= 2, s[0] == "v1", s[1] == "agents" else { return nil }
        guard authorized else {
            var response = HTTPResponse.error(401, "missing or wrong bearer token")
            response.headers.append(("WWW-Authenticate", "Bearer realm=\"glance\""))
            return response
        }
        let rest = Array(s.dropFirst(2))
        let route = request.method + " " + (rest.first ?? "") + "/\(rest.count)"
        switch route {
        case "POST report/1", "POST sessions/1":
            return report(request, hub: hub)
        case "GET requests/2":
            let wait = request.query["wait"].flatMap(Double.init) ?? 0
            return .json(statusJSON(hub.poll(rest[1], wait: wait), id: rest[1]))
        case "DELETE requests/2":
            hub.withdraw(rest[1], inTerminal: request.query["terminal"] == "1")
            return .json(.object([("id", .string(rest[1])), ("status", .string("withdrawn"))]))
        case "GET sessions/1":
            return .json(.object([("sessions", .array(hub.sessions.map(sessionJSON)))]))
        case "GET limits/1":
            return .json(limitsJSON(hub.store.state))
        case "GET sources/1":
            return .json(.object([("sources", .array([t3JSON(hub.t3?.status, attached: hub.t3 != nil)]))]))
        case "POST sources/2":
            // The one switch a source has: `{"enabled": false}`, kept in t3.json.
            guard rest[1] == "t3" else { return .error(404, "no such source") }
            guard let source = hub.t3 else { return .error(409, "this engine's cockpit does not read T3 Code") }
            guard let enabled = (try? ControlJSON.parse(request.body))?["enabled"]?.bool else { return .error(400, "enabled must be true or false") }
            do {
                try T3Config.setEnabled(enabled, in: source.options.configDirectory)
            } catch {
                return .error(500, "could not write t3.json: \(error.localizedDescription)")
            }
            source.reload()
            return .json(.object([("sources", .array([t3JSON(source.status, attached: true)]))]))
        case "DELETE sessions/3":
            guard hub.remove(kind: AgentKind(rest[1]), session: rest[2]) else { return .error(404, "no such session") }
            return .json(.object([("removed", .string(rest[2]))]))
        default:
            return .error(404, "unknown agents endpoint \(request.method) \(request.path)")
        }
    }

    static func report(_ request: HTTPRequest, hub: AgentHub) -> HTTPResponse {
        let report: AgentReport
        do {
            report = try AgentReport.decode(request.body)
        } catch {
            return .error(400, "bad report: \(describe(error))")
        }
        guard !report.session.isEmpty, report.session.count <= 200 else { return .error(400, "session must be 1 to 200 characters") }
        let result = hub.report(report)
        return .json(.object([
            ("session", .string(result.session.id)), ("host", .string(result.session.host)),
            ("status", .string(result.status)), ("request", result.request.map { .string($0) }),
            ("expires", result.expires.map { .number($0.timeIntervalSince1970.rounded()) }),
        ]))
    }

    static func statusJSON(_ status: AgentHub.Status, id: String) -> ControlJSON {
        switch status {
        case .pending:
            return .object([("id", .string(id)), ("status", .string("pending"))])
        case .unknown:
            return .object([("id", .string(id)), ("status", .string("unknown"))])
        case .done(let outcome):
            var pairs: [(String, ControlJSON?)] = [("id", .string(id)), ("status", .string(outcome.name))]
            switch outcome {
            case .answered(let answers):
                var map: [String: ControlJSON] = [:]
                for (key, labels) in answers { map[key] = .array(labels.map { .string($0) }) }
                pairs.append(("answers", .object(map)))
            case .denied(let message):
                pairs.append(("message", message.map { .string($0) }))
            default:
                break
            }
            return .object(pairs)
        }
    }

    static func sessionJSON(_ s: CockpitSession) -> ControlJSON {
        .object([
            ("agent", .string(s.kind.rawValue)), ("session", .string(s.ref.id)), ("host", .string(s.host)),
            ("status", .string(s.ended ? "ended" : s.status.rawValue)), ("title", s.title.map { .string($0) }),
            ("project", .string(s.projectName)), ("directory", s.directory.map { .string($0) }),
            ("activity", .string(s.activityLine)), ("model", s.model.map { .string($0.id) }),
            ("machine", s.machine.map { .string($0) }), ("via", s.via.map { .string($0) }),
            ("waitingFor", s.waitingFor.map { .string($0) }), ("cost", .number(s.cost)), ("tokens", .number(s.tokens.total)),
            ("contextPercent", s.contextPercent.map { .number($0) }),
            ("capabilities", .array(s.capabilities.names.map { .string($0) })),
            ("pending", .number(Double(s.permissions.count + s.questions.count))),
            ("updated", .number(s.updatedAt.timeIntervalSince1970.rounded())),
        ])
    }

    /// The plan limits per agent, as the limits page shows them.
    static func limitsJSON(_ state: CockpitState) -> ControlJSON {
        .object([("limits", .array(state.limitKinds.compactMap { kind -> ControlJSON? in
            guard let limits = state.limits[kind] else { return nil }
            return .object([
                ("agent", .string(kind.rawValue)), ("plan", limits.plan.map { .string($0) }),
                ("received", .number(limits.receivedAt.timeIntervalSince1970.rounded())),
                ("windows", .array(limits.windows.map { w in
                    .object([
                        ("name", .string(w.name)), ("label", .string(w.label)), ("usedPercent", .number(w.usedPercent)),
                        ("resetsAt", w.resetsAt.map { .number($0) }), ("windowMinutes", w.minutes.map { .number($0) }),
                    ])
                })),
            ])
        }))])
    }

    /// T3 Code as a source of sessions, for a client's agents page: is it
    /// there, is it read, and which machines its threads come from. Unlike
    /// the hook agents nothing is installed for it; it is found by itself.
    static func t3JSON(_ status: T3Status?, attached: Bool) -> ControlJSON {
        let status = status ?? T3Status(state: "off")
        let machines: [ControlJSON] = status.servers.flatMap { server in
            server.machines.map { m in
                .object([
                    ("id", .string(m.id)), ("name", .string(m.name)), ("server", .string(server.host)), ("linked", .bool(m.linked)),
                    ("status", .string(m.status)), ("threads", .number(Double(m.threads))), ("running", .number(Double(m.running))),
                    ("needsYou", .number(Double(m.needsYou))),
                ])
            }
        }
        return .object([
            ("id", "t3"), ("name", .string(T3Reducer.appName)),
            // Found: a T3 server answers. Installed: T3 Code has run here.
            ("found", .bool(!status.servers.isEmpty)), ("installed", .bool(status.installed)),
            ("enabled", .bool(attached && status.state != "off")), ("reports", "itself"),
            ("state", .string(status.state)), ("detail", status.detail.map { .string($0) }),
            ("servers", .array(status.servers.map { server in
                .object([
                    ("host", .string(server.host)), ("name", .string(server.name)), ("url", .string(server.url)), ("local", .bool(server.isLocal)),
                    ("version", server.version.map { .string($0) }), ("state", .string(server.state)), ("detail", server.detail.map { .string($0) }),
                ])
            })),
            ("machines", .array(machines)),
        ])
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? DecodingError {
            switch error {
            case .keyNotFound(let key, _): return "missing \(key.stringValue)"
            case .typeMismatch(_, let context), .valueNotFound(_, let context):
                return "wrong type at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
            case .dataCorrupted(let context):
                return context.codingPath.isEmpty ? "not JSON" : "bad value at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
            @unknown default: return "\(error)"
            }
        }
        return "\(error)"
    }
}

extension GlanceEngine {
    /// Whether a board could show a request now: it has the cockpit page
    /// and is live, or was live a moment ago and is finding its place on
    /// the line again. A lost frame costs a resync, and a request that
    /// arrives in that moment belongs on the board, which is back before
    /// anybody has looked up, not in the terminal.
    func canShowRequests() -> Bool {
        sync {
            let t = time
            return controllers.values.contains { c in
                guard c.deck.screens.contains(where: { $0.id == "cockpit" }) else { return false }
                switch c.status {
                case .live: return true
                case .connecting: return c.resyncingSince.map { t - $0 < options.resyncGrace } ?? false
                default: return false
                }
            }
        }
    }

    /// The hub behind `/v1/agents`. Its requests are offered only while a
    /// board with the cockpit page can show them (`canShowRequests`).
    func makeAgentHub() -> AgentHub {
        let hub = AgentHub(store: cockpit)
        hub.audience = { [weak self] in self?.canShowRequests() ?? false }
        hub.log = { [weak self] line in self?.options.log?(line) }
        // T3 Code's threads join the cockpit the engine made itself. A
        // cockpit handed in (a sample, a test's) stays as it was given;
        // `glanced` attaches the source to its own live one.
        if options.cockpit == nil, let source = T3Source.automatic(store: cockpit, log: hub.log) {
            hub.t3 = source
            source.start()
        }
        return hub
    }

    /// The agents API first, then `next` (the web studio).
    func agentRoutes(then next: (@Sendable (HTTPRequest, Bool) -> HTTPResponse?)?) -> @Sendable (HTTPRequest, Bool) -> HTTPResponse? {
        let hub = agents
        return { request, authorized in
            AgentRoutes.handle(request, authorized: authorized, hub: hub) ?? next?(request, authorized)
        }
    }
}
