import Foundation
import GlanceCore

extension ExtrasServices {
    /// Where the overhead page gets its aircraft. The engine puts its live
    /// feed here before building pages; until then the page only says how
    /// to turn it on.
    public nonisolated(unsafe) static var overhead: OverheadSource = NoOverhead()
}

/// A made-up sky for the simulator, pictures and tests: no network, no
/// real flights. The viewer stands at the Statue of Liberty in New York
/// Harbor; callsigns, registrations and addresses are invented.
public final class SampleOverheadSource: OverheadSource {
    /// The simulator's wall clock starts here (see glance-sim).
    public static let start = Date(timeIntervalSince1970: 1_796_646_480)
    /// The statue's pedestal: a landmark, not anyone's home.
    public static let viewer = GeoPoint(40.6892, -74.0445)

    public var state: OverheadSnapshot.State
    public var aircraft: [Aircraft]
    public var units: OverheadUnits
    public var service: OverheadSettings.Service
    public var problem: String?
    /// Seconds since the report when the simulator's clock starts.
    public var age: TimeInterval
    public var lastSeen: OverheadSnapshot.Sighting?
    public var routes: [String: FlightRoute]
    public let defaultRange: Int

    public init(
        _ state: OverheadSnapshot.State = .live, aircraft: [Aircraft] = SampleOverheadSource.sky, units: OverheadUnits = .metric,
        service: OverheadSettings.Service = .adsbfi, range: Int = 25, age: TimeInterval = 3, problem: String? = nil,
        lastSeen: OverheadSnapshot.Sighting? = nil, routes: [String: FlightRoute] = SampleOverheadSource.routes
    ) {
        self.state = state
        self.aircraft = aircraft
        self.units = units
        self.service = service
        defaultRange = range
        self.age = age
        self.problem = problem
        self.lastSeen = lastSeen
        self.routes = routes
    }

    public func snapshot(at now: Date, rangeNm: Int) -> OverheadSnapshot {
        guard state != .setup else { return OverheadSnapshot(state: .setup) }
        // Seconds into the simulation, wrapped so any clock gives a sky
        // with the aircraft still in range.
        var run = now.timeIntervalSince(SampleOverheadSource.start).truncatingRemainder(dividingBy: 120)
        if run < 0 { run += 120 }
        var out = OverheadSnapshot(state: state, units: units, service: service, problem: problem, lastSeen: lastSeen)
        if state == .waiting { return out }
        // A live feed gets a report every ten seconds; an old one stays old.
        let live = state == .live
        out.age = live ? (age + run).truncatingRemainder(dividingBy: service.interval) : age + run
        guard state != .lost else { return out }
        let moved = aircraft.map { $0.moved(by: live ? run : age + run) }.filter { $0.distance <= Double(rangeNm) }
        out.aircraft = moved.sorted { $0.distance < $1.distance }
        for a in out.aircraft where !a.isOnGround {
            // Where it was at the three reports before.
            out.trails[a.hex] = (1...3).reversed().map { k in
                let back = a.moved(by: 0.001).backed(by: Double(k) * service.interval + (out.age ?? 0))
                return OverheadSnapshot.Point2(back.east, back.north)
            }
        }
        return out
    }

    public func route(for aircraft: Aircraft, at now: Date) -> RouteAnswer {
        guard let callsign = aircraft.callsign, let route = routes[callsign] else { return .none }
        return .known(route)
    }

    // MARK: The made-up sky

    static func plane(
        _ hex: String, _ callsign: String, _ registration: String, _ type: String, _ model: String, _ category: String,
        feet: Double?, rate: Double = 0, speed: Double, track: Double, east: Double, north: Double, squawk: String = "1200", owner: String? = nil
    ) -> Aircraft {
        Aircraft(
            hex: hex, callsign: callsign, registration: registration, type: type, model: model, operatorName: owner, category: category,
            altitude: feet.map { .feet($0) } ?? .ground, speed: speed, track: track, verticalRate: rate, squawk: squawk, east: east, north: north)
    }

