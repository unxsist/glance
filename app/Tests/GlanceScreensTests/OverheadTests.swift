import Foundation
import GlanceControl
import GlanceCore
import XCTest

@testable import GlanceScreens

// The overhead page. Nothing here talks to a data service: answers are
// written by hand in the shape adsb.fi, adsb.lol and adsbdb gave on
// 2026-12-08, with invented flights. The viewer stands at the Statue of
// Liberty.

/// Answers requests from a script and remembers what was asked.
final class FakeOverheadTransport: OverheadTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _asked: [URL] = []
    private var _reply: @Sendable (URL) -> OverheadResponse

    init(_ reply: @escaping @Sendable (URL) -> OverheadResponse = { _ in OverheadResponse(status: 200, body: Data(OverheadFixtures.sky.utf8)) }) {
        _reply = reply
    }

    var asked: [URL] { lock.lock(); defer { lock.unlock() }; return _asked }
    /// Requests to the aircraft service, without the route lookups.
    var aircraftRequests: [URL] { asked.filter { !$0.path.contains("/callsign/") } }
    var routeRequests: [URL] { asked.filter { $0.path.contains("/callsign/") } }

    func reply(_ reply: @escaping @Sendable (URL) -> OverheadResponse) {
        lock.lock()
        _reply = reply
        lock.unlock()
    }

    private func note(_ url: URL) -> @Sendable (URL) -> OverheadResponse {
        lock.lock(); defer { lock.unlock() }
        _asked.append(url)
        return _reply
    }

    func get(_ url: URL, timeout: TimeInterval) async -> OverheadResponse {
        note(url)(url)
    }
}

enum OverheadFixtures {
    static let viewer = SampleOverheadSource.viewer
    static let t0 = Date(timeIntervalSince1970: 1_796_774_000)

