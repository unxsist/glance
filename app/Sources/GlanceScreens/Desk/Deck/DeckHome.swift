import Foundation
import GlanceCore

// Home Assistant keys: `{ "entity": "light.desk_lamp" }` in deck.json is a
// key that shows the entity's state and does the obvious thing on a tap.
// It is the hand-written recipe (an `http` action and an `http` state, see
// docs/deck.md) made first-class: the same two requests of Home
// Assistant's REST API, with the address and the token named once at the
// top of the file.
//
//   GET  <url>/api/states/<entity_id>              the state, every 3 seconds while the key is visible
//   POST <url>/api/services/<domain>/<service>     the action, with {"entity_id": "..."}
//
// Both carry `Authorization: Bearer <token>`.

/// The `homeAssistant` object at the top of deck.json.
public struct HomeServer: Equatable, Sendable {
    /// `http://homeassistant.local:8123`, without a slash at the end.
    public var url: String
    /// Where the long-lived token is: `${file:~/.config/glance/ha-token}`.
    /// A reference, never the token; it is read when a request is sent.
    public var token: String

    public init(url: String, token: String) {
        self.url = url
        self.token = token
    }

    /// The token file a fresh setup uses, beside deck.json.
    public static let tokenFileName = "ha-token"

    /// Reads the object. Throws what is wrong with it, in words for the
    /// deck's problem list.
    static func parse(_ value: Any?) throws -> HomeServer {
        guard let o = value as? [String: Any] else { throw DeckParser.Problem("homeAssistant must be an object with \"url\" and \"token\"") }
        guard let raw = o["url"] as? String, let url = normalized(raw) else {
            throw DeckParser.Problem("homeAssistant needs \"url\", like http://homeassistant.local:8123")
        }
        guard let token = o["token"] as? String, !token.isEmpty else {
            throw DeckParser.Problem("homeAssistant needs \"token\": \"${file:~/.config/glance/ha-token}\"")
        }
        // A token written into the file would end up in backups, in what
        // an editor shows, and on the board's approval sheet.
        guard isReference(token) else {
            throw DeckParser.Problem("homeAssistant: keep the token in its own file and write \"token\": \"${file:~/.config/glance/ha-token}\"")
        }
        return HomeServer(url: url, token: token)
    }

    /// The whole value is one `${file:…}`, `${env:…}` or `${NAME}`.
    static func isReference(_ token: String) -> Bool {
        token.hasPrefix("${") && token.hasSuffix("}") && token.dropFirst(2).dropLast().allSatisfy { $0 != "{" && $0 != "}" && $0 != "$" } && token.count > 3
    }

    /// An http(s) address with a host, without a path's trailing slash; nil
    /// for anything else. `homeassistant.local:8123` gets `http://`.
    public static func normalized(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if !s.contains("://") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty, url.query == nil, url.fragment == nil, url.user == nil else { return nil }
        return s
    }
}

/// A service call a key makes.
public struct HomeCall: Equatable, Sendable {
    public var server: HomeServer
    public var entity: String
    /// `light.toggle`. Nil for a lock or an alarm: the service is the
    /// opposite of the state it is in when the key is held.
    public var service: String?
    /// Extra service data as JSON object text with sorted keys
    /// (`{"brightness":180}`), sent beside the entity id.
    public var data: String?

    public init(server: HomeServer, entity: String, service: String?, data: String? = nil) {
        self.server = server
        self.entity = entity
        self.service = service
        self.data = data
    }

    /// What it does, in the words of the approval sheet.
    var words: String {
        let kind = HomeKind(entity: entity)
        let what = service ?? kind.servicesByState.joined(separator: " or ")
        return "\(what) \(entity)" + (data.map { " \($0)" } ?? "")
    }
}

