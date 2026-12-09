import Foundation
import GlanceControl
import GlanceCore

/// Settings of one board, kept by the board's unique id (the ESP32 MAC from
/// INFO, as 12 hex digits) so they survive unplugging, replugging and a
/// different USB socket.
public struct BoardSettings: Equatable, Sendable {
    /// Shown in UIs and accepted by the control API. Nil: a generated name.
    public var name: String?
    /// Page ids in order. Nil follows `GlanceConfig.defaultPages`, so a board
    /// nobody customised picks up new default pages.
    public var pages: [String]?
    /// Widget pages not to append automatically (widgets not listed in
    /// `pages` are added at the end unless hidden here).
    public var hiddenPages: [String] = []
    /// Theme name (`neon`, `amber`, `matrix`). Nil: the global theme.
    public var theme: String?
    /// 0...1. 0 turns the backlight off.
    public var brightness: Double = 1
    /// Picture turned 180 degrees. Nil leaves the board's stored setting.
    public var flipped: Bool?
    /// Follow the board's light sensor.
    public var autoDim = false
    /// Dim to `GlanceConfig.night.level` during the night hours.
    public var nightDim = false
    /// The board's LED as a "needs you" light: dim amber while something
    /// waits, red for ten seconds after a run failed, off otherwise.
    public var attentionLED = false
    /// Dim while the computer's screen is locked or its session is idle
    /// (`GlanceConfig.away`). A waiting request lights the board all the same.
    public var awayDim = false
    /// Fields this version does not know, kept so saving does not drop them.
    public var extra: [String: JSONValue] = [:]

    public init(name: String? = nil, pages: [String]? = nil) {
        self.name = name
        self.pages = pages
    }
}

/// The control server (HTTP API and MCP backend for agents).
public struct ControlSettings: Equatable, Sendable {
    public var enabled = true
    public var port: UInt16 = ControlConfig.defaultPort
    /// Listen on all interfaces instead of 127.0.0.1. The token still guards it.
    public var lan = false
    public init() {}
}

/// When "night" is, for boards with `nightDim`.
public struct NightSettings: Equatable, Sendable {
    /// Minutes after local midnight.
    public var start = 22 * 60
    public var end = 7 * 60
    /// Brightness factor at night, 0...1.
    public var level = 0.25
    public init() {}

    /// Whether `minute` (after local midnight) falls in the night window,
    /// which may wrap past midnight.
    public func contains(minute: Int) -> Bool {
        if start == end { return false }
        return start < end ? (minute >= start && minute < end) : (minute >= start || minute < end)
    }
}

/// Sounds from the computer when an agent needs you or is done. Both are
/// off unless turned on; nothing sounds during the night hours.
public struct ChimeSettings: Equatable, Sendable {
    /// A request, a question, or a wait in the agent's own UI opened.
    public var needsYou = false
    /// A run finished well.
    public var done = false
    public init() {}
}

/// What a board with `awayDim` does while nobody is at the computer.
public struct AwaySettings: Equatable, Sendable {
    public enum Locked: String, Sendable {
        /// The night level.
        case dim
        /// Backlight off.
        case off
    }

    /// While the screen is locked. An idle session always dims to the
    /// night level.
    public var locked = Locked.dim
    public init() {}
}

/// How raw light-sensor readings map to ambient light. The CYD's LDR reads
/// higher when it is darker.
public struct LightSensorSettings: Equatable, Sendable {
    /// Raw reading (0...4095) in a dark room.
    public var dark = 1500
    /// Raw reading in bright light.
    public var bright = 50
    /// Lowest brightness factor auto-dimming goes down to.
    public var minimum = 0.15
    public init() {}

    /// Ambient light 0 (dark) ... 1 (bright) for a raw reading.
    public func ambient(raw: Int) -> Double {
        guard dark != bright else { return 1 }
        let t = Double(raw - dark) / Double(bright - dark)
        return max(0, min(1, t))
    }
}

/// Plan limits for the limits page (`docs/agents.md`).
public struct LimitsSettings: Equatable, Sendable {
    /// Ask Codex for its limits (`codex app-server`) every five minutes
    /// while a Codex session is open.
    public var codex = true
    public init() {}
}

/// Everything Glance keeps between runs, in one JSON file (default
/// `~/.config/glance/config.json`). Reading is tolerant: missing fields take
/// defaults, wrong types are ignored, and unknown fields are kept and written
/// back unchanged. See docs/runtime.md.
public struct GlanceConfig: Equatable, Sendable {
    public static let currentVersion = 1

