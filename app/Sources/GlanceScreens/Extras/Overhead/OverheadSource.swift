import Foundation
import GlanceControl
import GlanceCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Where the overhead page gets its aircraft: the settings, the two data
// services, the polling and its limits. See docs/overhead.md, which says
// in plain words what leaves the computer.

/// The `overhead` section of the configuration. There is no default
/// location and none is ever guessed: without one the page asks for it
/// and nothing is requested from anyone.
public struct OverheadSettings: Equatable, Sendable {
    /// The service that is asked for aircraft, and so learns the rounded
    /// location. One at a time, and only the one named here.
    public enum Service: String, Sendable, CaseIterable {
        /// https://adsb.fi: one request a second allowed; asked every 10 seconds.
        case adsbfi = "adsb.fi"
        /// https://adsb.lol: 500 requests a day allowed; asked every 3 minutes.
        case adsblol = "adsb.lol"

        /// Seconds between two requests while the page is on a board.
        public var interval: TimeInterval { self == .adsbfi ? 10 : 180 }

        /// The shortest time between two requests whatever asks for one
        /// (a new range does): both far inside what the service allows.
        public var minimumSpacing: TimeInterval { self == .adsbfi ? 2 : 30 }

        public var site: String { self == .adsbfi ? "https://adsb.fi" : "https://adsb.lol" }

        /// The address that answers "what flies within `nm` of `point`".
        func url(_ point: (latitude: String, longitude: String), nm: Int, base: URL? = nil) -> URL {
            switch self {
            case .adsbfi:
                let root = base ?? URL(string: "https://opendata.adsb.fi")!
                return root.appendingPathComponent("api/v3/lat/\(point.latitude)/lon/\(point.longitude)/dist/\(nm)")
            case .adsblol:
                let root = base ?? URL(string: "https://api.adsb.lol")!
                return root.appendingPathComponent("v2/point/\(point.latitude)/\(point.longitude)/\(nm)")
            }
        }
    }

    /// Where the viewer is. Kept in the local configuration; requests carry
    /// `sentPoint`, never this.
    public var location: GeoPoint
    /// Radius of the scope in nautical miles: one of `ranges`.
    public var rangeNm = 25
    public var units = OverheadUnits.metric
    /// Show aircraft on the ground (taxiing, parked with the transponder on).
    public var ground = false
    public var service = Service.adsbfi
    /// Look up where the selected flight comes from and goes to, at
    /// adsbdb.com. That request carries the flight's callsign and nothing
    /// about the viewer.
    public var routes = true

    /// The ranges a long press steps through.
    public static let ranges = [10, 25, 50]

    public init(location: GeoPoint) {
        self.location = location
    }

    /// Reads the configuration's `overhead` object. Nil without a usable
    /// `latitude` and `longitude`: the page then stays in its setup state.
    public init?(json: JSONValue?) {
        guard let json, json.object != nil, let lat = json["latitude"]?.double, let lon = json["longitude"]?.double else { return nil }
        let point = GeoPoint(lat, lon)
        guard point.isValid else { return nil }
        location = point
        if let r = json["rangeNm"]?.int { rangeNm = OverheadSettings.nearestRange(r) }
        if let u = json["units"]?.string.flatMap(OverheadUnits.init(rawValue:)) { units = u }
        if let g = json["ground"]?.bool { ground = g }
        if let s = json["source"]?.string.flatMap(Service.init(rawValue:)) { service = s }
        if let r = json["routes"]?.bool { routes = r }
    }

    public var json: JSONValue {
        .object([
            "latitude": .number(location.latitude), "longitude": .number(location.longitude), "rangeNm": JSONValue(rangeNm),
            "units": .string(units.rawValue), "ground": .bool(ground), "source": .string(service.rawValue), "routes": .bool(routes),
        ])
    }

    static func nearestRange(_ nm: Int) -> Int {
        ranges.min { abs($0 - nm) < abs($1 - nm) } ?? 25
    }

    // MARK: What a request carries

