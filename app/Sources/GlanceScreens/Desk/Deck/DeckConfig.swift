import Foundation
import GlanceCore

/// An HTTP request a key sends (or polls for its state).
public struct DeckHTTP: Equatable, Sendable {
    public var url: String
    public var method: String
    public var headers: [String: String]
    /// Sent as-is; a JSON object in the file is encoded and sent as JSON.
    public var body: String?
    public var json: Bool

    public init(url: String, method: String? = nil, headers: [String: String] = [:], body: String? = nil, json: Bool = false) {
        self.url = url
        self.method = (method ?? (body == nil ? "GET" : "POST")).uppercased()
        self.headers = headers
        self.body = body
        self.json = json
    }
}

/// What a key does when pressed.
public indirect enum DeckAction: Equatable, Sendable {
    /// A shell command (`/bin/sh -c`).
    case run(String, cwd: String?, timeout: TimeInterval?)
    /// A URL, file or folder in its default app.
    case open(String)
    /// An application by name (`terminal`, `browser`, `Spotify`, `firefox`).
    case app(String)
    /// A key chord to the focused window, e.g. `ctrl+shift+m`.
    case keys(KeyChord)
    /// Text typed into the focused window.
    case text(String)
    /// A media or volume key.
    case media(MediaKey)
    case http(DeckHTTP, timeout: TimeInterval?)
    /// Shows a Glance page on this board, or on the board with this name or id.
    case page(String, board: String?)
    /// Shows another page of this deck (by name or 1-based number).
    case deck(String)
    /// Starts an agent from a preset in presets.json.
    case launch(String)
    /// Several actions in order; stops at the first failure.
    case steps([DeckAction], delay: TimeInterval)
    /// A Home Assistant service call (an `entity` key, see DeckHome.swift).
    case entity(HomeCall)

    /// Runs code, reaches the network or types into other apps: a key from
    /// the deck file with such an action must be approved once on the board
    /// before it runs (see `DeckApprovals`).
    public var needsApproval: Bool {
        switch self {
        case .run, .http, .app, .keys, .text, .entity: return true
        case .open(let target):
            let lower = target.lowercased()
            return !(lower.hasPrefix("https://") || lower.hasPrefix("http://"))
        case .steps(let steps, _): return steps.contains { $0.needsApproval }
        case .media, .page, .deck, .launch: return false
        }
    }

    /// Asks every time, unless the key says `"confirm": false`.
    var confirmsByDefault: Bool {
        switch self {
        case .launch: return true
        case .steps(let steps, _): return steps.contains { $0.confirmsByDefault }
        default: return false
        }
    }

    /// Exactly what the action does, for the approval sheet and as the
    /// approval's identity: any change to it asks again.
    public var summary: String {
        switch self {
        case .run(let script, let cwd, let timeout):
            var s = "run: \(script)"
            if let cwd { s += "\nin: \(cwd)" }
            if let timeout { s += "\ntimeout: \(Int(timeout))s" }
            return s
        case .open(let target): return "open: \(target)"
        case .app(let name): return "app: \(name)"
        case .keys(let chord): return "keys: \(chord)"
        case .text(let text): return "type: \(text)"
        case .media(let key): return "media: \(key.rawValue)"
        case .http(let h, let timeout):
            var s = "\(h.method) \(h.url)"
            for (k, v) in h.headers.sorted(by: { $0.key < $1.key }) { s += "\n\(k): \(v)" }
            if let body = h.body { s += "\n\(body)" }
            if let timeout { s += "\ntimeout: \(Int(timeout))s" }
            return s
        case .page(let page, let board): return "page: \(page)" + (board.map { " on \($0)" } ?? "")
        case .deck(let page): return "deck page: \(page)"
        case .launch(let preset): return "launch agent: \(preset)"
        case .steps(let steps, let delay):
            return steps.map(\.summary).joined(separator: "\n") + (delay > 0 ? "\n(\(delay)s apart)" : "")
        case .entity(let call):
            return "home assistant: \(call.words)\nat: \(call.server.url)\ntoken: \(call.server.token)"
        }
    }

    /// One short word for the key cap's corner, e.g. `RUN`, `HTTP`.
    var kindLabel: String {
        switch self {
        case .run: return "run"
        case .open: return "open"
        case .app: return "app"
        case .keys: return "keys"
        case .text: return "type"
        case .media: return "media"
        case .http: return "http"
        case .page: return "page"
        case .deck: return "deck"
        case .launch: return "agent"
        case .steps: return "macro"
        case .entity: return "home"
        }
    }
}