    /// Global theme name.
    public var theme = "neon"
    /// Pages for boards without their own list. Nil: `ScreenCatalog.defaultPageIDs`.
    public var defaultPages: [String]?
    /// Per-board settings by unique id.
    public var boards: [String: BoardSettings] = [:]
    /// Ids of virtual boards to recreate at start, in order.
    public var virtualBoards: [String] = []
    public var control = ControlSettings()
    /// Folder whose scripts become `widget:<name>` pages. Nil: `~/.config/glance/widgets`.
    public var widgetFolder: String?
    /// Folder of images and GIFs for the media page.
    public var mediaFolder: String?
    /// Preferred JavaScript runtime for widgets (`bun`, `deno`, `node`). Nil: the first installed.
    public var widgetRuntime: String?
    public var night = NightSettings()
    public var away = AwaySettings()
    public var chime = ChimeSettings()
    public var lightSensor = LightSensorSettings()
    /// How frames travel to serial boards (JPEG, a faster line).
    public var link = LinkSettings()
    public var limits = LimitsSettings()
    /// Top-level fields this version does not know.
    public var extra: [String: JSONValue] = [:]

    public init() {}

    /// `$GLANCE_CONFIG`, else `$XDG_CONFIG_HOME/glance/config.json`, else `~/.config/glance/config.json`.
    public static var defaultURL: URL {
        let env = ProcessInfo.processInfo.environment
        if let p = env["GLANCE_CONFIG"], !p.isEmpty { return URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }
        return configDirectory.appendingPathComponent("config.json")
    }

