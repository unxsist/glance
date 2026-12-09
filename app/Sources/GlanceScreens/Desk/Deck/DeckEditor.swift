import Foundation
import GlanceControl
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The common edits to `deck.json` for a UI (the Mac app's Deck tab): a
/// key's label, icon, tone and one simple action, clearing a key, adding a
/// page. Everything else in the file (state, hold actions, confirm, notes,
/// unknown fields, key order, number text) stays exactly as it was, so a
/// hand-written file survives being edited here.
public struct DeckFileEditor: Equatable {
    public private(set) var root: OrderedJSON

    /// Action fields a key may have; a key has one of them.
    public static let actionFields = ["run", "open", "app", "keys", "text", "media", "http", "page", "deck", "launch", "steps", "entity"]
    /// Options that belong to one action, dropped when the action changes.
    static let actionOptions: [String: [String]] = [
        "run": ["cwd", "timeout"], "http": ["method", "headers", "body", "timeout"], "page": ["board"], "steps": ["delay"],
        "entity": ["service", "data"],
    ]
    /// The action kinds this editor writes (others are kept, but edited in the file).
    public static let simpleKinds = ["run", "open", "app", "keys", "text", "media", "page", "deck", "launch", "http"]
    public static let tones = ["accent", "accent2", "ok", "warn", "danger", "dim"]

    /// Parses a deck file. A one-page form (`{"keys": [...]}` or a bare
    /// array) becomes `{"pages": [{"name": "Deck", "keys": [...]}]}`.
    public init(text: String) throws {
        let json = try OrderedJSON.parse(text)
        switch json {
        case .array(let keys):
            root = .object([("pages", .array([.object([("name", .string("Deck")), ("keys", .array(keys))])]))])
        case .object(var pairs):
            if case .array? = json["pages"] {
                root = json
            } else if let keys = json["keys"] {
                pairs.removeAll { $0.0 == "keys" }
                pairs.append(("pages", .array([.object([("name", .string("Deck")), ("keys", keys)])])))
                root = .object(pairs)
            } else {
                pairs.append(("pages", .array([])))
                root = .object(pairs)
            }
        default:
            throw DeckParser.ParseError(description: "the deck file must be a JSON object or array")
        }
    }

    /// The built-in deck for a platform, as a starting point for a new file.
    public static func starting(platform: String) -> DeckFileEditor {
        // The built-in decks are tested to parse.
        (try? DeckFileEditor(text: DeckDefaults.json(for: platform))) ?? (try! DeckFileEditor(text: #"{"pages": []}"#))
    }

    /// The file's text: two-space indents, key order kept, and a key (or
    /// any other small object) on one line, the way a deck is written by hand.
    public var text: String { Self.write(root, level: 0) + "\n" }

    static let lineWidth = 110

    static func write(_ json: OrderedJSON, level: Int) -> String {
        let pad = String(repeating: "  ", count: level + 1), close = String(repeating: "  ", count: level)
        switch json {
        case .array(let items) where !items.isEmpty:
            if level > 1, let line = oneLine(json), line.count + pad.count <= lineWidth { return line }
            return "[\n" + items.map { pad + write($0, level: level + 1) }.joined(separator: ",\n") + "\n" + close + "]"
        case .object(let pairs) where !pairs.isEmpty:
            if level > 0, let line = oneLine(json), line.count + pad.count <= lineWidth { return line }
            return "{\n" + pairs.map { pad + OrderedJSON.string($0.0).pretty() + ": " + write($0.1, level: level + 1) }.joined(separator: ",\n") + "\n" + close + "}"
        default:
            return json.pretty()
        }
    }

    /// `{ "entity": "light.desk_lamp" }`; nil for anything that holds a list of objects.
    static func oneLine(_ json: OrderedJSON) -> String? {
        switch json {
        case .array(let items):
            if items.isEmpty { return "[]" }
            var parts: [String] = []
            for item in items {
                if case .object = item { return nil }
                guard let part = oneLine(item) else { return nil }
                parts.append(part)
            }
            return "[" + parts.joined(separator: ", ") + "]"
        case .object(let pairs):
            if pairs.isEmpty { return "{}" }
            var parts: [String] = []
            for (key, value) in pairs {
                guard let part = oneLine(value) else { return nil }
                parts.append(OrderedJSON.string(key).pretty() + ": " + part)
            }
            return "{ " + parts.joined(separator: ", ") + " }"
        default:
            return json.pretty()
        }
    }

    // MARK: Pages

    public struct Page: Equatable {
        public var name: String
        public var columns: Int
        public var rows: Int
        /// Keys in reading order; nil is a gap. Padded to fill the grid.
        public var keys: [DeckKeyDraft?]
        /// Keys past the grid's slots (the board shows them on more pages).
        public var overflow: Int
    }

    private var pageObjects: [OrderedJSON] { root["pages"]?.array ?? [] }

    public var pages: [Page] {
        let columns = Self.int(root["columns"]) ?? DeckParser.defaultColumns
        let rows = Self.int(root["rows"]) ?? DeckParser.defaultRows
        return pageObjects.enumerated().map { i, page in
            let c = max(1, min(5, Self.int(page["columns"]) ?? columns))
            let r = max(1, min(4, Self.int(page["rows"]) ?? rows))
            let raw = page["keys"]?.array ?? []
            var keys: [DeckKeyDraft?] = raw.prefix(c * r).map { DeckKeyDraft(json: $0) }
            while keys.count < c * r { keys.append(nil) }
            return Page(name: page["name"]?.string ?? "Page \(i + 1)", columns: c, rows: r, keys: keys, overflow: max(0, raw.count - c * r))
        }
    }

    /// The key at a slot, as written in the file.
    public func json(page: Int, slot: Int) -> OrderedJSON? {
        guard page < pageObjects.count, let keys = pageObjects[page]["keys"]?.array, slot < keys.count else { return nil }
        let key = keys[slot]
        return key.isObject && key != .object([]) ? key : nil
    }

    /// Writes the draft's fields into the key at a slot (making the key, and
    /// gaps before it, when needed). Other fields of the key are kept.
    public mutating func set(page: Int, slot: Int, _ draft: DeckKeyDraft) {
        editKeys(page) { keys in
            while keys.count <= slot { keys.append(.null) }
            var key = keys[slot].isObject ? keys[slot] : .object([])
            draft.apply(to: &key)
            keys[slot] = key
        }
    }

    /// Leaves a gap where the key was.
    public mutating func clear(page: Int, slot: Int) {
        editKeys(page) { keys in
            guard slot < keys.count else { return }
            keys[slot] = .null
            while let last = keys.last, last == .null { keys.removeLast() }
        }
    }

    /// Swaps two slots of a page.
    public mutating func swap(page: Int, _ a: Int, _ b: Int) {
        editKeys(page) { keys in
            while keys.count <= max(a, b) { keys.append(.null) }
            keys.swapAt(a, b)
            while let last = keys.last, last == .null { keys.removeLast() }
        }
    }

    /// Adds an empty page at the end; returns its index.
    @discardableResult
    public mutating func addPage(name: String) -> Int {
        var pages = pageObjects
        pages.append(.object([("name", .string(name)), ("keys", .array([]))]))
        root["pages"] = .array(pages)
        return pages.count - 1
    }

    // MARK: Home Assistant

    /// The file's `homeAssistant` object, as written.
    public var home: (url: String, token: String)? {
        guard let section = root["homeAssistant"], let url = section["url"]?.string, let token = section["token"]?.string else { return nil }
        return (url, token)
    }

    /// Writes the `homeAssistant` object: the instance's address and the
    /// reference to the token's file. It goes first in a file that had none.
    public mutating func setHome(url: String, token: String) {
        let section = OrderedJSON.object([("url", .string(url)), ("token", .string(token))])
        if root["homeAssistant"] != nil {
            root["homeAssistant"] = section
        } else if case .object(var pairs) = root {
            pairs.insert(("homeAssistant", section), at: 0)
            root = .object(pairs)
        }
    }

    /// The entity ids of the file's `entity` keys.
    public var entities: [String] {
        pageObjects.flatMap { $0["keys"]?.array ?? [] }.compactMap { $0["entity"]?.string }
    }

    /// Adds `{ "entity": id }` keys at the end of the page called `page`,
    /// making the page when there is none. An entity that already has a key
    /// anywhere in the file gets no second one. Returns the ids added.
    @discardableResult
    public mutating func addEntities(_ ids: [String], page name: String) -> [String] {
        var have = Set(entities)
        let new = ids.filter { have.insert($0).inserted }
        guard !new.isEmpty else { return [] }
        let index = pageObjects.firstIndex { $0["name"]?.string?.lowercased() == name.lowercased() } ?? addPage(name: name)
        editKeys(index) { keys in
            while let last = keys.last, last == .null { keys.removeLast() }
            keys += new.map { .object([("entity", .string($0))]) }
        }
        return new
    }

    private mutating func editKeys(_ page: Int, _ body: (inout [OrderedJSON]) -> Void) {
        var pages = pageObjects
        guard page < pages.count else { return }
        var keys = pages[page]["keys"]?.array ?? []
        body(&keys)
        pages[page]["keys"] = .array(keys)
        root["pages"] = .array(pages)
    }

    static func int(_ j: OrderedJSON?) -> Int? {
        if case .number(let n)? = j { return Double(n).map { Int($0) } }
        return nil
    }

    // MARK: Files

    /// Writes the text atomically. A new file is made readable by its owner
    /// only; an existing one keeps its mode, minus write for group and
    /// others (a file others can write runs nothing; see `DeckFileTrust`).
    public static func write(_ text: String, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(Windows)
        // No modes: the file written next to it takes the folder's access
        // list (the profile's: the user's alone) and keeps it as it moves
        // into place, also over a file that let others write.
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).glance-\(Win32.currentProcess)")
        try Data(text.utf8).write(to: temp)
        if let why = Win32.replaceFile(temp.path, with: url.path) {
            _ = Win32.removeFile(temp.path)
            throw DeckParser.ParseError(description: "cannot write \(url.path): \(why)")
        }
        #else
        var mode = 0o600
        if let m = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber { mode = m.intValue & ~0o022 }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).glance-\(getpid())")
        try Data(text.utf8).write(to: temp)
        _ = chmod(temp.path, mode_t(mode))
        guard rename(temp.path, url.path) == 0 else {
            let why = String(cString: strerror(errno))
            unlink(temp.path)
            throw DeckParser.ParseError(description: "cannot write \(url.path): \(why)")
        }
        #endif
    }
}

/// The fields of one key that `DeckFileEditor` edits.
public struct DeckKeyDraft: Equatable, Sendable {
    public var label: String
    public var icon: String?
    public var tone: String?
    /// The action's kind (`run`, `open`, `media` ...) and its value (the
    /// command, URL, app, chord, text, media key, page, deck page or preset).
    /// `kind` nil: no action. A kind this editor does not write (`steps`, an
    /// `http` object) reads as `editable == false` and is left alone.
    public var kind: String?
    public var value: String
    /// The action can be changed here (a plain string value).
    public private(set) var editable = true
    /// The key also has a hold action, state or confirm setting (kept).
    public private(set) var extras: [String] = []

    public init(label: String, icon: String? = nil, tone: String? = nil, kind: String? = nil, value: String = "") {
        self.label = label
        self.icon = icon
        self.tone = tone
        self.kind = kind
        self.value = value
    }

    /// Nil for a gap (`null` or `{}`).
    public init?(json: OrderedJSON) {
        guard json.isObject, json != .object([]) else { return nil }
        label = json["label"]?.string ?? ""
        icon = json["icon"]?.string
        tone = json["tone"]?.string
        kind = DeckFileEditor.actionFields.first { json[$0] != nil }
        value = ""
        if let kind, let v = json[kind] {
            switch v {
            case .string(let s): value = s
            case .number(let n): value = n
            case .array(let parts) where kind == "run":
                value = parts.compactMap(\.string).joined(separator: " ")
                editable = false
            default: editable = false
            }
            if !DeckFileEditor.simpleKinds.contains(kind) { editable = false }
        }
        for field in ["hold", "state", "confirm", "iconLit"] where json[field] != nil { extras.append(field) }
    }

    /// The key as the board would read it, for previews and approval checks.
    public var key: DeckKey {
        var o: [String: Any] = ["label": label]
        if let icon { o["icon"] = icon }
        if let tone { o["tone"] = tone }
        if let kind { o[kind] = value }
        return DeckParser.parseKey(o)
    }

    func apply(to key: inout OrderedJSON) {
        key["label"] = label.isEmpty ? nil : .string(label)
        key["icon"] = (icon?.isEmpty ?? true) ? nil : .string(icon!)
        key["tone"] = (tone?.isEmpty ?? true) || tone == "accent" ? nil : .string(tone!)
        guard editable else { return }
        let old = DeckFileEditor.actionFields.first { key[$0] != nil }
        if old != kind {
            for field in DeckFileEditor.actionFields { key[field] = nil }
            if let old { for o in DeckFileEditor.actionOptions[old] ?? [] { key[o] = nil } }
        }
        if let kind { key[kind] = .string(value) }
    }
}
