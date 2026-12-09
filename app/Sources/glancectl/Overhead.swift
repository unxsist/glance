import Foundation
import GlanceControl
import GlanceScreens

// glancectl overhead: tell the overhead page where you are, and see what
// that makes Glance send to whom (docs/overhead.md). The settings are kept
// by the engine when it runs, else in the configuration file.

let overheadUsage = """
  overhead [status]                    what is set, and what is sent to which service
  overhead set LAT LON [--range 10|25|50] [--units metric|imperial|aviation] [--ground on|off]
                       [--source adsb.fi|adsb.lol] [--routes on|off]
                                       turn the page on for this place (decimal degrees, south and west negative);
                                       the options alone change a setting
  overhead show                        put the page on a board (--board) and switch to it
  overhead off                         forget the location; the page asks nobody anything
"""

/// The engine's client when an engine answers, else nil: the commands
/// then work on the configuration file.
private func overheadEngine() -> ControlClient? {
    guard let client = try? ControlClient.resolve(host: hostOption, token: tokenOption) else { return nil }
    do {
        _ = try client.call("GET", "/v1/overhead", nil, timeout: 3)
        return client
    } catch let error as ControlError where error.status != 503 {
        // An engine answers, but not this question (an older one, or a wrong token).
        fail("Glance answered: \(error.message)")
    } catch {
        return nil
    }
}

private func onOff(_ name: String) -> Bool? {
    guard let value = option(name) else { return nil }
    switch value.lowercased() {
    case "on", "true", "yes", "1": return true
    case "off", "false", "no", "0": return false
    default: fail("\(name) takes on or off")
    }
}

private func describeOverhead(_ settings: OverheadSettings?, requests: Int? = nil) {
    guard let settings else {
        say("The overhead page is off: no location is set, and nothing is asked of anyone.")
        say("Turn it on with: glancectl overhead set LAT LON   (decimal degrees, for example 40.6892 -74.0445)")
        return
    }
    let sent = settings.sentPoint
    say("Location   \(settings.location.latitude), \(settings.location.longitude)  (kept in the configuration on this computer)")
    say("Range      \(settings.rangeNm) NM (\(OverheadUnits.metric.range(Double(settings.rangeNm))))   units \(settings.units.rawValue)   aircraft on the ground \(settings.ground ? "shown" : "hidden")")
    say("")
    say("While a board shows the page, Glance asks \(settings.service.rawValue) every \(Int(settings.service.interval)) seconds:")
    say("  \(settings.requestURL(rangeNm: settings.rangeNm).absoluteString)")
    say("  That carries \(sent.latitude), \(sent.longitude): your location rounded to one decimal of a degree, a cell about")
    say("  11 km tall, and \(OverheadSettings.roundingMargin) NM more than the range so nothing in range is missed. Distances are worked out here.")
    if settings.routes {
        say("For the airline flight being read out it asks adsbdb.com for the route, at most once a day per flight:")
        say("  https://api.adsbdb.com/v0/callsign/<callsign>   (the callsign, nothing about you)")
    } else {
        say("Routes are off: no other service is asked anything.")
    }
    say("Each request names itself \"\(URLSessionOverheadTransport.userAgent)\" and sends no cookie, account or key.")
    let terms = settings.service == .adsbfi ? ", for personal, non-commercial use" : ""
    say("Like every request, it comes from your internet address. Data: \(settings.service.site)\(terms).")
    if let requests { say("Requests since Glance started: \(requests)") }
}

func overheadCommand() {
    let sub = optionalPositional() ?? "status"
    switch sub {
    case "status":
        finishArgs()
        if let engine = overheadEngine() {
            let r = (try? engine.call("GET", "/v1/overhead")) ?? .null
            describeOverhead(OverheadSettings(json: r), requests: r["requests"]?.int)
        } else {
            do {
                describeOverhead(try OverheadFiles.load(from: OverheadFiles.configURL))
            } catch {
                fail("cannot read \(OverheadFiles.configURL.path): \(error.localizedDescription)")
            }
        }

    case "set":
        var body: [String: JSONValue] = [:]
        if let range = option("--range") {
            guard let n = Int(range), OverheadSettings.ranges.contains(n) else { fail("--range takes 10, 25 or 50 (nautical miles)") }
            body["rangeNm"] = JSONValue(n)
        }
        if let units = option("--units") { body["units"] = .string(units) }
        if let source = option("--source") { body["source"] = .string(source) }
        if let ground = onOff("--ground") { body["ground"] = .bool(ground) }
        if let routes = onOff("--routes") { body["routes"] = .bool(routes) }
        // A latitude can start with a minus sign; it is still a place, not an option.
        var numbers: [String] = []
        while let i = args.firstIndex(where: { Double($0) != nil }) { numbers.append(args.remove(at: i)) }
        finishArgs()
        if !numbers.isEmpty {
            guard numbers.count == 2, let lat = Double(numbers[0]), let lon = Double(numbers[1]), GeoPoint(lat, lon).isValid else {
                fail("a place is LAT LON in decimal degrees: latitude -90 to 90, longitude -180 to 180, for example 40.6892 -74.0445")
            }
            body["latitude"] = .number(lat)
            body["longitude"] = .number(lon)
        }
        guard !body.isEmpty else { fail("set what? glancectl overhead set LAT LON [--range N] [--units U] ...") }
        var result: OverheadSettings?
        if let engine = overheadEngine() {
            do {
                result = OverheadSettings(json: try engine.call("POST", "/v1/overhead", .object(body)))
            } catch let error as ControlError {
                fail(error.message)
            } catch {
                fail("\(error)")
            }
        } else {
            let url = OverheadFiles.configURL
            do {
                var settings: OverheadSettings
                if let current = try OverheadFiles.load(from: url) {
                    settings = current
                } else {
                    guard let made = OverheadSettings(json: .object(body)) else { fail("set a location first: glancectl overhead set LAT LON") }
                    settings = made
                }
                try settings.apply(.object(body))
                try OverheadFiles.save(settings, to: url)
                result = settings
            } catch let error as OverheadSettingsError {
                fail(error.description)
            } catch {
                fail("cannot write \(url.path): \(error.localizedDescription)")
            }
        }
        describeOverhead(result)
        say("")
        say("Show it with: glancectl overhead show")

    case "show":
        finishArgs()
        guard let engine = overheadEngine() else {
            fail("Glance is not running. Start it, then run `glancectl overhead show` again; or add \"overhead\" to a board's pages in the app.")
        }
        do {
            let r = try engine.call("POST", "/v1/overhead/show", .object(boardOption.map { ["board": JSONValue.string($0)] } ?? [String: JSONValue]()))
            say("\(r["board"]?.string ?? "The board") shows the overhead page.")
        } catch let error as ControlError {
            fail(error.message)
        } catch {
            fail("\(error)")
        }

    case "off", "forget":
        finishArgs()
        if let engine = overheadEngine() {
            do { _ = try engine.call("DELETE", "/v1/overhead") } catch let error as ControlError { fail(error.message) } catch { fail("\(error)") }
        } else {
            do {
                try OverheadFiles.save(nil, to: OverheadFiles.configURL)
            } catch {
                fail("cannot write \(OverheadFiles.configURL.path): \(error.localizedDescription)")
            }
        }
        say("The location is forgotten. The overhead page asks nobody anything until you set one again.")

    default:
        fail("unknown overhead command \(sub)\n\n\(overheadUsage)")
    }
}