    /// Seven aircraft around New York Harbor: an arrival close by, two
    /// departures, a heavy climbing out over the ocean, a freighter high
    /// above, a light aircraft and a helicopter.
    public static let sky: [Aircraft] = [
        plane("a1b201", "UAL2207", "N27552", "B38M", "BOEING 737 MAX 8", "A3", feet: 4300, rate: -900, speed: 215, track: 228, east: 2.6, north: 2.4, squawk: "4144"),
        plane("a1b202", "DAL418", "N834DN", "B739", "BOEING 737-900", "A3", feet: 11_200, rate: 2100, speed: 310, track: 52, east: -7.4, north: -4.6, squawk: "2623"),
        plane("a1b203", "JBU615", "N709JB", "A320", "AIRBUS A-320", "A3", feet: 7800, rate: 1500, speed: 280, track: 138, east: 9.2, north: -8.4, squawk: "6273"),
        plane("a1b204", "BAW112", "G-STBK", "B77W", "BOEING 777-300ER", "A5", feet: 17_400, rate: 1800, speed: 390, track: 72, east: 15.0, north: 4.4, squawk: "2545"),
        plane("a1b205", "FDX1408", "N623FE", "MD11", "MCDONNELL DOUGLAS MD-11", "A5", feet: 36_000, speed: 472, track: 248, east: -12.5, north: 16.8, squawk: "1123"),
        plane("a1b206", "N512KT", "N512KT", "C172", "CESSNA 172 Skyhawk", "A1", feet: 1500, speed: 96, track: 305, east: -4.8, north: 7.6, owner: "Harbor Flying Club"),
        plane("a1b207", "N70PD", "N70PD", "B429", "BELL 429", "A7", feet: 800, speed: 108, track: 176, east: 5.2, north: -1.6, owner: "Harbor Air Tours"),
    ]

    static func airport(_ code: String, _ city: String, _ lat: Double, _ lon: Double) -> FlightRoute.Airport {
        FlightRoute.Airport(code: code, city: city, place: GeoPoint(lat, lon))
    }

    public static let routes: [String: FlightRoute] = [
        "UAL2207": FlightRoute(origin: airport("ORD", "Chicago", 41.98, -87.90), destination: airport("EWR", "Newark", 40.69, -74.17), airline: "United Airlines"),
        "DAL418": FlightRoute(origin: airport("EWR", "Newark", 40.69, -74.17), destination: airport("BOS", "Boston", 42.36, -71.01), airline: "Delta Air Lines"),
        "JBU615": FlightRoute(origin: airport("JFK", "New York", 40.64, -73.78), destination: airport("MCO", "Orlando", 28.43, -81.31), airline: "JetBlue"),
        "BAW112": FlightRoute(origin: airport("JFK", "New York", 40.64, -73.78), destination: airport("LHR", "London", 51.47, -0.45), airline: "British Airways"),
        "FDX1408": FlightRoute(origin: airport("CDG", "Paris", 49.01, 2.55), destination: airport("MEM", "Memphis", 35.04, -89.98), airline: "FedEx"),
        "RPA4521": FlightRoute(origin: airport("PIT", "Pittsburgh", 40.49, -80.23), destination: airport("LGA", "New York", 40.78, -73.87), airline: "Republic Airways"),
    ]

    /// The sky with one aircraft that has set the emergency code.
    public static var emergencySky: [Aircraft] {
        var list = sky
        list[0] = plane("a1b208", "RPA4521", "N421YX", "E75L", "EMBRAER 175", "A3", feet: 6200, rate: -1400, speed: 248, track: 96, east: -5.6, north: 3.0, squawk: "7700")
        return list
    }

