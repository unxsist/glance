import Foundation
import GlanceControl
import GlancePrinters
import GlanceScreens

extension GlanceConfig {
    /// The `printers` list of the configuration file: the 3D printers the
    /// printer page shows (see `docs/printer.md`). Kept among the settings
    /// this file's reader passes through untouched.
    public var printers: [PrinterSettings] {
        get { PrinterSettings.list(from: extra["printers"]) }
        set {
            if newValue.isEmpty { extra.removeValue(forKey: "printers") } else { extra["printers"] = .array(newValue.map(\.json)) }
        }
    }
}

/// Printers in the engine: the connections live as long as the engine
/// runs, and the control API lists, adds and removes them.
///
///   GET    /v1/printers              every printer, its connection and state
///   POST   /v1/printers              add or replace one {name, host, serial, accessCode, pin, port?}
///   GET    /v1/printers/<id>/report  the printer's own merged status report
///   DELETE /v1/printers/<id>         forget one
///   POST   /v1/printers/show         put the printer page on a board and show it {board?}
///
/// `accessCode` is where the code is, never the code: `${file:path}` or
/// `${env:NAME}`. A request that carries the code itself is refused, so it
/// reaches neither the configuration nor a log.
extension GlanceEngine {
    func startPrinters() {
        printerHub.log = { [weak self] line in self?.options.log?(line) }
        ExtrasServices.printers = printerHub
        printerHub.configure(config.printers)
    }

    func stopPrinters() {
        printerHub.stop()
    }

    /// The printers as configured, with what each connection knows.
    public var printerStatuses: [PrinterStatus] { printerHub.printers() }

    /// Adds a printer, or replaces the one with the same name. Saved at once.
    public func setPrinter(_ printer: PrinterSettings) {
        let list = sync { () -> [PrinterSettings] in
            var list = config.printers
            if let at = list.firstIndex(where: { $0.id == printer.id }) { list[at] = printer } else { list.append(printer) }
            config.printers = list
            save()
            return list
        }
        printerHub.configure(list)
        emit(.settings)
    }

    /// Forgets a printer. False when there is none with that id.
    @discardableResult
    public func removePrinter(_ id: String) -> Bool {
        let list = sync { () -> [PrinterSettings]? in
            var list = config.printers
            guard let at = list.firstIndex(where: { $0.id == id }) else { return nil }
            list.remove(at: at)
            config.printers = list
            save()
            return list
        }
        guard let list else { return false }
        printerHub.configure(list)
        emit(.settings)
        return true
    }

    /// Puts the printer page on a board, after the pages it was given, and
    /// shows it. Returns whether the page had to be added; nil when there
    /// is no such board.
    @discardableResult
    public func showPrinterPage(on boardID: String) -> Bool? {
        let page = "printer"
        // The board's own list (or the default it follows), not what its
        // deck holds now: the agent pages and widgets are appended to that
        // by themselves and should stay that way.
        let chosen = sync { controllers[boardID].map { $0.settings.pages ?? config.defaultPages ?? ScreenCatalog.defaultPageIDs } }
        guard let chosen else { return nil }
        let added = !chosen.contains(page)
        if added { setPages(boardID, chosen + [page]) }
        showPage(boardID, page: page)
        return added
    }

    func printerRoutes(then next: (@Sendable (HTTPRequest, Bool) -> HTTPResponse?)?) -> @Sendable (HTTPRequest, Bool) -> HTTPResponse? {
        return { [weak self] request, authorized in
            let s = request.segments
            guard let self, s.count >= 2, s[0] == "v1", s[1] == "printers" else { return next?(request, authorized) }
            guard authorized else {
                var response = HTTPResponse.error(401, "missing or wrong bearer token")
                response.headers.append(("WWW-Authenticate", "Bearer realm=\"glance\""))
                return response
            }
            return PrinterRoutes.handle(request, engine: self)
        }
    }
}