/// Where a key's state comes from.
public enum DeckStateSource: Equatable, Sendable {
    case run(String, cwd: String?)
    case http(DeckHTTP)
    case probe(DeskProbe)
    /// A Home Assistant entity's state (an `entity` key).
    case entity(DeckEntity)
}

/// A key's live state: polled while its page is visible, every `interval`
/// seconds and right after any key on the page is pressed.
public struct DeckStateSpec: Equatable, Sendable {
    public var source: DeckStateSource
    public var interval: TimeInterval
    public var timeout: TimeInterval
    /// Case-insensitive regular expression searched in the output: lit when
    /// it matches. Without it, lit means exit 0 (or HTTP 2xx).
    public var on: String?
    /// A dotted path into JSON output (`state`, `attributes.brightness`)
    /// whose value is used as the output.
    public var field: String?
    /// Show the output's first line on the key as its value.
    public var show: Bool

    public init(source: DeckStateSource, interval: TimeInterval = 10, timeout: TimeInterval = 5, on: String? = nil, field: String? = nil, show: Bool = false) {
        self.source = source
        self.interval = interval
        self.timeout = timeout
        self.on = on
        self.field = field
        self.show = show
    }

    var summary: String {
        switch source {
        case .run(let script, let cwd): return "state: \(script)" + (cwd.map { " (in \($0))" } ?? "")
        case .http(let h): return "state: \(h.method) \(h.url)" + h.headers.sorted { $0.key < $1.key }.map { "\n\($0.key): \($0.value)" }.joined()
        case .probe(let p): return "state: \(p.rawValue)"
        case .entity(let e): return "state: home assistant \(e.id)\nat: \(e.server.url)\ntoken: \(e.server.token)"
        }
    }

    var needsApproval: Bool {
        if case .probe = source { return false }
        return true
    }
}

/// When a key asks before it acts.
public enum DeckConfirm: Equatable, Sendable {
    /// Fires on tap.
    case none
    /// A sheet asks every time.
    case sheet
    /// Fires on a long press; a tap only says so.
    case hold
}

/// One key on the deck.
public struct DeckKey: Equatable, Sendable {
    public var label: String
    public var icon: String?
    /// The icon while the key is lit (`mic-off` on a lit mute key).
    public var iconLit: String?
    public var tone: HUD.Tone
    public var action: DeckAction?
    /// What a long press does instead.
    public var hold: DeckAction?
    public var state: DeckStateSpec?
    public var confirm: DeckConfirm
    /// Why the key could not be read; it is drawn as a broken key.
    public var problem: String?
    /// The Home Assistant entity of an `entity` key: its action and state
    /// are made from it.
    public var entity: DeckEntity?

    public init(
        label: String, icon: String? = nil, iconLit: String? = nil, tone: HUD.Tone = .accent, action: DeckAction? = nil,
        hold: DeckAction? = nil, state: DeckStateSpec? = nil, confirm: DeckConfirm? = nil, problem: String? = nil, entity: DeckEntity? = nil
    ) {
        self.label = label
        self.icon = icon
        self.iconLit = iconLit
        self.tone = tone
        self.action = action
        self.hold = hold
        self.state = state
        self.confirm = confirm ?? ((action?.confirmsByDefault ?? false) ? .sheet : .none)
        self.problem = problem
        self.entity = entity
    }

    /// Whether running this key's commands needs the user's one-time approval.
    public var needsApproval: Bool {
        (action?.needsApproval ?? false) || (hold?.needsApproval ?? false) || (state?.needsApproval ?? false)
    }

