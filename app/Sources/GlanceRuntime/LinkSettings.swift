import Foundation
import GlanceControl
import GlanceCore
import GlanceProtocol

/// How frames travel to boards, from the config's `link` object:
///
///     "link": { "jpeg": true, "deflate": true, "fasterLine": true, "slide": true }
///
/// All apply to each board's next connection.
public struct LinkSettings: Equatable, Sendable {
    /// Send photographs and video as JPEG to boards that decode it
    /// (firmware 0.2+). Flat UI is always sent exactly.
    public var jpeg = true
    /// Compress exact pixels with DEFLATE for boards that decode it
    /// (firmware 0.4+): a full page is about a third of its run-length
    /// size. `false` keeps every board on run-length coding.
    public var deflate = true
    /// After the handshake, try a faster serial line (2 Mbaud, then 1.5
    /// Mbaud) with boards that offer it, falling back to the base rate when
    /// the line does not carry it. A rate that never carried anything on a
    /// port is not tried there again while the program runs. See
    /// docs/serial.md ("A faster line").
    public var fasterLine = true
    /// Let boards that can (firmware 0.5+) scroll a sideways page change on
    /// the panel itself: 25 to 30 positions in a quarter of a second
    /// instead of the two or three whole screens the line carries. `false`
    /// keeps the slide the host renders. See docs/protocol.md, section 5.1.
    public var slide = true

    public init() {}

    init(json: JSONValue) {
        if let j = json["jpeg"]?.bool { jpeg = j }
        if let d = json["deflate"]?.bool { deflate = d }
        if let f = json["fasterLine"]?.bool { fasterLine = f }
        if let s = json["slide"]?.bool { slide = s }
    }

    var json: JSONValue {
        .object(["jpeg": .bool(jpeg), "deflate": .bool(deflate), "fasterLine": .bool(fasterLine), "slide": .bool(slide)])
    }

    /// Rates `BoardSession.fasterRates` gets with `fasterLine` on.
    public static let fasterRates = [2_000_000, 1_500_000]
}

extension BoardSession {
    /// Applies the config's link settings to a new session.
    public func apply(_ settings: LinkSettings) {
        allowJPEG = settings.jpeg
        allowDeflate = settings.deflate
        fasterRates = settings.fasterLine ? LinkSettings.fasterRates : []
        allowSlide = settings.slide
    }
}