    /// One aircraft the way readsb writes it. `north` and `east` are
    /// nautical miles from the viewer.
    static func entry(
        _ hex: String, flight: String? = "GLA100  ", r: String? = "N100GL", north: Double, east: Double, alt: String = "12000",
        gs: Double = 300, track: Double = 90, rate: Int = 0, squawk: String = "1200", extra: String = ""
    ) -> String {
        let lat = viewer.latitude + north / 60
        let lon = viewer.longitude + east / (60 * cos(viewer.latitude * .pi / 180))
        var fields = ["\"hex\":\"\(hex)\"", "\"type\":\"adsb_icao\""]
        if let flight { fields.append("\"flight\":\"\(flight)\"") }
        if let r { fields.append("\"r\":\"\(r)\"") }
        fields += [
            "\"t\":\"B738\"", "\"desc\":\"BOEING 737-800\"", "\"alt_baro\":\(alt)", "\"gs\":\(gs)", "\"track\":\(track)",
            "\"baro_rate\":\(rate)", "\"squawk\":\"\(squawk)\"", "\"category\":\"A3\"", "\"emergency\":\"none\"",
            "\"lat\":\(lat)", "\"lon\":\(lon)", "\"seen\":0.1", "\"seen_pos\":0.0", "\"rssi\":-12.5", "\"messages\":4100",
        ]
        if !extra.isEmpty { fields.append(extra) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    static func answer(_ entries: [String]) -> String {
        "{\"ac\":[\(entries.joined(separator: ","))],\"msg\":\"No error\",\"now\":1796774184000,\"total\":\(entries.count),\"ctime\":1796774184000,\"ptime\":0}"
    }

    /// Six aircraft: one 3 NM north, one 10 NM east, one on the ground,
    /// one outside 25 NM, one without a callsign and one without a
    /// callsign or a registration; and a seventh without a position.
    static let sky = answer([
        entry("aa0001", flight: "GLA101  ", north: 3, east: 0, track: 180),
        entry("aa0002", flight: "GLA202  ", north: 0, east: 10, alt: "35000", gs: 480),
        entry("aa0003", flight: "GLA303  ", north: 1, east: -6, alt: "\"ground\"", gs: 12),
        entry("aa0004", flight: "GLA404  ", north: 30, east: 5),
        entry("aa0005", flight: nil, r: "N55GL", north: -8, east: -8),
        entry("aa0006", flight: nil, r: nil, north: 12, east: -12),
        "{\"hex\":\"aa0007\",\"flight\":\"GLA707  \",\"alt_baro\":9000,\"seen\":14.2}",
    ])

    /// An entry of adsb.fi's answer over New York on 2026-12-08, with the
    /// flight and registration replaced: every field it had, null `desc`
    /// left out as the service leaves it out.
    static let adsbfi = """
    {"ac":[{"hex":"a00001","type":"adsb_icao","flight":"GLA2084 ","r":"N579GL","t":"B744","desc":"BOEING 747-400",
    "ownOp":"GLANCE AIR FREIGHT CO","year":"1999","alt_baro":6275,"alt_geom":6250,"gs":283.0,"track":101.83,"baro_rate":-448,
    "squawk":"2623","emergency":"none","category":"A5","nav_qnh":1013.6,"nav_altitude_mcp":6016,"lat":40.694092,
    "lon":-74.572693,"nic":8,"rc":186,"seen_pos":0.006,"version":2,"nic_baro":1,"nac_p":10,"nac_v":2,"sil":3,
    "sil_type":"perhour","gva":2,"sda":2,"alert":0,"spi":0,"mlat":[],"tisb":[],"messages":25183,"seen":0.0,"rssi":-9.1,
    "dst":24.197,"dir":270.8}],"msg":"No error","now":1796774184000,"total":1,"ctime":1796774184000,"ptime":0}
    """

    static func route(_ callsign: String, from: (String, String, Double, Double), to: (String, String, Double, Double)) -> String {
        func airport(_ a: (String, String, Double, Double)) -> String {
            "{\"country_iso_name\":\"US\",\"country_name\":\"United States\",\"elevation\":18,\"iata_code\":\"\(a.0)\",\"icao_code\":\"K\(a.0)\",\"latitude\":\(a.2),\"longitude\":\(a.3),\"municipality\":\"\(a.1)\",\"name\":\"\(a.1) International Airport\"}"
        }
        return "{\"response\":{\"flightroute\":{\"callsign\":\"\(callsign)\",\"callsign_icao\":\"\(callsign)\",\"callsign_iata\":\"GL101\",\"airline\":{\"name\":\"Glance Air\",\"icao\":\"GLA\",\"iata\":\"GL\",\"country\":\"United States\",\"country_iso\":\"US\",\"callsign\":\"GLANCE\"},\"origin\":\(airport(from)),\"destination\":\(airport(to))}}}"
    }

    static let denverToNewark = route("GLA101", from: ("DEN", "Denver", 39.8617, -104.673), to: ("EWR", "New York", 40.6925, -74.1687))

    static func settings() -> OverheadSettings { OverheadSettings(location: viewer) }
}

// MARK: - Reading an answer

final class OverheadDecodeTests: XCTestCase {
    typealias F = OverheadFixtures

    func testReadsTheFieldsThePageShows() throws {
        let report = try OverheadDecoder.decode(Data(F.adsbfi.utf8), viewer: GeoPoint(40.69, -74.04))
        let a = try XCTUnwrap(report.aircraft.first)
        XCTAssertEqual(a.hex, "a00001")
        XCTAssertEqual(a.callsign, "GLA2084", "the padding to eight characters is gone")
        XCTAssertEqual(a.registration, "N579GL")
        XCTAssertEqual(a.type, "B744")
        XCTAssertEqual(a.model, "BOEING 747-400")
        XCTAssertEqual(a.operatorName, "GLANCE AIR FREIGHT CO")
        XCTAssertEqual(a.altitude, .feet(6275))
        XCTAssertEqual(a.speed, 283)
        XCTAssertEqual(a.track, 101.83)
        XCTAssertEqual(a.verticalRate, -448)
        XCTAssertEqual(a.squawk, "2623")
        XCTAssertEqual(a.category, "A5")
        XCTAssertEqual(a.positionAge, 0.006)
        XCTAssertEqual(report.serverTime, Date(timeIntervalSince1970: 1_796_774_184), "`now` is in milliseconds")
    }

    /// The services measure `dst` and `dir` from the point in the request.
    /// Measured from that same point, this code agrees with the numbers
    /// adsb.fi gave for the entry above to a quarter of a percent: the
    /// service works on the ellipsoid, this on a sphere. On the scope that
    /// is a fifth of a pixel.
    func testDistanceAndBearingAgreeWithTheService() throws {
        let a = try XCTUnwrap(OverheadDecoder.decode(Data(F.adsbfi.utf8), viewer: GeoPoint(40.69, -74.04)).aircraft.first)
        XCTAssertEqual(a.distance, 24.197, accuracy: 24.197 * 0.0025)
        XCTAssertEqual(a.bearing, 270.8, accuracy: 0.2)
    }

    func testAltitudeIsANumberOrTheWordGround() throws {
        let list = try OverheadDecoder.decode(Data(F.sky.utf8), viewer: F.viewer).aircraft
        let byHex = Dictionary(uniqueKeysWithValues: list.map { ($0.hex, $0) })
        XCTAssertEqual(byHex["aa0001"]?.altitude, .feet(12000))
        XCTAssertEqual(byHex["aa0003"]?.altitude, .ground)
        XCTAssertEqual(byHex["aa0003"]?.isOnGround, true)
        XCTAssertNil(byHex["aa0003"]?.feet)
    }

    func testANameIsTheCallsignElseTheRegistrationElseTheAddress() throws {
        let list = try OverheadDecoder.decode(Data(F.sky.utf8), viewer: F.viewer).aircraft
        let byHex = Dictionary(uniqueKeysWithValues: list.map { ($0.hex, $0) })
        XCTAssertEqual(byHex["aa0001"]?.name, "GLA101")
        XCTAssertNil(byHex["aa0005"]?.callsign)
        XCTAssertEqual(byHex["aa0005"]?.name, "N55GL")
        XCTAssertEqual(byHex["aa0006"]?.name, "AA0006")
    }

    func testAnAircraftWithoutAPositionIsLeftOutAndTheRestIsNearestFirst() throws {
        let list = try OverheadDecoder.decode(Data(F.sky.utf8), viewer: F.viewer).aircraft
        XCTAssertEqual(list.map(\.hex), ["aa0001", "aa0003", "aa0002", "aa0005", "aa0006", "aa0004"])
        XCTAssertFalse(list.contains { $0.hex == "aa0007" })
    }

    /// `dst` and `dir` are not needed: the fixture has neither, and the
    /// places come out where they were put.
    func testPlacesComeFromLatitudeAndLongitude() throws {
        let list = try OverheadDecoder.decode(Data(F.sky.utf8), viewer: F.viewer).aircraft
        let north = try XCTUnwrap(list.first { $0.hex == "aa0001" })
        XCTAssertEqual(north.distance, 3, accuracy: 0.02)
        XCTAssertEqual(north.north, 3, accuracy: 0.02)
        XCTAssertEqual(north.east, 0, accuracy: 0.02)
        let east = try XCTUnwrap(list.first { $0.hex == "aa0002" })
        XCTAssertEqual(east.distance, 10, accuracy: 0.05)
        XCTAssertEqual(east.bearing, 90, accuracy: 0.3)
    }

    func testWhatIsNotAnAnswerThrowsAndOddFieldsAreSkipped() throws {
        XCTAssertThrowsError(try OverheadDecoder.decode(Data("<html>rate limited</html>".utf8), viewer: F.viewer))
        XCTAssertThrowsError(try OverheadDecoder.decode(Data("{\"msg\":\"No error\"}".utf8), viewer: F.viewer))
        XCTAssertThrowsError(try OverheadDecoder.decode(Data("[]".utf8), viewer: F.viewer))
        // Wrong types and impossible places are not aircraft; they do not stop the rest.
        let odd = """
        {"ac":[{"hex":"bb0001","lat":"40.7","lon":-74.0},{"hex":"bb0002","lat":140.7,"lon":-74.0},{"hex":true,"lat":40.7,"lon":-74.0},
        "text",{"hex":"bb0004","lat":40.7,"lon":-74.0,"alt_baro":true,"gs":"fast","flight":"        ","squawk":7700}],"now":1796774184.5}
        """
        let report = try OverheadDecoder.decode(Data(odd.utf8), viewer: F.viewer)
        XCTAssertEqual(report.aircraft.map(\.hex), ["bb0004"])
        let a = report.aircraft[0]
        XCTAssertNil(a.altitude)
        XCTAssertNil(a.speed)
        XCTAssertNil(a.callsign, "a callsign of spaces is none")
        XCTAssertNil(a.squawk, "a squawk is text")
        XCTAssertNil(a.emergency)
        XCTAssertEqual(report.serverTime, Date(timeIntervalSince1970: 1_796_774_184.5), "seconds are taken as seconds")
        XCTAssertEqual(try OverheadDecoder.decode(Data("{\"ac\":[]}".utf8), viewer: F.viewer).aircraft, [])
    }

    func testReadsARoute() throws {
        let route = try XCTUnwrap(FlightRoute.decode(Data(F.denverToNewark.utf8)))
        XCTAssertEqual(route.origin.code, "DEN")
        XCTAssertEqual(route.origin.city, "Denver")
        XCTAssertEqual(route.destination.code, "EWR")
        XCTAssertEqual(route.destination.city, "New York")
        XCTAssertEqual(route.airline, "Glance Air")
        XCTAssertEqual(route.destination.place, GeoPoint(40.6925, -74.1687))
        XCTAssertNil(FlightRoute.decode(Data("{\"response\":\"unknown callsign\"}".utf8)))
        XCTAssertNil(FlightRoute.decode(Data("not json".utf8)))
        XCTAssertNil(FlightRoute.decode(Data("{\"response\":{\"flightroute\":{\"origin\":{}}}}".utf8)))
    }
}

// MARK: - Moving, selecting, wording

final class OverheadModelTests: XCTestCase {
    func plane(_ hex: String, east: Double = 0, north: Double = 0, feet: Double? = 10_000, speed: Double? = 300, track: Double? = 0, rate: Double? = nil, squawk: String? = nil) -> Aircraft {
        Aircraft(hex: hex, callsign: hex.uppercased(), altitude: feet.map { .feet($0) }, speed: speed, track: track, verticalRate: rate, squawk: squawk, east: east, north: north)
    }

    func testDeadReckoning() {
        // 480 knots due east for 10 seconds is 1.33 nautical miles.
        let moved = plane("a", speed: 480, track: 90).moved(by: 10)
        XCTAssertEqual(moved.east, 1.333, accuracy: 0.001)
        XCTAssertEqual(moved.north, 0, accuracy: 0.001)
        let southwest = plane("a", speed: 360, track: 225).moved(by: 60)
        XCTAssertEqual(southwest.east, -6 * sin(Double.pi / 4), accuracy: 0.001)
        XCTAssertEqual(southwest.north, -6 * cos(Double.pi / 4), accuracy: 0.001)
        // Without a speed or a track it stays; so does an aircraft on the ground.
        XCTAssertEqual(plane("a", east: 2, speed: nil).moved(by: 60).east, 2)
        XCTAssertEqual(plane("a", east: 2, track: nil).moved(by: 60).east, 2)
        XCTAssertEqual(plane("a", east: 2, feet: nil).moved(by: 0), plane("a", east: 2, feet: nil))
        var parked = plane("a", east: 2, speed: 15, track: 90)
        parked.altitude = .ground
        XCTAssertEqual(parked.moved(by: 60), parked)
        XCTAssertEqual(plane("a", east: 2).moved(by: -5), plane("a", east: 2), "time does not run backwards")
    }

    func testAltitudeFollowsTheRateForAShortWhile() {
        let climbing = plane("a", feet: 5000, rate: 1800)
        XCTAssertEqual(climbing.moved(by: 10).feet, 5300)
        XCTAssertEqual(climbing.moved(by: 60).feet, 5450, "a rate is carried for 15 seconds only")
        XCTAssertEqual(plane("a", feet: 35_000, rate: 64).moved(by: 10).feet, 35_000, "a level cruise wobbles; it is not a climb")
        XCTAssertEqual(climbing.trend, 1)
        XCTAssertEqual(plane("a", rate: -900).trend, -1)
        XCTAssertEqual(plane("a", rate: 200).trend, 0)
        XCTAssertEqual(plane("a", rate: nil).trend, 0)
    }

    func testWhereOnTheScope() {
        // 12.5 NM out on a 25 NM scope is halfway to the rim; east is to the right, north is up.
        let c = OverheadScreen.center, r = OverheadScreen.radius
        XCTAssertEqual(OverheadScreen.position(plane("a", east: 12.5), range: 25), Point(c.x + Int(r / 2), c.y))
        XCTAssertEqual(OverheadScreen.position(plane("a", north: 25), range: 25), Point(c.x, c.y - Int(r)))
        XCTAssertEqual(OverheadScreen.position(plane("a", east: -5, north: -5), range: 10), Point(c.x - Int(r / 2), c.y + Int(r / 2)))
        XCTAssertEqual(plane("a", east: 5, north: 5).bearing, 45, accuracy: 0.001)
        XCTAssertEqual(plane("a", east: -3).bearing, 270, accuracy: 0.001)
        XCTAssertEqual(plane("a", east: 3, north: 4).distance, 5, accuracy: 0.001)
    }

    func testWhereToLook() throws {
        // 6076 feet up and one nautical mile away is 45 degrees above the horizon.
        XCTAssertEqual(try XCTUnwrap(plane("a", east: 1, feet: 6076.12).elevation), 45, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(plane("a", east: 20, feet: 36_000).elevation), 16.5, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(plane("a", east: 0, feet: 3000).elevation), 90, accuracy: 2, "straight overhead")
        XCTAssertNil(plane("a", east: 3, feet: nil).elevation)
        XCTAssertEqual(OverheadUnits.compass(0), "N")
        XCTAssertEqual(OverheadUnits.compass(44), "NE")
        XCTAssertEqual(OverheadUnits.compass(100), "E")
        XCTAssertEqual(OverheadUnits.compass(202), "S")
        XCTAssertEqual(OverheadUnits.compass(203), "SW")
        XCTAssertEqual(OverheadUnits.compass(338), "N")
        XCTAssertEqual(OverheadUnits.compass(-90), "W")
        XCTAssertEqual(OverheadUnits.compass(720 + 135), "SE")
    }

    func testEmergencyCodesAndShapes() {
        XCTAssertEqual(plane("a", squawk: "7700").emergency, "Emergency")
        XCTAssertEqual(plane("a", squawk: "7600").emergency, "Radio failure")
        XCTAssertEqual(plane("a", squawk: "7500").emergency, "Hijack code")
        XCTAssertNil(plane("a", squawk: "7000").emergency)
        XCTAssertNil(plane("a").emergency)
        var a = plane("a")
        XCTAssertEqual(a.shape, .airliner)
        a.category = "A7"
        XCTAssertEqual(a.shape, .helicopter)
        a.category = "A1"
        XCTAssertEqual(a.shape, .light)
        a.category = "A5"
        XCTAssertEqual(a.shape, .airliner)
    }

    func testSelectionFollowsTheNearestUntilYouPick() {
        let near = plane("near", east: 2), mid = plane("mid", east: 6), far = plane("far", east: 15)
        var s = OverheadSelection()
        XCTAssertNil(s.current(in: []))
        XCTAssertEqual(s.current(in: [near, mid, far])?.hex, "near")
        XCTAssertNil(s.picked)

        // A tap steps outwards by distance and wraps to the nearest.
        s.next(in: [near, mid, far])
        XCTAssertEqual(s.current(in: [near, mid, far])?.hex, "mid")
        s.next(in: [near, mid, far])
        XCTAssertEqual(s.current(in: [near, mid, far])?.hex, "far")
        s.next(in: [near, mid, far])
        XCTAssertEqual(s.current(in: [near, mid, far])?.hex, "near")

        // The pick survives a report in which it is no longer the nearest, or second.
        s.pick("mid")
        XCTAssertEqual(s.current(in: [plane("new", east: 1), near, plane("mid", east: 7), far])?.hex, "mid")
        // When it leaves, the nearest is followed again.
        XCTAssertEqual(s.current(in: [near, far])?.hex, "near")
        XCTAssertNil(s.picked)
        s.pick("far")
        s.release()
        XCTAssertEqual(s.current(in: [near, far])?.hex, "near")
        s.next(in: [])
        XCTAssertNil(s.current(in: []))
    }

    func testTwoAircraftAtAboutTheSameDistanceDoNotSwapOnEveryReport() {
        var s = OverheadSelection()
        XCTAssertEqual(s.current(in: [plane("a", east: 5.0), plane("b", east: 5.2)])?.hex, "a")
        XCTAssertEqual(s.current(in: [plane("b", east: 4.9), plane("a", east: 5.1)])?.hex, "a", "a little nearer is not enough")
        XCTAssertEqual(s.current(in: [plane("b", east: 3.0), plane("a", east: 5.3)])?.hex, "b", "clearly nearer is")
        XCTAssertEqual(s.current(in: [plane("c", east: 2.9), plane("b", east: 3.0)])?.hex, "b")
        XCTAssertEqual(s.current(in: [plane("c", east: 2.9)])?.hex, "c", "the one followed left")
    }

    func testAnEmergencyIsReadOutBeforeTheNearest() {
        var s = OverheadSelection()
        let list = [plane("near", east: 2), plane("mayday", east: 14, squawk: "7700")]
        XCTAssertEqual(s.current(in: list)?.hex, "mayday")
        // You can still look at another one.
        s.pick("near")
        XCTAssertEqual(s.current(in: list)?.hex, "near")
    }

    func testWording() throws {
        XCTAssertEqual(OverheadUnits.metric.distance(6.48), "12 KM")
        XCTAssertEqual(OverheadUnits.metric.distance(3.44), "6.4 KM")
        XCTAssertEqual(OverheadUnits.metric.distance(5.37), "9.9 KM")
        XCTAssertEqual(OverheadUnits.metric.distance(5.39), "10 KM")
        XCTAssertEqual(OverheadUnits.imperial.distance(8.7), "10 MI")
        XCTAssertEqual(OverheadUnits.aviation.distance(8.74), "8.7 NM")
        XCTAssertEqual(OverheadUnits.metric.range(25), "46 KM")
        XCTAssertEqual(OverheadUnits.imperial.range(25), "29 MI")
        XCTAssertEqual(OverheadUnits.aviation.range(10), "10 NM")

        func altitude(_ u: OverheadUnits, _ a: Aircraft.Altitude?) -> String? { u.altitude(a).map { $0.value + ($0.unit.isEmpty ? "" : " " + $0.unit) } }
        XCTAssertEqual(altitude(.aviation, .feet(35_000)), "FL350")
        XCTAssertEqual(altitude(.aviation, .feet(18_000)), "FL180")
        XCTAssertEqual(altitude(.aviation, .feet(3430)), "3,425 FT")
        XCTAssertEqual(altitude(.imperial, .feet(35_012)), "35,000 FT")
        XCTAssertEqual(altitude(.metric, .feet(35_000)), "10,670 M")
        XCTAssertEqual(altitude(.metric, .feet(4300)), "1,310 M")
        XCTAssertEqual(altitude(.metric, .feet(-150)), "-50 M", "below sea level on a low-pressure day")
        XCTAssertEqual(altitude(.metric, .ground), "GROUND")
        XCTAssertNil(altitude(.metric, nil))

        func speed(_ u: OverheadUnits, _ k: Double?) -> String? { u.speed(k).map { "\($0.value) \($0.unit)" } }
        XCTAssertEqual(speed(.aviation, 447.4), "447 KT")
        XCTAssertEqual(speed(.metric, 447), "828 KM/H")
        XCTAssertEqual(speed(.imperial, 447), "514 MPH")
        XCTAssertNil(speed(.metric, nil))
        XCTAssertEqual(OverheadUnits.grouped(0), "0")
        XCTAssertEqual(OverheadUnits.grouped(999), "999")
        XCTAssertEqual(OverheadUnits.grouped(1000), "1,000")
        XCTAssertEqual(OverheadUnits.grouped(1_234_567), "1,234,567")
    }

    func testARouteThatWouldTakeTheAircraftFarOutOfItsWayIsNotBelieved() {
        let newYork = FlightRoute.Airport(code: "JFK", place: GeoPoint(40.64, -73.78))
        let london = FlightRoute.Airport(code: "LHR", place: GeoPoint(51.47, -0.45))
        let orlando = FlightRoute.Airport(code: "MCO", place: GeoPoint(28.43, -81.31))
        let overNewYork = OverheadFixtures.viewer
        XCTAssertTrue(FlightRoute(origin: newYork, destination: london).isPlausible(at: overNewYork))
        XCTAssertTrue(FlightRoute(origin: london, destination: newYork).isPlausible(at: overNewYork), "either direction passes here")
        XCTAssertTrue(FlightRoute(origin: newYork, destination: orlando).isPlausible(at: overNewYork))
        // London to Paris does not come by New York.
        let paris = FlightRoute.Airport(code: "CDG", place: GeoPoint(49.01, 2.55))
        XCTAssertFalse(FlightRoute(origin: london, destination: paris).isPlausible(at: overNewYork))
        // Halfway across the Atlantic is on the way from New York to London.
        XCTAssertTrue(FlightRoute(origin: newYork, destination: london).isPlausible(at: GeoPoint(52, -35)))
        // Without the airports' places there is nothing to check against.
        XCTAssertTrue(FlightRoute(origin: .init(code: "AAA"), destination: .init(code: "BBB")).isPlausible(at: overNewYork))
    }
}

// MARK: - Settings and what a request carries

final class OverheadSettingsTests: XCTestCase {
    typealias F = OverheadFixtures

    func testThereIsNoLocationUntilOneIsGiven() {
        XCTAssertNil(OverheadSettings(json: nil))
        XCTAssertNil(OverheadSettings(json: .object([:])))
        XCTAssertNil(OverheadSettings(json: ["rangeNm": 25, "units": "metric"]))
        XCTAssertNil(OverheadSettings(json: ["latitude": 40.7]), "half a place is no place")
        XCTAssertNil(OverheadSettings(json: ["latitude": 95, "longitude": 10]))
        XCTAssertNil(OverheadSettings(json: ["latitude": 40, "longitude": 181]))
        XCTAssertNil(OverheadSettings(json: ["latitude": "north", "longitude": "west"]))
        // Numbers written as text are read, as everywhere in the configuration.
        XCTAssertEqual(OverheadSettings(json: ["latitude": "40.7", "longitude": "-74.0"])?.location, GeoPoint(40.7, -74.0))
        XCTAssertNil(OverheadSettings(json: .string("40.7,-74.0")))
    }

    func testReadsAndWritesTheSection() throws {
        let s = try XCTUnwrap(OverheadSettings(json: [
            "latitude": 40.6892, "longitude": -74.0445, "rangeNm": 50, "units": "aviation", "ground": true, "source": "adsb.lol", "routes": false,
        ]))
        XCTAssertEqual(s.location, F.viewer)
        XCTAssertEqual(s.rangeNm, 50)
        XCTAssertEqual(s.units, .aviation)
        XCTAssertTrue(s.ground)
        XCTAssertEqual(s.service, .adsblol)
        XCTAssertFalse(s.routes)
        XCTAssertEqual(OverheadSettings(json: s.json), s)

        // Defaults, and values this version does not know fall back to them.
        let plain = try XCTUnwrap(OverheadSettings(json: ["latitude": 40.6892, "longitude": -74.0445, "units": "furlongs", "source": "somewhere.else", "rangeNm": 28]))
        XCTAssertEqual(plain.units, .metric)
        XCTAssertEqual(plain.service, .adsbfi, "only the two known services are ever asked")
        XCTAssertEqual(plain.rangeNm, 25, "the nearest range the page has")
        XCTAssertFalse(plain.ground)
        XCTAssertTrue(plain.routes)
        // Fields of a newer version are kept when the section is written back.
        let merged = plain.merged(into: ["latitude": 1, "later": "kept"])
        XCTAssertEqual(merged["later"]?.string, "kept")
        XCTAssertEqual(merged["latitude"]?.double, 40.6892)
    }

    func testApplyChangesOnlyWhatIsGivenAndRefusesNonsense() throws {
        var s = F.settings()
        try s.apply(["units": "imperial", "rangeNm": 10])
        XCTAssertEqual(s.units, .imperial)
        XCTAssertEqual(s.rangeNm, 10)
        XCTAssertEqual(s.location, F.viewer)
        try s.apply(["latitude": 51.5, "longitude": -0.12, "ground": true, "routes": false, "source": "adsb.lol"])
        XCTAssertEqual(s.location, GeoPoint(51.5, -0.12))
        XCTAssertTrue(s.ground)
        XCTAssertFalse(s.routes)
        XCTAssertEqual(s.service, .adsblol)
        let before = s
        for bad: JSONValue in [
            ["latitude": 51.5], ["latitude": 91, "longitude": 0], ["rangeNm": 30], ["units": "furlongs"], ["source": "https://example.com"],
            ["ground": "maybe"], ["routes": []],
        ] {
            XCTAssertThrowsError(try s.apply(bad), bad.serialized())
        }
        XCTAssertEqual(s.location, before.location)
    }

    func testTheRequestCarriesTheRoundedLocationOnly() {
        let s = F.settings()
        XCTAssertEqual(s.sentPoint.latitude, "40.7")
        XCTAssertEqual(s.sentPoint.longitude, "-74.0")
        XCTAssertEqual(s.requestURL(rangeNm: 25).absoluteString, "https://opendata.adsb.fi/api/v3/lat/40.7/lon/-74.0/dist/30")
        var lol = s
        lol.service = .adsblol
        XCTAssertEqual(lol.requestURL(rangeNm: 10).absoluteString, "https://api.adsb.lol/v2/point/40.7/-74.0/15")
        for url in [s.requestURL(rangeNm: 25), lol.requestURL(rangeNm: 50)] {
            XCTAssertFalse(url.absoluteString.contains("6892"), url.absoluteString)
            XCTAssertFalse(url.absoluteString.contains("0445"), url.absoluteString)
            XCTAssertNil(url.query, "nothing rides along in a query")
        }
        XCTAssertEqual(OverheadSettings.rounded(-0.04), "0.0", "no minus zero")
        XCTAssertEqual(OverheadSettings.rounded(0.05), "0.1")
        XCTAssertEqual(OverheadSettings.rounded(-33.86), "-33.9")
        XCTAssertEqual(OverheadSettings.rounded(179.96), "180.0")
    }

    /// The point in a request is never farther from the real place than the
    /// extra radius that is asked for, so nothing in range is missed.
    func testRoundingNeverMovesThePlaceFartherThanTheMargin() throws {
        var worst = 0.0
        for lat in stride(from: -78.0, through: 78.0, by: 6.37) {
            for lon in stride(from: -179.0, through: 179.0, by: 17.13) {
                for (dy, dx) in [(0.0, 0.0), (0.049, 0.049), (-0.049, 0.049), (0.0499, -0.0499), (0.025, -0.05)] {
                    let real = GeoPoint(lat + dy, lon + dx)
                    let s = OverheadSettings(location: real)
                    let sent = GeoPoint(try XCTUnwrap(Double(s.sentPoint.latitude)), try XCTUnwrap(Double(s.sentPoint.longitude)))
                    worst = max(worst, real.distanceAndBearing(to: sent).nm)
                }
            }
        }
        XCTAssertLessThan(worst, Double(OverheadSettings.roundingMargin))
        XCTAssertGreaterThan(worst, 3, "and a tenth of a degree really does blur the place by kilometres")
    }

    func testWhatIsSentIsSpelledOut() throws {
        let d = F.settings().disclosure
        XCTAssertEqual(d["service"]?.string, "adsb.fi")
        XCTAssertEqual(d["latitude"]?.string, "40.7")
        XCTAssertEqual(d["longitude"]?.string, "-74.0")
        XCTAssertEqual(d["radiusNm"]?.int, 30)
        XCTAssertEqual(d["everySeconds"]?.int, 10)
        XCTAssertEqual(d["userAgent"]?.string, "glance (+https://github.com/unxsist/glance)")
        XCTAssertEqual(d["routes"]?["service"]?.string, "adsbdb.com")
        XCTAssertFalse(d.serialized().contains("6892"))
        var quiet = F.settings()
        quiet.routes = false
        quiet.service = .adsblol
        XCTAssertNil(quiet.disclosure["routes"])
        XCTAssertEqual(quiet.disclosure["everySeconds"]?.int, 180)
    }

    func testTheFileHelperTouchesOnlyItsSection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-overhead-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        XCTAssertNil(try OverheadFiles.load(from: url), "no file, no location")
        try OverheadFiles.save(F.settings(), to: url)
        XCTAssertEqual(try OverheadFiles.load(from: url), F.settings())

        try Data("{\"theme\":\"amber\",\"boards\":{\"a\":{\"name\":\"Desk\"}},\"overhead\":{\"latitude\":1,\"longitude\":2,\"later\":true}}".utf8).write(to: url)
        var s = try XCTUnwrap(try OverheadFiles.load(from: url))
        XCTAssertEqual(s.location, GeoPoint(1, 2))
        s.units = .aviation
        try OverheadFiles.save(s, to: url)
        var file = try JSONValue.parse(Data(contentsOf: url))
        XCTAssertEqual(file["theme"]?.string, "amber")
        XCTAssertEqual(file["boards"]?["a"]?["name"]?.string, "Desk")
        XCTAssertEqual(file["overhead"]?["units"]?.string, "aviation")
        XCTAssertEqual(file["overhead"]?["later"]?.bool, true)

        try OverheadFiles.save(nil, to: url)
        file = try JSONValue.parse(Data(contentsOf: url))
        XCTAssertNil(file["overhead"], "off leaves no location behind")
        XCTAssertEqual(file["theme"]?.string, "amber")
        XCTAssertNil(try OverheadFiles.load(from: url))
    }
}

// MARK: - The feed: when it asks, and what it does when the answer is bad

final class OverheadFeedTests: XCTestCase {
    typealias F = OverheadFixtures