    /// Everything the key can do, as the approval sheet shows it and as the
    /// approval is remembered: changing any of it asks again.
    public var fingerprint: String {
        var lines = ["key: \(label)"]
        if let entity {
            // Where the token goes, which file it comes from, what a press
            // does and what is read: a change to any of them asks again.
            lines.append("home assistant: \(entity.server.url)")
            lines.append("token: \(entity.server.token)")
            if case .entity(let call)? = action { lines.append("\(confirm == .hold ? "hold" : "tap"): \(call.words)") }
            if let hold { lines.append("hold: " + hold.summary) }
            lines.append("reads: \(entity.id)")
            return lines.joined(separator: "\n")
        }
        if let action { lines.append(action.summary) }
        if let hold { lines.append("hold: " + hold.summary) }
        if let state { lines.append(state.summary) }
        return lines.joined(separator: "\n")
    }
}

/// A page of keys.
public struct DeckPage: Equatable, Sendable {
    public var name: String
    public var columns: Int
    public var rows: Int
    /// Slots in reading order; nil leaves a gap.
    public var keys: [DeckKey?]

    public init(name: String, columns: Int = 4, rows: Int = 3, keys: [DeckKey?]) {
        self.name = name
        self.columns = columns
        self.rows = rows
        self.keys = keys
    }
}

/// A parsed deck file.
public struct DeckDocument: Equatable, Sendable {
    public var pages: [DeckPage]
    /// Problems with single keys or values (the rest of the deck still works).
    public var warnings: [String]
    /// The file's `homeAssistant` object: where `entity` keys ask.
    public var home: HomeServer?

    public init(pages: [DeckPage], warnings: [String] = [], home: HomeServer? = nil) {
        self.pages = pages
        self.warnings = warnings
        self.home = home
    }
}

/// Reads `deck.json`. Tolerant like the other Glance files: unknown keys
/// are ignored, a bad key becomes a broken key with its reason, and only
/// a file that is not JSON at all fails as a whole.
public enum DeckParser {
    public static let defaultColumns = 4
    public static let defaultRows = 3
    static let columnRange = 1...5
    static let rowRange = 1...4

    public struct ParseError: Error, Equatable, CustomStringConvertible {
        public var description: String
    }

    public static func parse(_ data: Data) throws -> DeckDocument {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw ParseError(description: describe(error, in: data))
        }
        var warnings: [String] = []
        var columns = defaultColumns, rows = defaultRows
        var pageObjects: [(name: String?, object: [String: Any])] = []
        var home: HomeServer?
        switch json {
        case let top as [String: Any]:
            if let section = top["homeAssistant"] {
                do { home = try HomeServer.parse(section) } catch { warnings.append("\(error)") }
            }
            columns = gridValue(top["columns"], columnRange, defaultColumns, "columns", &warnings)
            rows = gridValue(top["rows"], rowRange, defaultRows, "rows", &warnings)
            if let pages = top["pages"] as? [Any] {
                for (i, p) in pages.enumerated() {
                    if let o = p as? [String: Any] {
                        pageObjects.append((o["name"] as? String, o))
                    } else {
                        warnings.append("page \(i + 1) is not an object")
                    }
                }
            } else if let keys = top["keys"] as? [Any] {
                pageObjects.append((nil, ["keys": keys]))
            } else {
                throw ParseError(description: "needs \"pages\" or \"keys\"")
            }
        case let keys as [Any]:
            pageObjects.append((nil, ["keys": keys]))
        default:
            throw ParseError(description: "needs an object with \"pages\" or \"keys\"")
        }