    /// How far the point in a request can be from the real location, in
    /// nautical miles: half a tenth of a degree each way is at most 3 NM
    /// north-south and 3 NM east-west, 4.3 NM together. Requests ask for
    /// this much more than the range, so nothing in range is missed.
    public static let roundingMargin = 5

    /// The location as it goes into a request: rounded to one decimal of a
    /// degree. That names a cell 11 km tall and, at 50 degrees north, 7 km
    /// wide: a town or a city district, not a street. The page loses
    /// nothing by it, because distances and bearings are worked out on this
    /// computer from the unrounded location.
    public var sentPoint: (latitude: String, longitude: String) {
        (OverheadSettings.rounded(location.latitude), OverheadSettings.rounded(location.longitude))
    }

    static func rounded(_ degrees: Double) -> String {
        let text = String(format: "%.1f", degrees)
        return text == "-0.0" ? "0.0" : text
    }

    /// The request for aircraft within `rangeNm` of the viewer.
    public func requestURL(rangeNm: Int, base: URL? = nil) -> URL {
        service.url(sentPoint, nm: rangeNm + OverheadSettings.roundingMargin, base: base)
    }
}

// MARK: - Transport

/// The answer to one request.
public struct OverheadResponse: Sendable {
    public var status: Int?
    public var body: Data
    /// Seconds the service asks to be left alone (`Retry-After`).
    public var retryAfter: TimeInterval?
    public var error: String?

    public init(status: Int? = nil, body: Data = Data(), retryAfter: TimeInterval? = nil, error: String? = nil) {
        self.status = status
        self.body = body
        self.retryAfter = retryAfter
        self.error = error
    }
}

/// Fetches a URL for the overhead page. Tests put a recorded answer here.
public protocol OverheadTransport: Sendable {
    func get(_ url: URL, timeout: TimeInterval) async -> OverheadResponse
}

/// The real thing. It is not the deck's `DeckHTTPClient`: that one cuts
/// answers at 64 KB (a busy sky is more) and does not pass on
/// `Retry-After`.
public struct URLSessionOverheadTransport: OverheadTransport {
    /// Names the project and nothing about the user or the computer.
    public static let userAgent = "glance (+https://github.com/unxsist/glance)"
    static let maximumBody = 4 << 20

    private let session: URLSession

    public init() {
        // No cookies, no cache, no credentials: two requests cannot be
        // tied together by anything this side sends.
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c)
    }

    public func get(_ url: URL, timeout: TimeInterval) async -> OverheadResponse {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(URLSessionOverheadTransport.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Otherwise macOS sends the user's languages.
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.httpShouldHandleCookies = false
        do {
            let (data, response) = try await TimedRequests.data(for: request, on: session)
            let http = response as? HTTPURLResponse
            let retry = http?.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
            guard data.count <= URLSessionOverheadTransport.maximumBody else {
                return OverheadResponse(status: http?.statusCode, retryAfter: retry, error: "answer too large")
            }
            return OverheadResponse(status: http?.statusCode, body: data, retryAfter: retry)
        } catch {
            let ns = error as NSError
            if ns.code == NSURLErrorTimedOut { return OverheadResponse(error: "timed out") }
            if ns.code == NSURLErrorNotConnectedToInternet || ns.code == NSURLErrorCannotFindHost
                || ns.code == NSURLErrorCannotConnectToHost || ns.code == NSURLErrorNetworkConnectionLost {
                return OverheadResponse(error: "offline")
            }
            return OverheadResponse(error: "no answer")
        }
    }
}

// MARK: - What the page draws