    func feed(_ transport: FakeOverheadTransport, _ change: (inout OverheadSettings) -> Void = { _ in }) -> OverheadFeed {
        var s = F.settings()
        change(&s)
        return OverheadFeed(settings: s, transport: transport)
    }

    func testWithoutALocationNothingIsAsked() async {
        let transport = FakeOverheadTransport()
        let feed = OverheadFeed(settings: nil, transport: transport)
        for i in 0..<50 {
            XCTAssertEqual(feed.snapshot(at: F.t0.addingTimeInterval(Double(i)), rangeNm: 25).state, .setup)
        }
        var a = Aircraft(hex: "aa0001", callsign: "GLA101", east: 0, north: 3)
        a.altitude = .feet(9000)
        XCTAssertEqual(feed.route(for: a, at: F.t0.addingTimeInterval(60)), .none)
        await feed.settle()
        XCTAssertEqual(transport.asked, [])
        XCTAssertEqual(feed.requestCount, 0)
        XCTAssertEqual(NoOverhead().snapshot(at: F.t0, rangeNm: 25).state, .setup)
    }

    func testTheFirstFrameAsksOnceAndThePictureFollows() async throws {
        let transport = FakeOverheadTransport()
        let feed = feed(transport)
        XCTAssertEqual(feed.snapshot(at: F.t0, rangeNm: 25).state, .waiting)
        await feed.settle()
        XCTAssertEqual(transport.asked.map(\.absoluteString), ["https://opendata.adsb.fi/api/v3/lat/40.7/lon/-74.0/dist/30"])

        let shot = feed.snapshot(at: F.t0.addingTimeInterval(1), rangeNm: 25)
        XCTAssertEqual(shot.state, .live)
        XCTAssertEqual(shot.service, .adsbfi)
        XCTAssertEqual(try XCTUnwrap(shot.age), 1, accuracy: 0.001)
        // Nearest first; the one on the ground and the one outside 25 NM are not shown.
        XCTAssertEqual(shot.aircraft.map(\.hex), ["aa0001", "aa0002", "aa0005", "aa0006"])
        XCTAssertNil(shot.problem)
        XCTAssertEqual(feed.snapshot(at: F.t0.addingTimeInterval(1), rangeNm: 10).aircraft.map(\.hex), ["aa0001"], "a board on a shorter range")
        XCTAssertEqual(feed.defaultRange, 25)
    }