/// What kind of thing an entity is: the part of its id before the dot.
public enum HomeKind: Equatable, Sendable {
    /// On or off, and a tap toggles: light, switch, fan, input_boolean and their like.
    case toggle(String)
    /// Does something once: scene, script, button.
    case trigger(String)
    case cover
    case mediaPlayer
    case sensor
    case binarySensor
    case climate
    case lock
    case alarm
    case person
    /// Any other domain: its state as text, and no tap unless the key names a service.
    case other(String)

    static let toggles: [String: String] = [
        "light": "lamp", "switch": "plug", "fan": "fan", "input_boolean": "power", "siren": "bell", "humidifier": "drop",
        "automation": "settings", "remote": "tv",
    ]
    static let triggers: [String: (icon: String, service: String)] = [
        "scene": ("sparkle", "turn_on"), "script": ("launch", "turn_on"), "button": ("send", "press"), "input_button": ("send", "press"),
    ]

    public init(entity: String) {
        let domain = HomeKind.domain(entity)
        switch domain {
        case "cover": self = .cover
        case "media_player": self = .mediaPlayer
        case "sensor": self = .sensor
        case "binary_sensor": self = .binarySensor
        case "climate": self = .climate
        case "lock": self = .lock
        case "alarm_control_panel": self = .alarm
        case "person", "device_tracker": self = .person
        default:
            if HomeKind.toggles[domain] != nil { self = .toggle(domain) } else if HomeKind.triggers[domain] != nil { self = .trigger(domain) } else { self = .other(domain) }
        }
    }

    static func domain(_ entity: String) -> String { String(entity.prefix { $0 != "." }) }

    /// `light.desk_lamp`: lower-case letters, digits and underscores around one dot.
    static func isEntityID(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_")
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(allowed.contains) }
    }

    /// The icon of a key that names none.
    var icon: String? {
        switch self {
        case .toggle(let d): return HomeKind.toggles[d]
        case .trigger(let d): return HomeKind.triggers[d]?.icon
        case .cover: return "blinds"
        case .mediaPlayer: return "music"
        case .climate: return "thermostat"
        case .lock: return "lock"
        case .alarm: return "shield"
        case .person: return "home"
        case .sensor, .binarySensor, .other: return nil
        }
    }

    /// The service a tap calls, as `domain.service`; nil when a tap does nothing.
    func tapService(_ entity: String) -> String? {
        let domain = HomeKind.domain(entity)
        switch self {
        case .toggle: return "\(domain).toggle"
        case .trigger(let d): return HomeKind.triggers[d].map { "\(domain).\($0.service)" }
        case .cover: return "cover.toggle"
        case .mediaPlayer: return "media_player.media_play_pause"
        case .sensor, .binarySensor, .climate, .person, .other, .lock, .alarm: return nil
        }
    }

    /// A lock or an alarm does the opposite of its state: the two services.
    var servicesByState: [String] {
        switch self {
        case .lock: return ["lock.unlock", "lock.lock"]
        case .alarm: return ["alarm_control_panel.alarm_arm_away", "alarm_control_panel.alarm_disarm"]
        default: return []
        }
    }

    /// The service for a lock or alarm in `state`.
    func service(forState state: String) -> String? {
        switch self {
        case .lock: return state == "locked" || state == "locking" ? "lock.unlock" : "lock.lock"
        case .alarm: return state == "disarmed" ? "alarm_control_panel.alarm_arm_away" : "alarm_control_panel.alarm_disarm"
        default: return nil
        }
    }

    /// Acts on a long press only, unless the key says otherwise.
    var holdsByDefault: Bool {
        switch self {
        case .lock, .alarm: return true
        default: return false
        }
    }

    /// Its state is what the key shows, so an action ends in the new state
    /// and not in a tick.
    var showsState: Bool {
        if case .trigger = self { return false }
        return true
    }
}

/// The Home Assistant side of a key.
public struct DeckEntity: Equatable, Sendable {
    public var id: String
    public var server: HomeServer
    /// The key has its own `label`: the entity's name does not replace it.
    public var labelGiven: Bool
    /// The key has its own `icon`: the state does not change it.
    public var iconGiven: Bool