enum PrinterRoutes {
    static func handle(_ request: HTTPRequest, engine: GlanceEngine) -> HTTPResponse {
        let rest = Array(request.segments.dropFirst(2))
        switch request.method + " \(rest.count)" {
        case "GET 0":
            return .json(.object(["printers": .array(list(engine))]))
        case "POST 0":
            guard let json = try? JSONValue.parse(request.body), json.object != nil else { return .error(400, "the body must be a JSON object") }
            guard let printer = PrinterSettings(json: json) else { return .error(400, "a printer needs a host and a serial") }
            guard printer.kind == "bambu" else { return .error(400, "unknown printer kind \"\(printer.kind)\"; this version knows bambu") }
            // The code itself must never arrive here: it would be written
            // to the configuration and could end up in a request log.
            guard printer.keepsCodeOutOfConfig else {
                return .error(400, "accessCode must point at the code, as ${file:path} or ${env:NAME}; glancectl printer add writes the file")
            }
            guard let pin = printer.pin, TLS.sameFingerprint(pin, pin) else {
                return .error(400, "pin must be the certificate's fingerprint (sha256: and 64 hex digits); glancectl printer add reads it from the printer")
            }
            engine.setPrinter(printer)
            return .json(.object(["printers": .array(list(engine))]))
        case "POST 1" where rest[0] == "show":
            let body = try? JSONValue.parse(request.body)
            let boards = engine.boards
            let name = body?["board"]?.string ?? "default"
            let found = name == "default" ? boards.first
                : boards.first { $0.id == name } ?? boards.first { $0.name.lowercased() == name.lowercased() }
            guard let board = found, let added = engine.showPrinterPage(on: board.id) else {
                return .error(404, boards.isEmpty ? "no board is connected" : "no board \"\(name)\"")
            }
            return .json(.object(["board": .string(board.id), "name": .string(board.name), "page": .string("printer"), "added": .bool(added)]))
        case "GET 2" where rest[1] == "report":
            guard let link = engine.printerHub.link(rest[0]) else { return .error(404, "no printer \"\(rest[0])\"") }
            return .json(.object(["id": .string(rest[0]), "reports": JSONValue(link.diagnostics.messages), "print": link.mergedReport]))
        case "DELETE 1":
            guard engine.removePrinter(rest[0]) else { return .error(404, "no printer \"\(rest[0])\"") }
            return .json(.object(["removed": .string(rest[0])]))
        default:
            return .error(404, "unknown printers endpoint \(request.method) \(request.path)")
        }
    }

    static func list(_ engine: GlanceEngine) -> [JSONValue] {
        let settings = engine.printerHub.settings
        return engine.printerHub.printers().map { status in
            json(status, settings: settings.first { $0.id == status.id }, link: engine.printerHub.link(status.id))
        }
    }

    /// One printer for the API: its settings without the secret, its
    /// connection, and the state the page draws.
    static func json(_ s: PrinterStatus, settings: PrinterSettings?, link: BambuLink?) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(s.id), "name": .string(s.name)]
        if let settings {
            o["kind"] = .string(settings.kind)
            o["host"] = .string(settings.host)
            o["port"] = JSONValue(settings.port)
            o["serial"] = .string(settings.serial)
            o["pin"] = JSONValue(settings.pin)
            // Where the code is kept, never the code.
            o["accessCode"] = .string(settings.keepsCodeOutOfConfig ? settings.accessCode : "(written in the configuration; move it to a file)")
            o["accessCodeFound"] = .bool(!settings.resolveAccessCode().isEmpty)
        }
        switch s.link {
        case .connecting: o["link"] = "connecting"
        case .online: o["link"] = "online"
        case .silent: o["link"] = "silent"
        case .offline(let fault):
            o["link"] = "offline"
            switch fault {
            case .unreachable: o["fault"] = "unreachable"
            case .accessDenied: o["fault"] = "access-denied"
            case .certificateChanged: o["fault"] = "certificate-changed"
            case .other(let why): o["fault"] = .string(why)
            }
        }
        if let link {
            let d = link.diagnostics
            o["connections"] = JSONValue(d.connections)
            o["messages"] = JSONValue(d.messages)
            o["lastFault"] = JSONValue(d.lastFault)
        }
        o["phase"] = .string(s.phase.rawValue)
        o["stage"] = JSONValue(s.stage)
        o["progress"] = JSONValue(s.progress)
        o["file"] = JSONValue(s.file)
        o["layer"] = s.layer.map { JSONValue($0) } ?? .null
        o["totalLayers"] = s.totalLayers.map { JSONValue($0) } ?? .null
        o["secondsLeft"] = s.secondsLeft.map { JSONValue($0) } ?? .null
        func heat(_ h: PrinterStatus.Heat?) -> JSONValue {
            guard let h else { return .null }
            return .object(["current": .number(h.current), "target": JSONValue(h.target)])
        }
        o["nozzles"] = .array(s.nozzles.map { heat($0) })
        o["bed"] = heat(s.bed)
        o["chamber"] = heat(s.chamber)
        if let e = s.error {
            o["error"] = .object(["code": .string(e.code), "part": JSONValue(e.part), "severity": JSONValue(e.severity)])
        }
        o["slots"] = .array(s.slots.map { slot in
            .object([
                "unit": JSONValue(slot.unit), "index": JSONValue(slot.index), "material": .string(slot.material),
                "color": slot.color.map { .string(String(format: "#%02X%02X%02X", $0.r, $0.g, $0.b)) } ?? .null,
                "active": .bool(slot.active), "remaining": slot.remaining.map { JSONValue($0) } ?? .null,
            ])
        })
        o["updatedAt"] = JSONValue(s.updatedAt.map { $0.timeIntervalSince1970 })
        return .object(o)
    }
}