    func testAircraftOnTheGroundAreShownWhenAskedFor() async {
        let transport = FakeOverheadTransport()
        let feed = feed(transport) { $0.ground = true }
        _ = feed.snapshot(at: F.t0, rangeNm: 25)
        await feed.settle()
        XCTAssertEqual(feed.snapshot(at: F.t0, rangeNm: 25).aircraft.map(\.hex), ["aa0001", "aa0003", "aa0002", "aa0005", "aa0006"])
    }

    func testBetweenAnswersAircraftMoveAlongTheirTracks() async throws {
        let transport = FakeOverheadTransport()
        let feed = feed(transport)
        _ = feed.snapshot(at: F.t0, rangeNm: 25)
        await feed.settle()
        // aa0002 flies east at 480 knots from 10 NM east: 1.33 NM further every 10 seconds.
        let then = try XCTUnwrap(feed.snapshot(at: F.t0.addingTimeInterval(9), rangeNm: 25).aircraft.first { $0.hex == "aa0002" })
        XCTAssertEqual(then.east, 10 + 480.0 * 9 / 3600, accuracy: 0.05)
        // aa0001 flies south towards the viewer at 300 knots from 3 NM north.
        let south = try XCTUnwrap(feed.snapshot(at: F.t0.addingTimeInterval(6), rangeNm: 25).aircraft.first { $0.hex == "aa0001" })
        XCTAssertEqual(south.north, 3 - 300.0 * 6 / 3600, accuracy: 0.02)
    }

