import Foundation
import GlanceControl
import GlanceScreens

extension GlanceConfig {
    /// The `overhead` section of the configuration file: where the viewer
    /// is and how the overhead page shows the sky (`docs/overhead.md`).
    /// Nil until a location is set; the page asks nobody anything before.
    /// Kept among the settings this file's reader passes through untouched.
    public var overhead: OverheadSettings? {
        get { OverheadSettings(json: extra["overhead"]) }
        set {
            if let newValue { extra["overhead"] = newValue.merged(into: extra["overhead"]) } else { extra.removeValue(forKey: "overhead") }
        }
    }
}

/// The overhead page in the engine: one feed for every board, and the
/// control API that sets where you are.
///
///   GET    /v1/overhead        the settings, and what they make Glance send to whom
///   POST   /v1/overhead        set or change {latitude, longitude, rangeNm?, units?, ground?, source?, routes?}
///   DELETE /v1/overhead        forget the location: the page stops asking
///   POST   /v1/overhead/show   put the page on a board {board?} and switch to it
extension GlanceEngine {
    func startOverhead() {
        overheadFeed.log = { [weak self] line in self?.options.log?(line) }
        overheadFeed.configure(config.overhead)
        ExtrasServices.overhead = overheadFeed
    }

    /// The overhead settings; nil while no location is set.
    public var overheadSettings: OverheadSettings? { sync { config.overhead } }

    /// Sets the overhead settings, or with nil forgets the location.
    /// Takes effect at once and is saved.
    public func setOverhead(_ settings: OverheadSettings?) {
        sync {
            config.overhead = settings
            save()
        }
        overheadFeed.configure(settings)
        emit(.settings)
    }

    /// Adds the overhead page to a board that does not have it and shows it.
    @discardableResult
    public func showOverhead(on boardID: String) -> Bool {
        guard let board = board(boardID) else { return false }
        let pages = board.pages.map(\.id)
        if !pages.contains("overhead") { setPages(boardID, pages + ["overhead"]) }
        // Queued behind the page change above.
        return showPage(boardID, page: "overhead")
    }

    func overheadRoutes(then next: (@Sendable (HTTPRequest, Bool) -> HTTPResponse?)?) -> @Sendable (HTTPRequest, Bool) -> HTTPResponse? {
        return { [weak self] request, authorized in
            let s = request.segments
            guard let self, s.count >= 2, s[0] == "v1", s[1] == "overhead" else { return next?(request, authorized) }
            guard authorized else {
                var response = HTTPResponse.error(401, "missing or wrong bearer token")
                response.headers.append(("WWW-Authenticate", "Bearer realm=\"glance\""))
                return response
            }
            return OverheadRoutes.handle(request, engine: self)
        }
    }
}

enum OverheadRoutes {
    static func handle(_ request: HTTPRequest, engine: GlanceEngine) -> HTTPResponse {
        let rest = Array(request.segments.dropFirst(2))
        do {
            switch request.method + " \(rest.count)" {
            case "GET 0":
                return .json(describe(engine))
            case "POST 0", "PUT 0":
                let body = try WallRoutes.body(request)
                var settings: OverheadSettings
                if let current = engine.overheadSettings {
                    settings = current
                } else {
                    // The first time, the location is what turns the page on.
                    guard let made = OverheadSettings(json: body) else {
                        throw ControlError(400, "set a location first: latitude (-90 to 90) and longitude (-180 to 180)")
                    }
                    settings = made
                }
                do { try settings.apply(body) } catch { throw ControlError(400, "\(error)") }
                engine.setOverhead(settings)
                return .json(describe(engine))
            case "DELETE 0":
                engine.setOverhead(nil)
                return .json(describe(engine))
            case "POST 1" where rest[0] == "show":
                let body = try WallRoutes.body(request)
                let boards = engine.boards
                let id: String
                if let name = body["board"]?.string, !name.isEmpty, name != "default" {
                    id = try WallRoutes.resolve(name, engine)
                } else if let first = boards.first {
                    id = first.id
                } else {
                    throw ControlError(409, "no board to show it on")
                }
                guard engine.showOverhead(on: id) else { throw ControlError(409, "board \(id) cannot show the page") }
                return .json(["board": .string(id), "page": "overhead"])
            default:
                return .error(404, "unknown overhead endpoint \(request.method) \(request.path)")
            }
        } catch let error as ControlError {
            return .error(error.status, error.message, extra: error.extra)
        } catch {
            return .error(400, "\(error)")
        }
    }

    /// The settings and, spelled out, what they send where.
    static func describe(_ engine: GlanceEngine) -> JSONValue {
        guard let settings = engine.overheadSettings else {
            return ["configured": false, "sends": .null]
        }
        var o = settings.json.object ?? [:]
        o["configured"] = true
        o["sends"] = settings.disclosure
        o["requests"] = JSONValue(engine.overheadFeed.requestCount)
        return .object(o)
    }
}
