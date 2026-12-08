import Foundation
import GlanceControl
import GlanceProtocol

/// The `/v1/wireless` API (docs/wireless.md, "API"): what `glancectl wifi`
/// and the studio call.
///
///     GET  /v1/wireless                 listener status and every board's wireless side
///     POST /v1/wireless/setup           {board, ssid, password, hints?}   (from this machine only)
///     POST /v1/wireless/forget          {board}
///     POST /v1/wireless/unpair          {board}
///     POST /v1/wireless/refresh         {board}
enum WirelessRoutes {
    static func handle(_ request: HTTPRequest, authorized: Bool, engine: GlanceEngine) -> HTTPResponse? {
        let s = request.segments
        guard s.count >= 2, s[0] == "v1", s[1] == "wireless" else { return nil }
        guard authorized else { return .error(401, "missing or wrong bearer token") }
        let route = request.method + " " + (s.count > 2 ? s[2] : "")
        switch route {
        case "GET ":
            return .json(overview(engine))
        case "POST setup", "POST forget", "POST unpair", "POST refresh":
            let body: JSONValue
            do { body = request.body.isEmpty ? .object([:]) : try JSONValue.parse(request.body) } catch {
                return .error(400, "body must be JSON")
            }
            let boardID: String
            do { boardID = try engine.control.resolveBoard(body["board"]?.string) } catch let e as ControlError {
                return .error(e.status, e.message)
            } catch { return .error(400, "\(error)") }
            switch s[2] {
            case "setup":
                // The password travels in this request: only from this
                // machine, never over a LAN in plain HTTP.
                guard isLoopback(request.remote) else {
                    return .error(403, "Wi-Fi setup is only accepted from the machine the engine runs on")
                }
                guard let ssid = body["ssid"]?.string else { return .error(400, "ssid is required") }
                let password = body["password"]?.string ?? ""
                let hints = body["hints"]?.array?.compactMap(\.string)
                return wait { done in engine.setUpWireless(boardID, ssid: ssid, password: password, hints: hints, completion: done) }
            case "forget":
                return wait { done in engine.forgetWireless(boardID, completion: done) }
            case "unpair":
                engine.unpairWireless(boardID)
                return .json(.object([("board", .string(boardID)), ("unpaired", .bool(true))]))
            default:
                engine.refreshWireless(boardID)
                return .json(.object([("board", .string(boardID)), ("asked", .bool(true))]))
            }
        default:
            return .error(404, "unknown wireless endpoint \(request.method) \(request.path)")
        }
    }

    static func isLoopback(_ remote: String) -> Bool {
        remote.isEmpty || remote.hasPrefix("127.") || remote.hasPrefix("::1") || remote.hasPrefix("[::1]") || remote.hasPrefix("localhost")
    }

    private static func wait(_ start: (@escaping (Result<WirelessStatus, WirelessSetupError>) -> Void) -> Void) -> HTTPResponse {
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        start { result in
            box.result = result
            done.signal()
        }
        _ = done.wait(timeout: .now() + 6)
        switch box.result {
        case .success(let status)?:
            return .json(statusJSON(status))
        case .failure(let error)?:
            let code: Int
            switch error {
            case .noSuchBoard: code = 404
            case .noAnswer: code = 504
            case .notConnected: code = 503
            default: code = 409
            }
            return .error(code, error.description)
        case nil:
            return .error(504, "no answer")
        }
    }

    private final class ResultBox: @unchecked Sendable {
        var result: Result<WirelessStatus, WirelessSetupError>?
    }

    static func overview(_ engine: GlanceEngine) -> JSONValue {
        let host = engine.wirelessHostStatus
        let boards = engine.wirelessBoards.map { b -> JSONValue in
            .object([
                ("id", .string(b.boardID)), ("name", .string(b.name)), ("link", .string(b.link.rawValue)),
                ("firmwareSupportsWireless", .bool(b.firmwareSupportsWireless)), ("pairedHere", .bool(b.pairedHere)),
                ("keyMatches", b.keyMatches.map { .bool($0) }), ("address", b.address.map { .string($0) }),
                ("status", b.status.map(statusJSON)),
            ])
        }
        return .object([
            ("host", .object([
                ("running", .bool(host.running)), ("port", host.port.map { .number(Double($0)) }), ("bind", .string(host.bind)),
                ("error", host.error.map { .string($0) }), ("pairedBoards", .array(host.pairedBoards.map { .string($0) })),
                ("offers", .number(Double(host.stats.offers))), ("handshakes", .number(Double(host.stats.handshakes))),
                ("failedHandshakes", .number(Double(host.stats.failedHandshakes))),
            ])),
            ("boards", .array(boards)),
        ])
    }

    /// A board's report. There is no password in it to leave out: the
    /// board never sends it.
    static func statusJSON(_ s: WirelessStatus) -> JSONValue {
        .object([
            ("state", .string(s.state.label)), ("configured", .bool(s.configured)), ("ssid", .string(s.ssid)),
            ("rssi", s.rssi == 0 ? nil : .number(Double(s.rssi))), ("address", s.address.isEmpty ? nil : .string(s.address)),
            ("host", s.hostAddress.isEmpty ? nil : .string("\(s.hostAddress):\(s.hostPort)")),
            ("keyID", s.keyID.isEmpty ? nil : .string(s.keyID.map { String(format: "%02x", $0) }.joined())),
            ("connects", .number(Double(s.connects))), ("drops", .number(Double(s.drops))),
            ("lastError", s.lastErrorText.map { .string($0) }),
        ])
    }
}

extension GlanceEngine {
    /// Chains the wireless routes in front of `next` (see `startControlServer`).
    func wirelessRoutes(then next: (@Sendable (HTTPRequest, Bool) -> HTTPResponse?)?) -> @Sendable (HTTPRequest, Bool) -> HTTPResponse? {
        { [weak self] request, authorized in
            guard let self else { return next?(request, authorized) }
            return WirelessRoutes.handle(request, authorized: authorized, engine: self) ?? next?(request, authorized)
        }
    }
}