    /// The limit the service publishes is one request a second. The page
    /// asks every ten seconds however often it is drawn, on however many
    /// boards.
    func testItAsksEveryTenSecondsHoweverOftenItIsDrawn() async {
        let transport = FakeOverheadTransport()
        let feed = feed(transport)
        // Sixty seconds at 20 frames a second, two boards.
        for frame in 0..<1200 {
            let now = F.t0.addingTimeInterval(Double(frame) / 20)
            _ = feed.snapshot(at: now, rangeNm: 25)
            _ = feed.snapshot(at: now, rangeNm: 25)
            if frame % 20 == 0 { await feed.settle() }
        }
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 6, "at 0, 10, 20, 30, 40 and 50 seconds")
        XCTAssertEqual(feed.requestCount, 6)
    }

    func testAPageNobodyDrawsAsksNothing() async {
        let transport = FakeOverheadTransport()
        let feed = feed(transport)
        _ = feed.snapshot(at: F.t0, rangeNm: 25)
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 1)
        // An hour passes with the page not on any board: no timer runs, so
        // nothing was asked. The first frame after that asks once.
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(transport.asked.count, 1)
        XCTAssertEqual(feed.snapshot(at: F.t0.addingTimeInterval(3600), rangeNm: 25).state, .lost, "an hour-old picture is not shown")
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 2)
        XCTAssertEqual(feed.snapshot(at: F.t0.addingTimeInterval(3601), rangeNm: 25).state, .live)
    }

    func testTheSlowServiceIsAskedEveryThreeMinutes() async {
        let transport = FakeOverheadTransport()
        let feed = feed(transport) { $0.service = .adsblol }
        for second in 0..<600 {
            _ = feed.snapshot(at: F.t0.addingTimeInterval(Double(second)), rangeNm: 25)
            if second % 30 == 0 { await feed.settle() }
        }
        await feed.settle()
        XCTAssertEqual(transport.asked.map(\.absoluteString), Array(repeating: "https://api.adsb.lol/v2/point/40.7/-74.0/30", count: 4), "at 0, 3, 6 and 9 minutes")
        // 480 requests a day if the page never leaves the board: under the 500 the service allows.
        XCTAssertLessThan(86_400 / OverheadSettings.Service.adsblol.interval, 500)
        // Its picture is still shown between two answers.
        XCTAssertEqual(feed.snapshot(at: F.t0.addingTimeInterval(540 + 170), rangeNm: 25).state, .live)
    }

    func testAskedToSlowDownItKeepsThePictureAndWaitsAsLongAsItIsTold() async throws {
        let transport = FakeOverheadTransport()
        let feed = feed(transport)
        _ = feed.snapshot(at: F.t0, rangeNm: 25)
        await feed.settle()
        transport.reply { _ in OverheadResponse(status: 429, body: Data("Too Many Requests".utf8), retryAfter: 120) }
        _ = feed.snapshot(at: F.t0.addingTimeInterval(10), rangeNm: 25)
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 2)

        // The last picture stays, first as live, then marked old.
        var shot = feed.snapshot(at: F.t0.addingTimeInterval(20), rangeNm: 25)
        XCTAssertEqual(shot.state, .live)
        XCTAssertEqual(shot.problem, "asked to slow down")
        XCTAssertEqual(shot.aircraft.count, 4)
        shot = feed.snapshot(at: F.t0.addingTimeInterval(45), rangeNm: 25)
        XCTAssertEqual(shot.state, .stale)
        XCTAssertFalse(shot.aircraft.isEmpty)
        // For the 120 seconds it was told to wait, not one request.
        for second in 11..<130 {
            _ = feed.snapshot(at: F.t0.addingTimeInterval(Double(second)), rangeNm: 25)
        }
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 2)
        // After two minutes without data the scope is empty and says why.
        shot = feed.snapshot(at: F.t0.addingTimeInterval(125), rangeNm: 25)
        XCTAssertEqual(shot.state, .lost)
        XCTAssertEqual(shot.aircraft, [])
        XCTAssertEqual(shot.problem, "asked to slow down")
        XCTAssertEqual(shot.lastSeen?.name, "GLA101")
        // Then it tries again, and recovers.
        transport.reply { _ in OverheadResponse(status: 200, body: Data(F.sky.utf8)) }
        _ = feed.snapshot(at: F.t0.addingTimeInterval(131), rangeNm: 25)
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 3)
        shot = feed.snapshot(at: F.t0.addingTimeInterval(132), rangeNm: 25)
        XCTAssertEqual(shot.state, .live)
        XCTAssertNil(shot.problem)
    }

    func testA429WithoutAWaitStillWaitsAMinute() async {
        let transport = FakeOverheadTransport { _ in OverheadResponse(status: 429) }
        let feed = feed(transport)
        for second in 0..<60 {
            _ = feed.snapshot(at: F.t0.addingTimeInterval(Double(second)), rangeNm: 25)
            await feed.settle()
        }
        XCTAssertEqual(transport.asked.count, 1)
        _ = feed.snapshot(at: F.t0.addingTimeInterval(61), rangeNm: 25)
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 2)
    }

    func testEveryFailureDoublesTheWaitUpToFiveMinutes() async {
        let transport = FakeOverheadTransport { _ in OverheadResponse(error: "timed out") }
        let feed = feed(transport)
        var times: [Int] = []
        for second in 0..<1500 {
            let before = transport.asked.count
            let shot = feed.snapshot(at: F.t0.addingTimeInterval(Double(second)), rangeNm: 25)
            await feed.settle()
            if transport.asked.count > before { times.append(second) }
            XCTAssertEqual(shot.state, .waiting, "there never was a picture")
            if second > 0 { XCTAssertEqual(shot.problem, "timed out") }
        }
        // 20, 40, 80, 160 seconds, then 300 each time.
        XCTAssertEqual(times, [0, 20, 60, 140, 300, 600, 900, 1200])
    }

    func testOtherBadAnswersAreFailuresToo() async {
        for (response, why) in [
            (OverheadResponse(status: 503), "HTTP 503"), (OverheadResponse(status: 403, body: Data("{}".utf8)), "HTTP 403"),
            (OverheadResponse(status: 200, body: Data("<html>".utf8)), "unreadable answer"), (OverheadResponse(error: "offline"), "offline"),
        ] {
            let transport = FakeOverheadTransport { _ in response }
            let feed = feed(transport)
            _ = feed.snapshot(at: F.t0, rangeNm: 25)
            await feed.settle()
            let shot = feed.snapshot(at: F.t0.addingTimeInterval(1), rangeNm: 25)
            XCTAssertEqual(shot.state, .waiting)
            XCTAssertEqual(shot.problem, why)
            _ = feed.snapshot(at: F.t0.addingTimeInterval(15), rangeNm: 25)
            await feed.settle()
            XCTAssertEqual(transport.asked.count, 1, "\(why): not again after ten seconds")
        }
    }

    func testAWiderRangeIsFetchedSoonButNotAtOnce() async {
        let transport = FakeOverheadTransport()
        let feed = feed(transport)
        _ = feed.snapshot(at: F.t0, rangeNm: 25)
        await feed.settle()
        // A hold switches the board to 50 NM half a second later.
        _ = feed.snapshot(at: F.t0.addingTimeInterval(0.5), rangeNm: 50)
        _ = feed.snapshot(at: F.t0.addingTimeInterval(1.0), rangeNm: 50)
        _ = feed.snapshot(at: F.t0.addingTimeInterval(1.9), rangeNm: 50)
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 1, "two seconds between requests, always")
        _ = feed.snapshot(at: F.t0.addingTimeInterval(2.1), rangeNm: 50)
        await feed.settle()
        XCTAssertEqual(transport.asked.last?.absoluteString, "https://opendata.adsb.fi/api/v3/lat/40.7/lon/-74.0/dist/55")
        XCTAssertEqual(feed.snapshot(at: F.t0.addingTimeInterval(2.2), rangeNm: 50).aircraft.map(\.hex), ["aa0001", "aa0002", "aa0005", "aa0006", "aa0004"])
        // A shorter range needs no request: the data covers it.
        _ = feed.snapshot(at: F.t0.addingTimeInterval(5), rangeNm: 10)
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 2)
    }

    func testTrailsAreTheEarlierReportedPlaces() async throws {
        let step = LockedCounter()
        let transport = FakeOverheadTransport { _ in
            let n = Double(step.next())
            return OverheadResponse(status: 200, body: Data(F.answer([F.entry("aa0002", north: 0, east: 10 + n)]).utf8))
        }
        let feed = feed(transport)
        for poll in 0..<5 {
            _ = feed.snapshot(at: F.t0.addingTimeInterval(Double(poll) * 10), rangeNm: 25)
            await feed.settle()
        }
        let shot = feed.snapshot(at: F.t0.addingTimeInterval(40), rangeNm: 25)
        let trail = try XCTUnwrap(shot.trails["aa0002"])
        XCTAssertEqual(trail.count, 3, "the last three, not all of them")
        for (point, east) in zip(trail, [11.0, 12.0, 13.0]) { XCTAssertEqual(point.east, east, accuracy: 0.05) }
        XCTAssertEqual(try XCTUnwrap(shot.aircraft.first).east, 14, accuracy: 0.05)
    }

    func testANewPlaceForgetsTheOldSky() async {
        let transport = FakeOverheadTransport()
        let feed = feed(transport)
        _ = feed.snapshot(at: F.t0, rangeNm: 25)
        await feed.settle()
        XCTAssertEqual(feed.snapshot(at: F.t0.addingTimeInterval(1), rangeNm: 25).state, .live)

        // Units change nothing about the data.
        var s = F.settings()
        s.units = .aviation
        feed.configure(s)
        var shot = feed.snapshot(at: F.t0.addingTimeInterval(2), rangeNm: 25)
        XCTAssertEqual(shot.state, .live)
        XCTAssertEqual(shot.units, .aviation)

        s.location = GeoPoint(51.5007, -0.1246)
        feed.configure(s)
        shot = feed.snapshot(at: F.t0.addingTimeInterval(3), rangeNm: 25)
        XCTAssertEqual(shot.state, .waiting)
        XCTAssertNil(shot.lastSeen)
        await feed.settle()
        XCTAssertEqual(transport.asked.last?.absoluteString, "https://opendata.adsb.fi/api/v3/lat/51.5/lon/-0.1/dist/30")

        feed.configure(nil)
        XCTAssertEqual(feed.snapshot(at: F.t0.addingTimeInterval(20), rangeNm: 25).state, .setup)
        await feed.settle()
        XCTAssertEqual(transport.asked.count, 2, "off is off")
    }

    // MARK: Routes

    func selected(_ callsign: String?) -> Aircraft {
        Aircraft(hex: "aa0001", callsign: callsign, altitude: .feet(9000), speed: 250, track: 90, east: 0, north: 3)
    }

    func testTheRouteOfTheSelectedFlightIsLookedUpOnceAndKept() async {
        let transport = FakeOverheadTransport { url in
            OverheadResponse(status: 200, body: Data((url.path.contains("/callsign/") ? F.denverToNewark : F.sky).utf8))
        }
        let feed = feed(transport)
        let a = selected("GLA101")
        // Stepping past an aircraft is not a reason to look it up.
        XCTAssertEqual(feed.route(for: a, at: F.t0), .looking)
        XCTAssertEqual(feed.route(for: a, at: F.t0.addingTimeInterval(1)), .looking)
        await feed.settle()
        XCTAssertEqual(transport.routeRequests, [])
        XCTAssertEqual(feed.route(for: a, at: F.t0.addingTimeInterval(1.6)), .looking)
        await feed.settle()
        XCTAssertEqual(transport.routeRequests.map(\.absoluteString), ["https://api.adsbdb.com/v0/callsign/GLA101"])
        guard case .known(let route) = feed.route(for: a, at: F.t0.addingTimeInterval(2)) else { return XCTFail("no route") }
        XCTAssertEqual(route.origin.code, "DEN")
        XCTAssertEqual(route.destination.code, "EWR")
        // Asked on every frame for hours: still the one request.
        for minute in 0..<600 { _ = feed.route(for: a, at: F.t0.addingTimeInterval(Double(minute) * 60)) }
        await feed.settle()
        XCTAssertEqual(transport.routeRequests.count, 1)
        // The next day it is asked again.
        _ = feed.route(for: a, at: F.t0.addingTimeInterval(25 * 3600))
        _ = feed.route(for: a, at: F.t0.addingTimeInterval(25 * 3600 + 2))
        await feed.settle()
        XCTAssertEqual(transport.routeRequests.count, 2)
    }

    func testOnlyAirlineCallsignsAreLookedUp() async {
        let transport = FakeOverheadTransport()
        let feed = feed(transport)
        for callsign in ["N512KT", "GSTBK", nil, "", "GLA", "1234", "POLICE1", "N70PD", "GLANCEAIR1", "gl 101"] as [String?] {
            for second in 0..<4 { XCTAssertEqual(feed.route(for: selected(callsign), at: F.t0.addingTimeInterval(Double(second))), .none, callsign ?? "nil") }
        }
        await feed.settle()
        XCTAssertEqual(transport.asked, [], "a registration is nobody's route")
        XCTAssertTrue(OverheadFeed.isAirlineCallsign("UAL1572"))
        XCTAssertTrue(OverheadFeed.isAirlineCallsign("BAW9"))
        XCTAssertTrue(OverheadFeed.isAirlineCallsign("EZY12AB"))
        XCTAssertFalse(OverheadFeed.isAirlineCallsign("N512KT"))
    }

    func testRoutesCanBeOffAndAnUnknownFlightIsNotAskedTwice() async {
        let transport = FakeOverheadTransport { _ in OverheadResponse(status: 404, body: Data("{\"response\":\"unknown callsign\"}".utf8)) }
        let off = feed(transport) { $0.routes = false }
        for second in 0..<5 { XCTAssertEqual(off.route(for: selected("GLA101"), at: F.t0.addingTimeInterval(Double(second))), .none) }
        await off.settle()
        XCTAssertEqual(transport.asked, [])

        let feed = feed(transport)
        _ = feed.route(for: selected("GLA101"), at: F.t0)
        _ = feed.route(for: selected("GLA101"), at: F.t0.addingTimeInterval(2))
        await feed.settle()
        XCTAssertEqual(transport.routeRequests.count, 1)
        for second in 3..<3600 where second % 7 == 0 {
            XCTAssertEqual(feed.route(for: selected("GLA101"), at: F.t0.addingTimeInterval(Double(second))), .none)
        }
        await feed.settle()
        XCTAssertEqual(transport.routeRequests.count, 1)
    }

    func testTroubleAtTheRouteDatabaseLeavesItAlone() async {
        let transport = FakeOverheadTransport { _ in OverheadResponse(status: 429, retryAfter: 300) }
        let feed = feed(transport)
        _ = feed.route(for: selected("GLA101"), at: F.t0)
        _ = feed.route(for: selected("GLA101"), at: F.t0.addingTimeInterval(2))
        await feed.settle()
        XCTAssertEqual(transport.routeRequests.count, 1)
        // Another flight within the five minutes: no request.
        for second in stride(from: 3.0, to: 300, by: 3) { _ = feed.route(for: selected("GLA202"), at: F.t0.addingTimeInterval(second)) }
        await feed.settle()
        XCTAssertEqual(transport.routeRequests.count, 1)
        _ = feed.route(for: selected("GLA202"), at: F.t0.addingTimeInterval(303))
        await feed.settle()
        XCTAssertEqual(transport.routeRequests.count, 2)
    }

    func testARouteThatCannotBeThisFlightIsNotShown() async {
        // The database says London to Paris; the aircraft is over New York.
        let wrong = F.route("GLA101", from: ("LHR", "London", 51.47, -0.45), to: ("CDG", "Paris", 49.01, 2.55))
        let transport = FakeOverheadTransport { _ in OverheadResponse(status: 200, body: Data(wrong.utf8)) }
        let feed = feed(transport)
        _ = feed.route(for: selected("GLA101"), at: F.t0)
        _ = feed.route(for: selected("GLA101"), at: F.t0.addingTimeInterval(2))
        await feed.settle()
        XCTAssertEqual(feed.route(for: selected("GLA101"), at: F.t0.addingTimeInterval(3)), .none)
    }
}

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value - 1 }
}