        var pages: [DeckPage] = []
        for (pi, entry) in pageObjects.enumerated() {
            let pc = gridValue(entry.object["columns"], columnRange, columns, "columns", &warnings)
            let pr = gridValue(entry.object["rows"], rowRange, rows, "rows", &warnings)
            let rawKeys = entry.object["keys"] as? [Any] ?? []
            var keys: [DeckKey?] = []
            for (ki, raw) in rawKeys.enumerated() {
                let label = "page \(entry.name ?? String(pi + 1)), key \(ki + 1)"
                if raw is NSNull {
                    keys.append(nil)
                } else if let o = raw as? [String: Any] {
                    if o.isEmpty {
                        keys.append(nil)
                        continue
                    }
                    let key = parseKey(o, home: home)
                    if let problem = key.problem { warnings.append("\(label): \(problem)") }
                    for icon in [key.icon, key.iconLit].compactMap({ $0 }) where !HUD.iconNames.contains(icon) {
                        warnings.append("\(label): no icon called \(icon)")
                    }
                    keys.append(key)
                } else {
                    warnings.append("\(label) is not an object")
                    keys.append(DeckKey(label: "?", tone: .danger, problem: "not an object"))
                }
            }
            // Keys beyond one page's slots spill onto further pages of the same name.
            let perPage = pc * pr
            let chunks = keys.isEmpty ? [[]] : stride(from: 0, to: keys.count, by: perPage).map { Array(keys[$0..<min($0 + perPage, keys.count)]) }
            for (ci, chunk) in chunks.enumerated() {
                var name = entry.name ?? String(pages.count + 1)
                if chunks.count > 1, entry.name != nil { name += " \(ci + 1)" }
                pages.append(DeckPage(name: name, columns: pc, rows: pr, keys: chunk))
            }
        }
        return DeckDocument(pages: pages, warnings: warnings, home: home)
    }

    static func gridValue(_ value: Any?, _ range: ClosedRange<Int>, _ fallback: Int, _ name: String, _ warnings: inout [String]) -> Int {
        guard let value else { return fallback }
        guard let n = (value as? NSNumber)?.intValue, range.contains(n) else {
            warnings.append("\(name) must be \(range.lowerBound) to \(range.upperBound)")
            return fallback
        }
        return n
    }

    static let actionKinds = ["run", "open", "app", "keys", "text", "media", "http", "page", "deck", "launch", "steps"]

    /// One key object. Never throws: problems end up in `problem`. `home`
    /// is the file's `homeAssistant` object, for `entity` keys.
    public static func parseKey(_ o: [String: Any], home: HomeServer? = nil) -> DeckKey {
        var label = (o["label"] as? String) ?? ""
        let icon = o["icon"] as? String
        var problems: [String] = []
        var tone = HUD.Tone.accent
        if let t = o["tone"] as? String {
            if let parsed = parseTone(t) { tone = parsed } else { problems.append("unknown tone \(t)") }
        }
        var action: DeckAction?
        var entity: DeckEntity?
        var state: DeckStateSpec?
        if let named = o["entity"] {
            // A Home Assistant key: the entity decides the action and the state.
            do {
                let parsed = try HomeAssistant.parse(named, o, server: home)
                (entity, action, state) = (parsed.entity, parsed.action, parsed.state)
                let others = actionKinds.filter { o[$0] != nil } + (o["state"] == nil ? [] : ["state"])
                if !others.isEmpty { problems.append("an entity key has no \(others.joined(separator: " or ")) of its own (a second action goes in \"hold\")") }
            } catch {
                problems.append("\(error)")
            }
        } else {
            do {
                action = try parseAction(o)
            } catch {
                problems.append("\(error)")
            }
        }
        var hold: DeckAction?
        if let h = o["hold"] {
            if let ho = h as? [String: Any] {
                do {
                    hold = try parseAction(ho)
                    if hold == nil { problems.append("hold has no action") }
                } catch {
                    problems.append("hold: \(error)")
                }
            } else {
                problems.append("hold must be an object")
            }
        }
        if entity == nil, let s = o["state"] {
            do {
                state = try parseState(s)
            } catch {
                problems.append("state: \(error)")
            }
        }
        var confirm: DeckConfirm?
        switch o["confirm"] {
        case nil: break
        case let b as Bool:
            confirm = b ? .sheet : DeckConfirm.none
        case let s as String where s.lowercased() == "hold": confirm = .hold
        default: problems.append("confirm must be true, false or \"hold\"")
        }
        if action == nil, hold == nil, state == nil, problems.isEmpty {
            problems.append("no action (one of \(actionKinds.joined(separator: ", ")))")
        }
        if let entity {
            if label.isEmpty { label = HomeAssistant.defaultLabel(entity.id) }
            // A lock or an alarm acts on a long press unless the key says otherwise.
            if confirm == nil, action != nil, entity.kind.holdsByDefault { confirm = .hold }
        } else if label.isEmpty, let named = o["entity"] as? String {
            label = named
        }
        if label.isEmpty { label = defaultLabel(action) }
        return DeckKey(
            label: label, icon: icon ?? entity?.kind.icon ?? defaultIcon(action), iconLit: o["iconLit"] as? String, tone: problems.isEmpty ? tone : .danger, action: action, hold: hold,
            state: state, confirm: confirm, problem: problems.isEmpty ? nil : problems.joined(separator: "; "), entity: entity)
    }

    struct Problem: Error, CustomStringConvertible {
        var description: String
        init(_ d: String) { description = d }
    }

    static func parseAction(_ o: [String: Any]) throws -> DeckAction? {
        let present = actionKinds.filter { o[$0] != nil }
        guard let kind = present.first else { return nil }
        if present.count > 1 { throw Problem("one action per key, found \(present.joined(separator: " and "))") }
        let value = o[kind]!
        let timeout = (o["timeout"] as? NSNumber)?.doubleValue
        switch kind {
        case "run":
            if let s = value as? String, !s.isEmpty { return .run(s, cwd: o["cwd"] as? String, timeout: timeout) }
            if let argv = value as? [String], !argv.isEmpty {
                return .run(argv.map(HostCommand.quoted).joined(separator: " "), cwd: o["cwd"] as? String, timeout: timeout)
            }
            throw Problem("run needs a command")
        case "open":
            guard let s = value as? String, !s.isEmpty else { throw Problem("open needs a URL or path") }
            return .open(s)
        case "app":
            guard let s = value as? String, !s.isEmpty else { throw Problem("app needs a name") }
            return .app(s)
        case "keys":
            guard let s = value as? String, let chord = KeyChord(s) else { throw Problem("keys needs a chord like ctrl+shift+m") }
            return .keys(chord)
        case "text":
            guard let s = value as? String else { throw Problem("text needs a string") }
            return .text(s)
        case "media":
            guard let s = value as? String, let key = MediaKey(rawValue: s.lowercased()) else {
                throw Problem("media is one of \(MediaKey.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return .media(key)
        case "http":
            return .http(try parseHTTP(value, o), timeout: timeout)
        case "page":
            guard let s = value as? String, !s.isEmpty else { throw Problem("page needs a page id") }
            return .page(s, board: o["board"] as? String)
        case "deck":
            if let s = value as? String, !s.isEmpty { return .deck(s) }
            if let n = value as? NSNumber { return .deck(String(n.intValue)) }
            throw Problem("deck needs a page name or number")
        case "launch":
            guard let s = value as? String, !s.isEmpty else { throw Problem("launch needs a preset name") }
            return .launch(s)
        case "steps":
            guard let list = value as? [Any], !list.isEmpty else { throw Problem("steps needs a list of actions") }
            var steps: [DeckAction] = []
            for (i, item) in list.enumerated() {
                guard let io = item as? [String: Any], let step = try parseAction(io) else { throw Problem("step \(i + 1) has no action") }
                steps.append(step)
            }
            return .steps(steps, delay: (o["delay"] as? NSNumber)?.doubleValue ?? 0)
        default:
            return nil
        }
    }

    /// `"http": "https://..."` with `method`, `headers`, `body` beside it, or
    /// `"http": {"url": ..., "method": ..., ...}`.
    static func parseHTTP(_ value: Any, _ outer: [String: Any]) throws -> DeckHTTP {
        let o: [String: Any]
        if let s = value as? String {
            o = outer.merging(["url": s]) { _, new in new }
        } else if let inner = value as? [String: Any] {
            o = inner
        } else {
            throw Problem("http needs a URL")
        }
        guard let url = o["url"] as? String, let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { throw Problem("http needs an http(s) URL") }
        var headers: [String: String] = [:]
        if let h = o["headers"] as? [String: Any] {
            for (k, v) in h { headers[k] = (v as? String) ?? "\(v)" }
        }
        var body: String?
        var json = false
        switch o["body"] {
        case nil: break
        case let s as String: body = s
        case let other?:
            guard JSONSerialization.isValidJSONObject(other),
                  let data = try? JSONSerialization.data(withJSONObject: other, options: [.sortedKeys]) else { throw Problem("body must be text or JSON") }
            body = String(decoding: data, as: UTF8.self)
            json = true
        }
        return DeckHTTP(url: url, method: o["method"] as? String, headers: headers, body: body, json: json)
    }

    static func parseState(_ value: Any) throws -> DeckStateSpec {
        let o: [String: Any]
        if let s = value as? String {
            if let probe = DeskProbe(rawValue: s) { return DeckStateSpec(source: .probe(probe), interval: 5) }
            o = ["run": s]
        } else if let d = value as? [String: Any] {
            o = d
        } else {
            throw Problem("state must be an object")
        }
        let source: DeckStateSource
        if let s = o["run"] as? String, !s.isEmpty {
            source = .run(s, cwd: o["cwd"] as? String)
        } else if let h = o["http"] {
            source = .http(try parseHTTP(h, o))
        } else if let p = o["probe"] as? String {
            guard let probe = DeskProbe(rawValue: p) else {
                throw Problem("probe is one of \(DeskProbe.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            source = .probe(probe)
        } else {
            throw Problem("needs run, http or probe")
        }
        if let on = o["on"] as? String, (try? NSRegularExpression(pattern: on)) == nil {
            throw Problem("\"on\" is not a valid regular expression")
        }
        let isProbe: Bool = { if case .probe = source { return true } else { return false } }()
        let interval = max(1, (o["interval"] as? NSNumber)?.doubleValue ?? (isProbe ? 5 : 10))
        let timeout = max(0.5, (o["timeout"] as? NSNumber)?.doubleValue ?? 5)
        let show = (o["show"] as? Bool) ?? false
        return DeckStateSpec(source: source, interval: interval, timeout: timeout, on: o["on"] as? String, field: o["field"] as? String, show: show)
    }

    static func parseTone(_ name: String) -> HUD.Tone? {
        switch name.lowercased() {
        case "accent", "cyan", "primary": return .accent
        case "accent2", "magenta", "secondary": return .accent2
        case "ok", "green", "good": return .ok
        case "warn", "yellow", "amber", "warning": return .warn
        case "danger", "red", "error": return .danger
        case "dim", "grey", "gray": return .dim
        default: return nil
        }
    }

    static func defaultLabel(_ action: DeckAction?) -> String {
        switch action {
        case .media(let k)?: return k.rawValue.replacingOccurrences(of: "-", with: " ")
        case .page(let p, _)?: return p
        case .deck(let p)?: return p
        case .launch(let p)?: return p
        case .app(let a)?: return a
        case .keys(let c)?: return c.description
        case .open(let target)?:
            // `https://github.com/x` -> `Github.com`, `~/Downloads` -> `Downloads`.
            if let url = URL(string: target), let host = url.host, !host.isEmpty {
                let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                return name.prefix(1).uppercased() + name.dropFirst()
            }
            let last = (target as NSString).lastPathComponent
            return last.isEmpty || last == "~" ? "Home" : last
        default: return "key"
        }
    }

    static func defaultIcon(_ action: DeckAction?) -> String? {
        switch action {
        case .media(let k)?:
            switch k {
            case .playPause, .play: return "play"
            case .pause: return "pause"
            case .next: return "next"
            case .previous: return "previous"
            case .stop: return "stop"
            case .volumeUp: return "volume"
            case .volumeDown: return "volume"
            case .mute: return "mute"
            case .micMute: return "mic"
            case .brightnessUp, .brightnessDown: return "brightness"
            }
        case .run?: return "shell"
        case .open(let t)?: return t.lowercased().hasPrefix("http") ? "browser" : "folder"
        case .app(let a)?: return a.lowercased() == "terminal" ? "shell" : (a.lowercased() == "browser" ? "browser" : "launch")
        case .keys?, .text?: return "keyboard"
        case .http?: return "link"
        case .page?, .deck?: return "more"
        case .launch?: return "agent"
        case .steps?: return "sparkle"
        case .entity?: return "home"
        case nil: return nil
        }
    }

    /// "Unexpected character at line 4" from whatever the JSON parser said.
    static func describe(_ error: Error, in data: Data) -> String {
        let ns = error as NSError
        let text = (ns.userInfo[NSDebugDescriptionErrorKey] as? String) ?? ns.localizedDescription
        // Foundation reports a character offset on some platforms, a line on others.
        if let range = text.range(of: #"character (\d+)"#, options: .regularExpression),
           let offset = Int(text[range].split(separator: " ").last ?? "") {
            let prefix = data.prefix(offset)
            let line = prefix.reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) }
            return "not valid JSON near line \(line)"
        }
        if let range = text.range(of: #"line \d+"#, options: .regularExpression) {
            return "not valid JSON near \(text[range])"
        }
        return "not valid JSON"
    }
}
