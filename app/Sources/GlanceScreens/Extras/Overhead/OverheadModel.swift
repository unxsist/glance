import Foundation
import GlanceCore

// The overhead page's data, without drawing or network: aircraft as the
// data services report them, where each is from the viewer, how they move
// between two reports, which one is read out, and how numbers are worded.
// See docs/overhead.md.

/// A place on the ground, in degrees.
public struct GeoPoint: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(_ latitude: Double, _ longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180
    }

    static let earthRadiusNm = 3440.065

    /// Great-circle distance in nautical miles and the bearing to start
    /// out on (degrees clockwise from north) from here to `other`.
    public func distanceAndBearing(to other: GeoPoint) -> (nm: Double, bearing: Double) {
        let p1 = latitude * .pi / 180, p2 = other.latitude * .pi / 180
        let dp = p2 - p1, dl = (other.longitude - longitude) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        let distance = 2 * GeoPoint.earthRadiusNm * asin(min(1, a.squareRoot()))
        var bearing = atan2(sin(dl) * cos(p2), cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)) * 180 / .pi
        if bearing < 0 { bearing += 360 }
        return (distance, bearing)
    }
}

/// One aircraft in a report, placed relative to the viewer.
public struct Aircraft: Equatable, Sendable {
    public enum Altitude: Equatable, Sendable {
        case ground
        /// Barometric altitude in feet.
        case feet(Double)
    }

    /// Which painted silhouette stands for it.
    public enum Shape: Equatable, Sendable {
        case airliner, light, helicopter
    }

    /// The 24-bit transponder address as six hex digits: what tells one
    /// aircraft from another between reports.
    public var hex: String
    /// The flight's callsign, without the padding the feed adds.
    public var callsign: String?
    public var registration: String?
    /// ICAO type designator, `B738`.
    public var type: String?
    /// The type in words, `BOEING 737-800` (adsb.fi only).
    public var model: String?
    /// The registered operator, when the feed has it.
    public var operatorName: String?
    /// ADS-B emitter category, `A1` (light) to `A7` (rotorcraft).
    public var category: String?
    public var altitude: Altitude?
    /// Ground speed in knots.
    public var speed: Double?
    /// Direction of travel over the ground, degrees clockwise from north.
    public var track: Double?
    /// Feet a minute, positive up.
    public var verticalRate: Double?
    public var squawk: String?
    /// Nautical miles east and north of the viewer.
    public var east: Double
    public var north: Double
    /// How old the position was when the service answered, in seconds.
    public var positionAge: Double

    public init(
        hex: String, callsign: String? = nil, registration: String? = nil, type: String? = nil, model: String? = nil,
        operatorName: String? = nil, category: String? = nil, altitude: Altitude? = nil, speed: Double? = nil,
        track: Double? = nil, verticalRate: Double? = nil, squawk: String? = nil, east: Double, north: Double, positionAge: Double = 0
    ) {
        self.hex = hex
        self.callsign = callsign
        self.registration = registration
        self.type = type
        self.model = model
        self.operatorName = operatorName
        self.category = category
        self.altitude = altitude
        self.speed = speed
        self.track = track
        self.verticalRate = verticalRate
        self.squawk = squawk
        self.east = east
        self.north = north
        self.positionAge = positionAge
    }

    /// Nautical miles from the viewer, along the ground.
    public var distance: Double { (east * east + north * north).squareRoot() }

    /// Where to look from the viewer, degrees clockwise from north.
    public var bearing: Double {
        var b = atan2(east, north) * 180 / .pi
        if b < 0 { b += 360 }
        return b
    }

    /// What to call it: the callsign, else the registration, else the address.
    public var name: String {
        if let callsign, !callsign.isEmpty { return callsign }
        if let registration, !registration.isEmpty { return registration }
        return hex.uppercased()
    }

    public var isOnGround: Bool { altitude == .ground }

    /// Feet above sea level; nil on the ground or when not reported.
    public var feet: Double? {
        if case .feet(let f) = altitude { return f }
        return nil
    }