// MARK: - The real transport, against a server on this computer

final class OverheadTransportTests: XCTestCase {
    /// What a request carries besides the address: a name for the project,
    /// and nothing that says who is asking.
    func testARequestNamesTheProjectAndNothingElse() async throws {
        let seen = LockedRequests()
        let server = HTTPServer { request in
            seen.add(request)
            if request.path.hasSuffix("/slow") {
                return HTTPResponse(status: 429, headers: [("Retry-After", "90"), ("Set-Cookie", "id=abc; Path=/")], body: Data("slow down".utf8))
            }
            return HTTPResponse(status: 200, headers: [("Content-Type", "application/json"), ("Set-Cookie", "id=abc; Path=/")], body: Data(OverheadFixtures.sky.utf8))
        }
        try server.start()
        defer { server.stop() }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let transport = URLSessionOverheadTransport()
        let url = OverheadFixtures.settings().requestURL(rangeNm: 25, base: base)

        let first = await transport.get(url, timeout: 5)
        XCTAssertEqual(first.status, 200)
        XCTAssertNil(first.error)
        XCTAssertEqual(try OverheadDecoder.decode(first.body, viewer: OverheadFixtures.viewer).aircraft.count, 6)
        // A second request, after the server tried to set a cookie.
        _ = await transport.get(url, timeout: 5)

        XCTAssertEqual(seen.all.count, 2)
        for request in seen.all {
            XCTAssertEqual(request.method, "GET")
            XCTAssertEqual(request.path, "/api/v3/lat/40.7/lon/-74.0/dist/30")
            XCTAssertEqual(request.query, [:])
            XCTAssertEqual(request.headers["user-agent"], "glance (+https://github.com/unxsist/glance)")
            XCTAssertNil(request.headers["cookie"], "no cookie comes back")
            XCTAssertNil(request.headers["authorization"])
            XCTAssertNil(request.headers["referer"])
            XCTAssertEqual(request.headers["accept-language"], "en", "not the user's languages")
            XCTAssertTrue(request.body.isEmpty)
            // Nothing in any header names the user, the computer or the real place.
            let everything = request.headers.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
            for secret in [NSUserName(), ProcessInfo.processInfo.hostName, "6892", "0445"] where secret.count > 2 {
                XCTAssertFalse(everything.localizedCaseInsensitiveContains(secret), "\(secret) in \(everything)")
            }
        }

        let slow = await transport.get(base.appendingPathComponent("slow"), timeout: 5)
        XCTAssertEqual(slow.status, 429)
        XCTAssertEqual(slow.retryAfter, 90)
    }