/// The sky at one moment, ready to draw.
public struct OverheadSnapshot: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// No location set: nothing is asked of anyone.
        case setup
        /// The first answer has not come yet.
        case waiting
        case live
        /// The last answer is older than it should be; still shown.
        case stale
        /// Too old to show: the scope is empty.
        case lost
    }

    public var state: State
    public var units: OverheadUnits
    /// The service the data is from, for the credit its terms ask for.
    public var service: OverheadSettings.Service
    /// Aircraft within the range asked for, nearest first, moved on to now.
    public var aircraft: [Aircraft]
    /// Earlier reported positions of each aircraft (east, north in NM), oldest first.
    public var trails: [String: [Point2]]
    /// Seconds since the answer the picture is based on.
    public var age: TimeInterval?
    /// Why there is no fresh data, in a few words.
    public var problem: String?
    /// The last aircraft that was in range, and when.
    public var lastSeen: Sighting?

    public struct Point2: Equatable, Sendable {
        public var east: Double
        public var north: Double
        public init(_ east: Double, _ north: Double) {
            self.east = east
            self.north = north
        }
    }

    public struct Sighting: Equatable, Sendable {
        public var name: String
        public var at: Date
        public init(name: String, at: Date) {
            self.name = name
            self.at = at
        }
    }

    public init(
        state: State, units: OverheadUnits = .metric, service: OverheadSettings.Service = .adsbfi, aircraft: [Aircraft] = [],
        trails: [String: [Point2]] = [:], age: TimeInterval? = nil, problem: String? = nil, lastSeen: Sighting? = nil
    ) {
        self.state = state
        self.units = units
        self.service = service
        self.aircraft = aircraft
        self.trails = trails
        self.age = age
        self.problem = problem
        self.lastSeen = lastSeen
    }
}

/// What the route database says about one flight.
public enum RouteAnswer: Equatable, Sendable {
    /// Not looked up (routes are off, or the callsign is not an airline's).
    case none
    case looking
    case known(FlightRoute)
}

/// Gives the overhead page its aircraft.
public protocol OverheadSource: AnyObject {
    /// The range the page starts at.
    var defaultRange: Int { get }

    /// The sky at `now` within `rangeNm`. The page calls this on every
    /// frame it draws, and that is what keeps a live source asking: a
    /// source nobody draws from asks nothing.
    func snapshot(at now: Date, rangeNm: Int) -> OverheadSnapshot

    /// The route of the aircraft being read out, if it is known or can be
    /// found. Called every frame for the selected aircraft only.
    func route(for aircraft: Aircraft, at now: Date) -> RouteAnswer
}

// MARK: - The live feed

/// Asks the configured service while a board shows the page, keeps the
/// newest answer, and moves aircraft along their tracks in between.
///
/// What it sends, to whom and how often is the subject of docs/overhead.md;
/// the rules are enforced here:
///  - nothing without a location, and nothing while no page draws;
///  - the rounded location only (`OverheadSettings.sentPoint`);
///  - one request at a time, never closer together than the service's
///    `minimumSpacing`, normally every `interval`;
///  - after a failure the wait doubles, up to five minutes; `Retry-After`
///    is obeyed; a 429 without one waits a minute at least.
public final class OverheadFeed: OverheadSource, @unchecked Sendable {
    /// Seconds a route lookup waits after an aircraft is selected, so
    /// stepping through a busy sky does not look every flight up.
    static let routeDwell: TimeInterval = 1.5
    static let routeSpacing: TimeInterval = 2
    static let routeLifetime: TimeInterval = 24 * 3600
    static let maximumBackoff: TimeInterval = 300
    /// Positions older than this when the service answered are not shown.
    static let maximumPositionAge: TimeInterval = 60

    private let transport: OverheadTransport
    private let lock = NSLock()
    private var settings: OverheadSettings?
    /// Test servers; nil asks the real services.
    private let serviceBase: URL?
    private let routeBase: URL
    public var log: (@Sendable (String) -> Void)?

    // Aircraft
    private var report: OverheadReport?
    private var reportAt: Date?
    private var reportRange = 0
    private var trails: [String: [OverheadSnapshot.Point2]] = [:]
    private var lastSeen: OverheadSnapshot.Sighting?
    private var polling = false
    private var lastRequestAt: Date?
    private var nextPollAt = Date.distantPast
    private var failures = 0
    private var problem: String?
    private var wantedRange = 0
    private var wantedAt = Date.distantPast
    /// Counts configurations, so an answer to an old one is dropped.
    private var generation = 0
    private var tasks: [Task<Void, Never>] = []
    /// Requests sent since the start: for tests and `glancectl overhead`.
    public private(set) var requestCount = 0

