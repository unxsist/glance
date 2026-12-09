import Foundation
#if os(Windows)
import GlanceCore
#endif
import GlanceControl

/// The `overhead` section of the configuration file, for `glancectl
/// overhead` when no engine runs. Reads and writes that one section and
/// leaves every other setting as it is.
public enum OverheadFiles {
    /// `$GLANCE_CONFIG`, else `$XDG_CONFIG_HOME/glance/config.json`, else
    /// `~/.config/glance/config.json`: the engine's own rule.
    public static var configURL: URL {
        let env = ProcessInfo.processInfo.environment
        if let p = env["GLANCE_CONFIG"], !p.isEmpty { return URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }
        #if os(Windows)
        return WindowsFolders.config(env).appendingPathComponent("config.json")
        #else
        if let x = env["XDG_CONFIG_HOME"], !x.isEmpty { return URL(fileURLWithPath: x).appendingPathComponent("glance/config.json") }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/glance/config.json")
        #endif
    }

    private static func document(at url: URL) throws -> [String: JSONValue] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let o = try JSONValue.parse(data).object else { throw CocoaError(.fileReadCorruptFile) }
        return o
    }

    /// The settings in the file; nil when no location is set.
    public static func load(from url: URL) throws -> OverheadSettings? {
        OverheadSettings(json: try document(at: url)["overhead"])
    }

    /// Writes the settings, or with nil removes the section (and with it
    /// the location).
    public static func save(_ settings: OverheadSettings?, to url: URL) throws {
        var document = try document(at: url)
        if let settings {
            document["overhead"] = settings.merged(into: document["overhead"])
        } else {
            document.removeValue(forKey: "overhead")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let any = try JSONSerialization.jsonObject(with: Data(JSONValue.object(document).serialized().utf8))
        var text = try JSONSerialization.data(withJSONObject: any, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        text.append(0x0A)
        try text.write(to: url, options: .atomic)
    }
}

extension OverheadSettings {
    /// These settings written over an existing `overhead` object, keeping
    /// fields this version does not know.
    public func merged(into existing: JSONValue?) -> JSONValue {
        var o = existing?.object ?? [:]
        for (key, value) in json.object ?? [:] { o[key] = value }
        return .object(o)
    }

    /// Applies the fields of a JSON object (an API request) that are
    /// present; throws a sentence when one is not usable.
    public mutating func apply(_ json: JSONValue) throws {
        func fail(_ message: String) -> OverheadSettingsError { OverheadSettingsError(description: message) }
        let lat = json["latitude"], lon = json["longitude"]
        if lat != nil || lon != nil {
            guard let la = lat?.double, let lo = lon?.double else { throw fail("latitude and longitude are numbers, and come together") }
            let point = GeoPoint(la, lo)
            guard point.isValid else { throw fail("latitude is -90 to 90 and longitude -180 to 180") }
            location = point
        }
        if let v = json["rangeNm"] {
            guard let n = v.int, OverheadSettings.ranges.contains(n) else {
                throw fail("rangeNm is one of \(OverheadSettings.ranges.map(String.init).joined(separator: ", "))")
            }
            rangeNm = n
        }
        if let v = json["units"] {
            guard let u = v.string.flatMap(OverheadUnits.init(rawValue:)) else {
                throw fail("units is one of \(OverheadUnits.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            units = u
        }
        if let v = json["source"] {
            guard let s = v.string.flatMap(Service.init(rawValue:)) else {
                throw fail("source is one of \(Service.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            service = s
        }
        if let v = json["ground"] {
            guard let b = v.bool else { throw fail("ground is true or false") }
            ground = b
        }
        if let v = json["routes"] {
            guard let b = v.bool else { throw fail("routes is true or false") }
            routes = b
        }
    }

    /// What these settings make Glance send, for the API and `glancectl
    /// overhead`: the answer to "what leaves my computer".
    public var disclosure: JSONValue {
        let point = sentPoint
        var o: [String: JSONValue] = [
            "service": .string(service.rawValue), "site": .string(service.site),
            "latitude": .string(point.latitude), "longitude": .string(point.longitude),
            "radiusNm": JSONValue(rangeNm + OverheadSettings.roundingMargin), "everySeconds": JSONValue(Int(service.interval)),
            "url": .string(requestURL(rangeNm: rangeNm).absoluteString), "userAgent": .string(URLSessionOverheadTransport.userAgent),
        ]
        if routes { o["routes"] = .object(["service": "adsbdb.com", "what": "the callsign of the airline flight being read out", "url": "https://api.adsbdb.com/v0/callsign/<callsign>"]) }
        return .object(o)
    }
}

public struct OverheadSettingsError: Error, CustomStringConvertible, Equatable {
    public var description: String
}