    func testAServerThatIsNotThereIsAnErrorNotACrash() async throws {
        // A port nothing listens on.
        let response = await URLSessionOverheadTransport().get(try XCTUnwrap(URL(string: "http://127.0.0.1:1/api")), timeout: 3)
        XCTAssertNil(response.status)
        XCTAssertNotNil(response.error)
    }
}

final class LockedRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [HTTPRequest] = []
    func add(_ r: HTTPRequest) { lock.lock(); list.append(r); lock.unlock() }
    var all: [HTTPRequest] { lock.lock(); defer { lock.unlock() }; return list }
}

// MARK: - The page

final class OverheadScreenTests: XCTestCase {
    typealias S = SampleOverheadSource

    func draw(_ screen: Screen, at time: Double = 1, theme: Theme = .neon) -> Canvas {
        let canvas = Canvas(Bitmap(width: Display.width, height: Display.height, fill: .clear))
        screen.draw(canvas, RenderContext(time: time, date: S.start.addingTimeInterval(time), theme: theme))
        return canvas
    }

    func testEveryStatePaintsTheWholeScreenInEveryTheme() {
        for entry in ScreensGallery.overheadGallery {
            for theme in Theme.all {
                let screen = entry.make()
                XCTAssertEqual(screen.id, "overhead")
                let canvas = draw(screen, theme: theme)
                XCTAssertFalse(canvas.bitmap.pixels.contains { $0 & 0xFF == 0 }, "\(entry.id) in \(theme.name)")
                _ = draw(screen, at: 2.25, theme: theme)
            }
        }
        XCTAssertEqual(Set(ScreensGallery.overheadGallery.map(\.id)).count, ScreensGallery.overheadGallery.count)
        for id in ["overhead", "overhead-empty", "overhead-stale", "overhead-setup", "overhead-emergency"] {
            XCTAssertTrue(ScreensGallery.overheadGallery.contains { $0.id == id }, id)
        }
    }