    // Routes
    private struct RouteEntry {
        var route: FlightRoute?
        var at: Date
    }
    private var routeCache: [String: RouteEntry] = [:]
    private var routeAsked: (callsign: String, since: Date)?
    private var routeLooking: String?
    private var nextRouteAt = Date.distantPast

    public init(
        settings: OverheadSettings? = nil, transport: OverheadTransport = URLSessionOverheadTransport(),
        serviceBase: URL? = nil, routeBase: URL = URL(string: "https://api.adsbdb.com")!
    ) {
        self.settings = settings
        self.transport = transport
        self.serviceBase = serviceBase
        self.routeBase = routeBase
    }

    /// Changes the settings. A new location, service or ground setting
    /// forgets what was known; nil stops everything.
    public func configure(_ new: OverheadSettings?) {
        lock.locked {
            guard new != settings else { return }
            let keep = new != nil && new?.location == settings?.location && new?.service == settings?.service
            settings = new
            generation += 1
            if !keep {
                report = nil
                reportAt = nil
                trails = [:]
                lastSeen = nil
                problem = nil
                failures = 0
                // The service's spacing still holds across a change.
                nextPollAt = .distantPast
            }
            if new?.routes != true { routeAsked = nil }
        }
    }

    public var current: OverheadSettings? { lock.locked { settings } }

    public var defaultRange: Int { lock.locked { settings?.rangeNm ?? 25 } }

    // MARK: Snapshot

    public func snapshot(at now: Date, rangeNm: Int) -> OverheadSnapshot {
        let (snapshot, request) = lock.locked { () -> (OverheadSnapshot, (URL, OverheadSettings, Int, Int)?) in
            guard let settings else { return (OverheadSnapshot(state: .setup), nil) }
            // The widest range any board asked for in the last few seconds.
            if now.timeIntervalSince(wantedAt) > 5 || now < wantedAt { wantedRange = 0 }
            wantedRange = max(wantedRange, rangeNm)
            wantedAt = now
            let request = dueRequest(settings, now: now)
            return (build(settings, now: now, rangeNm: rangeNm), request)
        }
        if let (url, settings, range, generation) = request { fetch(url, settings: settings, range: range, generation: generation) }
        return snapshot
    }

    /// Decides, under the lock, whether to ask now. Marks the request as
    /// sent when it does.
    private func dueRequest(_ settings: OverheadSettings, now: Date) -> (URL, OverheadSettings, Int, Int)? {
        guard !polling else { return nil }
        if let last = lastRequestAt, now >= last, now.timeIntervalSince(last) < settings.service.minimumSpacing { return nil }
        // A wider range than the data covers is worth an early request,
        // but never while backing off.
        let wider = failures == 0 && report != nil && wantedRange > reportRange
        guard now >= nextPollAt || wider else { return nil }
        polling = true
        lastRequestAt = now
        requestCount += 1
        nextPollAt = now.addingTimeInterval(settings.service.interval)
        return (settings.requestURL(rangeNm: wantedRange, base: serviceBase), settings, wantedRange, generation)
    }

    private func fetch(_ url: URL, settings: OverheadSettings, range: Int, generation: Int) {
        let transport = self.transport
        track(Task.detached { [weak self] in
            let response = await transport.get(url, timeout: 8)
            self?.received(response, settings: settings, range: range, generation: generation)
        })
    }

