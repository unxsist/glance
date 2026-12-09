import Foundation
import GlanceControl
import GlanceCore
import XCTest

@testable import GlanceScreens

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Home Assistant keys in the deck. No Home Assistant is asked anything
// here: answers are written by hand in the shape its REST documentation
// gives, or come from `StubHomeAssistant`, a small server on this computer
// that speaks the documented API for an invented home.

private let server = #""homeAssistant": { "url": "http://ha.test:8123", "token": "${file:/nonexistent/ha-token}" }"#

private func deck(_ keys: String, server section: String = server) throws -> DeckDocument {
    try DeckParser.parse(Data("{ \(section), \"keys\": [\(keys)] }".utf8))
}

private func key(_ json: String) throws -> DeckKey {
    try XCTUnwrap(try deck(json).pages[0].keys[0])
}

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-home-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    _ = chmod(dir.path, 0o700)
    return dir
}

private func mode(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

private let linuxDesk = LinuxDeskPlatform(environment: ["WAYLAND_DISPLAY": "wayland-1", "HOME": "/nonexistent"], installed: ["wpctl", "xdg-open"])

private func deskServices(http: DeckHTTPClient, approvals: DeckApprovals = DeckApprovals(file: nil)) -> DeskServices {
    DeskServices(platform: linuxDesk, runner: FakeRunner(), http: http, nowPlaying: NowPlayingMonitor(fixed: .init()), deckFile: nil, approvals: approvals)
}

/// A clock a test moves by hand.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_796_774_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return date }
    func advance(_ seconds: TimeInterval) { lock.lock(); date += seconds; lock.unlock() }
}