    public var kind: HomeKind { HomeKind(entity: id) }

    public init(id: String, server: HomeServer, labelGiven: Bool = false, iconGiven: Bool = false) {
        self.id = id
        self.server = server
        self.labelGiven = labelGiven
        self.iconGiven = iconGiven
    }
}

public enum HomeAssistant {
    /// How often a visible key asks for its state, and how soon after an
    /// action it asks again.
    public static let pollInterval: TimeInterval = 3
    public static let rereadDelay: TimeInterval = 0.3

    // MARK: Reading deck.json

    /// The `entity` field of a key and what goes with it (`service`, `data`).
    static func parse(_ value: Any, _ o: [String: Any], server: HomeServer?) throws -> (entity: DeckEntity, action: DeckAction?, state: DeckStateSpec) {
        guard let id = value as? String, HomeKind.isEntityID(id) else {
            throw DeckParser.Problem("entity needs an entity id like light.desk_lamp")
        }
        guard let server else {
            throw DeckParser.Problem("an entity key needs \"homeAssistant\" at the top of the file (glancectl home connect)")
        }
        let kind = HomeKind(entity: id)
        var data: String?
        if let raw = o["data"] {
            guard let object = raw as? [String: Any], JSONSerialization.isValidJSONObject(object), object["entity_id"] == nil,
                  let encoded = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
                throw DeckParser.Problem("data must be an object of service data (the entity id is added)")
            }
            if !object.isEmpty { data = String(decoding: encoded, as: UTF8.self) }
        }
        var service = kind.tapService(id)
        if let raw = o["service"] {
            // `turn_on` means the entity's own domain; `light.turn_on` names it.
            guard let name = raw as? String, let full = fullService(name, entity: id) else {
                throw DeckParser.Problem("service is a name like turn_on or light.turn_on")
            }
            service = full
        }
        var action: DeckAction?
        if service != nil || !kind.servicesByState.isEmpty {
            action = .entity(HomeCall(server: server, entity: id, service: service, data: data))
        } else if data != nil {
            throw DeckParser.Problem("data needs a \"service\": a tap on a \(HomeKind.domain(id)) does nothing by itself")
        }
        let entity = DeckEntity(id: id, server: server, labelGiven: !((o["label"] as? String) ?? "").isEmpty, iconGiven: o["icon"] is String)
        let state = DeckStateSpec(source: .entity(entity), interval: pollInterval, timeout: 5)
        return (entity, action, state)
    }

    static func fullService(_ name: String, entity: String) -> String? {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_")
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(allowed.contains) }) else { return nil }
        return parts.count == 2 ? name : "\(HomeKind.domain(entity)).\(name)"
    }

    /// `desk_lamp` as `Desk lamp`: the label until the entity's own name is known.
    static func defaultLabel(_ entity: String) -> String {
        let name = entity.drop { $0 != "." }.dropFirst().replacingOccurrences(of: "_", with: " ")
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    // MARK: Requests

    /// Names the project to the instance, as every request Glance makes.
    static let userAgent = "glance (+https://github.com/unxsist/glance)"

    static func headers(_ server: HomeServer) -> [String: String] {
        ["Authorization": "Bearer \(server.token)", "User-Agent": userAgent]
    }

    static func stateRequest(_ server: HomeServer, _ entity: String) -> DeckHTTP {
        DeckHTTP(url: "\(server.url)/api/states/\(entity)", method: "GET", headers: headers(server))
    }

    /// `service` is `domain.service`.
    static func callRequest(_ call: HomeCall, service: String) -> DeckHTTP {
        let path = service.replacingOccurrences(of: ".", with: "/")
        var body: [String: Any] = [:]
        if let data = call.data, let o = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] { body = o }
        body["entity_id"] = call.entity
        let text = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return DeckHTTP(url: "\(call.server.url)/api/services/\(path)", method: "POST", headers: headers(call.server), body: text, json: true)
    }

    // MARK: From an answer to a key

    /// What a key shows for the answer to its state request. A request
    /// that failed keeps what the key showed (`previous`), dimmed, with a
    /// word for why.
    static func reading(_ entity: DeckEntity, status: Int?, body: String, error: String?, previous: KeyReading?) -> KeyReading {
        func kept(_ why: String) -> KeyReading {
            var r = previous ?? KeyReading(lit: false)
            r.dimmed = true
            r.error = why
            return r
        }
        if error != nil { return kept("no reply") }
        guard let status else { return kept("no reply") }
        switch status {
        case 200..<300: break
        // The instance answers, and says the token is not one of its own.
        case 401, 403: return KeyReading(lit: false, label: previous?.label, error: "token?", dimmed: true)
        case 404: return KeyReading(lit: false, error: "no entity", dimmed: true)
        default: return kept("HTTP \(status)")
        }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any], let state = o["state"] as? String else {
            return kept("odd reply")
        }
        return reading(entity, state: state, attributes: (o["attributes"] as? [String: Any]) ?? [:])
    }

    /// What a key shows for an entity in `state`. Pure.
    static func reading(_ entity: DeckEntity, state: String, attributes a: [String: Any]) -> KeyReading {
        var r = KeyReading(lit: false)
        if !entity.labelGiven, let name = a["friendly_name"] as? String, !name.isEmpty { r.label = name }
        let deviceClass = (a["device_class"] as? String) ?? ""
        let kind = entity.kind
        let gone = state == "unavailable"
        let unknown = state == "unknown" || state.isEmpty
        func icon(_ name: String) { if !entity.iconGiven { r.icon = name } }

        switch kind {
        case .toggle(let domain):
            r.lit = state == "on"
            // A dimmable lamp says how bright, a fan how fast.
            if r.lit, domain == "light", let b = number(a["brightness"]), b < 254.5 { r.note = "\(max(1, Int((b / 255 * 100).rounded())))%" }
            if r.lit, domain == "fan", let p = number(a["percentage"]), p < 99.5 { r.note = "\(Int(p.rounded()))%" }
        case .trigger(let domain):
            // A scene's state is the time it was last used; a script is on while it runs.
            r.lit = domain == "script" && state == "on"
        case .cover:
            if ["garage", "gate", "door"].contains(deviceClass) { icon("garage") }
            r.lit = !gone && !unknown && state != "closed"
            if let p = number(a["current_position"]), p > 0.5, p < 99.5, state == "open" { r.value = "\(Int(p.rounded()))%" } else { r.value = words(state) }
        case .mediaPlayer:
            if deviceClass == "tv" { icon("tv") }
            r.lit = state == "playing"
            if !gone && !unknown { r.note = words(state) }
        case .sensor:
            let (value, unit) = measurement(state, unit: a["unit_of_measurement"] as? String, deviceClass: deviceClass)
            r.value = value
            r.unit = unit
        case .binarySensor:
            let on = state == "on"
            r.lit = on
            let (onWord, offWord, name, alarming) = binaryWords(deviceClass)
            r.value = on ? onWord : offWord
            if let name { icon(name) }
            if on && alarming { r.tone = .warn }
        case .climate:
            if let now = number(a["current_temperature"]) { r.value = degrees(now) } else { r.value = words(state) }
            if state != "off", let target = number(a["temperature"]) { r.note = "SET \(decimal(target))" }
            if let action = a["hvac_action"] as? String { r.lit = action == "heating" || action == "cooling" } else { r.lit = !gone && !unknown && state != "off" }
        case .lock:
            let open = state == "unlocked" || state == "open" || state == "unlocking" || state == "opening"
            r.lit = open || state == "jammed"
            r.value = words(state)
            if open { icon("unlock") }
            if state == "jammed" { r.tone = .danger }
        case .alarm:
            r.lit = !gone && !unknown && state != "disarmed"
            r.value = state.hasPrefix("armed_") ? words(String(state.dropFirst(6))) : words(state)
            if state == "triggered" { r.tone = .danger }
        case .person:
            r.lit = state == "home"
            r.value = state == "not_home" ? "AWAY" : words(state)
        case .other:
            let (value, unit) = measurement(state, unit: a["unit_of_measurement"] as? String, deviceClass: deviceClass)
            r.value = value
            r.unit = unit
            r.lit = state == "on"
        }

        if gone {
            // Home Assistant cannot reach the device.
            r.lit = false
            r.dimmed = true
            r.tone = nil
            r.unit = nil
            if r.value != nil { r.value = "--" } else { r.note = "OFFLINE" }
        } else if unknown, r.value != nil {
            r.value = "--"
            r.unit = nil
        }
        return r
    }

    /// `armed_home` as `ARMED HOME`.
    static func words(_ state: String) -> String {
        String(state.replacingOccurrences(of: "_", with: " ").uppercased().prefix(14))
    }

    static func number(_ value: Any?) -> Double? {
        switch value {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    /// A sensor's state and unit as they fit a key: `21.4` and `°C`.
    static func measurement(_ state: String, unit: String?, deviceClass: String) -> (value: String, unit: String?) {
        if deviceClass == "timestamp", let date = timestamp(state) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "d MMM"
            return (f.string(from: date).uppercased(), nil)
        }
        guard let n = Double(state), n.isFinite else { return (words(state), nil) }
        return (decimal(n, given: state), unit.flatMap(plain))
    }

    /// A number without digits nobody reads on a key: at most two
    /// decimals as given, one from 100 up, none from 1000.
    static func decimal(_ n: Double, given: String? = nil) -> String {
        let magnitude = abs(n)
        var givenDecimals = 1
        if let given { givenDecimals = given.firstIndex(of: ".").map { given.distance(from: $0, to: given.endIndex) - 1 } ?? 0 }
        let places = magnitude >= 1000 ? 0 : (magnitude >= 100 ? min(givenDecimals, 1) : min(givenDecimals, 2))
        let text = String(format: "%.\(places)f", n)
        return text == "-0" ? "0" : text
    }

    static func degrees(_ n: Double) -> String { decimal(n) + "°" }

    /// Units in letters the key's fonts have.
    static func plain(_ unit: String) -> String? {
        let u = unit.replacingOccurrences(of: "µ", with: "u").replacingOccurrences(of: "μ", with: "u")
            .replacingOccurrences(of: "³", with: "3").replacingOccurrences(of: "²", with: "2")
        return u.isEmpty ? nil : String(u.prefix(6))
    }

    static func timestamp(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text)
    }

    /// The words, icon and whether "on" is bad news, for a binary sensor of a device class.
    static func binaryWords(_ deviceClass: String) -> (on: String, off: String, icon: String?, alarming: Bool) {
        switch deviceClass {
        case "door", "garage_door", "window", "opening": return ("OPEN", "CLOSED", "door", false)
        case "motion", "occupancy", "presence", "moving": return (deviceClass == "motion" || deviceClass == "moving" ? "MOTION" : "PRESENT", "CLEAR", "motion", false)
        case "moisture": return ("WET", "DRY", "drop", true)
        case "lock": return ("UNLOCKED", "LOCKED", "lock", false)
        case "battery": return ("LOW", "OK", "battery", true)
        case "connectivity": return ("ONLINE", "OFFLINE", "network", false)
        case "problem", "safety", "smoke", "gas", "carbon_monoxide", "tamper", "heat", "cold": return ("ALERT", "OK", nil, true)
        case "update": return ("UPDATE", "CURRENT", nil, false)
        default: return ("ON", "OFF", nil, false)
        }
    }
}