    private func received(_ response: OverheadResponse, settings: OverheadSettings, range: Int, generation: Int) {
        let now = Date()
        var line: String?
        lock.locked {
            polling = false
            guard generation == self.generation else { return }
            let sent = lastRequestAt ?? now
            if response.error == nil, response.status == 200, let decoded = try? OverheadDecoder.decode(response.body, viewer: settings.location) {
                if failures > 0 { line = "overhead: \(settings.service.rawValue) answers again" }
                failures = 0
                problem = nil
                accept(decoded, settings: settings, range: range, at: sent)
                return
            }
            failures += 1
            let why: String
            if let error = response.error {
                why = error
            } else if response.status == 429 {
                why = "asked to slow down"
            } else if let status = response.status, status != 200 {
                why = "HTTP \(status)"
            } else {
                why = "unreadable answer"
            }
            problem = why
            var wait = min(OverheadFeed.maximumBackoff, settings.service.interval * pow(2, Double(min(failures, 8))))
            if response.status == 429 { wait = max(wait, 60) }
            if let retry = response.retryAfter, retry > 0 { wait = max(wait, min(retry, 3600)) }
            nextPollAt = sent.addingTimeInterval(wait)
            if failures == 1 || failures % 10 == 0 {
                line = "overhead: \(settings.service.rawValue): \(why); next try in \(Int(wait)) s"
            }
        }
        if let line { log?(line) }
    }

    private func accept(_ decoded: OverheadReport, settings: OverheadSettings, range: Int, at: Date) {
        var kept = decoded.aircraft.filter { $0.positionAge <= OverheadFeed.maximumPositionAge && $0.distance <= Double(range) }
        if !settings.ground { kept.removeAll { $0.isOnGround } }
        // Each aircraft's earlier reported positions, for its trail.
        var next: [String: [OverheadSnapshot.Point2]] = [:]
        let previous = Dictionary(uniqueKeysWithValues: (report?.aircraft ?? []).map { ($0.hex, $0) })
        for a in kept {
            var trail = trails[a.hex] ?? []
            if let before = previous[a.hex], before.east != a.east || before.north != a.north {
                trail.append(OverheadSnapshot.Point2(before.east, before.north))
            }
            if trail.count > 3 { trail.removeFirst(trail.count - 3) }
            if !trail.isEmpty { next[a.hex] = trail }
        }
        trails = next
        report = OverheadReport(aircraft: kept, serverTime: decoded.serverTime)
        reportAt = at
        reportRange = range
        if let nearest = kept.first { lastSeen = OverheadSnapshot.Sighting(name: nearest.name, at: at) }
    }

    private func build(_ settings: OverheadSettings, now: Date, rangeNm: Int) -> OverheadSnapshot {
        var out = OverheadSnapshot(state: .waiting, units: settings.units, service: settings.service, problem: problem, lastSeen: lastSeen)
        guard let report, let reportAt else { return out }
        let age = max(0, now.timeIntervalSince(reportAt))
        let interval = settings.service.interval
        out.age = age
        // Two missed answers make it stale; after two minutes (or three
        // intervals, for the slow service) it is no longer a picture of now.
        if age > max(120, interval * 3) {
            out.state = .lost
            return out
        }
        out.state = age > interval * 2 + 10 ? .stale : .live
        let limit = Double(rangeNm)
        out.aircraft = report.aircraft
            .map { $0.moved(by: age + $0.positionAge) }
            .filter { $0.distance <= limit }
            .sorted { $0.distance < $1.distance }
        let shown = Set(out.aircraft.map(\.hex))
        out.trails = trails.filter { shown.contains($0.key) }
        return out
    }

    // MARK: Routes

    /// Only callsigns that look like an airline's (three letters, then a
    /// flight number) are looked up. A private aircraft's callsign is its
    /// registration: it has no route, and it is nobody else's business.
    static func isAirlineCallsign(_ callsign: String) -> Bool {
        let c = Array(callsign.unicodeScalars)
        guard c.count >= 4, c.count <= 8 else { return false }
        func letter(_ s: Unicode.Scalar) -> Bool { s.value >= 65 && s.value <= 90 }
        func digit(_ s: Unicode.Scalar) -> Bool { s.value >= 48 && s.value <= 57 }
        return c[0..<3].allSatisfy(letter) && digit(c[3]) && c[4...].allSatisfy { letter($0) || digit($0) }
    }