/// The answers of an invented home, as `FakeHTTP` gives them: the three
/// of the documentation's shape that the brief names, and a few more.
private final class FakeHome: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [String: String] = [
        "light.desk_lamp": #"{"entity_id":"light.desk_lamp","state":"on","attributes":{"friendly_name":"Desk lamp","brightness":180}}"#,
        "sensor.office_temperature": #"{"entity_id":"sensor.office_temperature","state":"21.4","attributes":{"friendly_name":"Office","unit_of_measurement":"°C","device_class":"temperature"}}"#,
        "switch.printer_plug": #"{"entity_id":"switch.printer_plug","state":"unavailable","attributes":{"friendly_name":"Printer plug"}}"#,
        "lock.front_door": #"{"entity_id":"lock.front_door","state":"locked","attributes":{"friendly_name":"Front door"}}"#,
        "scene.movie": #"{"entity_id":"scene.movie","state":"2026-12-08T19:02:11+00:00","attributes":{"friendly_name":"Movie"}}"#,
        "media_player.living_room": #"{"entity_id":"media_player.living_room","state":"paused","attributes":{"friendly_name":"Living room"}}"#,
        "cover.office_blinds": #"{"entity_id":"cover.office_blinds","state":"closed","attributes":{"friendly_name":"Blinds"}}"#,
        "alarm_control_panel.house": #"{"entity_id":"alarm_control_panel.house","state":"disarmed","attributes":{"friendly_name":"House"}}"#,
    ]
    var status = 200
    var error: String?

    func set(_ id: String, _ state: String) {
        lock.lock()
        states[id] = "{\"entity_id\":\"\(id)\",\"state\":\"\(state)\",\"attributes\":{}}"
        lock.unlock()
    }

    var client: FakeHTTP {
        FakeHTTP { [self] request in
            lock.lock()
            defer { lock.unlock() }
            if let error { return (nil, "", error) }
            guard status == 200 else { return (status, "", nil) }
            let path = URL(string: request.url)?.path ?? ""
            if request.method == "GET", path.hasPrefix("/api/states/") {
                guard let body = states[String(path.dropFirst("/api/states/".count))] else { return (404, #"{"message":"Entity not found."}"#, nil) }
                return (200, body, nil)
            }
            if request.method == "POST", path.hasPrefix("/api/services/") { return (200, "[]", nil) }
            return (404, "", nil)
        }
    }
}

// MARK: - deck.json

final class DeckHomeConfigTests: XCTestCase {
    func testAnEntityKeyIsOneLine() throws {
        let doc = try deck(#"{ "entity": "light.desk_lamp" }"#)
        XCTAssertEqual(doc.warnings, [])
        XCTAssertEqual(doc.home, HomeServer(url: "http://ha.test:8123", token: "${file:/nonexistent/ha-token}"))
        let k = try XCTUnwrap(doc.pages[0].keys[0])
        XCTAssertNil(k.problem)
        XCTAssertEqual(k.entity?.id, "light.desk_lamp")
        XCTAssertEqual(k.label, "Desk lamp", "until the entity's own name is known")
        XCTAssertEqual(k.icon, "lamp")
        XCTAssertEqual(k.action, .entity(HomeCall(server: try XCTUnwrap(doc.home), entity: "light.desk_lamp", service: "light.toggle")))
        XCTAssertEqual(k.state?.interval, 3, "a visible key asks every three seconds")
        XCTAssertEqual(k.confirm, DeckConfirm.none)
        XCTAssertTrue(k.needsApproval, "like an http key: it reaches the network with a token")
    }

    /// Every row of the table in docs/deck.md: the icon, what a tap calls,
    /// and whether it waits for a hold.
    func testEachKindHasItsIconAndItsTap() throws {
        let rows: [(String, String?, String?, DeckConfirm)] = [
            ("light.desk_lamp", "lamp", "light.toggle", .none),
            ("switch.printer_plug", "plug", "switch.toggle", .none),
            ("fan.bedroom", "fan", "fan.toggle", .none),
            ("input_boolean.guests", "power", "input_boolean.toggle", .none),
            ("scene.movie", "sparkle", "scene.turn_on", .none),
            ("script.goodnight", "launch", "script.turn_on", .none),
            ("button.doorbell_restart", "send", "button.press", .none),
            ("cover.office_blinds", "blinds", "cover.toggle", .none),
            ("media_player.living_room", "music", "media_player.media_play_pause", .none),
            ("sensor.office_temperature", nil, nil, .none),
            ("binary_sensor.back_door", nil, nil, .none),
            ("climate.living_room", "thermostat", nil, .none),
            ("person.sam", "home", nil, .none),
            ("weather.home", nil, nil, .none),
        ]
        for (id, icon, service, confirm) in rows {
            let k = try key("{ \"entity\": \"\(id)\" }")
            XCTAssertNil(k.problem, id)
            XCTAssertEqual(k.icon, icon, id)
            XCTAssertEqual(k.confirm, confirm, id)
            if let service {
                guard case .entity(let call)? = k.action else { XCTFail("\(id) has no action"); continue }
                XCTAssertEqual(call.service, service, id)
                XCTAssertEqual(call.entity, id)
            } else {
                XCTAssertNil(k.action, "\(id): a tap does nothing")
            }
            XCTAssertNotNil(k.state, "\(id) shows its state")
            XCTAssertTrue(k.icon.map(HUD.iconNames.contains) ?? true, "\(id): \(k.icon ?? "") is a painted icon")
        }
    }

    func testALockAndAnAlarmActOnAHoldAndDoTheOppositeOfTheirState() throws {
        for (id, icon) in [("lock.front_door", "lock"), ("alarm_control_panel.house", "shield")] {
            let k = try key("{ \"entity\": \"\(id)\" }")
            XCTAssertEqual(k.confirm, .hold, id)
            XCTAssertEqual(k.icon, icon)
            guard case .entity(let call)? = k.action else { return XCTFail("no action") }
            XCTAssertNil(call.service, "decided by the state when it is held")
        }
        XCTAssertEqual(HomeKind.lock.service(forState: "locked"), "lock.unlock")
        XCTAssertEqual(HomeKind.lock.service(forState: "unlocked"), "lock.lock")
        XCTAssertEqual(HomeKind.lock.service(forState: "jammed"), "lock.lock")
        XCTAssertEqual(HomeKind.alarm.service(forState: "disarmed"), "alarm_control_panel.alarm_arm_away")
        XCTAssertEqual(HomeKind.alarm.service(forState: "armed_home"), "alarm_control_panel.alarm_disarm")
        XCTAssertEqual(HomeKind.alarm.service(forState: "triggered"), "alarm_control_panel.alarm_disarm")
        // The key can ask in a sheet instead, or not at all.
        XCTAssertEqual(try key(#"{ "entity": "lock.front_door", "confirm": true }"#).confirm, .sheet)
        XCTAssertEqual(try key(#"{ "entity": "lock.front_door", "confirm": false }"#).confirm, DeckConfirm.none)
        XCTAssertEqual(try key(#"{ "entity": "light.desk_lamp", "confirm": "hold" }"#).confirm, .hold)
    }

    func testLabelIconServiceAndDataCanBeGiven() throws {
        let k = try key(#"{ "entity": "light.desk_lamp", "label": "Lamp", "icon": "bulb", "tone": "warn", "service": "turn_on", "data": { "brightness": 180, "color_name": "red" }, "hold": { "deck": "Lights" } }"#)
        XCTAssertNil(k.problem)
        XCTAssertEqual(k.label, "Lamp")
        XCTAssertEqual(k.icon, "bulb")
        XCTAssertEqual(k.tone, .warn)
        XCTAssertEqual(k.entity?.labelGiven, true)
        XCTAssertEqual(k.entity?.iconGiven, true)
        guard case .entity(let call)? = k.action else { return XCTFail("no action") }
        XCTAssertEqual(call.service, "light.turn_on", "a bare service name is the entity's own domain")
        XCTAssertEqual(call.data, #"{"brightness":180,"color_name":"red"}"#)
        XCTAssertEqual(k.hold, .deck("Lights"))
        // A service of another domain, and a service for a kind that has no tap of its own.
        guard case .entity(let other)? = try key(#"{ "entity": "light.desk_lamp", "service": "homeassistant.toggle" }"#).action else { return XCTFail() }
        XCTAssertEqual(other.service, "homeassistant.toggle")
        guard case .entity(let vacuum)? = try key(#"{ "entity": "vacuum.robot", "service": "start" }"#).action else { return XCTFail() }
        XCTAssertEqual(vacuum.service, "vacuum.start")
        guard case .entity(let climate)? = try key(#"{ "entity": "climate.living_room", "service": "set_temperature", "data": { "temperature": 21 } }"#).action else { return XCTFail() }
        XCTAssertEqual(climate.service, "climate.set_temperature")
    }

    func testWhatIsWrongIsSaidOnTheKey() throws {
        func problem(_ json: String, server section: String = server) throws -> String {
            let doc = try deck(json, server: section)
            let k = try XCTUnwrap(doc.pages[0].keys[0])
            XCTAssertEqual(k.tone, .danger)
            XCTAssertNil(k.action)
            XCTAssertNil(k.state, "a broken key asks nothing")
            return try XCTUnwrap(k.problem)
        }
        XCTAssertTrue(try problem(#"{ "entity": "desk lamp" }"#).contains("entity id like light.desk_lamp"))
        XCTAssertTrue(try problem(#"{ "entity": "Light.Desk" }"#).contains("entity id"))
        XCTAssertTrue(try problem(#"{ "entity": "light.desk/../../config" }"#).contains("entity id"), "nothing but an id goes into the address")
        XCTAssertTrue(try problem(#"{ "entity": 7 }"#).contains("entity id"))
        XCTAssertTrue(try problem(#"{ "entity": "light.desk_lamp", "service": "light/turn_on" }"#).contains("service is a name"))
        XCTAssertTrue(try problem(#"{ "entity": "light.desk_lamp", "data": [1] }"#).contains("data must be an object"))
        XCTAssertTrue(try problem(#"{ "entity": "light.desk_lamp", "data": { "entity_id": "lock.front_door" } }"#).contains("data must be"), "the key's entity is the one that is called")
        XCTAssertTrue(try problem(#"{ "entity": "sensor.power", "data": { "x": 1 } }"#).contains("needs a \"service\""))

        // An entity key next to another action, or with a state of its own.
        let both = try deck(#"{ "entity": "light.desk_lamp", "run": "make", "state": "muted" }"#)
        XCTAssertTrue(try XCTUnwrap(both.pages[0].keys[0]?.problem).contains("no run or state of its own"))

        // No address to ask.
        let none = try DeckParser.parse(Data(#"{ "keys": [ { "entity": "light.desk_lamp" } ] }"#.utf8))
        XCTAssertTrue(try XCTUnwrap(none.pages[0].keys[0]?.problem).contains("glancectl home connect"))
        XCTAssertEqual(none.pages[0].keys[0]?.label, "light.desk_lamp")
        XCTAssertEqual(none.warnings.count, 1)
    }

    func testTheSectionNeedsAnAddressAndATokenInAFile() throws {
        func warnings(_ section: String) throws -> [String] { try deck(#"{ "media": "mute" }"#, server: section).warnings }
        XCTAssertTrue(try warnings(#""homeAssistant": "http://ha.test:8123""#)[0].contains("must be an object"))
        XCTAssertTrue(try warnings(#""homeAssistant": { "token": "${file:/x}" }"#)[0].contains("needs \"url\""))
        XCTAssertTrue(try warnings(#""homeAssistant": { "url": "ftp://ha.test", "token": "${file:/x}" }"#)[0].contains("needs \"url\""))
        XCTAssertTrue(try warnings(#""homeAssistant": { "url": "http://ha.test:8123" }"#)[0].contains("needs \"token\""))

        // A token written into the file is refused, and not repeated in the complaint.
        let literal = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.invented.token"
        let doc = try deck(#"{ "entity": "light.desk_lamp" }"#, server: "\"homeAssistant\": { \"url\": \"http://ha.test:8123\", \"token\": \"\(literal)\" }")
        XCTAssertNil(doc.home)
        XCTAssertTrue(doc.warnings[0].contains("keep the token in its own file"))
        XCTAssertFalse(doc.warnings.joined().contains(literal))
        XCTAssertNotNil(doc.pages[0].keys[0]?.problem)
        XCTAssertFalse(HomeServer.isReference("Bearer ${file:/x}"))
        XCTAssertFalse(HomeServer.isReference("${file:/x}${file:/y}"))
        XCTAssertTrue(HomeServer.isReference("${file:~/.config/glance/ha-token}"))
        XCTAssertTrue(HomeServer.isReference("${env:HA_TOKEN}"))
        XCTAssertTrue(HomeServer.isReference("${HA_TOKEN}"))

        XCTAssertEqual(HomeServer.normalized("http://homeassistant.local:8123/"), "http://homeassistant.local:8123")
        XCTAssertEqual(HomeServer.normalized("homeassistant.local:8123"), "http://homeassistant.local:8123")
        XCTAssertEqual(HomeServer.normalized(" https://home.example.org "), "https://home.example.org")
        XCTAssertEqual(HomeServer.normalized("http://10.0.0.2:8123/ha//"), "http://10.0.0.2:8123/ha")
        for bad in ["", "ftp://x", "http://", "http://user:pw@ha.test", "http://ha.test/?a=1", "home assistant"] {
            XCTAssertNil(HomeServer.normalized(bad), bad)
        }
    }

    /// What the board shows before a key's first use, and what its approval
    /// is tied to: the address the token goes to, the file it comes from,
    /// what a press calls and what is read.
    func testTheApprovalNamesTheAddressTheTokenFileAndTheCall() throws {
        let lamp = try key(#"{ "entity": "light.desk_lamp" }"#)
        XCTAssertEqual(lamp.fingerprint, """
            key: Desk lamp
            home assistant: http://ha.test:8123
            token: ${file:/nonexistent/ha-token}
            tap: light.toggle light.desk_lamp
            reads: light.desk_lamp
            """)
        let lock = try key(#"{ "entity": "lock.front_door", "label": "Door" }"#)
        XCTAssertTrue(lock.fingerprint.contains("hold: lock.unlock or lock.lock lock.front_door"))
        let sensor = try key(#"{ "entity": "sensor.power" }"#)
        XCTAssertTrue(sensor.fingerprint.contains("token: ${file:/nonexistent/ha-token}"), "a key that only reads sends the token too")
        XCTAssertFalse(sensor.fingerprint.contains("tap:"))
        let data = try key(#"{ "entity": "light.desk_lamp", "service": "turn_on", "data": { "brightness": 10 } }"#)
        XCTAssertTrue(data.fingerprint.contains(#"tap: light.turn_on light.desk_lamp {"brightness":10}"#))

        // Another address, another token file, another service: each asks again.
        let approvals = DeckApprovals(file: nil)
        approvals.approve(lamp)
        XCTAssertTrue(approvals.isApproved(lamp))
        let moved = try XCTUnwrap(try deck(#"{ "entity": "light.desk_lamp" }"#, server: #""homeAssistant": { "url": "http://elsewhere.test:8123", "token": "${file:/nonexistent/ha-token}" }"#).pages[0].keys[0])
        XCTAssertFalse(approvals.isApproved(moved), "the token would go somewhere else")
        let otherFile = try XCTUnwrap(try deck(#"{ "entity": "light.desk_lamp" }"#, server: #""homeAssistant": { "url": "http://ha.test:8123", "token": "${file:/home/me/.ssh/id_ed25519}" }"#).pages[0].keys[0])
        XCTAssertFalse(approvals.isApproved(otherFile), "another file would be sent")
        XCTAssertFalse(approvals.isApproved(data))
        XCTAssertFalse(approvals.isApproved(try key(#"{ "entity": "light.ceiling" }"#)))
        // A new label alone is the same key doing the same thing under another name: it asks, as every key does.
        XCTAssertFalse(approvals.isApproved(try key(#"{ "entity": "light.desk_lamp", "label": "Lamp" }"#)))
    }

    func testTheRequestsAreTheDocumentedOnes() throws {
        let home = HomeServer(url: "http://ha.test:8123", token: "${file:/nonexistent/ha-token}")
        let read = HomeAssistant.stateRequest(home, "light.desk_lamp")
        XCTAssertEqual(read.method, "GET")
        XCTAssertEqual(read.url, "http://ha.test:8123/api/states/light.desk_lamp")
        XCTAssertEqual(read.headers["Authorization"], "Bearer ${file:/nonexistent/ha-token}", "the reference; the file is read when the request is sent")
        XCTAssertEqual(read.headers["User-Agent"], "glance (+https://github.com/unxsist/glance)")
        XCTAssertNil(read.body)

        let call = HomeAssistant.callRequest(HomeCall(server: home, entity: "light.desk_lamp", service: nil, data: #"{"brightness":180}"#), service: "light.turn_on")
        XCTAssertEqual(call.method, "POST")
        XCTAssertEqual(call.url, "http://ha.test:8123/api/services/light/turn_on")
        XCTAssertEqual(call.body, #"{"brightness":180,"entity_id":"light.desk_lamp"}"#)
        XCTAssertTrue(call.json)
        XCTAssertEqual(call.headers["Authorization"], "Bearer ${file:/nonexistent/ha-token}")
    }
}

// MARK: - From a state to a key

final class DeckHomeReadingTests: XCTestCase {
    private let home = HomeServer(url: "http://ha.test:8123", token: "${file:/nonexistent/ha-token}")

    private func read(_ id: String, _ state: String, _ attributes: [String: Any] = [:], label: Bool = false, icon: Bool = false) -> KeyReading {
        HomeAssistant.reading(DeckEntity(id: id, server: home, labelGiven: label, iconGiven: icon), state: state, attributes: attributes)
    }

    func testTheThreeAnswersOfTheDocumentation() {
        let entity = { (id: String) in DeckEntity(id: id, server: self.home) }
        let lamp = HomeAssistant.reading(
            entity("light.desk_lamp"), status: 200,
            body: #"{"entity_id":"light.desk_lamp","state":"on","attributes":{"friendly_name":"Desk lamp","brightness":180}}"#, error: nil, previous: nil)
        XCTAssertEqual(lamp, KeyReading(lit: true, label: "Desk lamp", note: "71%"))

        let sensor = HomeAssistant.reading(
            entity("sensor.office_temperature"), status: 200,
            body: #"{"entity_id":"sensor.office_temperature","state":"21.4","attributes":{"friendly_name":"Office","unit_of_measurement":"°C","device_class":"temperature"}}"#,
            error: nil, previous: nil)
        XCTAssertEqual(sensor, KeyReading(lit: false, value: "21.4", label: "Office", unit: "°C"))

        let plug = HomeAssistant.reading(
            entity("switch.printer_plug"), status: 200,
            body: #"{"entity_id":"switch.printer_plug","state":"unavailable","attributes":{"friendly_name":"Printer plug"}}"#, error: nil, previous: nil)
        XCTAssertEqual(plug, KeyReading(lit: false, label: "Printer plug", note: "OFFLINE", dimmed: true))
    }

    func testOnAndOffThings() {
        XCTAssertTrue(read("light.desk_lamp", "on").lit)
        XCTAssertFalse(read("light.desk_lamp", "off").lit)
        XCTAssertNil(read("light.desk_lamp", "on").note, "a lamp without a dimmer has no percentage")
        XCTAssertNil(read("light.desk_lamp", "on", ["brightness": 255]).note, "full is just on")
        XCTAssertEqual(read("light.desk_lamp", "on", ["brightness": 1]).note, "1%")
        XCTAssertNil(read("light.desk_lamp", "off", ["brightness": 100]).note)
        XCTAssertTrue(read("switch.printer_plug", "on").lit)
        XCTAssertEqual(read("fan.bedroom", "on", ["percentage": 50]).note, "50%")
        XCTAssertTrue(read("input_boolean.guests", "on").lit)
        // Its own name replaces the one made from the id, unless the key has a label.
        XCTAssertEqual(read("light.desk_lamp", "on", ["friendly_name": "Desk lamp"]).label, "Desk lamp")
        XCTAssertNil(read("light.desk_lamp", "on", ["friendly_name": "Desk lamp"], label: true).label)
    }

    func testScenesScriptsAndButtonsDoNotLight() {
        XCTAssertFalse(read("scene.movie", "2026-12-08T19:02:11+00:00").lit)
        XCTAssertFalse(read("scene.movie", "unknown").lit, "a scene never used")
        XCTAssertNil(read("scene.movie", "unknown").value)
        XCTAssertFalse(read("scene.movie", "unknown").dimmed)
        XCTAssertTrue(read("script.goodnight", "on").lit, "a script is on while it runs")
        XCTAssertFalse(read("script.goodnight", "off").lit)
        XCTAssertFalse(read("button.restart", "2026-12-08T19:02:11+00:00").lit)
    }

    func testCovers() {
        XCTAssertEqual(read("cover.office_blinds", "closed"), KeyReading(lit: false, value: "CLOSED"))
        XCTAssertEqual(read("cover.office_blinds", "open"), KeyReading(lit: true, value: "OPEN"))
        XCTAssertEqual(read("cover.office_blinds", "open", ["current_position": 40]).value, "40%")
        XCTAssertEqual(read("cover.office_blinds", "open", ["current_position": 100]).value, "OPEN")
        XCTAssertEqual(read("cover.office_blinds", "opening", ["current_position": 40]).value, "OPENING")
        XCTAssertEqual(read("cover.garage_door", "closed", ["device_class": "garage"]).icon, "garage")
        XCTAssertNil(read("cover.garage_door", "closed", ["device_class": "garage"], icon: true).icon, "the key's own icon stays")
        XCTAssertNil(read("cover.office_blinds", "closed", ["device_class": "blind"]).icon)
    }

    func testMediaPlayers() {
        XCTAssertEqual(read("media_player.living_room", "playing"), KeyReading(lit: true, note: "PLAYING"))
        XCTAssertEqual(read("media_player.living_room", "paused"), KeyReading(lit: false, note: "PAUSED"))
        XCTAssertEqual(read("media_player.living_room", "idle").note, "IDLE")
        XCTAssertEqual(read("media_player.tv", "off", ["device_class": "tv"]).icon, "tv")
    }

    func testSensorsShowTheNumberAndTheUnit() {
        XCTAssertEqual(read("sensor.office_temperature", "21.4", ["unit_of_measurement": "°C"]), KeyReading(lit: false, value: "21.4", unit: "°C"))
        XCTAssertEqual(read("sensor.humidity", "46", ["unit_of_measurement": "%"]).value, "46")
        XCTAssertEqual(read("sensor.power", "1240.6", ["unit_of_measurement": "W"]).value, "1241", "no decimals from a thousand up")
        XCTAssertEqual(read("sensor.power", "240.63", ["unit_of_measurement": "W"]).value, "240.6", "one from a hundred up")
        XCTAssertEqual(read("sensor.energy", "3.14159", ["unit_of_measurement": "kWh"]).value, "3.14", "two at most")
        XCTAssertEqual(read("sensor.energy", "3.14159", ["unit_of_measurement": "kWh"]).unit, "kWh")
        XCTAssertEqual(read("sensor.outside", "-0.04", ["unit_of_measurement": "°C"]).value, "-0.04")
        XCTAssertEqual(read("sensor.outside", "-3", ["unit_of_measurement": "°C"]).value, "-3")
        XCTAssertEqual(read("sensor.dust", "12", ["unit_of_measurement": "µg/m³"]).unit, "ug/m3", "letters the key's type has")
        // Words, and things that are not known.
        XCTAssertEqual(read("sensor.washer", "spin_cycle", ["device_class": "enum"]), KeyReading(lit: false, value: "SPIN CYCLE"))
        XCTAssertEqual(read("sensor.office_temperature", "unknown", ["unit_of_measurement": "°C"]), KeyReading(lit: false, value: "--"))
        XCTAssertEqual(read("sensor.office_temperature", "unavailable", ["unit_of_measurement": "°C"]), KeyReading(lit: false, value: "--", dimmed: true))
        XCTAssertFalse(read("sensor.office_temperature", "21.4").lit, "a number is not on or off")
        // A time is shown as a time, not as the long text Home Assistant sends.
        let stamp = read("sensor.next_alarm", "2031-03-04T06:30:00+00:00", ["device_class": "timestamp"]).value
        XCTAssertNotNil(stamp)
        XCTAssertLessThanOrEqual(stamp?.count ?? 99, 6)
    }

    func testBinarySensorsSayItInTheWordOfTheirKind() {
        XCTAssertEqual(read("binary_sensor.back_door", "on", ["device_class": "door"]), KeyReading(lit: true, value: "OPEN", icon: "door"))
        XCTAssertEqual(read("binary_sensor.back_door", "off", ["device_class": "door"]), KeyReading(lit: false, value: "CLOSED", icon: "door"))
        XCTAssertEqual(read("binary_sensor.hall", "on", ["device_class": "motion"]), KeyReading(lit: true, value: "MOTION", icon: "motion"))
        XCTAssertEqual(read("binary_sensor.hall", "off", ["device_class": "motion"]).value, "CLEAR")
        XCTAssertEqual(read("binary_sensor.sink", "on", ["device_class": "moisture"]), KeyReading(lit: true, value: "WET", icon: "drop", tone: .warn))
        XCTAssertNil(read("binary_sensor.sink", "off", ["device_class": "moisture"]).tone)
        XCTAssertEqual(read("binary_sensor.smoke", "on", ["device_class": "smoke"]), KeyReading(lit: true, value: "ALERT", tone: .warn))
        XCTAssertEqual(read("binary_sensor.smoke", "off", ["device_class": "smoke"]).value, "OK")
        XCTAssertEqual(read("binary_sensor.thing", "on"), KeyReading(lit: true, value: "ON"))
        XCTAssertEqual(read("binary_sensor.thing", "off").value, "OFF")
        XCTAssertEqual(read("binary_sensor.thing", "unavailable"), KeyReading(lit: false, value: "--", dimmed: true))
        for (_, _, icon, _) in ["door", "motion", "moisture", "lock", "battery", "connectivity"].map(HomeAssistant.binaryWords) {
            XCTAssertTrue(icon.map(HUD.iconNames.contains) ?? true, icon ?? "")
        }
    }

    func testClimateShowsTheRoomAndTheTargetSmall() {
        let heating = read("climate.living_room", "heat", ["current_temperature": 20.5, "temperature": 21, "hvac_action": "heating"])
        XCTAssertEqual(heating, KeyReading(lit: true, value: "20.5°", note: "SET 21.0"))
        let idle = read("climate.living_room", "heat", ["current_temperature": 21.2, "temperature": 21, "hvac_action": "idle"])
        XCTAssertFalse(idle.lit, "at temperature: not heating")
        XCTAssertEqual(idle.value, "21.2°")
        let off = read("climate.living_room", "off", ["current_temperature": 19, "temperature": 21])
        XCTAssertEqual(off, KeyReading(lit: false, value: "19.0°"))
        XCTAssertEqual(read("climate.living_room", "cool", [:]).value, "COOL", "a thermostat that reports no temperature")
        XCTAssertTrue(read("climate.living_room", "cool", [:]).lit)
    }

    func testLocksAndAlarms() {
        XCTAssertEqual(read("lock.front_door", "locked"), KeyReading(lit: false, value: "LOCKED"))
        XCTAssertEqual(read("lock.front_door", "unlocked"), KeyReading(lit: true, value: "UNLOCKED", icon: "unlock"))
        XCTAssertEqual(read("lock.front_door", "jammed"), KeyReading(lit: true, value: "JAMMED", tone: .danger))
        XCTAssertEqual(read("alarm_control_panel.house", "disarmed"), KeyReading(lit: false, value: "DISARMED"))
        XCTAssertEqual(read("alarm_control_panel.house", "armed_home"), KeyReading(lit: true, value: "HOME"))
        XCTAssertEqual(read("alarm_control_panel.house", "armed_away").value, "AWAY")
        XCTAssertEqual(read("alarm_control_panel.house", "triggered"), KeyReading(lit: true, value: "TRIGGERED", tone: .danger))
        XCTAssertEqual(read("person.sam", "home"), KeyReading(lit: true, value: "HOME"))
        XCTAssertEqual(read("person.sam", "not_home").value, "AWAY")
        XCTAssertEqual(read("person.sam", "Office").value, "OFFICE", "a zone")
        XCTAssertEqual(read("weather.home", "partlycloudy").value, "PARTLYCLOUDY")
        XCTAssertEqual(read("sun.sun", "above_horizon").value, "ABOVE HORIZON")
    }

    func testAnswersThatAreNotAState() {
        let entity = DeckEntity(id: "light.desk_lamp", server: home)
        let before = KeyReading(lit: true, label: "Desk lamp", note: "71%")
        func answer(_ status: Int?, _ body: String = "", error: String? = nil, previous: KeyReading? = before) -> KeyReading {
            HomeAssistant.reading(entity, status: status, body: body, error: error, previous: previous)
        }
        // A wrong token is said on the key.
        XCTAssertEqual(answer(401), KeyReading(lit: false, label: "Desk lamp", error: "token?", dimmed: true))
        XCTAssertEqual(answer(403).error, "token?")
        // No answer: what the key showed stays, dimmed.
        let silent = answer(nil, error: "timed out")
        XCTAssertEqual(silent, KeyReading(lit: true, label: "Desk lamp", error: "no reply", note: "71%", dimmed: true))
        XCTAssertEqual(answer(nil, error: "cannot reach ha.test"), silent)
        XCTAssertEqual(answer(nil, error: "timed out", previous: nil), KeyReading(lit: false, error: "no reply", dimmed: true), "and with nothing shown yet, nothing lit")
        XCTAssertEqual(answer(502).error, "HTTP 502")
        XCTAssertTrue(answer(502).lit, "a gateway error is not the lamp going off")
        XCTAssertEqual(answer(404), KeyReading(lit: false, error: "no entity", dimmed: true))
        XCTAssertEqual(answer(200, "<html>").error, "odd reply")
        XCTAssertEqual(answer(200, #"{"message":"hello"}"#).error, "odd reply")
        // The next good answer clears it.
        XCTAssertEqual(answer(200, #"{"state":"off","attributes":{}}"#, previous: silent), KeyReading(lit: false))
    }
}

// MARK: - Presses and polls, with a fake client

final class DeckHomeRuntimeTests: XCTestCase {
    private let context = RenderContext(time: 1)
    private let clock = TestClock()

    private func screen(_ keys: String, _ home: FakeHome, client: FakeHTTP? = nil, approve: Bool = true) throws -> (DeckScreen, FakeHTTP) {
        let doc = try deck(keys)
        XCTAssertEqual(doc.warnings, [])
        let approvals = DeckApprovals(file: nil, approved: approve ? Set(doc.pages[0].keys.compactMap { $0?.fingerprint }) : [])
        let http = client ?? home.client
        let clock = self.clock
        let s = DeckScreen(services: deskServices(http: http, approvals: approvals), fixed: doc, now: { clock.now })
        return (s, http)
    }

    private func draw(_ s: DeckScreen) { s.draw(Canvas(width: Display.width, height: Display.height), context) }

    private func press(_ s: DeckScreen, _ slot: Int, long: Bool = false) {
        let rect = s.hits.first { $0.slot == slot }!.rect
        _ = s.handle(long ? .longPress(Point(rect.midX, rect.midY)) : .tap(Point(rect.midX, rect.midY)), context)
        draw(s)
    }

    private func reading(_ s: DeckScreen, _ slot: Int) -> KeyReading? {
        s.runtime.status(DeckScreen.keyID(page: 0, slot: slot, s.document.pages[0].keys[slot]!)).reading
    }

    private func paths(_ http: FakeHTTP) -> [String] { http.sent.map { "\($0.method) \(URL(string: $0.url)?.path ?? $0.url)" } }

    func testATapOnTheLampTogglesItAndReadsItAgain() async throws {
        let home = FakeHome()
        home.set("light.desk_lamp", "off")
        let (s, http) = try screen(#"{ "entity": "light.desk_lamp" }"#, home)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(paths(http), ["GET /api/states/light.desk_lamp"])
        XCTAssertEqual(reading(s, 0)?.lit, false)

        // The lamp goes on when it is toggled.
        home.set("light.desk_lamp", "on")
        press(s, 0)
        await s.runtime.settle()
        XCTAssertEqual(paths(http), ["GET /api/states/light.desk_lamp", "POST /api/services/light/toggle", "GET /api/states/light.desk_lamp"])
        let call = http.sent[1]
        XCTAssertEqual(call.body, #"{"entity_id":"light.desk_lamp"}"#)
        XCTAssertEqual(call.headers["Authorization"], "Bearer ${file:/nonexistent/ha-token}")
        XCTAssertTrue(call.json)
        // The key ends in the lamp's new state, not in a tick.
        let status = s.runtime.status(DeckScreen.keyID(page: 0, slot: 0, s.document.pages[0].keys[0]!))
        XCTAssertEqual(status.phase, .idle)
        XCTAssertEqual(status.reading?.lit, true)
        draw(s)
    }

    func testAVisibleKeyAsksEveryThreeSecondsAndOnlyForItself() async throws {
        let home = FakeHome()
        let (s, http) = try screen(#"{ "entity": "light.desk_lamp" }, { "entity": "sensor.office_temperature" }"#, home)
        // Thirty seconds at ten frames a second.
        for frame in 0..<300 {
            draw(s)
            if frame % 10 == 9 { await s.runtime.settle() }
            clock.advance(0.1)
        }
        await s.runtime.settle()
        let lamp = paths(http).filter { $0 == "GET /api/states/light.desk_lamp" }.count
        let sensor = paths(http).filter { $0 == "GET /api/states/sensor.office_temperature" }.count
        XCTAssertTrue((9...11).contains(lamp), "\(lamp) requests in 30 seconds")
        XCTAssertEqual(lamp, sensor)
        XCTAssertEqual(http.sent.count, lamp + sensor, "nothing else: never the whole list of states")
        XCTAssertFalse(paths(http).contains("GET /api/states"))
        XCTAssertEqual(s.framesPerSecond, 1, "the page wakes once a second to see what is due")
        XCTAssertEqual(reading(s, 1)?.value, "21.4")
        XCTAssertEqual(reading(s, 1)?.unit, "°C")
    }

    func testAKeyOnAnotherDeckPageAsksNothing() async throws {
        let home = FakeHome()
        let doc = try DeckParser.parse(Data("""
        { \(server), "pages": [ { "name": "Desk", "keys": [ { "media": "mute" } ] }, { "name": "Home", "keys": [ { "entity": "light.desk_lamp" } ] } ] }
        """.utf8))
        let http = home.client
        let approvals = DeckApprovals(file: nil, approved: Set(doc.pages[1].keys.compactMap { $0?.fingerprint }))
        let s = DeckScreen(services: deskServices(http: http, approvals: approvals), fixed: doc, now: { Date() })
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(http.sent.count, 0)
        _ = s.handle(.swipe(.up, from: Point(100, 100)), context)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(paths(http), ["GET /api/states/light.desk_lamp"])
    }

    func testANewKeyAsksOnTheBoardBeforeItSendsAnything() async throws {
        let home = FakeHome()
        let (s, http) = try screen(#"{ "entity": "light.desk_lamp" }, { "entity": "sensor.office_temperature" }"#, home, approve: false)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(http.sent.count, 0, "not even its state: the token stays here until you allow it")

        press(s, 0)
        guard case .approve(let key, _, _, _) = s.sheet else { return XCTFail("expected the approval sheet") }
        XCTAssertTrue(key.fingerprint.contains("home assistant: http://ha.test:8123"))
        let cancel = try XCTUnwrap(s.sheetHits["cancel"])
        _ = s.handle(.tap(Point(cancel.midX, cancel.midY)), context)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(http.sent.count, 0)

        press(s, 0)
        let allow = try XCTUnwrap(s.sheetHits["allow"])
        _ = s.handle(.tap(Point(allow.midX, allow.midY)), context)
        draw(s)
        await s.runtime.settle()
        XCTAssertTrue(paths(http).contains("POST /api/services/light/toggle"))
        XCTAssertFalse(paths(http).contains("GET /api/states/sensor.office_temperature"), "the other key still waits for its own first press")

        // A key that only shows a value is allowed the same way.
        press(s, 1)
        guard case .approve = s.sheet else { return XCTFail("the sensor asks too") }
        let allowSensor = try XCTUnwrap(s.sheetHits["allow"])
        _ = s.handle(.tap(Point(allowSensor.midX, allowSensor.midY)), context)
        draw(s)
        await s.runtime.settle()
        XCTAssertTrue(paths(http).contains("GET /api/states/sensor.office_temperature"))
    }

    func testALockDoesNothingOnATapAndActsOnAHold() async throws {
        let home = FakeHome()
        let (s, http) = try screen(#"{ "entity": "lock.front_door" }"#, home)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(reading(s, 0)?.value, "LOCKED")
        let before = http.sent.count

        press(s, 0)
        await s.runtime.settle()
        XCTAssertEqual(http.sent.count, before, "a tap only says to hold")
        XCTAssertFalse(paths(http).contains { $0.hasPrefix("POST") })

        home.set("lock.front_door", "locked")
        press(s, 0, long: true)
        await s.runtime.settle()
        // It asks what the lock is, then does the opposite, then looks again.
        XCTAssertEqual(Array(paths(http).dropFirst(before)), ["GET /api/states/lock.front_door", "POST /api/services/lock/unlock", "GET /api/states/lock.front_door"])
        XCTAssertEqual(http.sent[before + 1].body, #"{"entity_id":"lock.front_door"}"#)

        home.set("lock.front_door", "unlocked")
        let count = http.sent.count
        press(s, 0, long: true)
        await s.runtime.settle()
        XCTAssertEqual(paths(http)[count + 1], "POST /api/services/lock/lock")
        XCTAssertEqual(reading(s, 0)?.value, "UNLOCKED")
        XCTAssertEqual(reading(s, 0)?.icon, "unlock")
    }

    func testAnAlarmArmsWhenDisarmedAndDisarmsOtherwiseWithItsCodeFromAFile() async throws {
        let home = FakeHome()
        let (s, http) = try screen(#"{ "entity": "alarm_control_panel.house", "data": { "code": "${file:/nonexistent/alarm-code}" } }"#, home)
        draw(s)
        await s.runtime.settle()
        press(s, 0)
        await s.runtime.settle()
        XCTAssertFalse(paths(http).contains { $0.hasPrefix("POST") })
        press(s, 0, long: true)
        await s.runtime.settle()
        XCTAssertTrue(paths(http).contains("POST /api/services/alarm_control_panel/alarm_arm_away"))
        // The code travels as a reference to its file, like the token.
        XCTAssertEqual(http.sent.first { $0.method == "POST" }?.body, #"{"code":"${file:\/nonexistent\/alarm-code}","entity_id":"alarm_control_panel.house"}"#)
        home.set("alarm_control_panel.house", "armed_away")
        press(s, 0, long: true)
        await s.runtime.settle()
        XCTAssertEqual(paths(http).last { $0.hasPrefix("POST") }, "POST /api/services/alarm_control_panel/alarm_disarm")
    }

    func testTheOtherKindsCallTheirService() async throws {
        let home = FakeHome()
        let (s, http) = try screen(#"{ "entity": "scene.movie" }, { "entity": "media_player.living_room" }, { "entity": "cover.office_blinds" }, { "entity": "sensor.office_temperature" }, { "entity": "light.desk_lamp", "service": "turn_on", "data": { "brightness": 40 } }"#, home)
        draw(s)
        await s.runtime.settle()
        for slot in 0..<5 {
            press(s, slot)
            await s.runtime.settle()
        }
        let posts = http.sent.filter { $0.method == "POST" }
        XCTAssertEqual(posts.map { URL(string: $0.url)!.path }, [
            "/api/services/scene/turn_on", "/api/services/media_player/media_play_pause", "/api/services/cover/toggle", "/api/services/light/turn_on",
        ], "and nothing for the sensor: a tap on it only looks again")
        XCTAssertEqual(posts.map(\.body), [
            #"{"entity_id":"scene.movie"}"#, #"{"entity_id":"media_player.living_room"}"#, #"{"entity_id":"cover.office_blinds"}"#,
            #"{"brightness":40,"entity_id":"light.desk_lamp"}"#,
        ])
        // A scene has no state to show, so its key says it was done.
        if case .done = s.runtime.status(DeckScreen.keyID(page: 0, slot: 0, s.document.pages[0].keys[0]!)).phase {} else { XCTFail("the scene key shows a tick") }
    }

    func testAWrongTokenShowsOnTheKeyAndAFailedCallSaysWhy() async throws {
        let home = FakeHome()
        let (s, _) = try screen(#"{ "entity": "light.desk_lamp" }"#, home)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(reading(s, 0)?.lit, true)

        home.status = 401
        clock.advance(4)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(reading(s, 0)?.error, "token?")
        XCTAssertEqual(reading(s, 0)?.dimmed, true)
        XCTAssertEqual(reading(s, 0)?.lit, false)

        press(s, 0)
        await s.runtime.settle()
        guard case .failed(_, let reason) = s.runtime.status(DeckScreen.keyID(page: 0, slot: 0, s.document.pages[0].keys[0]!)).phase else { return XCTFail("the call failed") }
        XCTAssertEqual(reason, "Home Assistant refused the token")
        draw(s)

        // The right token again: the next look is a state.
        home.status = 200
        clock.advance(4)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(reading(s, 0)?.lit, true)
        XCTAssertNil(reading(s, 0)?.error)
    }

    func testATimeOutKeepsTheLastStateAndDimsTheKey() async throws {
        let home = FakeHome()
        let (s, _) = try screen(#"{ "entity": "light.desk_lamp" }, { "entity": "switch.printer_plug" }"#, home)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(reading(s, 0), KeyReading(lit: true, label: "Desk lamp", note: "71%"))
        XCTAssertEqual(reading(s, 1), KeyReading(lit: false, label: "Printer plug", note: "OFFLINE", dimmed: true), "unavailable is dimmed")

        home.error = "timed out"
        clock.advance(4)
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(reading(s, 0), KeyReading(lit: true, label: "Desk lamp", error: "no reply", note: "71%", dimmed: true))
        draw(s)

        press(s, 0)
        await s.runtime.settle()
        guard case .failed(_, let reason) = s.runtime.status(DeckScreen.keyID(page: 0, slot: 0, s.document.pages[0].keys[0]!)).phase else { return XCTFail() }
        XCTAssertEqual(reason, "Home Assistant: timed out")
    }

    func testEveryGalleryPageDrawsInEveryTheme() {
        XCTAssertEqual(DeskSamples.homeEntries.map(\.id), ["deck-home", "deck-home-kinds", "deck-home-trouble", "deck-home-approve", "deck-home-hold"])
        for entry in DeskSamples.homeEntries {
            for theme in Theme.all {
                let canvas = Canvas(Bitmap(width: Display.width, height: Display.height, fill: .clear))
                entry.make().draw(canvas, RenderContext(time: 1, date: DeskSamples.simStart, theme: theme))
                XCTAssertFalse(canvas.bitmap.pixels.contains { $0 & 0xFF == 0 }, "\(entry.id) in \(theme.name)")
            }
        }
        // The gallery's home is six keys: two lights with one lit, a scene, a sensor, a player, a switch out of reach.
        let doc = try? DeckParser.parse(Data(DeskSamples.homeJSON.utf8))
        XCTAssertEqual(doc?.warnings, [])
        XCTAssertEqual(doc?.pages.first?.keys.compactMap { $0?.entity?.id }.count, 6)
        XCTAssertEqual((try? DeckParser.parse(Data(DeskSamples.homeKindsJSON.utf8)))?.warnings, [])
    }
}

// MARK: - The editor keeps entity keys

final class DeckHomeEditorTests: XCTestCase {
    let handWritten = """
        {
          "homeAssistant": { "url": "http://ha.test:8123", "token": "${file:~/.config/glance/ha-token}" },
          "pages": [
            { "name": "Home", "columns": 3, "rows": 2, "keys": [
              { "entity": "light.desk_lamp" },
              { "entity": "lock.front_door", "label": "Door", "confirm": true, "service": "open", "data": { "code": "1" }, "x-mine": 1 },
              { "label": "Mute", "media": "mute" }
            ] }
          ]
        }
        """

    func testAnEntityKeySurvivesAnEdit() throws {
        var e = try DeckFileEditor(text: handWritten)
        XCTAssertEqual(e.entities, ["light.desk_lamp", "lock.front_door"])
        let drafts = e.pages[0].keys
        XCTAssertEqual(drafts[0]?.kind, "entity")
        XCTAssertEqual(drafts[0]?.value, "light.desk_lamp")
        XCTAssertEqual(drafts[0]?.editable, false, "its action is changed in the file, not in the editor")

        // A new label and tone on the lamp, a new icon on the lock, another key edited beside them.
        var lamp = try XCTUnwrap(drafts[0])
        lamp.label = "Lamp"
        lamp.tone = "warn"
        e.set(page: 0, slot: 0, lamp)
        var door = try XCTUnwrap(drafts[1])
        door.icon = "unlock"
        e.set(page: 0, slot: 1, door)
        e.set(page: 0, slot: 2, DeckKeyDraft(label: "Next", kind: "media", value: "next"))
        e.set(page: 0, slot: 4, DeckKeyDraft(label: "Files", kind: "open", value: "~"))

        let after = try DeckFileEditor(text: e.text)
        XCTAssertEqual(after.json(page: 0, slot: 0), try OrderedJSON.parse(#"{ "entity": "light.desk_lamp", "label": "Lamp", "tone": "warn" }"#))
        XCTAssertEqual(after.json(page: 0, slot: 1), try OrderedJSON.parse(#"{ "entity": "lock.front_door", "label": "Door", "confirm": true, "service": "open", "data": { "code": "1" }, "x-mine": 1, "icon": "unlock" }"#))
        XCTAssertEqual(after.home?.url, "http://ha.test:8123")
        XCTAssertEqual(after.home?.token, "${file:~/.config/glance/ha-token}")

        // The board reads the edited file as the same keys.
        let doc = try DeckParser.parse(Data(e.text.utf8))
        XCTAssertEqual(doc.warnings, [])
        XCTAssertEqual(doc.pages[0].keys[0]?.entity?.id, "light.desk_lamp")
        XCTAssertEqual(doc.pages[0].keys[0]?.label, "Lamp")
        XCTAssertEqual(doc.pages[0].keys[1]?.confirm, .sheet)
        XCTAssertEqual(doc.pages[0].keys[1]?.icon, "unlock")
        guard case .entity(let call)? = doc.pages[0].keys[1]?.action else { return XCTFail() }
        XCTAssertEqual(call.service, "lock.open")
        XCTAssertEqual(call.data, #"{"code":"1"}"#)
    }

    func testAddingEntitiesAndTheSection() throws {
        var e = try DeckFileEditor(text: #"{ "note": "mine", "pages": [ { "name": "Desk", "keys": [ { "label": "Mute", "media": "mute" } ] } ] }"#)
        XCTAssertNil(e.home)
        e.setHome(url: "http://ha.test:8123", token: "${file:/x/ha-token}")
        XCTAssertTrue(e.text.hasPrefix("{\n  \"homeAssistant\": {"), "first in the file, where a reader looks for it")
        XCTAssertEqual(e.addEntities(["light.desk_lamp", "scene.movie"], page: "Home"), ["light.desk_lamp", "scene.movie"])
        XCTAssertEqual(e.pages.map(\.name), ["Desk", "Home"])
        // The same entity again adds nothing, on this page or another.
        XCTAssertEqual(e.addEntities(["light.desk_lamp", "sensor.power", "sensor.power"], page: "home"), ["sensor.power"])
        XCTAssertEqual(e.addEntities(["scene.movie"], page: "Elsewhere"), [])
        XCTAssertEqual(e.pages.map(\.name), ["Desk", "Home"], "no empty page is made for nothing")
        XCTAssertEqual(e.entities, ["light.desk_lamp", "scene.movie", "sensor.power"])
        XCTAssertEqual(e.json(page: 1, slot: 2), try OrderedJSON.parse(#"{ "entity": "sensor.power" }"#), "one line per key")
        XCTAssertEqual(e.root["note"]?.string, "mine")
        // A new address replaces the old one in place.
        e.setHome(url: "http://other.test:8123", token: "${file:/x/ha-token}")
        XCTAssertEqual(e.home?.url, "http://other.test:8123")
        XCTAssertEqual(e.text.components(separatedBy: "homeAssistant").count, 2)
        XCTAssertEqual(try DeckParser.parse(Data(e.text.utf8)).warnings, [])
    }
}

// MARK: - A stand-in Home Assistant on this computer

/// Speaks the part of Home Assistant's REST API the keys use, for an
/// invented home: `GET /api/`, `GET /api/states`, `GET /api/states/<id>`
/// and `POST /api/services/<domain>/<service>`, all behind a bearer token.
final class StubHomeAssistant: @unchecked Sendable {
    let token = "stub-token-" + UUID().uuidString
    private let lock = NSLock()
    private var states: [String: (state: String, attributes: [String: JSONValue])] = [
        "light.desk_lamp": ("off", ["friendly_name": "Desk lamp", "brightness": 180]),
        "light.ceiling": ("off", ["friendly_name": "Ceiling"]),
        "scene.movie": ("unknown", ["friendly_name": "Movie"]),
        "sensor.office_temperature": ("21.4", ["friendly_name": "Office", "unit_of_measurement": "°C", "device_class": "temperature"]),
        "media_player.living_room": ("paused", ["friendly_name": "Living room"]),
        "switch.printer_plug": ("unavailable", ["friendly_name": "Printer plug"]),
        "lock.front_door": ("locked", ["friendly_name": "Front door"]),
    ]
    private var seen: [HTTPRequest] = []
    private var server: HTTPServer!

    init() throws {
        server = HTTPServer { [unowned self] request in self.answer(request) }
        try server.start()
    }

    deinit { server.stop() }

    func stop() { server.stop() }
    var url: String { "http://127.0.0.1:\(server.port)" }
    var requests: [HTTPRequest] { lock.lock(); defer { lock.unlock() }; return seen }
    func state(_ id: String) -> String? { lock.lock(); defer { lock.unlock() }; return states[id]?.state }

    private func entity(_ id: String) -> JSONValue? {
        guard let s = states[id] else { return nil }
        return ["entity_id": .string(id), "state": .string(s.state), "attributes": .object(s.attributes), "last_changed": "2026-12-08T19:02:11.000000+00:00"]
    }

    private func answer(_ request: HTTPRequest) -> HTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        seen.append(request)
        guard request.headers["authorization"] == "Bearer \(token)" else {
            return HTTPResponse(status: 401, headers: [("Content-Type", "text/plain")], body: Data("401: Unauthorized".utf8))
        }
        let parts = request.path.split(separator: "/").map(String.init)
        switch (request.method, parts.count) {
        case ("GET", 1) where parts == ["api"]:
            return .json(["message": "API running."])
        case ("GET", 2) where parts == ["api", "states"]:
            return .json(.array(states.keys.sorted().compactMap(entity)))
        case ("GET", 3) where parts[1] == "states":
            guard let found = entity(parts[2]) else { return .json(["message": "Entity not found."], status: 404) }
            return .json(found)
        case ("POST", 4) where parts[1] == "services":
            guard let body = try? JSONValue.parse(request.body), let id = body["entity_id"]?.string, let now = states[id]?.state else {
                return .json(["message": "Bad request"], status: 400)
            }
            var next = now
            switch "\(parts[2]).\(parts[3])" {
            case "light.toggle", "switch.toggle": next = now == "on" ? "off" : "on"
            case "light.turn_on": next = "on"
            case "scene.turn_on": next = "2026-12-08T20:00:00+00:00"
            case "media_player.media_play_pause": next = now == "playing" ? "paused" : "playing"
            case "lock.unlock": next = "unlocked"
            case "lock.lock": next = "locked"
            default: return .json(["message": "Service not found."], status: 400)
            }
            states[id]?.state = next
            return .json(.array(next == now ? [] : [entity(id)!]))
        default:
            return HTTPResponse(status: 404, headers: [("Content-Type", "text/plain")], body: Data("404: Not Found".utf8))
        }
    }
}

final class DeckHomeStubTests: XCTestCase {
    private let context = RenderContext(time: 1)
    var dir: URL!
    var stub: StubHomeAssistant!

    override func setUpWithError() throws {
        dir = tempDir()
        stub = try StubHomeAssistant()
    }

    override func tearDown() {
        stub.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    private var deckFile: URL { dir.appendingPathComponent("glance/deck.json") }
    private var tokenFile: URL { dir.appendingPathComponent("glance/ha-token") }

    // MARK: Setting up

    func testTheTokenIsCheckedBeforeAnythingIsWritten() throws {
        XCTAssertEqual(try HomeSetup.check(url: stub.url, token: stub.token), "API running.")
        XCTAssertEqual(stub.requests.last?.path, "/api/")
        XCTAssertEqual(stub.requests.last?.headers["user-agent"], "glance (+https://github.com/unxsist/glance)")
        XCTAssertNil(stub.requests.last?.headers["cookie"])

        XCTAssertThrowsError(try HomeSetup.check(url: stub.url, token: "not-the-token")) { error in
            XCTAssertTrue("\(error)".contains("refused the token"), "\(error)")
            XCTAssertFalse("\(error)".contains("not-the-token"), "an error never repeats the token")
        }
        // An address where something else answers, and one where nothing does.
        let other = HTTPServer { _ in HTTPResponse(status: 200, headers: [("Content-Type", "text/html")], body: Data("<html>router</html>".utf8)) }
        try other.start()
        defer { other.stop() }
        XCTAssertThrowsError(try HomeSetup.check(url: "http://127.0.0.1:\(other.port)", token: stub.token)) { error in
            XCTAssertTrue("\(error)".contains("not as Home Assistant"), "\(error)")
        }
        XCTAssertThrowsError(try HomeSetup.check(url: "http://127.0.0.1:1", token: stub.token, timeout: 3)) { error in
            XCTAssertTrue("\(error)".contains("cannot reach http://127.0.0.1:1"), "\(error)")
            XCTAssertFalse("\(error)".contains(stub.token))
        }
    }

    func testTheTokenFileIsForItsOwnerOnlyAndDeckJsonNamesTheFile() throws {
        #if os(Windows)
        // A folder everyone may read, so the file's own access list is what keeps the token private.
        try icacls(dir.path, "/grant", "*S-1-1-0:(OI)(CI)R")
        #endif
        let reference = try HomeSetup.storeToken(stub.token, at: tokenFile)
        XCTAssertEqual(mode(tokenFile), 0o600)
        #if os(Windows)
        XCTAssertNil(Win32.othersMayRead(tokenFile.path))
        #endif
        XCTAssertEqual(try String(contentsOf: tokenFile, encoding: .utf8), stub.token + "\n")
        XCTAssertTrue(reference.hasPrefix("${file:") && reference.hasSuffix("/glance/ha-token}"), reference)
        XCTAssertEqual(DeckSecrets.expand(reference), stub.token, "the reference reads back as the token")
        XCTAssertFalse(reference.contains(stub.token))

        // A token file that was readable by others is tightened; a new token replaces the old one whole.
        _ = chmod(tokenFile.path, 0o644)
        #if os(Windows)
        try icacls(tokenFile.path, "/grant", "*S-1-1-0:(R)")
        XCTAssertEqual(Win32.othersMayRead(tokenFile.path), "readable by everyone")
        #endif
        _ = try HomeSetup.storeToken("short", at: tokenFile)
        XCTAssertEqual(mode(tokenFile), 0o600)
        #if os(Windows)
        XCTAssertNil(Win32.othersMayRead(tokenFile.path))
        #endif
        XCTAssertEqual(try String(contentsOf: tokenFile, encoding: .utf8), "short\n")

        // No deck.json yet: it starts as the built-in deck, with the section added.
        XCTAssertNil(try HomeSetup.connection(deck: deckFile))
        XCTAssertTrue(try HomeSetup.connect(deck: deckFile, url: stub.url, tokenReference: reference, platform: "linux"))
        XCTAssertEqual(mode(deckFile), 0o600)
        let text = try String(contentsOf: deckFile, encoding: .utf8)
        XCTAssertFalse(text.contains(stub.token), "the token is not in deck.json")
        XCTAssertFalse(text.contains("short"))
        XCTAssertTrue(text.contains(reference))
        let doc = try DeckParser.parse(Data(text.utf8))
        XCTAssertEqual(doc.warnings, [])
        XCTAssertEqual(doc.home?.url, stub.url)
        XCTAssertEqual(doc.pages.map(\.name), DeckDefaults.document(for: "linux").pages.map(\.name), "the keys the board had are still there")
        XCTAssertNil(DeckFileTrust.problem(with: deckFile))

        // Connecting again is not a second file or a second section.
        XCTAssertFalse(try HomeSetup.connect(deck: deckFile, url: stub.url, tokenReference: reference, platform: "linux"))
        XCTAssertEqual(try String(contentsOf: deckFile, encoding: .utf8), text)
        let c = try XCTUnwrap(try HomeSetup.connection(deck: deckFile))
        XCTAssertEqual(c.url, stub.url)
        XCTAssertEqual(c.token, "short")
    }

    func testListingAndAddingEntities() throws {
        let all = try HomeSetup.entities(url: stub.url, token: stub.token)
        XCTAssertEqual(all.map(\.id), ["light.ceiling", "light.desk_lamp", "lock.front_door", "media_player.living_room", "scene.movie", "sensor.office_temperature", "switch.printer_plug"])
        XCTAssertEqual(all.first { $0.id == "sensor.office_temperature" }, HomeSetup.Entity(id: "sensor.office_temperature", state: "21.4", name: "Office", unit: "°C"))
        XCTAssertEqual(HomeSetup.matching(all, "light").map(\.id), ["light.ceiling", "light.desk_lamp"])
        XCTAssertEqual(HomeSetup.matching(all, "OFFICE").map(\.id), ["sensor.office_temperature"], "by name too")
        XCTAssertEqual(HomeSetup.matching(all, nil).count, 7)
        XCTAssertEqual(try HomeSetup.entity("light.desk_lamp", url: stub.url, token: stub.token)?.name, "Desk lamp")
        XCTAssertNil(try HomeSetup.entity("light.nowhere", url: stub.url, token: stub.token))
        XCTAssertThrowsError(try HomeSetup.entities(url: stub.url, token: "wrong"))

        // Adding before connecting is refused; nothing is written.
        XCTAssertThrowsError(try HomeSetup.add(["light.desk_lamp"], deck: deckFile, platform: "linux")) { XCTAssertTrue("\($0)".contains("glancectl home connect")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: deckFile.path))

        let reference = try HomeSetup.storeToken(stub.token, at: tokenFile)
        try FileManager.default.createDirectory(at: deckFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{ "note": "mine", "pages": [ { "name": "Desk", "keys": [ { "label": "Mute", "media": "mute" } ] } ] }"#.write(to: deckFile, atomically: true, encoding: .utf8)
        _ = chmod(deckFile.path, 0o640)
        XCTAssertFalse(try HomeSetup.connect(deck: deckFile, url: stub.url, tokenReference: reference, platform: "linux"))
        XCTAssertEqual(try HomeSetup.add(["light.desk_lamp", "scene.movie", "sensor.office_temperature"], deck: deckFile, platform: "linux"),
                       ["light.desk_lamp", "scene.movie", "sensor.office_temperature"])
        let once = try String(contentsOf: deckFile, encoding: .utf8)
        // A second add of the same entity adds nothing and leaves the file alone.
        XCTAssertEqual(try HomeSetup.add(["light.desk_lamp"], deck: deckFile, platform: "linux"), [])
        XCTAssertEqual(try String(contentsOf: deckFile, encoding: .utf8), once)
        XCTAssertEqual(try HomeSetup.add(["scene.movie", "light.ceiling"], deck: deckFile, platform: "linux"), ["light.ceiling"])
        XCTAssertEqual(HomeSetup.keys(deck: deckFile), ["light.desk_lamp", "scene.movie", "sensor.office_temperature", "light.ceiling"])
        XCTAssertThrowsError(try HomeSetup.add(["Desk Lamp"], deck: deckFile, platform: "linux"))

        let doc = try DeckParser.parse(Data(contentsOf: deckFile))
        XCTAssertEqual(doc.warnings, [])
        XCTAssertEqual(doc.pages.map(\.name), ["Desk", "Home"])
        XCTAssertEqual(doc.pages[0].keys[0]?.action, .media(.mute), "what was in the file stays")
        XCTAssertEqual(doc.pages[1].keys.compactMap { $0?.entity?.id }, ["light.desk_lamp", "scene.movie", "sensor.office_temperature", "light.ceiling"])
        XCTAssertTrue(once.contains("\n        { \"entity\": \"light.desk_lamp\" },\n"), "one line per key: \(once)")
        XCTAssertTrue(try String(contentsOf: deckFile, encoding: .utf8).contains("\"note\": \"mine\""))
        #if !os(Windows)  // no POSIX modes there
        XCTAssertEqual(mode(deckFile), 0o640, "an existing file keeps its mode")
        #endif

        // A file that is not JSON is left as it is.
        try "{ not json".write(to: deckFile, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try HomeSetup.add(["light.ceiling"], deck: deckFile, platform: "linux")) { XCTAssertTrue("\($0)".contains("nothing was changed")) }
        XCTAssertEqual(try String(contentsOf: deckFile, encoding: .utf8), "{ not json")
    }

    // MARK: The keys, through the real client

    private func liveScreen(_ entities: [String], token reference: String? = nil) throws -> DeckScreen {
        let reference = try reference ?? HomeSetup.storeToken(stub.token, at: tokenFile)
        let keys = entities.map { "{ \"entity\": \"\($0)\" }" }.joined(separator: ",")
        let doc = try DeckParser.parse(Data("{ \"homeAssistant\": { \"url\": \"\(stub.url)\", \"token\": \"\(reference)\" }, \"keys\": [\(keys)] }".utf8))
        XCTAssertEqual(doc.warnings, [])
        let approvals = DeckApprovals(file: nil, approved: Set(doc.pages[0].keys.compactMap { $0?.fingerprint }))
        return DeckScreen(services: deskServices(http: URLSessionHTTPClient(), approvals: approvals), fixed: doc, now: { Date() })
    }

    private func draw(_ s: DeckScreen) { s.draw(Canvas(width: Display.width, height: Display.height), context) }

    private func reading(_ s: DeckScreen, _ slot: Int) -> KeyReading? {
        s.runtime.status(DeckScreen.keyID(page: 0, slot: slot, s.document.pages[0].keys[slot]!)).reading
    }

    private func press(_ s: DeckScreen, _ slot: Int, long: Bool = false) {
        let rect = s.hits.first { $0.slot == slot }!.rect
        _ = s.handle(long ? .longPress(Point(rect.midX, rect.midY)) : .tap(Point(rect.midX, rect.midY)), context)
        draw(s)
    }

    func testALampIsToggledOnTheStandInWithTheTokenFromItsFile() async throws {
        let s = try liveScreen(["light.desk_lamp", "sensor.office_temperature", "switch.printer_plug", "lock.front_door"])
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(reading(s, 0), KeyReading(lit: false, label: "Desk lamp"))
        XCTAssertEqual(reading(s, 1), KeyReading(lit: false, value: "21.4", label: "Office", unit: "°C"))
        XCTAssertEqual(reading(s, 2), KeyReading(lit: false, label: "Printer plug", note: "OFFLINE", dimmed: true))
        XCTAssertEqual(reading(s, 3)?.value, "LOCKED")
        // Every request carried the token the file holds, and named the project.
        XCTAssertEqual(stub.requests.count, 4)
        for request in stub.requests {
            XCTAssertEqual(request.headers["authorization"], "Bearer \(stub.token)")
            XCTAssertEqual(request.headers["user-agent"], "glance (+https://github.com/unxsist/glance)")
        }

        press(s, 0)
        await s.runtime.settle()
        XCTAssertEqual(stub.state("light.desk_lamp"), "on", "the lamp is on")
        XCTAssertEqual(reading(s, 0), KeyReading(lit: true, label: "Desk lamp", note: "71%"), "and the key shows it")
        let post = try XCTUnwrap(stub.requests.first { $0.method == "POST" })
        XCTAssertEqual(post.path, "/api/services/light/toggle")
        XCTAssertEqual(post.headers["content-type"], "application/json")
        XCTAssertEqual(try JSONValue.parse(post.body), ["entity_id": "light.desk_lamp"])

        press(s, 0)
        await s.runtime.settle()
        XCTAssertEqual(stub.state("light.desk_lamp"), "off")
        XCTAssertEqual(reading(s, 0)?.lit, false)

        // The lock: a tap leaves it, a hold opens it.
        press(s, 3)
        await s.runtime.settle()
        XCTAssertEqual(stub.state("lock.front_door"), "locked")
        press(s, 3, long: true)
        await s.runtime.settle()
        XCTAssertEqual(stub.state("lock.front_door"), "unlocked")
        XCTAssertEqual(reading(s, 3)?.value, "UNLOCKED")
        draw(s)
    }

    func testAWrongOrMissingTokenShowsOnTheKey() async throws {
        try FileManager.default.createDirectory(at: tokenFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "an-old-token\n".write(to: tokenFile, atomically: true, encoding: .utf8)
        let wrong = try liveScreen(["light.desk_lamp"], token: "${file:\(tokenFile.path)}")
        draw(wrong)
        await wrong.runtime.settle()
        XCTAssertEqual(reading(wrong, 0)?.error, "token?")
        XCTAssertEqual(reading(wrong, 0)?.dimmed, true)
        press(wrong, 0)
        await wrong.runtime.settle()
        XCTAssertEqual(stub.state("light.desk_lamp"), "off", "nothing happened in the home")

        // The file is gone: the same answer, not a crash and not a request without a token that works.
        let missing = try liveScreen(["light.desk_lamp"], token: "${file:\(dir.path)/no-such-file}")
        draw(missing)
        await missing.runtime.settle()
        XCTAssertEqual(reading(missing, 0)?.error, "token?")
    }

    func testAnInstanceThatStopsAnsweringLeavesTheStateDimmed() async throws {
        let s = try liveScreen(["sensor.office_temperature", "light.nowhere"])
        draw(s)
        await s.runtime.settle()
        XCTAssertEqual(reading(s, 0)?.value, "21.4")
        XCTAssertEqual(reading(s, 1), KeyReading(lit: false, error: "no entity", dimmed: true))

        // The stand-in closes its door a moment after it is told to.
        stub.stop()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, (try? HomeSetup.check(url: stub.url, token: stub.token, timeout: 2)) != nil { Thread.sleep(forTimeInterval: 0.05) }
        press(s, 0)  // a tap on a sensor looks again
        await s.runtime.settle()
        XCTAssertEqual(reading(s, 0), KeyReading(lit: false, value: "21.4", label: "Office", error: "no reply", unit: "°C", dimmed: true))
        draw(s)
    }

    // MARK: glancectl home, the real program

    private func glancectl(_ arguments: [String], input: String? = nil) throws -> (status: Int32, output: String) {
        #if os(Windows)
        let name = "glancectl.exe"
        #else
        let name = "glancectl"
        #endif
        let candidates = [
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent(name),
        ].compactMap { $0 }
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw XCTSkip("glancectl binary not found next to the test runner")
        }
        let p = Process()
        p.executableURL = binary
        p.arguments = arguments
        // A scratch configuration folder: the user's own is never read or written.
        #if os(Windows)
        // Windows starts a program only with its system variables, and the
        // Swift runtime is found through PATH: the runner's environment, with
        // every folder Glance or Foundation could use moved into the scratch
        // folder. deck.json and ha-token land in dir\Glance.
        var environment = ProcessInfo.processInfo.environment
        for key in ["GLANCE_CONFIG", "GLANCE_CONTROL_CONFIG", "XDG_CONFIG_HOME", "XDG_STATE_HOME"] { environment[key] = nil }
        let profile = dir.appendingPathComponent("profile")
        for folder in ["AppData/Local", "AppData/Roaming", "Temp"] {
            try FileManager.default.createDirectory(at: profile.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        environment["USERPROFILE"] = profile.path
        environment["HOME"] = profile.path
        environment["APPDATA"] = profile.appendingPathComponent("AppData/Roaming").path
        environment["LOCALAPPDATA"] = dir.path
        environment["TEMP"] = profile.appendingPathComponent("Temp").path
        environment["TMP"] = profile.appendingPathComponent("Temp").path
        p.environment = environment
        #else
        p.environment = ["XDG_CONFIG_HOME": dir.path, "XDG_STATE_HOME": dir.appendingPathComponent("state").path, "HOME": dir.path, "PATH": "/usr/bin:/bin"]
        #endif
        let stdin = Pipe(), output = Pipe()
        p.standardInput = stdin
        p.standardOutput = output
        p.standardError = output
        try p.run()
        if let input { stdin.fileHandleForWriting.write(Data(input.utf8)) }
        try stdin.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testGlancectlHomeConnectEntitiesAndAdd() throws {
        // Before anything: it says how to start.
        var r = try glancectl(["home"])
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.output.contains("glancectl home connect"), r.output)

        // The token is not an argument.
        r = try glancectl(["home", "connect", stub.url])
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.output.contains("never given as an argument"), r.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tokenFile.path))

        // A wrong token writes nothing.
        r = try glancectl(["home", "connect", stub.url, "--token-stdin"], input: "wrong-token\n")
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.output.contains("refused the token"), r.output)
        XCTAssertFalse(r.output.contains("wrong-token"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tokenFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: deckFile.path))

        r = try glancectl(["home", "connect", stub.url + "/", "--token-stdin"], input: stub.token + "\n")
        XCTAssertEqual(r.status, 0, r.output)
        XCTAssertTrue(r.output.contains("accepted the token"), r.output)
        XCTAssertFalse(r.output.contains(stub.token), "the token is never printed")
        XCTAssertEqual(mode(tokenFile), 0o600)
        XCTAssertEqual(try String(contentsOf: tokenFile, encoding: .utf8), stub.token + "\n")
        let connected = try String(contentsOf: deckFile, encoding: .utf8)
        XCTAssertFalse(connected.contains(stub.token))
        XCTAssertEqual(try DeckParser.parse(Data(connected.utf8)).home?.url, stub.url)

        r = try glancectl(["home", "entities", "light"])
        XCTAssertEqual(r.status, 0, r.output)
        XCTAssertTrue(r.output.contains("light.desk_lamp"), r.output)
        XCTAssertTrue(r.output.contains("Desk lamp"))
        XCTAssertTrue(r.output.contains("2 of 7 entities"), r.output)
        XCTAssertFalse(r.output.contains("sensor.office_temperature"))
        XCTAssertFalse(r.output.contains(stub.token))

        r = try glancectl(["home", "add", "light.desk_lamp", "scene.movie", "sensor.office_temperature"])
        XCTAssertEqual(r.status, 0, r.output)
        XCTAssertEqual(r.output.components(separatedBy: "added ").count - 1, 3, r.output)
        var doc = try DeckParser.parse(Data(contentsOf: deckFile))
        XCTAssertEqual(doc.warnings, [])
        XCTAssertEqual(doc.pages.last?.name, "Home")
        XCTAssertEqual(doc.pages.last?.keys.compactMap { $0?.entity?.id }, ["light.desk_lamp", "scene.movie", "sensor.office_temperature"])

        // The same entity again adds nothing; one the home does not have is said and not added.
        let before = try String(contentsOf: deckFile, encoding: .utf8)
        r = try glancectl(["home", "add", "light.desk_lamp"])
        XCTAssertEqual(r.status, 0, r.output)
        XCTAssertTrue(r.output.contains("already  light.desk_lamp"), r.output)
        XCTAssertEqual(try String(contentsOf: deckFile, encoding: .utf8), before)
        r = try glancectl(["home", "add", "light.nowhere", "light.ceiling"])
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.output.contains("unknown  light.nowhere"), r.output)
        XCTAssertTrue(r.output.contains("added    light.ceiling"), r.output)
        doc = try DeckParser.parse(Data(contentsOf: deckFile))
        XCTAssertEqual(doc.pages.last?.keys.compactMap { $0?.entity?.id }, ["light.desk_lamp", "scene.movie", "sensor.office_temperature", "light.ceiling"])

        r = try glancectl(["home", "status"])
        XCTAssertEqual(r.status, 0, r.output)
        XCTAssertTrue(r.output.contains(stub.url))
        XCTAssertTrue(r.output.contains("accepted"))
        XCTAssertTrue(r.output.contains("light.ceiling"))
        XCTAssertFalse(r.output.contains(stub.token))
        // Nothing the program sent or printed carried the token outside the header.
        for request in stub.requests {
            XCTAssertFalse(request.path.contains(stub.token))
            XCTAssertFalse(String(decoding: request.body, as: UTF8.self).contains(stub.token))
        }
    }
}