    /// 7500, 7600 and 7700 are the three codes a crew sets to say something
    /// is wrong.
    public var emergency: String? {
        switch squawk {
        case "7500": return "Hijack code"
        case "7600": return "Radio failure"
        case "7700": return "Emergency"
        default: return nil
        }
    }

    public var shape: Shape {
        if category == "A7" { return .helicopter }
        if category == "A1" || category == "B1" || category == "B4" { return .light }
        return .airliner
    }

    /// Climbing (+1), descending (-1) or level (0). 250 feet a minute is
    /// where the noise of a level cruise ends.
    public var trend: Int {
        guard let v = verticalRate, !isOnGround else { return 0 }
        return v > 250 ? 1 : (v < -250 ? -1 : 0)
    }

    /// How high above the horizon to look, in degrees: 0 at the horizon,
    /// 90 straight up. Nil without an altitude.
    public var elevation: Double? {
        guard let feet else { return isOnGround ? 0 : nil }
        let up = max(0, feet) / 6076.12
        return atan2(up, max(0.01, distance)) * 180 / .pi
    }

    /// Where the aircraft is `seconds` after this report if it flies on as
    /// it did: along its track at its ground speed, climbing or sinking at
    /// its rate. An estimate between two reports, not data.
    public func moved(by seconds: Double) -> Aircraft {
        guard seconds > 0, !isOnGround else { return self }
        var out = self
        if let speed, let track, speed > 0 {
            let run = speed * seconds / 3600
            out.east += run * sin(track * .pi / 180)
            out.north += run * cos(track * .pi / 180)
        }
        if let feet, let rate = verticalRate, trend != 0 {
            // Rates change quickly near a level-off: carry them a short while only.
            out.altitude = .feet(feet + rate * min(seconds, 15) / 60)
        }
        return out
    }
}

/// What one answer of a data service says.
public struct OverheadReport: Equatable, Sendable {
    /// Everything with a position, nearest first.
    public var aircraft: [Aircraft]
    /// The service's clock when it answered.
    public var serverTime: Date?
}

public struct OverheadDecodeError: Error, CustomStringConvertible, Equatable {
    public var description: String
}