    public func route(for aircraft: Aircraft, at now: Date) -> RouteAnswer {
        guard let callsign = aircraft.callsign?.uppercased(), OverheadFeed.isAirlineCallsign(callsign) else { return .none }
        let (answer, lookup) = lock.locked { () -> (RouteAnswer, URL?) in
            guard let settings, settings.routes else { return (.none, nil) }
            if let entry = routeCache[callsign], now.timeIntervalSince(entry.at) < OverheadFeed.routeLifetime, now >= entry.at {
                guard let route = entry.route else { return (.none, nil) }
                return (route.isPlausible(at: position(of: aircraft, from: settings.location)) ? .known(route) : .none, nil)
            }
            if routeAsked?.callsign != callsign { routeAsked = (callsign, now) }
            guard routeLooking == nil, let asked = routeAsked, now.timeIntervalSince(asked.since) >= OverheadFeed.routeDwell, now >= nextRouteAt else {
                return (.looking, nil)
            }
            routeLooking = callsign
            nextRouteAt = now.addingTimeInterval(OverheadFeed.routeSpacing)
            requestCount += 1
            return (.looking, routeBase.appendingPathComponent("v0/callsign/\(callsign)"))
        }
        if let url = lookup {
            let transport = self.transport
            track(Task.detached { [weak self] in
                let response = await transport.get(url, timeout: 8)
                // Stamped with the page's clock, which the cache is read with.
                self?.receivedRoute(response, callsign: callsign, at: now)
            })
        }
        return answer
    }

    private func receivedRoute(_ response: OverheadResponse, callsign: String, at now: Date) {
        lock.locked {
            routeLooking = nil
            if response.error == nil, response.status == 200 {
                routeCache[callsign] = RouteEntry(route: FlightRoute.decode(response.body), at: now)
            } else if response.error == nil, response.status == 404 {
                // The database does not know the flight: do not ask again today.
                routeCache[callsign] = RouteEntry(route: nil, at: now)
            } else {
                // Trouble at the database: leave it alone for a while, and
                // this callsign for ten minutes.
                var wait = 60.0
                if let retry = response.retryAfter, retry > 0 { wait = max(wait, min(retry, 3600)) }
                nextRouteAt = now.addingTimeInterval(wait)
                routeCache[callsign] = RouteEntry(route: nil, at: now.addingTimeInterval(600 - OverheadFeed.routeLifetime))
            }
            if routeCache.count > 500 {
                let old = routeCache.filter { now.timeIntervalSince($0.value.at) > 3600 }.map(\.key)
                for key in old { routeCache.removeValue(forKey: key) }
                if routeCache.count > 500 { routeCache.removeAll() }
            }
        }
    }

    /// Where an aircraft is on the map, from its offset to the viewer.
    private func position(of aircraft: Aircraft, from viewer: GeoPoint) -> GeoPoint {
        let lat = viewer.latitude + aircraft.north / 60
        let lon = viewer.longitude + aircraft.east / (60 * max(0.05, cos(viewer.latitude * .pi / 180)))
        return GeoPoint(lat, lon)
    }

    // MARK: Tests

    private func track(_ task: Task<Void, Never>) {
        lock.locked {
            if tasks.count > 32 { tasks.removeFirst(tasks.count - 32) }
            tasks.append(task)
        }
    }

    /// Waits for every request started so far (tests).
    public func settle() async {
        let all = lock.locked { tasks }
        for task in all { await task.value }
    }

    /// When the next request to the aircraft service may go out (tests,
    /// `glancectl overhead`).
    public var nextRequestAt: Date { lock.locked { nextPollAt } }
}

/// No location and no network: the page in its setup state. What a page
/// gets until the engine has put a feed in place.
public final class NoOverhead: OverheadSource {
    public init() {}
    public var defaultRange: Int { 25 }
    public func snapshot(at now: Date, rangeNm: Int) -> OverheadSnapshot { OverheadSnapshot(state: .setup) }
    public func route(for aircraft: Aircraft, at now: Date) -> RouteAnswer { .none }
}
