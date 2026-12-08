import Foundation
import GlanceControl
import GlanceCore
import GlanceProtocol

/// How frames travel to boards, from the config's `link` object:
///
///     "link": { "jpeg": true, "fasterLine": true }
///
/// Both apply to each board's next connection.
public struct LinkSettings: Equatable, Sendable {
    /// Send photographs and video as JPEG to boards that decode it
    /// (firmware 0.2+). Flat UI is always sent exactly.
    public var jpeg = true
    /// After the handshake, try a faster serial line (2 Mbaud, then 1.5
    /// Mbaud) with boards that offer it, falling back to the base rate when
    /// the line does not carry it. A rate that never carried anything on a
    /// port is not tried there again while the program runs. See
    /// docs/serial.md ("A faster line").
    public var fasterLine = true

    public init() {}

    init(json: JSONValue) {
        if let j = json["jpeg"]?.bool { jpeg = j }
        if let f = json["fasterLine"]?.bool { fasterLine = f }
    }

    var json: JSONValue { .object(["jpeg": .bool(jpeg), "fasterLine": .bool(fasterLine)]) }

    /// Rates `BoardSession.fasterRates` gets with `fasterLine` on.
    public static let fasterRates = [2_000_000, 1_500_000]
}

extension BoardSession {
    /// Applies the config's link settings to a new session.
    public func apply(_ settings: LinkSettings) {
        allowJPEG = settings.jpeg
        fasterRates = settings.fasterLine ? LinkSettings.fasterRates : []
    }
}