    func testItIsInTheCatalogButNotOnABoardByDefault() throws {
        let factory = try XCTUnwrap(ScreenCatalog.factory("overhead"))
        XCTAssertEqual(factory.name, "Overhead")
        XCTAssertFalse(ScreenCatalog.defaultPageIDs.contains("overhead"), "off until you turn it on")
        // Built by the engine before a location is set, it only explains itself.
        let saved = ExtrasServices.overhead
        ExtrasServices.overhead = NoOverhead()
        defer { ExtrasServices.overhead = saved }
        let screen = factory.make(.sample())
        _ = draw(screen)
        XCTAssertFalse(screen.handle(.tap(Point(100, 120)), RenderContext()), "nothing to tap in the setup state")
        XCTAssertFalse(screen.handle(.longPress(Point(100, 120)), RenderContext()))
    }

    func testTheNearestIsReadOutAndATapStepsOutwards() throws {
        let screen = OverheadScreen(source: S())
        _ = draw(screen)
        var selection = screen.selection
        let sky = S().snapshot(at: S.start.addingTimeInterval(1), rangeNm: 25).aircraft
        XCTAssertEqual(selection.current(in: sky)?.callsign, "UAL2207")

        // A tap away from every aircraft: the next one outwards.
        XCTAssertTrue(screen.handle(.tap(Point(300, 230)), RenderContext()))
        selection = screen.selection
        XCTAssertEqual(selection.current(in: sky)?.hex, sky[1].hex)

        // A tap on an aircraft: that one.
        let target = try XCTUnwrap(sky.first { $0.callsign == "FDX1408" })
        XCTAssertTrue(screen.handle(.tap(OverheadScreen.position(target, range: 25)), RenderContext()))
        XCTAssertEqual(screen.selection.picked, target.hex)
        _ = draw(screen, at: 3)
        XCTAssertEqual(screen.selection.picked, target.hex, "it stays picked while it is in range")
        XCTAssertFalse(screen.handle(.swipe(.up, from: Point(100, 100)), RenderContext()))
    }

    func testAHoldStepsThroughTheRangesAndTheSourceIsAskedForThatRange() {
        final class Recorder: OverheadSource {
            var asked: [Int] = []
            var defaultRange = 25
            func snapshot(at now: Date, rangeNm: Int) -> OverheadSnapshot {
                asked.append(rangeNm)
                return OverheadSnapshot(state: .live, aircraft: [Aircraft(hex: "a", east: 30, north: 0)], age: 1)
            }
            func route(for aircraft: Aircraft, at now: Date) -> RouteAnswer { .none }
        }
        let source = Recorder()
        let screen = OverheadScreen(source: source)
        XCTAssertEqual(screen.range, 25)
        _ = draw(screen)
        for expected in [50, 10, 25] {
            XCTAssertTrue(screen.handle(.longPress(Point(100, 120)), RenderContext()))
            XCTAssertEqual(screen.range, expected)
            _ = draw(screen)
        }
        XCTAssertEqual(source.asked, [25, 50, 10, 25])
        // A new range in the settings is taken over, once.
        source.defaultRange = 50
        _ = draw(screen)
        XCTAssertEqual(screen.range, 50)
        XCTAssertTrue(screen.handle(.longPress(Point(100, 120)), RenderContext()))
        _ = draw(screen)
        XCTAssertEqual(screen.range, 10, "and the hold still works after that")
    }

    func testABusySkyAndOddAircraftDraw() {
        var odd = S.busySky + S.busySky.map { a -> Aircraft in
            var b = a
            b.hex += "x"
            b.east *= 0.6
            return b
        }
        // No callsign, no altitude, no speed, no track; dead centre; a very long name.
        odd.append(Aircraft(hex: "ffffff", east: 0, north: 0))
        odd.append(Aircraft(hex: "fffffe", callsign: "LONGCALLSIGN99", type: "ZZZZ", model: String(repeating: "VERY LONG MODEL NAME ", count: 4), altitude: .ground, east: 0.2, north: 0.1))
        for selected in ["ffffff", "fffffe", odd[0].hex] {
            let screen = OverheadScreen(source: S(aircraft: odd, units: .aviation))
            screen.select(selected)
            for theme in Theme.all {
                let canvas = draw(screen, theme: theme)
                XCTAssertFalse(canvas.bitmap.pixels.contains { $0 & 0xFF == 0 })
            }
        }
    }

    func testASpriteTurnsWithTheHeading() {
        // A test picture with its only ink at the top: the nose.
        let art = Bitmap(width: 48, height: 48)
        for y in 2..<14 { for x in 20..<28 { art.pixels[y * 48 + x] = Color.white.packed } }
        func centreOfInk(_ b: Bitmap) -> (x: Double, y: Double) {
            var sx = 0.0, sy = 0.0, n = 0.0
            for y in 0..<b.height { for x in 0..<b.width {
                let a = Double(b.pixels[y * b.width + x] & 0xFF)
                sx += Double(x) * a; sy += Double(y) * a; n += a
            } }
            return (sx / n - Double(b.width) / 2, sy / n - Double(b.height) / 2)
        }
        let up = centreOfInk(OverheadSprites.rotated(art, size: 24, degrees: 0))
        XCTAssertEqual(up.x, 0, accuracy: 1)
        XCTAssertLessThan(up.y, -5, "nose up")
        let east = centreOfInk(OverheadSprites.rotated(art, size: 24, degrees: 90))
        XCTAssertGreaterThan(east.x, 5, "heading 090 points right")
        XCTAssertEqual(east.y, 0, accuracy: 1)
        let south = centreOfInk(OverheadSprites.rotated(art, size: 24, degrees: 180))
        XCTAssertGreaterThan(south.y, 5)
        let west = centreOfInk(OverheadSprites.rotated(art, size: 24, degrees: 270))
        XCTAssertLessThan(west.x, -5)
        // Any angle fits on the sprite's canvas: no ink is cut off at 45 degrees.
        let full = Bitmap(width: 48, height: 48, fill: .white)
        let turned = OverheadSprites.rotated(full, size: 20, degrees: 45)
        let ink = turned.pixels.reduce(0.0) { $0 + Double($1 & 0xFF) / 255 }
        XCTAssertEqual(ink, 400, accuracy: 12, "a 20 by 20 square keeps its area")
        // The same sprite is made once.
        let ramp = Ramp([.black, .white])
        XCTAssertTrue(OverheadSprites.turned(art, size: 13, heading: 94, ramp: ramp) === OverheadSprites.turned(art, size: 13, heading: 86, ramp: ramp))
        XCTAssertFalse(OverheadSprites.turned(art, size: 13, heading: 94, ramp: ramp) === OverheadSprites.turned(art, size: 13, heading: 104, ramp: ramp))
        XCTAssertTrue(OverheadSprites.turned(art, size: 13, heading: 359, ramp: ramp) === OverheadSprites.turned(art, size: 13, heading: -2, ramp: ramp))
    }

    func testThePaintedAircraftAreInTheAssets() {
        for shape in [Aircraft.Shape.airliner, .light, .helicopter] {
            XCTAssertTrue(Assets.shared.hasImage(OverheadSprites.artName(shape)), OverheadSprites.artName(shape))
        }
    }

    func testTheSampleSkyHoldsNothingReal() {
        // Invented flights around a landmark: every address is in the block
        // these samples use, and the viewer is the statue in the harbour.
        XCTAssertEqual(S.viewer, GeoPoint(40.6892, -74.0445))
        for a in S.sky + S.emergencySky + S.busySky { XCTAssertTrue(a.hex.hasPrefix("a1b") || a.hex.hasPrefix("a1c"), a.hex) }
        XCTAssertEqual(S.sky.count, 7)
        XCTAssertEqual(S.busySky.count, 40)
    }
}
