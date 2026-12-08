import Foundation
import GlanceControl
import GlanceProtocol

// The panel's SPI clock, as an experiment (docs/serial.md, "A faster panel
// clock"). Pushing pixels to the panel is the largest thing a board does
// with a frame: 0.415 us a pixel at the default 40 MHz, 32 ms for a full
// screen. The ESP32 can clock the bus at 80 MHz; whether a given panel and
// its wiring take that is something only trying shows. The board keeps the
// value itself (CONFIG key 6, in its flash), so the host has no setting for
// it: this is the switch.

extension GlanceEngine {
    /// The range the firmware accepts for CONFIG key 6.
    public static let panelClockRange = 10...80

    /// Asks a board to clock its panel at `mhz` MHz from now on (firmware
    /// 0.5 applies it at once; older firmware at its next reboot), or at
    /// its default (40) with nil. The board stores the value. This travels
    /// on the link, not through the panel, so it also undoes a clock that
    /// left the picture unreadable.
    ///
    /// False when the board is not connected or the value is out of range.
    @discardableResult
    public func setPanelClock(_ boardID: String, mhz: Int?) -> Bool {
        if let mhz, !GlanceEngine.panelClockRange.contains(mhz) { return false }
        return sync {
            guard let c = controllers[boardID], let link = c.link, link.session.state == .ready else { return false }
            link.session.send(.config(key: ConfigKey.spiMHz.rawValue, value: Int32(mhz ?? -1)))
            // What the panel shows may be wrong from the clock before.
            link.session.requestFullRepaint()
            log("board \(c.name): panel clock \(mhz.map { "\($0) MHz" } ?? "back to the default")")
            return true
        }
    }

    /// `POST /v1/boards/<board>/panel-clock` with `{"mhz": 80}`, or
    /// `{"mhz": null}` for the board's default. Chained in front of `next`
    /// (see `startControlServer`).
    func panelRoutes(then next: (@Sendable (HTTPRequest, Bool) -> HTTPResponse?)?) -> @Sendable (HTTPRequest, Bool) -> HTTPResponse? {
        { [weak self] request, authorized in
            let s = request.segments
            guard let self, s.count == 4, s[0] == "v1", s[1] == "boards", s[3] == "panel-clock", request.method == "POST" else {
                return next?(request, authorized)
            }
            guard authorized else {
                var response = HTTPResponse.error(401, "missing or wrong bearer token")
                response.headers.append(("WWW-Authenticate", "Bearer realm=\"glance\""))
                return response
            }
            do {
                let boards = self.boards
                let id: String
                if s[2] == "default", let first = boards.first { id = first.id } else { id = try WallRoutes.resolve(s[2], self) }
                let body = try WallRoutes.body(request)
                let mhz: Int?
                switch body["mhz"] {
                case nil, .some(.null): mhz = nil
                case let v?:
                    guard let n = v.int, GlanceEngine.panelClockRange.contains(n) else {
                        throw ControlError(400, "mhz is \(GlanceEngine.panelClockRange.lowerBound) to \(GlanceEngine.panelClockRange.upperBound), or null for the board's default")
                    }
                    mhz = n
                }
                guard self.setPanelClock(id, mhz: mhz) else { throw ControlError(409, "board \(id) is not connected") }
                return .json(["board": .string(id), "mhz": mhz.map { JSONValue($0) } ?? .null])
            } catch let error as ControlError {
                return .error(error.status, error.message, extra: error.extra)
            } catch {
                return .error(400, "\(error)")
            }
        }
    }
}