    /// `$XDG_CONFIG_HOME/glance`, else `~/.config/glance`; on Windows
    /// `%LOCALAPPDATA%\\Glance`.
    public static var configDirectory: URL {
        #if os(Windows)
        return WindowsFolders.config()
        #else
        if let x = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !x.isEmpty {
            return URL(fileURLWithPath: x).appendingPathComponent("glance")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/glance")
        #endif
    }

    public static var defaultWidgetFolder: URL { configDirectory.appendingPathComponent("widgets") }

    /// The widget folder with `~` expanded.
    public var widgetFolderURL: URL {
        widgetFolder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? GlanceConfig.defaultWidgetFolder
    }

    public var mediaFolderURL: URL? {
        mediaFolder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    }

    /// The theme for a name, falling back to Neon.
    public static func theme(named name: String?) -> Theme {
        guard let name else { return .neon }
        return Theme.all.first { $0.name.lowercased() == name.lowercased() } ?? .neon
    }

    // MARK: Reading

    /// Reads a config file. A missing file gives the defaults; a file that is
    /// not JSON throws `ConfigError.malformed`.
    public static func load(from url: URL) throws -> GlanceConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return GlanceConfig() }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw ConfigError.unreadable(url.path, "\(error)") }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return GlanceConfig() }
        do {
            return GlanceConfig(json: try JSONValue.parse(data))
        } catch {
            throw ConfigError.malformed(url.path, "\(error)")
        }
    }

    /// Builds a config from JSON, ignoring what does not fit.
    public init(json: JSONValue) {
        guard var o = json.object else { return }
        func take(_ key: String) -> JSONValue? { o.removeValue(forKey: key) }
        _ = take("version")
        if let s = take("theme")?.string { theme = s }
        if let a = take("defaultPages")?.array { defaultPages = a.compactMap(\.string) }
        if let b = take("boards")?.object {
            for (id, value) in b { boards[id] = BoardSettings(json: value) }
        }
        if let v = take("virtualBoards")?.array {
            // Strings, or objects with an id (and a name, folded into the board's settings).
            for item in v {
                if let id = item.string ?? item["id"]?.string, !id.isEmpty, !virtualBoards.contains(id) {
                    virtualBoards.append(id)
                    if let name = item["name"]?.string, boards[id]?.name == nil {
                        boards[id, default: BoardSettings()].name = name
                    }
                }
            }
        }
        if let c = take("control") {
            if let e = c["enabled"]?.bool { control.enabled = e }
            if let p = c["port"]?.int, p > 0, p < 65536 { control.port = UInt16(p) }
            if let l = c["lan"]?.bool { control.lan = l }
        }
        if let w = take("widgetFolder")?.string, !w.isEmpty { widgetFolder = w }
        if let m = take("mediaFolder")?.string, !m.isEmpty { mediaFolder = m }
        if let r = take("widgetRuntime")?.string, !r.isEmpty { widgetRuntime = r }
        if let n = take("night") {
            if let s = n["start"]?.string.flatMap(GlanceConfig.parseClock) { night.start = s }
            if let e = n["end"]?.string.flatMap(GlanceConfig.parseClock) { night.end = e }
            if let l = n["level"]?.double { night.level = max(0, min(1, l)) }
        }
        if let l = take("link") { link = LinkSettings(json: l) }
        if let l = take("limits"), let codex = l["codex"]?.bool { limits.codex = codex }
        if let c = take("chime") {
            if let n = c["needsYou"]?.bool { chime.needsYou = n }
            if let d = c["done"]?.bool { chime.done = d }
        }
        if let a = take("away"), let locked = a["locked"]?.string.flatMap(AwaySettings.Locked.init(rawValue:)) { away.locked = locked }
        if let l = take("lightSensor") {
            if let d = l["dark"]?.int { lightSensor.dark = d }
            if let b = l["bright"]?.int { lightSensor.bright = b }
            if let m = l["minimum"]?.double { lightSensor.minimum = max(0, min(1, m)) }
        }
        extra = o
    }

    /// "22:30" -> 1350.
    static func parseClock(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    static func clockString(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    // MARK: Writing

    public var json: JSONValue {
        var o = extra
        o["version"] = JSONValue(GlanceConfig.currentVersion)
        o["theme"] = .string(theme)
        if let d = defaultPages { o["defaultPages"] = .array(d.map { .string($0) }) }
        o["boards"] = .object(boards.mapValues(\.json))
        o["virtualBoards"] = .array(virtualBoards.map { .string($0) })
        o["control"] = .object(["enabled": .bool(control.enabled), "port": JSONValue(Int(control.port)), "lan": .bool(control.lan)])
        if let w = widgetFolder { o["widgetFolder"] = .string(w) }
        if let m = mediaFolder { o["mediaFolder"] = .string(m) }
        if let r = widgetRuntime { o["widgetRuntime"] = .string(r) }
        o["night"] = .object([
            "start": .string(GlanceConfig.clockString(night.start)), "end": .string(GlanceConfig.clockString(night.end)),
            "level": .number(night.level),
        ])
        o["lightSensor"] = .object(["dark": JSONValue(lightSensor.dark), "bright": JSONValue(lightSensor.bright), "minimum": .number(lightSensor.minimum)])
        if link != LinkSettings() { o["link"] = link.json }
        if limits != LimitsSettings() { o["limits"] = .object(["codex": .bool(limits.codex)]) }
        if chime != ChimeSettings() { o["chime"] = .object(["needsYou": .bool(chime.needsYou), "done": .bool(chime.done)]) }
        if away != AwaySettings() { o["away"] = .object(["locked": .string(away.locked.rawValue)]) }
        return .object(o)
    }

    /// Writes the file atomically (temporary file, then rename), creating
    /// the folder if needed.
    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = PrettyJSON.format(json) + "\n"
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}

extension BoardSettings {
    init(json: JSONValue) {
        guard var o = json.object else { return }
        func take(_ key: String) -> JSONValue? { o.removeValue(forKey: key) }
        if let n = take("name")?.string, !n.isEmpty { name = n }
        if let p = take("pages")?.array { pages = p.compactMap(\.string) }
        if let h = take("hiddenPages")?.array { hiddenPages = h.compactMap(\.string) }
        if let t = take("theme")?.string, !t.isEmpty { theme = t }
        if let b = take("brightness")?.double { brightness = max(0, min(1, b)) }
        if let f = take("flipped")?.bool { flipped = f }
        if let a = take("autoDim")?.bool { autoDim = a }
        if let n = take("nightDim")?.bool { nightDim = n }
        if let l = take("attentionLED")?.bool { attentionLED = l }
        if let a = take("awayDim")?.bool { awayDim = a }
        extra = o
    }

    var json: JSONValue {
        var o = extra
        if let name { o["name"] = .string(name) }
        if let pages { o["pages"] = .array(pages.map { .string($0) }) }
        if !hiddenPages.isEmpty { o["hiddenPages"] = .array(hiddenPages.map { .string($0) }) }
        if let theme { o["theme"] = .string(theme) }
        o["brightness"] = .number(brightness)
        if let flipped { o["flipped"] = .bool(flipped) }
        o["autoDim"] = .bool(autoDim)
        o["nightDim"] = .bool(nightDim)
        if attentionLED { o["attentionLED"] = .bool(true) }
        if awayDim { o["awayDim"] = .bool(true) }
        return .object(o)
    }
}

public enum ConfigError: Error, CustomStringConvertible {
    case unreadable(String, String)
    case malformed(String, String)

    public var description: String {
        switch self {
        case .unreadable(let path, let why): return "cannot read \(path): \(why)"
        case .malformed(let path, let why): return "\(path) is not valid JSON: \(why)"
        }
    }
}

/// Indented JSON with sorted keys, for files people edit by hand.
enum PrettyJSON {
    static func format(_ value: JSONValue, indent: String = "") -> String {
        let inner = indent + "  "
        switch value {
        case .array(let a):
            if a.isEmpty { return "[]" }
            if a.allSatisfy({ $0.array == nil && $0.object == nil }) {
                let flat = "[" + a.map { $0.serialized() }.joined(separator: ", ") + "]"
                if flat.count + indent.count < 100 { return flat }
            }
            return "[\n" + a.map { inner + format($0, indent: inner) }.joined(separator: ",\n") + "\n" + indent + "]"
        case .object(let o):
            if o.isEmpty { return "{}" }
            let body = o.keys.sorted().map { key in
                inner + JSONValue.string(key).serialized() + ": " + format(o[key]!, indent: inner)
            }
            return "{\n" + body.joined(separator: ",\n") + "\n" + indent + "}"
        default:
            return value.serialized()
        }
    }
}