/// Reads the answer of adsb.fi (`/api/v3/lat/../lon/../dist/..`) and of
/// adsb.lol (`/v2/point/..`): both speak readsb's JSON, an object with the
/// aircraft under `ac`. Written against real answers from both (December
/// 2026); fields that are missing or of another type are skipped, never
/// fatal.
public enum OverheadDecoder {
    /// - Parameter viewer: where distances and bearings are measured from.
    ///   The services' own `dst` and `dir` are not used: they are measured
    ///   from the point in the request, which is rounded (see
    ///   `OverheadSettings.sentPoint`).
    public static func decode(_ data: Data, viewer: GeoPoint) throws -> OverheadReport {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OverheadDecodeError(description: "the answer is not a JSON object")
        }
        guard let list = (root["ac"] ?? root["aircraft"]) as? [Any] else {
            throw OverheadDecodeError(description: "the answer has no aircraft list")
        }
        var out: [Aircraft] = []
        for case let o as [String: Any] in list {
            guard let hex = text(o["hex"]), let lat = number(o["lat"]), let lon = number(o["lon"]) else { continue }
            let place = GeoPoint(lat, lon)
            guard place.isValid else { continue }
            let (nm, bearing) = viewer.distanceAndBearing(to: place)
            var altitude: Aircraft.Altitude?
            if let feet = number(o["alt_baro"]) {
                altitude = .feet(feet)
            } else if text(o["alt_baro"])?.lowercased() == "ground" {
                altitude = .ground
            } else if let feet = number(o["alt_geom"]) {
                altitude = .feet(feet)
            }
            out.append(Aircraft(
                hex: hex.lowercased(), callsign: text(o["flight"]), registration: text(o["r"]), type: text(o["t"]),
                model: text(o["desc"]), operatorName: text(o["ownOp"]), category: text(o["category"]), altitude: altitude,
                speed: number(o["gs"]), track: number(o["track"]) ?? number(o["true_heading"]),
                verticalRate: number(o["baro_rate"]) ?? number(o["geom_rate"]), squawk: text(o["squawk"]),
                east: nm * sin(bearing * .pi / 180), north: nm * cos(bearing * .pi / 180),
                positionAge: max(0, number(o["seen_pos"]) ?? 0)
            ))
        }
        out.sort { $0.distance < $1.distance }
        let stamp = number(root["now"]).map { Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) }
        return OverheadReport(aircraft: out, serverTime: stamp)
    }

    static func number(_ value: Any?) -> Double? {
        // A JSON true is an NSNumber too; it is not a number here.
        guard let n = value as? NSNumber, !(value is Bool) else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    static func text(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Where a flight comes from and goes to, as the route database has it.
public struct FlightRoute: Equatable, Sendable {
    public struct Airport: Equatable, Sendable {
        /// IATA code (`JFK`), else ICAO (`KJFK`).
        public var code: String
        public var city: String?
        public var place: GeoPoint?

        public init(code: String, city: String? = nil, place: GeoPoint? = nil) {
            self.code = code
            self.city = city
            self.place = place
        }
    }

    public var origin: Airport
    public var destination: Airport
    public var airline: String?

    public init(origin: Airport, destination: Airport, airline: String? = nil) {
        self.origin = origin
        self.destination = destination
        self.airline = airline
    }

    /// Reads adsbdb's `/v0/callsign/<callsign>` answer; nil when it holds
    /// no route (an unknown callsign answers `{"response": "unknown callsign"}`).
    public static func decode(_ data: Data) -> FlightRoute? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let flight = response["flightroute"] as? [String: Any],
              let origin = airport(flight["origin"]), let destination = airport(flight["destination"])
        else { return nil }
        let airline = (flight["airline"] as? [String: Any]).flatMap { OverheadDecoder.text($0["name"]) }
        return FlightRoute(origin: origin, destination: destination, airline: airline)
    }

    private static func airport(_ value: Any?) -> Airport? {
        guard let o = value as? [String: Any],
              let code = OverheadDecoder.text(o["iata_code"]) ?? OverheadDecoder.text(o["icao_code"])
        else { return nil }
        var place: GeoPoint?
        if let lat = OverheadDecoder.number(o["latitude"]), let lon = OverheadDecoder.number(o["longitude"]) {
            let p = GeoPoint(lat, lon)
            if p.isValid { place = p }
        }
        return Airport(code: code.uppercased(), city: OverheadDecoder.text(o["municipality"]), place: place)
    }

    /// Whether an aircraft at `position` can be flying this route. Route
    /// databases are keyed by callsign, and airlines reuse callsigns, so a
    /// wrong route is common; one that would take the aircraft far out of
    /// its way is not shown. Going by way of `position` may add half the
    /// direct distance plus 150 nautical miles (holds, weather, a detour
    /// around closed airspace). Unknown airport positions pass.
    public func isPlausible(at position: GeoPoint) -> Bool {
        guard let a = origin.place, let b = destination.place else { return true }
        let direct = a.distanceAndBearing(to: b).nm
        let via = a.distanceAndBearing(to: position).nm + position.distanceAndBearing(to: b).nm
        return via <= direct * 1.5 + 150
    }
}

/// Which words and units the readout uses.
public enum OverheadUnits: String, Sendable, CaseIterable {
    /// Kilometres, km/h, metres.
    case metric
    /// Miles, mph, feet.
    case imperial
    /// Nautical miles, knots, feet and flight levels: what pilots say.
    case aviation

    static let kmPerNm = 1.852
    static let milesPerNm = 1.150_779

    public var distanceUnit: String {
        switch self {
        case .metric: return "KM"
        case .imperial: return "MI"
        case .aviation: return "NM"
        }
    }

    public func distanceValue(_ nm: Double) -> Double {
        switch self {
        case .metric: return nm * OverheadUnits.kmPerNm
        case .imperial: return nm * OverheadUnits.milesPerNm
        case .aviation: return nm
        }
    }

    /// `8.4 KM` under ten, `46 KM` from there.
    public func distance(_ nm: Double) -> String {
        let v = distanceValue(nm)
        return (v < 9.95 ? String(format: "%.1f", v) : String(Int(v.rounded()))) + " " + distanceUnit
    }

    /// A whole number for a range ring or the header: `46 KM`.
    public func range(_ nm: Double) -> String {
        "\(Int(distanceValue(nm).rounded())) \(distanceUnit)"
    }

    /// The number and the unit of an altitude: `10,670` `M`, `3,425` `FT`,
    /// or `FL350` with no unit from 18,000 feet in aviation units.
    public func altitude(_ altitude: Aircraft.Altitude?) -> (value: String, unit: String)? {
        switch altitude {
        case nil: return nil
        case .ground: return ("GROUND", "")
        case .feet(let feet):
            switch self {
            case .metric: return (OverheadUnits.grouped((feet * 0.3048 / 10).rounded() * 10), "M")
            case .imperial: return (OverheadUnits.grouped((feet / 25).rounded() * 25), "FT")
            case .aviation:
                if feet >= 18_000 { return (String(format: "FL%03d", Int((feet / 100).rounded())), "") }
                return (OverheadUnits.grouped((feet / 25).rounded() * 25), "FT")
            }
        }
    }

    public func speed(_ knots: Double?) -> (value: String, unit: String)? {
        guard let knots else { return nil }
        switch self {
        case .metric: return (String(Int((knots * OverheadUnits.kmPerNm).rounded())), "KM/H")
        case .imperial: return (String(Int((knots * OverheadUnits.milesPerNm).rounded())), "MPH")
        case .aviation: return (String(Int(knots.rounded())), "KT")
        }
    }

    /// `12,350`: a whole number with a comma every three digits.
    static func grouped(_ value: Double) -> String {
        let n = Int(value.rounded())
        var digits = String(abs(n))
        var out = ""
        while digits.count > 3 {
            out = "," + digits.suffix(3) + out
            digits.removeLast(3)
        }
        return (n < 0 ? "-" : "") + digits + out
    }

    /// The eight-point compass word for a bearing: `NE`.
    public static func compass(_ degrees: Double) -> String {
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        return names[Int((d / 45).rounded()) % 8]
    }
}

/// Which aircraft the readout describes.
///
/// Left alone it follows the nearest aircraft, an emergency first. A tap
/// picks another, and that choice holds while the aircraft is in range.
public struct OverheadSelection: Equatable, Sendable {
    /// The aircraft the viewer picked, by address.
    public private(set) var picked: String?
    /// The aircraft being followed when nothing is picked.
    private var following: String?

    public init() {}

    /// The aircraft to read out, from a list sorted nearest first.
    public mutating func current(in aircraft: [Aircraft]) -> Aircraft? {
        if let picked {
            if let hit = aircraft.first(where: { $0.hex == picked }) { return hit }
            self.picked = nil
        }
        guard let nearest = aircraft.first else {
            following = nil
            return nil
        }
        if let urgent = aircraft.first(where: { $0.emergency != nil }) {
            following = urgent.hex
            return urgent
        }
        // Two aircraft at about the same distance would swap places on
        // every report; the one being followed stays until another is
        // clearly nearer.
        if let following, let held = aircraft.first(where: { $0.hex == following }), nearest.distance > held.distance * 0.75 {
            return held
        }
        following = nearest.hex
        return nearest
    }

    /// Picks the next aircraft outwards, and after the farthest the nearest.
    public mutating func next(in aircraft: [Aircraft]) {
        guard !aircraft.isEmpty else { return }
        let now = current(in: aircraft)?.hex
        let i = aircraft.firstIndex { $0.hex == now } ?? -1
        picked = aircraft[(i + 1) % aircraft.count].hex
    }

    public mutating func pick(_ hex: String) { picked = hex }

    /// Back to following the nearest.
    public mutating func release() { picked = nil }
}