    /// Forty aircraft: the busiest picture the scope draws.
    public static var busySky: [Aircraft] {
        var random = XRandom(seed: 7)
        let types: [(String, String, String)] = [("A320", "AIRBUS A-320", "A3"), ("B738", "BOEING 737-800", "A3"), ("E75L", "EMBRAER 175", "A3"), ("B77W", "BOEING 777-300ER", "A5"), ("C172", "CESSNA 172 Skyhawk", "A1"), ("B429", "BELL 429", "A7")]
        let airlines = ["UAL", "DAL", "JBU", "AAL", "RPA", "FDX", "BAW", "EDV"]
        return sky + (0..<33).map { i in
            let t = types[random.int(0..<types.count)]
            let bearing = random.unit() * 2 * Double.pi, distance = 3 + random.unit() * 21
            let feet = t.2 == "A1" || t.2 == "A7" ? 600 + random.unit() * 2400 : 2000 + random.unit() * 36_000
            let callsign = t.2 == "A1" || t.2 == "A7" ? "N\(100 + random.int(0..<800))GL" : "\(airlines[random.int(0..<airlines.count)])\(100 + random.int(0..<3900))"
            return plane(
                String(format: "a1c%03x", i), callsign, "N\(200 + i)GL", t.0, t.1, t.2, feet: (feet / 25).rounded() * 25,
                rate: Double(random.int(0..<5) - 2) * 700, speed: t.2 == "A1" ? 100 : (t.2 == "A7" ? 110 : 220 + random.unit() * 250),
                track: random.unit() * 360, east: distance * sin(bearing), north: distance * cos(bearing))
        }
    }
}

extension Aircraft {
    /// Where the aircraft was `seconds` ago, flying as it does now.
    func backed(by seconds: Double) -> Aircraft {
        var out = self
        if let speed, let track {
            let run = speed * seconds / 3600
            out.east -= run * sin(track * .pi / 180)
            out.north -= run * cos(track * .pi / 180)
        }
        return out
    }
}

extension ScreensGallery {
    /// The overhead page in each state worth looking at, over a made-up sky.
    static let overheadGallery: [Gallery.Entry] = {
        typealias S = SampleOverheadSource
        func page(_ source: S, range: Int? = nil, select: String? = nil) -> Screen {
            let screen = OverheadScreen(source: source, range: range)
            if let select { screen.select(select) }
            return screen
        }
        let earlier = OverheadSnapshot.Sighting(name: "JBU615", at: S.start.addingTimeInterval(-14 * 60))
        return [
            Gallery.Entry("overhead", "Overhead: seven aircraft, the nearest read out with its route") { page(S()) },
            Gallery.Entry("overhead-selected", "Overhead: a tapped aircraft climbing out, flight levels and knots") {
                page(S(units: .aviation), select: "a1b204")
            },
            Gallery.Entry("overhead-light", "Overhead: a light aircraft without a route, miles and feet") {
                page(S(units: .imperial), select: "a1b206")
            },
            Gallery.Entry("overhead-emergency", "Overhead: an aircraft that has set the emergency code 7700") { page(S(aircraft: S.emergencySky)) },
            Gallery.Entry("overhead-busy", "Overhead: forty aircraft within 25 nautical miles") { page(S(aircraft: S.busySky)) },
            Gallery.Entry("overhead-near", "Overhead: the 10 nautical mile range") { page(S(), range: 10) },
            Gallery.Entry("overhead-empty", "Overhead: a quiet sky, with the last aircraft that passed") {
                page(S(aircraft: [], lastSeen: earlier))
            },
            Gallery.Entry("overhead-stale", "Overhead: no answer for 48 seconds, the last picture dimmed") {
                page(S(.stale, age: 48, problem: "timed out"))
            },
            Gallery.Entry("overhead-lost", "Overhead: no data for three minutes, the scope empty") {
                page(S(.lost, age: 190, problem: "offline", lastSeen: OverheadSnapshot.Sighting(name: "UAL2207", at: S.start.addingTimeInterval(-190))))
            },
            Gallery.Entry("overhead-waiting", "Overhead: just turned on, waiting for the first answer") { page(S(.waiting)) },
            Gallery.Entry("overhead-setup", "Overhead before a location is set: how to turn it on, and what that sends") { page(S(.setup)) },
        ]
    }()
}
